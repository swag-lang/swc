//! Format: Dolby Digital Plus (E-AC-3) packet decoder component.
//! Supported: Independent and dependent E-AC-3 substreams through 5.1 channels, with coupling, the adaptive hybrid transform, and spectral extension.
//! Not supported: Enhanced coupling. Mixing metadata and transient pre-noise data are skipped.
//! Role: This file owns E-AC-3 frame syntax, audio blocks, and coupling.
//
#global namespace Dolby

using Core, Core.Errors, Core.Math

// Table E2.10: one five-bit frame strategy expands to six block strategies.
private const Eac3FrameExponentStrategies: [32, 6] u32 = [
    1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 3, 1, 0, 0, 0, 2, 0, 1, 0, 0, 0, 3, 3,
    2, 0, 0, 2, 0, 0, 2, 0, 0, 2, 0, 3, 2, 0, 0, 3, 2, 0, 2, 0, 0, 3, 3, 3,
    2, 0, 1, 0, 0, 0, 2, 0, 2, 0, 0, 3, 2, 0, 2, 0, 2, 0, 2, 0, 2, 0, 3, 3,
    2, 0, 3, 2, 0, 0, 2, 0, 3, 2, 0, 3, 2, 0, 3, 3, 2, 0, 2, 0, 3, 3, 3, 3,
    3, 1, 0, 0, 0, 0, 3, 1, 0, 0, 0, 3, 3, 2, 0, 0, 2, 0, 3, 2, 0, 0, 3, 3,
    3, 2, 0, 2, 0, 0, 3, 2, 0, 2, 0, 3, 3, 2, 0, 3, 2, 0, 3, 2, 0, 3, 3, 3,
    3, 3, 1, 0, 0, 0, 3, 3, 2, 0, 0, 3, 3, 3, 2, 0, 2, 0, 3, 3, 2, 0, 3, 3,
    3, 3, 3, 2, 0, 0, 3, 3, 3, 2, 0, 3, 3, 3, 3, 3, 2, 0, 3, 3, 3, 3, 3, 3]

// The types of a substream. A converted one is an independent one that was made from AC-3.
private const IndependentStream = 0_u32
private const DependentStream   = 1_u32
private const ConvertedStream   = 2_u32

private const EnhancedCouplingMessage     = "E-AC-3 enhanced coupling is not supported"
private const MaxEac3ChannelBandwidthCode = 60_u32
private const MaxEac3FrameBytes           = 2 * (1 << 11)

private struct Eac3Bsi
{
    streamType:   u32
    frameSize:    u32
    fscod:        u32
    reducedFscod: u32
    sampleRate:   u32
    blocks:       u32
    acmod:        u32
    nfchans:      u32
    lfeon:        bool
    channelMap:   u32     // Positions that a dependent substream states for its channels, or zero.
}

private struct Eac3Frame
{
    expstre:     bool
    snrStrategy: u32
    blockSwitch: bool
    ditherFlags: bool
    allocation:  bool
    fastGain:    bool
    delta:       bool
    skip:        bool
    coupling:    [BlocksPerAc3Frame] bool
    couplingNew: [BlocksPerAc3Frame] bool
    couplingExp: [BlocksPerAc3Frame] u32
    channelExp:  [BlocksPerAc3Frame, MaxFullBandwidthChannels] u32
    lfeExp:      [BlocksPerAc3Frame] u32
    coarseSnr:   u32
    fineSnr:     u32
    hybrid:      [HybridChannels] bool     // Channels coded with the hybrid transform.
    anyHybrid:   bool
    attenuation: [MaxFullBandwidthChannels] s32     // Notch codes of the spectral extension, or -1.
}

// Decodes the frames of one substream, independent or not.
internal struct Eac3Decoder
{
    sampleRate:      u32
    channels:        u32
    block:           Ac3Block
    imdct:           [MaxChannels] Imdct
    stereoImdct:     StereoImdct
    surroundImdct:   SurroundImdct
    mantissaGains:   PreparedMantissaGains
    coefficients:    [MaxChannels, SamplesPerBlock] f64
    dither:          DitherGenerator
    spectral:        SpectralExtension
    hybrid:          [HybridChannels] HybridSpectra
    firstLeak:       bool     // The next coupled block of the frame states the leak terms.
    packetCopy:      [MaxEac3FrameBytes + MantissaReadPadding] u8
    packetCopyBytes: u64
}

internal func eac3BitAllocationFscod(fscod, reducedFscod: u32)->u32 => fscod == 3 ? reducedFscod : fscod

private func parseEac3Bsi(reader: *BitReader)->Eac3Bsi fail
{
    if reader.read(16) != 0x0B77
    {
        fail InvalidFormatError{"E-AC-3 packet has an invalid sync word"}
    }

    var result: #returntype
    result.streamType = reader.read(2)
    if result.streamType > ConvertedStream
    {
        fail InvalidFormatError{"E-AC-3 packet has a reserved substream type"}
    }

    discard reader.read(3)
    result.frameSize = (reader.read(11) + 1) * 2
    result.fscod     = reader.read(2)
    if result.fscod == 3
    {
        let reduced = reader.read(2)
        if reduced >= 3
        {
            fail InvalidFormatError{"E-AC-3 packet has a reserved reduced sample rate"}
        }

        result.sampleRate   = SampleRates[reduced] / 2
        result.reducedFscod = reduced
        result.blocks       = 6
    }
    else
    {
        result.sampleRate = SampleRates[result.fscod]
        const BlockCounts: [4] u32 = [1, 2, 3, 6]
        result.blocks = BlockCounts[reader.read(2)]
    }

    result.acmod   = reader.read(3)
    result.nfchans = FullBandwidthChannels[result.acmod]
    result.lfeon   = reader.readBit() != 0
    let bsid = reader.read(5)
    if bsid < 11 or bsid > 16
    {
        fail InvalidFormatError{"E-AC-3 packet has an invalid bit-stream identification"}
    }

    discard reader.read(5)
    if reader.readBit()
    {
        reader.skip(8)
    }

    if not result.acmod
    {
        reader.skip(5)
        if reader.readBit()
        {
            reader.skip(8)
        }
    }

    if result.streamType == DependentStream and reader.readBit()
    {
        result.channelMap = reader.read(16)
    }

    skipMixingMetadata(reader, result)
    if reader.readBit()
    {
        reader.skip(5)     // bsmod, copyrightb, origbs
        if result.acmod == 2
        {
            reader.skip(4)     // dsurmod, dheadphonmod
        }

        if result.acmod >= 6
        {
            reader.skip(2)     // dsurexmod
        }

        if reader.readBit()
        {
            reader.skip(8)     // mixlevel, roomtyp, adconvtyp
        }

        if not result.acmod and reader.readBit()
        {
            reader.skip(8)
        }

        if result.fscod < 3
        {
            reader.skip(1)     // sourcefscod
        }
    }

    if result.streamType == ConvertedStream
    {
        if result.blocks == 6 or reader.readBit()
        {
            reader.skip(6)     // frmsizecod
        }
    }
    else if result.streamType == IndependentStream and result.blocks != 6
    {
        reader.skip(1)     // convsync
    }

    if reader.readBit()
    {
        let bytes = reader.read(6) + 1
        reader.skip(cast(u64, bytes) * 8)
    }

    if reader.overrun
    {
        fail InvalidFormatError{"E-AC-3 bit-stream information is truncated"}
    }

    return result
}

// Skips what only a mixer of several programs needs. It does not change the program itself.
private func skipMixingMetadata(reader: *BitReader, bsi: Eac3Bsi)
{
    if not reader.readBit()
    {
        return
    }

    if bsi.acmod > 2
    {
        reader.skip(2)     // dmixmod
        if bsi.acmod & 1
        {
            reader.skip(6)     // ltrtcmixlev, lorocmixlev
        }

        if bsi.acmod & 4
        {
            reader.skip(6)     // ltrtsurmixlev, lorosurmixlev
        }
    }

    if bsi.lfeon and reader.readBit()
    {
        reader.skip(5)     // lfemixlevcod
    }

    // The rest places a programme among others.
    if bsi.streamType != IndependentStream
    {
        return
    }

    // pgmscl, pgmscl2, extpgmscl
    let scales = bsi.acmod ? 2 : 3
    for scales
    {
        if reader.readBit()
        {
            reader.skip(6)
        }
    }

    switch reader.read(2)
    {
    case 1: reader.skip(5)
    case 2: reader.skip(12)
    case 3: reader.skip((reader.read(5) + 2) * 8)
    }

    if bsi.acmod < 2
    {
        // panmean and paninfo of each program
        for 2 - bsi.acmod
        {
            if reader.readBit()
            {
                reader.skip(14)
            }
        }
    }

    if reader.readBit()
    {
        for bsi.blocks
        {
            if bsi.blocks == 1 or reader.readBit()
            {
                reader.skip(5)     // blkmixcfginfo
            }
        }
    }
}

private func parseEac3Frame(reader: *BitReader, bsi: *const Eac3Bsi)->Eac3Frame fail
{
    var result: #returntype
    var hybrid: bool
    if bsi.blocks == 6
    {
        result.expstre = reader.readBit() != 0
        hybrid         = reader.readBit() != 0
    }
    else
    {
        result.expstre = true
    }

    result.snrStrategy = reader.read(2)
    let transients = reader.readBit() != 0
    result.blockSwitch = reader.readBit() != 0
    result.ditherFlags = reader.readBit() != 0
    result.allocation  = reader.readBit() != 0
    result.fastGain    = reader.readBit() != 0
    result.delta       = reader.readBit() != 0
    result.skip        = reader.readBit() != 0
    let attenuated = reader.readBit() != 0
    if bsi.acmod > 1
    {
        result.coupling[0]    = reader.readBit() != 0
        result.couplingNew[0] = true
        var previous = result.coupling[0]
        var block    = 1_u32
        while block < bsi.blocks
        {
            result.couplingNew[block] = reader.readBit() != 0
            if result.couplingNew[block]
            {
                previous = reader.readBit() != 0
            }

            result.coupling[block] = previous
            block += 1
        }
    }

    if result.expstre
    {
        for block in bsi.blocks
        {
            if result.coupling[block]
            {
                result.couplingExp[block] = reader.read(2)
            }

            for channel in bsi.nfchans
            {
                result.channelExp[block, channel] = reader.read(2)
            }
        }
    }
    else
    {
        if bsi.acmod > 1
        {
            var coupled = false
            for block in bsi.blocks where result.coupling[block]
            {
                coupled = true
            }

            if coupled
            {
                let code = reader.read(5)
                for block in bsi.blocks
                {
                    result.couplingExp[block] = Eac3FrameExponentStrategies[code, block]
                }
            }
        }

        for channel in bsi.nfchans
        {
            let code = reader.read(5)
            for block in bsi.blocks
            {
                result.channelExp[block, channel] = Eac3FrameExponentStrategies[code, block]
            }
        }
    }

    if bsi.lfeon
    {
        for block in bsi.blocks
        {
            result.lfeExp[block] = reader.readBit()
        }
    }

    if bsi.streamType == IndependentStream
    {
        let converterStrategies = bsi.blocks == 6 or reader.readBit() != 0
        if converterStrategies
        {
            for bsi.nfchans
            {
                discard reader.read(5)
            }
        }
    }

    if hybrid
    {
        result.readHybridChannels(reader, bsi)
    }

    if result.snrStrategy == 0
    {
        result.coarseSnr = reader.read(6)
        result.fineSnr   = reader.read(4)
    }

    if transients
    {
        for bsi.nfchans
        {
            if reader.readBit()
            {
                reader.skip(18)     // transprocloc, transproclen
            }
        }
    }

    for channel in bsi.nfchans
    {
        result.attenuation[channel] = attenuated and reader.readBit() ? cast(s32, reader.read(5)) : -1
    }

    if bsi.blocks != 1 and reader.readBit()
    {
        // Each block start is an offset in 16-bit words, plus four bits.
        var log2 = 0_u32
        while (1_u32 << log2) < bsi.frameSize / 2
        {
            log2 += 1
        }

        reader.skip(cast(u64, (bsi.blocks - 1)) * (4 + log2))
    }

    if reader.overrun
    {
        fail InvalidFormatError{"E-AC-3 audio-frame header is truncated"}
    }

    return result
}

private impl Eac3Frame
{
    // Reads which channels use the hybrid transform. Only one that states its exponents once in the
    // frame can.
    mtd readHybridChannels(reader: *BitReader, bsi: *const Eac3Bsi)
    {
        var couplingStarts, lfeStarts: u32
        var starts: [MaxFullBandwidthChannels] u32
        var coupled = true
        for block in BlocksPerAc3Frame
        {
            coupled        = coupled and .coupling[block]
            couplingStarts += .couplingNew[block] or .couplingExp[block] ? 1 : 0
            lfeStarts      += .lfeExp[block] ? 1 : 0
            for channel in bsi.nfchans
            {
                starts[channel] += .channelExp[block, channel] ? 1 : 0
            }
        }

        .hybrid[HybridCoupling] = coupled and couplingStarts == 1 and reader.readBit() != 0
        for channel in bsi.nfchans
        {
            .hybrid[channel] = starts[channel] == 1 and reader.readBit() != 0
        }

        .hybrid[HybridLfe] = bsi.lfeon and lfeStarts == 1 and reader.readBit() != 0
        for used in .hybrid where used
        {
            .anyHybrid = true
        }
    }
}

#[Swag.Inline]
private func isDefaultEac3CouplingJoin(absoluteSubband: u32)->bool => absoluteSubband == 8 or
                                                                      absoluteSubband == 10 or
                                                                      absoluteSubband == 11 or
                                                                      absoluteSubband == 13 or
                                                                      absoluteSubband >= 14

internal impl Eac3Decoder
{
    // Prepares the decoder for frames of this shape, and keeps its state when nothing changes.
    mtd configure(sampleRate, channels: u32)
    {
        if .sampleRate != sampleRate or .channels != channels
        {
            .sampleRate = sampleRate
            .channels   = channels
            .resetState()
        }
    }

    // Decodes one frame. `destination` holds the frames that its header states, in WAVE channel order.
    mtd decode!{T}(packet: [..] const u8, destination: [*] T) fail
    {
        var header = BitReader.create(packet.buffer, packet.count)
        let bsi    = try parseEac3Bsi(ref header)
        try .decodeFrame(header, bsi, destination)
    }

    mtd resetState()
    {
        Memory.set(ref .block, 0, #sizeof(.block))
        Memory.set(ref .coefficients, 0, #sizeof(.coefficients))
        .spectral = {}
        .stereoImdct.active = false
        .surroundImdct.reset()
        for channel in MaxChannels
        {
            .imdct[channel].reset()
        }

        .dither.state = 0x6E624EB7
    }

    mtd readCoupling(reader: *BitReader, bsi: *const Eac3Bsi, frame: *const Eac3Frame, blockIndex: u32, firstCoordinates: *[MaxFullBandwidthChannels] bool, firstStrategy: *bool) fail
    {
        let block = ref .block
        block.coupling = frame.coupling[blockIndex]
        if frame.couplingNew[blockIndex]
        {
            if not block.coupling
            {
                for channel in bsi.nfchans
                {
                    block.channelCoupled[channel]     = false
                    (deref firstCoordinates)[channel] = true
                }

                .firstLeak = true
                return
            }

            if reader.readBit()
            {
                fail UnsupportedFormatError{EnhancedCouplingMessage}
            }

            if bsi.acmod == 2
            {
                block.channelCoupled[0] = true
                block.channelCoupled[1] = true
            }
            else
            {
                for channel in bsi.nfchans
                {
                    block.channelCoupled[channel] = reader.readBit() != 0
                }
            }

            block.phaseFlagsInUse = bsi.acmod == 2 and reader.readBit() != 0
            block.couplingBegin   = reader.read(4)

            // Coupling stops where the spectral extension starts.
            let couplingEnd = .spectral.active ? cast(s32, .spectral.firstSub) - 4 : cast(s32, reader.read(4))
            let subbands    = 3_s32 + couplingEnd - cast(s32, block.couplingBegin)
            if subbands < 1 or subbands > 18
            {
                fail InvalidFormatError{"E-AC-3 coupling range is invalid"}
            }

            block.couplingSubbands = cast(u32, subbands)
            let explicitBands = reader.readBit() != 0
            block.couplingBandJoin[0] = false
            block.couplingBands       = block.couplingSubbands
            var subband = 1_u32
            while subband < block.couplingSubbands
            {
                if explicitBands
                {
                    block.couplingBandJoin[subband] = reader.readBit() != 0
                }
                else if deref firstStrategy
                {
                    block.couplingBandJoin[subband] = isDefaultEac3CouplingJoin(block.couplingBegin + subband)
                }

                if block.couplingBandJoin[subband]
                {
                    block.couplingBands -= 1
                }

                subband += 1
            }

            deref firstStrategy       = false
            block.couplingStart       = cast(s32, block.couplingBegin) * 12 + 37
            block.couplingEndMantissa = (couplingEnd + 3) * 12 + 37
        }

        if not block.coupling
        {
            return
        }

        var anyCoordinates = false
        for channel in bsi.nfchans
        {
            if not block.channelCoupled[channel]
            {
                (deref firstCoordinates)[channel] = true
                continue
            }

            let newCoordinates = (deref firstCoordinates)[channel] or reader.readBit() != 0
            (deref firstCoordinates)[channel] = false
            if newCoordinates
            {
                anyCoordinates = true
                block.couplingMaster[channel] = reader.read(2)
                for band in block.couplingBands
                {
                    block.couplingCoordExp[channel, band]  = reader.read(4)
                    block.couplingCoordMant[channel, band] = reader.read(4)
                }
            }
        }

        if bsi.acmod == 2 and block.phaseFlagsInUse and anyCoordinates
        {
            for band in block.couplingBands
            {
                block.couplingPhase[band] = reader.readBit() != 0
            }
        }

        for channel in bsi.nfchans where block.channelCoupled[channel]
        {
            var coordinate: f64
            var coordinateBand = 0_u32
            for subband in block.couplingSubbands
            {
                if not block.couplingBandJoin[subband]
                {
                    let exponent = block.couplingCoordExp[channel, coordinateBand]
                    let mantissa = block.couplingCoordMant[channel, coordinateBand]
                    coordinate = exponent == 15 ? cast(f64, mantissa) / 16.0 : cast(f64, (mantissa + 16)) / 32.0
                    coordinate *= mantissaScale(cast(s32, (exponent + 3 * block.couplingMaster[channel])))
                    if channel == 1 and block.phaseFlagsInUse and block.couplingPhase[coordinateBand]
                    {
                        coordinate = -coordinate
                    }

                    coordinateBand += 1
                }

                block.couplingCoord[channel, subband] = coordinate
            }
        }
    }

    mtd readExponents(reader: *BitReader, bsi: *const Eac3Bsi, frame: *const Eac3Frame, blockIndex: u32) fail
    {
        let block = ref .block
        block.couplingExpStrategy = frame.couplingExp[blockIndex]
        for channel in bsi.nfchans
        {
            block.channelExpStrategy[channel] = frame.channelExp[blockIndex, channel]
        }

        block.lfeExpStrategy = frame.lfeExp[blockIndex]

        for channel in bsi.nfchans where block.channelExpStrategy[channel] and
                                         not block.channelCoupled[channel] and
                                         not .spectral.channels[channel]
        {
            let bandwidth = reader.read(6)
            if bandwidth > MaxEac3ChannelBandwidthCode
            {
                fail InvalidFormatError{"E-AC-3 channel bandwidth code is reserved"}
            }

            block.channelBandwidth[channel] = bandwidth
        }

        if block.coupling and block.couplingExpStrategy
        {
            let couplingSpan = block.couplingEndMantissa - block.couplingStart
            let groupWidth   = 3 * ExponentGroupSize[block.couplingExpStrategy]
            let groups       = cast(u32, couplingSpan / cast(s32, groupWidth))
            try decodeExponents(reader, block.couplingExpStrategy, groups, reader.read(4) << 1, 0, ref block.couplingExponents)
        }

        for channel in bsi.nfchans where block.channelExpStrategy[channel]
        {
            block.channelEnd[channel] = block.channelCoupled[channel] ? block.couplingStart :
                                        .spectral.channels[channel] ? cast(s32, .spectral.begin) :
                                        37 + 3 * cast(s32, block.channelBandwidth[channel] + 12)
            let groupSize = cast(s32, ExponentGroupSize[block.channelExpStrategy[channel]])
            let groups    = cast(u32, ((block.channelEnd[channel] - 1 + 3 * groupSize - 1) / (3 * groupSize)))
            try decodeExponents(reader, block.channelExpStrategy[channel], groups, reader.read(4), 1, ref block.channelExponents[channel, 0])
            discard reader.read(2)
        }

        for channel in bsi.nfchans where not block.channelExpStrategy[channel]
        {
            if block.channelCoupled[channel]
            {
                block.channelEnd[channel] = block.couplingStart
            }
            else if .spectral.channels[channel]
            {
                block.channelEnd[channel] = cast(s32, .spectral.begin)
            }
        }

        if bsi.lfeon and block.lfeExpStrategy
        {
            try decodeExponents(reader, 1, 2, reader.read(4), 1, ref block.lfeExponents)
        }
    }

    mtd readAllocation(reader: *BitReader, bsi: *const Eac3Bsi, frame: *const Eac3Frame, blockIndex: u32, previousChannelEnd: *const ([MaxFullBandwidthChannels] s32), couplingChanged: bool) fail
    {
        let block = ref .block

        // A new frame resets the allocation defaults, even when later blocks reuse them.
        var refreshAll      = not blockIndex
        var refreshCoupling = couplingChanged
        if frame.allocation and reader.readBit()
        {
            refreshAll          = true
            block.slowDecayCode = reader.read(2)
            block.fastDecayCode = reader.read(2)
            block.slowGainCode  = reader.read(2)
            block.dbPerBitCode  = reader.read(2)
            block.floorCode     = reader.read(3)
        }
        else if not blockIndex
        {
            block.slowDecayCode = 2
            block.fastDecayCode = 1
            block.slowGainCode  = 1
            block.dbPerBitCode  = 2
            block.floorCode     = 7
        }

        if not blockIndex
        {
            block.coarseSnr = frame.coarseSnr
            for channel in bsi.nfchans
            {
                block.channelFineSnr[channel]  = frame.fineSnr
                block.channelFastGain[channel] = 4
            }

            block.couplingFineSnr  = frame.fineSnr
            block.couplingFastGain = 4
            block.lfeFineSnr       = frame.fineSnr
            block.lfeFastGain      = 4
        }

        if frame.snrStrategy != 0
        {
            let present = not blockIndex or reader.readBit() != 0
            if present
            {
                refreshAll      = true
                block.coarseSnr = reader.read(6)
                if frame.snrStrategy == 1
                {
                    let fine = reader.read(4)
                    block.couplingFineSnr = fine
                    for channel in bsi.nfchans
                    {
                        block.channelFineSnr[channel] = fine
                    }

                    block.lfeFineSnr = fine
                }
                else
                {
                    if block.coupling
                    {
                        block.couplingFineSnr = reader.read(4)
                    }

                    for channel in bsi.nfchans
                    {
                        block.channelFineSnr[channel] = reader.read(4)
                    }

                    if bsi.lfeon
                    {
                        block.lfeFineSnr = reader.read(4)
                    }
                }
            }
        }

        if frame.fastGain and reader.readBit()
        {
            refreshAll = true
            if block.coupling
            {
                block.couplingFastGain = reader.read(3)
            }

            for channel in bsi.nfchans
            {
                block.channelFastGain[channel] = reader.read(3)
            }

            if bsi.lfeon
            {
                block.lfeFastGain = reader.read(3)
            }
        }

        if bsi.streamType == IndependentStream and reader.readBit()
        {
            reader.skip(10)
        }

        if block.coupling
        {
            let leakPresent = .firstLeak or reader.readBit() != 0
            .firstLeak = false
            if leakPresent
            {
                refreshCoupling        = true
                block.couplingFastLeak = reader.read(3)
                block.couplingSlowLeak = reader.read(3)
            }
        }

        if frame.delta and reader.readBit()
        {
            refreshAll = true
            if block.coupling
            {
                block.couplingDelta.mode = reader.read(2)
                if block.couplingDelta.mode == 3
                {
                    fail InvalidFormatError{"E-AC-3 coupling delta allocation is reserved"}
                }
            }

            for channel in bsi.nfchans
            {
                block.channelDelta[channel].mode = reader.read(2)
                if block.channelDelta[channel].mode == 3
                {
                    fail InvalidFormatError{"E-AC-3 channel delta allocation is reserved"}
                }
            }

            if block.coupling and block.couplingDelta.mode == 1
            {
                block.couplingDelta.count = reader.read(3) + 1
                for segment in block.couplingDelta.count
                {
                    block.couplingDelta.offset[segment] = reader.read(5)
                    block.couplingDelta.length[segment] = reader.read(4)
                    block.couplingDelta.value[segment]  = reader.read(3)
                }
            }

            for channel in bsi.nfchans where block.channelDelta[channel].mode == 1
            {
                block.channelDelta[channel].count = reader.read(3) + 1
                for segment in block.channelDelta[channel].count
                {
                    block.channelDelta[channel].offset[segment] = reader.read(5)
                    block.channelDelta[channel].length[segment] = reader.read(4)
                    block.channelDelta[channel].value[segment]  = reader.read(3)
                }
            }
        }
        else if not blockIndex
        {
            block.couplingDelta.mode = 2
            for channel in bsi.nfchans
            {
                block.channelDelta[channel].mode = 2
            }
        }

        if frame.skip and reader.readBit()
        {
            let bytes = reader.read(9)
            reader.skip(cast(u64, bytes) * 8)
        }

        let slowDecay       = SLOW_DECAY[block.slowDecayCode]
        let fastDecay       = FAST_DECAY[block.fastDecayCode]
        let slowGain        = SLOW_GAIN[block.slowGainCode]
        let dbKnee          = DB_PER_BIT[block.dbPerBitCode]
        let floor           = FLOOR[block.floorCode]
        let allocationFscod = eac3BitAllocationFscod(bsi.fscod, bsi.reducedFscod)

        // Coupling can alter the channel end even when its exponents are reused.
        for channel in bsi.nfchans where refreshAll or
                                         block.channelExpStrategy[channel] or
                                         block.channelEnd[channel] != (deref previousChannelEnd)[channel]
        {
            if frame.hybrid[channel]
            {
                try bitAllocation!{true}(allocationFscod, 0, block.channelEnd[channel], ref block.channelExponents[channel, 0], FAST_GAIN[block.channelFastGain[channel]], slowGain, fastDecay, slowDecay, dbKnee, floor, ((cast(s32, block.coarseSnr) - 15) * 16 + cast(s32, block.channelFineSnr[channel])) * 4, 0, 0, ref block.channelDelta[channel], ref block.channelBap[channel, 0], ref .mantissaGains.channel[channel, 0])
            }
            else
            {
                try bitAllocation!{false}(allocationFscod, 0, block.channelEnd[channel], ref block.channelExponents[channel, 0], FAST_GAIN[block.channelFastGain[channel]], slowGain, fastDecay, slowDecay, dbKnee, floor, ((cast(s32, block.coarseSnr) - 15) * 16 + cast(s32, block.channelFineSnr[channel])) * 4, 0, 0, ref block.channelDelta[channel], ref block.channelBap[channel, 0], ref .mantissaGains.channel[channel, 0])
            }
        }

        if block.coupling and (refreshAll or refreshCoupling or block.couplingExpStrategy)
        {
            if frame.hybrid[HybridCoupling]
            {
                try bitAllocation!{true}(allocationFscod, block.couplingStart, block.couplingEndMantissa, ref block.couplingExponents, FAST_GAIN[block.couplingFastGain], slowGain, fastDecay, slowDecay, dbKnee, floor, ((cast(s32, block.coarseSnr) - 15) * 16 + cast(s32, block.couplingFineSnr)) * 4, cast(s32, (block.couplingFastLeak << 8)) + 768, cast(s32, (block.couplingSlowLeak << 8)) + 768, ref block.couplingDelta, ref block.couplingBap, ref .mantissaGains.coupling)
            }
            else
            {
                try bitAllocation!{false}(allocationFscod, block.couplingStart, block.couplingEndMantissa, ref block.couplingExponents, FAST_GAIN[block.couplingFastGain], slowGain, fastDecay, slowDecay, dbKnee, floor, ((cast(s32, block.coarseSnr) - 15) * 16 + cast(s32, block.couplingFineSnr)) * 4, cast(s32, (block.couplingFastLeak << 8)) + 768, cast(s32, (block.couplingSlowLeak << 8)) + 768, ref block.couplingDelta, ref block.couplingBap, ref .mantissaGains.coupling)
            }
        }

        if bsi.lfeon and (refreshAll or block.lfeExpStrategy)
        {
            if frame.hybrid[HybridLfe]
            {
                try bitAllocation!{true}(allocationFscod, 0, 7, ref block.lfeExponents, FAST_GAIN[block.lfeFastGain], slowGain, fastDecay, slowDecay, dbKnee, floor, ((cast(s32, block.coarseSnr) - 15) * 16 + cast(s32, block.lfeFineSnr)) * 4, 0, 0, null, ref block.lfeBap, ref .mantissaGains.lfe)
            }
            else
            {
                try bitAllocation!{false}(allocationFscod, 0, 7, ref block.lfeExponents, FAST_GAIN[block.lfeFastGain], slowGain, fastDecay, slowDecay, dbKnee, floor, ((cast(s32, block.coarseSnr) - 15) * 16 + cast(s32, block.lfeFineSnr)) * 4, 0, 0, null, ref block.lfeBap, ref .mantissaGains.lfe)
            }
        }
    }

    // Reads the mantissas of a block of a frame that codes some channels with the hybrid transform. Those
    // carry all their blocks in the first one, at their place among the others.
    mtd readHybridMantissas(reader: *BitReader, bsi: *const Eac3Bsi, frame: *const Eac3Frame, blockIndex: u32)
    {
        let block        = ref .block
        let zero         = Simd.splat(0_s32)
        var mantissas    = MantissaReader.create(reader)
        var couplingMantissas: [SamplesPerBlock] f64
        var couplingRead = false
        for channel in bsi.nfchans
        {
            let output = cast([*] f64, ref .coefficients[channel, 0])
            let codes  = cast([*] const s32, ref block.channelBap[channel, 0])
            let gains  = cast([*] const f64, ref .mantissaGains.channel[channel, 0])
            let end    = cast(u64, block.channelEnd[channel])
            if frame.hybrid[channel]
            {
                if not blockIndex
                {
                    readHybridSpectra(reader, codes, gains, end, block.dither[channel] ? ref .dither : null, ref .hybrid[channel])
                }

                Memory.copy(output, ref .hybrid[channel][blockIndex, 0], end * #sizeof(f64))
                Memory.set(output + end, 0, (SamplesPerBlock - end) * #sizeof(f64))
            }
            else if block.dither[channel]
            {
                readChannelMantissas!{true, true, true}(ref mantissas, ref .dither, output, codes, gains, end, zero)
            }
            else
            {
                readChannelMantissas!{true, true, false}(ref mantissas, ref .dither, output, codes, gains, end, zero)
            }

            if not block.coupling or not block.channelCoupled[channel] or couplingRead
            {
                continue
            }

            couplingRead = true
            let span = cast(u64, block.couplingEndMantissa - block.couplingStart)
            if frame.hybrid[HybridCoupling]
            {
                if not blockIndex
                {
                    readHybridSpectra(reader, ref block.couplingBap, ref .mantissaGains.coupling, span, null, ref .hybrid[HybridCoupling])
                }

                Memory.copy(ref couplingMantissas, ref .hybrid[HybridCoupling][blockIndex, 0], span * #sizeof(f64))
            }
            else
            {
                for bin in span
                {
                    couplingMantissas[bin] = mantissas.getPrepared!{true, false}(block.couplingBap[bin], .mantissaGains.coupling[bin])
                }
            }
        }

        if bsi.lfeon
        {
            let output = cast([*] f64, ref .coefficients[bsi.nfchans, 0])
            Memory.set(output, 0, SamplesPerBlock * #sizeof(f64))
            if frame.hybrid[HybridLfe]
            {
                if not blockIndex
                {
                    readHybridSpectra(reader, ref block.lfeBap, ref .mantissaGains.lfe, 7, null, ref .hybrid[HybridLfe])
                }

                Memory.copy(output, ref .hybrid[HybridLfe][blockIndex, 0], 7 * #sizeof(f64))
            }
            else
            {
                for bin in 7
                {
                    output[bin] = mantissas.getPrepared!{true, false}(block.lfeBap[bin], .mantissaGains.lfe[bin])
                }
            }
        }

        if not block.coupling
        {
            return
        }

        let ditherGain = frame.hybrid[HybridCoupling] ? HybridDitherGain : 1.0
        for channel in bsi.nfchans where block.channelCoupled[channel]
        {
            let destination = cast([*] f64, ref .coefficients[channel, cast(u32, block.couplingStart)])
            for bin in block.couplingSubbands * 12
            {
                // Each channel has its own noise where the coupling channel has no bits.
                let value = block.couplingBap[bin] or not block.dither[channel] ?
                            couplingMantissas[bin] :
                            .dither.get(PreparedMantissaGain[block.couplingExponents[bin]] * ditherGain)
                destination[bin] = value * block.couplingCoord[channel, bin / 12] * 8.0
            }
        }
    }

    mtd sourceChannel(destination: u32, bsi: *const Eac3Bsi)->u32 => dolbySourceChannel(destination, bsi.acmod, bsi.nfchans, bsi.lfeon)

    mtd decodeFrame!{T}(parsed: BitReader, bsi: Eac3Bsi, destination: [*] T) fail
    {
        var reader = parsed

        if bsi.frameSize > reader.size
        {
            fail InvalidFormatError{"E-AC-3 packet size does not match its sync-frame header"}
        }

        reader.size = bsi.frameSize

        if bsi.sampleRate != .sampleRate
        {
            fail InvalidFormatError{"E-AC-3 packet sample rate differs from its container track"}
        }

        if bsi.nfchans + (bsi.lfeon ? 1 : 0) != .channels
        {
            fail InvalidFormatError{"E-AC-3 packet channel layout differs from its container track"}
        }

        // Keep the logical limit on the reader while reserving space for
        // unaligned reads from the mantissa decoder.
        let buffer = cast([*] u8, ref .packetCopy[0])
        Memory.copy(buffer, reader.data, reader.size)
        if .packetCopyBytes > reader.size
        {
            Memory.set(buffer + reader.size, 0, .packetCopyBytes - reader.size)
        }

        .packetCopyBytes = reader.size
        reader.data      = buffer

        let frame = try parseEac3Frame(ref reader, ref bsi)
        .spectral.beginFrame()
        .firstLeak = true
        var firstCoordinates: [MaxFullBandwidthChannels] bool
        for channel in bsi.nfchans
        {
            firstCoordinates[channel] = true
        }

        var firstStrategy = true
        for blockIndex in bsi.blocks
        {
            for channel in bsi.nfchans
            {
                .block.blockSwitch[channel] = frame.blockSwitch and reader.readBit() != 0
            }

            for channel in bsi.nfchans
            {
                .block.dither[channel] = not frame.ditherFlags or reader.readBit() != 0
            }

            if reader.readBit()
            {
                reader.skip(8)
            }

            if not bsi.acmod and reader.readBit()
            {
                reader.skip(8)
            }

            try .spectral.read(ref reader, bsi.acmod, bsi.nfchans, not blockIndex)
            let previousChannelEnd = .block.channelEnd
            let hadCoupling        = .block.coupling
            let previousStart      = .block.couplingStart
            let previousEnd        = .block.couplingEndMantissa
            try .readCoupling(ref reader, ref bsi, ref frame, blockIndex, ref firstCoordinates, ref firstStrategy)
            if bsi.acmod == 2
            {
                let rematrixNew = not blockIndex or reader.readBit() != 0
                if rematrixNew
                {
                    var rematrixCount = 4_u32
                    if .block.coupling
                    {
                        if .block.couplingBegin > 2
                        {
                            rematrixCount = 4
                        }
                        else if .block.couplingBegin > 0
                        {
                            rematrixCount = 3
                        }
                        else
                        {
                            rematrixCount = 2
                        }
                    }
                    else if .spectral.active and .spectral.firstSub < 4
                    {
                        rematrixCount = 3
                    }

                    .block.rematrixCount = rematrixCount
                    for band in .block.rematrixCount
                    {
                        .block.rematrix[band] = reader.readBit() != 0
                    }
                }
            }

            try .readExponents(ref reader, ref bsi, ref frame, blockIndex)
            let couplingChanged = not hadCoupling or
                                  previousStart != .block.couplingStart or
                                  previousEnd != .block.couplingEndMantissa
            try .readAllocation(ref reader, ref bsi, ref frame, blockIndex, ref previousChannelEnd, couplingChanged)

            // Check the logical limit at the end of a block before synthesis.
            if frame.anyHybrid
            {
                .readHybridMantissas(ref reader, ref bsi, ref frame, blockIndex)
            }
            else if not reader.overrun
            {
                readPreparedMantissas!{false, true}(ref reader, ref .block, bsi.nfchans, bsi.lfeon, ref .coefficients[0, 0], ref .mantissaGains, ref .dither)
                reader.overrun = reader.bitPos > reader.size * 8
            }
            else
            {
                readPreparedMantissas!{true, true}(ref reader, ref .block, bsi.nfchans, bsi.lfeon, ref .coefficients[0, 0], ref .mantissaGains, ref .dither)
            }

            if reader.overrun
            {
                fail InvalidFormatError{"E-AC-3 audio block is truncated"}
            }

            if bsi.acmod == 2
            {
                applyRematrix(ref .block, ref .coefficients[0, 0])
            }

            for channel in bsi.nfchans where .spectral.channels[channel]
            {
                .spectral.extend(channel, frame.attenuation[channel], ref .coefficients[channel, 0], ref .dither)
            }

            let target = destination + blockIndex * SamplesPerBlock * .channels
            if .channels == 2 and
               not .block.blockSwitch[0] and
               (bsi.nfchans < 2 or not .block.blockSwitch[1])
            {
                .stereoImdct.process(ref .imdct, ref .coefficients[0, 0], target)
                continue
            }

            if .channels == MaxChannels
            {
                .surroundImdct.process(ref .imdct, ref .coefficients, ref .block.blockSwitch, target)
                continue
            }

            if .channels >= 3
            {
                switch .channels
                {
                case 3: .surroundImdct.processMapped!{3, T}(ref .imdct, ref .coefficients[0, 0], ref .block.blockSwitch, bsi.acmod, bsi.nfchans, bsi.lfeon, target)
                case 4: .surroundImdct.processMapped!{4, T}(ref .imdct, ref .coefficients[0, 0], ref .block.blockSwitch, bsi.acmod, bsi.nfchans, bsi.lfeon, target)
                case 5: .surroundImdct.processMapped!{5, T}(ref .imdct, ref .coefficients[0, 0], ref .block.blockSwitch, bsi.acmod, bsi.nfchans, bsi.lfeon, target)
                }

                continue
            }

            .stereoImdct.restore(ref .imdct)
            for channel in .channels
            {
                let source     = .sourceChannel(channel, ref bsi)
                let shortBlock = source < bsi.nfchans and .block.blockSwitch[source]
                .imdct[source].process(ref .coefficients[source, 0], shortBlock, target + channel, .channels)
            }
        }
    }
}

// Fails with the name of the coding tool that keeps the decoder from playing an independent frame.
//
// Only the headers up to the coupling strategy of the first block are read. What is damaged there
// is left to the decoder.
internal func checkEac3Tools(packet: [..] const u8) fail
{
    var reader = BitReader.create(packet.buffer, packet.count)
    let bsi    = catch parseEac3Bsi(ref reader) { return; }
    let frame  = catch parseEac3Frame(ref reader, ref bsi) { return; }
    if not frame.coupling[0]
    {
        return
    }

    reader.skip((frame.blockSwitch ? bsi.nfchans : 0) + (frame.ditherFlags ? bsi.nfchans : 0))
    if reader.readBit()
    {
        reader.skip(8)
    }

    var spectral: SpectralExtension
    catch spectral.read(ref reader, bsi.acmod, bsi.nfchans, true) { return; }
    if reader.readBit() and not reader.overrun
    {
        fail UnsupportedFormatError{EnhancedCouplingMessage}
    }
}

// Returns the channel map of a dependent frame, or zero when it states none.
internal func eac3ChannelMap(packet: [..] const u8)->u32 fail
{
    var reader = BitReader.create(packet.buffer, packet.count)
    return (try parseEac3Bsi(ref reader)).channelMap
}

// Reads the shape of one E-AC-3 sync frame without decoding it, clause E.1.3.1.
internal func eac3FrameInfo(packet: [..] const u8)->FrameInfo fail
{
    const Rates:   [3] u32 = [48_000, 44_100, 32_000]
    const Reduced: [3] u32 = [24_000, 22_050, 16_000]
    const Blocks:  [4] u32 = [1, 2, 3, 6]

    if packet.count < 5
    {
        fail InvalidFormatError{"E-AC-3 packet header is truncated"}
    }

    if packet[0] != 0x0B or packet[1] != 0x77
    {
        fail InvalidFormatError{"E-AC-3 packet has no sync word"}
    }

    var result: #returntype
    result.frameBytes = 2 * (((cast(u64, packet[2]) & 7) << 8) | cast(u64, packet[3])) + 2
    if result.frameBytes < 7
    {
        fail InvalidFormatError{"E-AC-3 frame is shorter than its sync header"}
    }

    let fscod = cast(u32, (packet[4] >> 6)) & 3
    if fscod == 3
    {
        let fscod2 = cast(u32, (packet[4] >> 4)) & 3
        if fscod2 == 3
        {
            fail InvalidFormatError{"E-AC-3 frame states a reserved sampling frequency"}
        }

        result.sampleRate = Reduced[cast(u64, fscod2)]
        result.frames     = 1536
    }
    else
    {
        result.sampleRate = Rates[cast(u64, fscod)]
        result.frames     = Blocks[(packet[4] >> 4) & 3] * 256
    }

    let acmod = cast(u32, (packet[4] >> 1)) & 7
    let lfe   = cast(u32, packet[4]) & 1
    result.channels    = AcmodChannels[cast(u64, acmod)] + lfe
    result.speakerMask = dolbySpeakerMask(acmod, lfe != 0)
    return result
}

// Returns the number of sample frames an E-AC-3 packet decodes to.
//
// Unlike AC-3, an E-AC-3 frame may carry one, two, three, or six blocks of 256 samples. A packet that is there in
// full can hold several frames. The header alone tells the duration of the first one.
internal func eac3PacketFrameCount(packet: [..] const u8)->u32 fail
{
    if packet.count < 5
    {
        fail InvalidFormatError{"E-AC-3 packet header is truncated"}
    }

    if packet[0] != 0x0B or packet[1] != 0x77
    {
        fail InvalidFormatError{"E-AC-3 packet has no sync word"}
    }

    var unit   = catch AccessUnit.read(packet) { return eac3FirstFrameCount(packet) }
    var result = unit.frames
    while unit.next(packet)
    {
        result += unit.frames
    }

    return result
}

private func eac3FirstFrameCount(header: [..] const u8)->u32
{
    // A frame of AC-3, and a reduced sampling rate, always have six blocks; otherwise the block count is coded.
    let fscod = cast(u32, (header[4] >> 6)) & 3
    if fscod == 3 or (header.count > 5 and header[5] >> 3 <= 10)
    {
        return 1536
    }

    const Blocks: [4] u32 = [1, 2, 3, 6]
    return Blocks[(header[4] >> 4) & 3] * 256
}
