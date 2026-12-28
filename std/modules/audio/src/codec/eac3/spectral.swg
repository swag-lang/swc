//! Format: Dolby Digital Plus (E-AC-3) packet decoder component.
//! Supported: Spectral extension: its strategy, coordinates, translation, border attenuation, and noise blending.
//! Not supported: Encoding.
//! Role: This file rebuilds the high frequencies that a channel derives from its low ones.
//
#global #[Swag.StrictSafety]
#global namespace Dolby
#global internal

using Core, Core.Errors

private const MaxSpectralBands = 17
private const BandBins         = 12_u32

// Table E2.11: subbands that join the one before them when a frame does not state its bands.
private const DefaultJoins: [MaxSpectralBands] bool = [
    false, false, false, false, false, false, false, false, true, false, true, false, true, false, true, false, true]

// Returns the first coefficient of a spectral-extension subband.
private func subbandStart(subband: u32)->u32 => 25 + BandBins * subband

// How the channels of a frame extend their spectrum. A block keeps what it does not state again.
struct SpectralExtension
{
    active:     bool
    known:      bool                                // This frame already stated its bands.
    channels:   [MaxFullBandwidthChannels] bool     // Channels that use the extension.
    located:    [MaxFullBandwidthChannels] bool     // Channels whose coordinates this frame stated.
    copyStart:  u32                                 // First coefficient the extension copies.
    begin:      u32                                 // First extended coefficient.
    firstSub:   u32                                 // Subband of `begin`.
    joins:      [MaxSpectralBands] bool
    bandCount:  u32
    bandSizes:  [MaxSpectralBands] u32
    signalGain: [MaxFullBandwidthChannels, MaxSpectralBands] f64
    noiseGain:  [MaxFullBandwidthChannels, MaxSpectralBands] f64
}

impl SpectralExtension
{
    // Forgets the state that no frame hands to the next one.
    mtd beginFrame()
    {
        .active = false
        .known  = false
        for channel in MaxFullBandwidthChannels
        {
            .channels[channel] = false
            .located[channel]  = false
        }
    }

    // Reads the strategy and the coordinates of one block.
    mtd read(reader: *BitReader, acmod, channelCount: u32, firstBlock: bool) fail
    {
        if firstBlock or reader.readBit()
        {
            .active = reader.readBit() != 0
            if .active
            {
                try .readStrategy(reader, acmod, channelCount)
            }
            else
            {
                for channel in channelCount
                {
                    .channels[channel] = false
                }
            }
        }

        for channel in channelCount
        {
            if not .channels[channel]
            {
                .located[channel] = false
                continue
            }

            if not .located[channel] or reader.readBit()
            {
                .located[channel] = true
                .readCoordinates(reader, channel)
            }
        }
    }

    private mtd readStrategy(reader: *BitReader, acmod, channelCount: u32) fail
    {
        for channel in channelCount
        {
            .channels[channel] = acmod == 1 or reader.readBit() != 0
        }

        .copyStart = subbandStart(reader.read(2))
        let beginCode = reader.read(3)
        let endCode   = reader.read(3)
        .firstSub = beginCode < 6 ? beginCode + 2 : beginCode * 2 - 3
        let endSub = endCode < 3 ? endCode + 5 : endCode * 2 + 3
        .begin = subbandStart(.firstSub)
        if endSub <= .firstSub or .copyStart >= .begin
        {
            fail InvalidFormatError{"E-AC-3 spectral extension range is invalid"}
        }

        if reader.readBit()
        {
            for subband in .firstSub + 1 until endSub
            {
                .joins[subband] = reader.readBit() != 0
            }
        }
        else if not .known
        {
            .joins = DefaultJoins
        }

        .known        = true
        .bandCount    = 1
        .bandSizes[0] = BandBins
        for subband in .firstSub + 1 until endSub
        {
            if .joins[subband]
            {
                .bandSizes[.bandCount - 1] += BandBins
            }
            else
            {
                .bandSizes[.bandCount] = BandBins
                .bandCount += 1
            }
        }
    }

    private mtd readCoordinates(reader: *BitReader, channel: u32)
    {
        let blend  = cast(f64, reader.read(5)) / 32.0
        let master = 3 * reader.read(2)
        var end    = .begin
        for band in .bandCount
        {
            end += .bandSizes[band]
        }

        var start = cast(f64, .begin)
        for band in .bandCount
        {
            let exponent = reader.read(4)
            let mantissa = cast(f64, reader.read(2))
            var gain     = exponent == 15 ? mantissa / 4.0 : (mantissa + 4.0) / 8.0
            gain *= 32.0 * mantissaScale(cast(s32, exponent + master))

            // The higher the band, the more noise replaces the copied signal.
            let size  = cast(f64, .bandSizes[band])
            let ratio = Math.clamp((start + 0.5 * size) / cast(f64, end) - blend, 0.0, 1.0)
            .noiseGain[channel, band]  = gain * Math.sqrt(ratio)
            .signalGain[channel, band] = gain * Math.sqrt(1.0 - ratio)
            start += size
        }
    }

    // Fills the extended coefficients of `channel` from the decoded ones below them.
    //
    // `attenuation` is the notch code for the seams of the copy, or negative to keep them.
    mtd const extend(channel: u32, attenuation: s32, coefficients: [..] f64, noise: *DitherGenerator)
    {
        var energies: [MaxSpectralBands] f64
        var seams:    [MaxSpectralBands] bool
        var source = .copyStart
        var target = .begin
        seams[0] = true
        for band in .bandCount
        {
            let size = .bandSizes[band]
            if source + size > .begin
            {
                source      = .copyStart
                seams[band] = true
            }

            for _ in size
            {
                if source == .begin
                {
                    source      = .copyStart
                    seams[band] = true
                }

                let value = coefficients[source]
                coefficients[target] = value
                energies[band]       += value * value
                source               += 1
                target               += 1
            }
        }

        target = .begin
        if attenuation >= 0
        {
            // Table E3.14 falls by the same factor from row to row and from tap to tap.
            let edge = Math.pow(2.0, -cast(f64, attenuation + 1) / 15.0)
            for band in .bandCount
            {
                if seams[band]
                {
                    coefficients[target - 2] *= edge
                    coefficients[target - 1] *= edge * edge
                    coefficients[target]     *= edge * edge * edge
                    coefficients[target + 1] *= edge * edge
                    coefficients[target + 2] *= edge
                }

                target += .bandSizes[band]
            }
        }

        // Noise of unit variance: a uniform distribution reaches the square root of three.
        target = .begin
        for band in .bandCount
        {
            let size       = .bandSizes[band]
            let signalGain = .signalGain[channel, band]
            let noiseGain  = .noiseGain[channel, band] * Math.sqrt(energies[band] * 3.0 / cast(f64, size)) / 8_388_608.0
            for _ in size
            {
                coefficients[target] = coefficients[target] * signalGain + noise.get(noiseGain)
                target += 1
            }
        }
    }
}
