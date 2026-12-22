//! Format: MPEG-4 low overhead audio transport multiplex (LATM) of AAC packets.
//! Supported: Multiplex elements of one program, one layer and one AAC Low Complexity access unit, in versions 0 and 1 of the multiplex.
//! Not supported: Other AAC profiles, several programs, layers or access units in one element, and scalable or non-AAC frame lengths.
//! Role: This file reads multiplex elements, the configuration they carry, and the access unit inside them.
//
#global namespace Aac
#global internal

using Core, Core.Errors

private const LowComplexity     = 2_u32
private const SpectralBandCodec = 5_u32
private const ParametricStereo  = 29_u32

// The access units a multiplex configuration describes.
struct LatmConfig
{
    rateIndex:    u32
    channelIndex: u32
    hasLengths:   bool     // Version 1 of the multiplex states the lengths of its fields.
}

impl LatmConfig
{
    mtd const sampleRate()->u32 => AdtsRates[.rateIndex]

    // Channel configurations 1 through 6 have as many channels as their number.
    mtd const channels()->u32 => .channelIndex

    // Reads the fields a multiplex element puts in front of its access unit, table 1.42 of
    // ISO/IEC 14496-3.
    mtd parse(reader: *BitReader) fail
    {
        let hasLengths = reader.get1() != 0
        .hasLengths = hasLengths
        if hasLengths and reader.get1()
        {
            fail UnsupportedFormatError{"LATM multiplex uses a reserved version"}
        }

        if hasLengths
        {
            discard readLatmValue(reader)
        }

        let hasSameFraming = reader.get1() != 0
        let subframes      = reader.get(6) + 1
        let programs       = reader.get(4) + 1
        let layers         = reader.get(3) + 1
        if reader.overrun
        {
            fail InvalidFormatError{"LATM multiplex configuration is truncated"}
        }

        if not hasSameFraming or subframes != 1 or programs != 1 or layers != 1
        {
            fail UnsupportedFormatError{"LATM reader supports one AAC access unit of one layer in each element"}
        }

        let configBits = hasLengths ? cast(u64, readLatmValue(reader)) : 0
        let before     = reader.left()
        try .parseAudioConfig(reader)
        if hasLengths
        {
            // Extensions of the audio configuration may follow what is decoded.
            let used = before - reader.left()
            if reader.overrun or configBits < used or configBits - used > reader.left()
            {
                fail InvalidFormatError{"LATM audio configuration has an invalid length"}
            }

            skipBits(reader, configBits - used)
        }
    }

    // Reads the `AudioSpecificConfig` of the one layer.
    private mtd parseAudioConfig(reader: *BitReader) fail
    {
        let objectType    = reader.get(5)
        let rateIndex     = reader.get(4)
        let channelIndex  = reader.get(4)
        let hasExtensions = reader.get(3) != 0
        if reader.overrun
        {
            fail InvalidFormatError{"LATM audio configuration is truncated"}
        }

        if objectType == SpectralBandCodec or objectType == ParametricStereo
        {
            fail UnsupportedFormatError{"audio decoder does not support HE-AAC (SBR or parametric stereo)"}
        }

        if objectType != LowComplexity
        {
            fail UnsupportedFormatError{"audio decoder reads AAC Low Complexity only"}
        }

        if rateIndex >= 12
        {
            fail UnsupportedFormatError{"AAC explicit and reserved sample rates are not supported"}
        }

        if not channelIndex or channelIndex > MaxChannels
        {
            fail UnsupportedFormatError{"audio decoder supports AAC channel configurations 1 through 6"}
        }

        if hasExtensions
        {
            fail UnsupportedFormatError{"AAC 960-sample frames, core-coder dependencies, and extension flags are not supported"}
        }

        .rateIndex    = rateIndex
        .channelIndex = channelIndex
    }
}

// Reads the byte count an element gives in up to four bytes, table 1.43.
private func readLatmValue(reader: *BitReader)->u32
{
    var result = 0_u32
    for reader.get(2) + 1
    {
        result = (result << 8) | reader.get(8)
    }

    return result
}

private func skipBits(reader: *BitReader, count: u64)
{
    var remaining = count
    while remaining
    {
        let step = cast(s32, Math.min(remaining, 32))
        discard reader.get(step)
        remaining -= cast(u64, step)
    }
}

// Reads what follows the audio configuration and matters only to find the access unit.
private func skipLatmTrailer(reader: *BitReader, hasLengths: bool) fail
{
    if reader.get(3)
    {
        fail UnsupportedFormatError{"LATM reader supports access units of variable length only"}
    }

    // Decoder buffer fullness.
    discard reader.get(8)

    // Other data comes after the access unit, so its length does not matter.
    if reader.get1()
    {
        if hasLengths
        {
            discard readLatmValue(reader)
        }
        else
        {
            while reader.get(9) & 0x100 and not reader.overrun {}
        }
    }

    if reader.get1()
    {
        discard reader.get(8)
    }
}

// Copies the access unit out of one multiplex element.
//
// The multiplex does not align access units to bytes. An element that repeats the stream's
// configuration must repeat it unchanged: the decoder keeps the state it was set up with.
func readLatmAccessUnit(element: [..] const u8, rateIndex, channelIndex: u32)->Array!{u8} fail
{
    var reader = BitReader.create(element.buffer, element.count)
    if not reader.get1()
    {
        var config: LatmConfig
        try config.parse(ref reader)
        if config.rateIndex != rateIndex or config.channelIndex != channelIndex
        {
            fail InvalidFormatError{"LATM stream changes its audio configuration"}
        }

        try skipLatmTrailer(ref reader, config.hasLengths)
    }

    var size = 0_u64
    for
    {
        let part = reader.get(8)
        size += part
        if part != 0xFF
        {
            break
        }
    }

    if reader.overrun or not size or size > reader.left() / 8
    {
        fail InvalidFormatError{"LATM access unit is truncated"}
    }

    var result: #returntype
    result.reserve(size)
    for size
    {
        result.add(cast(u8, reader.get(8)))
    }

    return result
}
