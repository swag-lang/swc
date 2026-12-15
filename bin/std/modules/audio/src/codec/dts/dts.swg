//! Format: DTS Coherent Acoustics Core packet decoder component.
//! Supported: 14- and 16-bit big- and little-endian core frames through 5.1 channels, including the backward-compatible core of DTS-HD access units, scalar quantization, ADPCM prediction, omission of high-frequency VQ bands, subframe transitions, both synthesis filters, and 64x or 128x LFE.
//! Not supported: High-frequency VQ reconstruction, joint intensity, and decoding DTS extension substreams.
//! Role: This file owns DTS Core frame syntax, subband reconstruction, channel mapping, and packet dispatch.
//
#global namespace Dts

using Core, Core.Errors, Core.Math

internal const MaxChannels       = 6
private const MaxPrimaryChannels = 5
private const MaxSubbands        = 32
private const MaxSubbandSamples  = 128
private const HistorySamples     = 512
private const SamplesPerSubband  = 8

private const SubbandMinimum: f64 = -8_388_608.0
private const SubbandMaximum: f64 = 8_388_607.0

private const ModeChannels:     [10] u32  = [1, 2, 2, 2, 2, 3, 3, 4, 4, 5]
internal const SampleRates:     [16] u32  = [0, 8_000, 16_000, 32_000, 0, 0, 11_025, 22_050, 44_100, 0, 0, 12_000, 24_000, 48_000, 0, 0]
private const QuantLevels:      [8] u32   = [0, 3, 5, 7, 9, 13, 17, 25]
private const BlockCodeBits:    [8] u32   = [0, 7, 10, 12, 13, 15, 17, 19]
private const QuantSelectBits:  [10] u32  = [1, 2, 2, 2, 2, 3, 3, 3, 3, 3]
private const QuantGroupSize:   [10] u32  = [1, 3, 3, 3, 3, 7, 7, 7, 7, 7]
private const QuantAdjustments: [4] f64   = [1.0, 1.125, 1.25, 1.4375]
private const StepSizeLossy:    [27] f64  = [0, 6_710_886, 4_194_304, 3_355_443, 2_474_639, 2_097_152, 1_761_608, 1_426_063, 796_918, 461_373, 251_658, 146_801, 79_692, 46_137, 27_263, 16_777, 10_486, 5_872, 3_355, 1_887, 1_258, 713, 336, 168, 84, 42, 21]
private const StepSizeLossless: [27] f64  = [0, 4_194_304, 2_097_152, 1_384_120, 1_048_576, 696_254, 524_288, 348_127, 262_144, 131_072, 65_431, 33_026, 16_450, 8_208, 4_100, 2_049, 1_024, 512, 256, 128, 64, 32, 16, 8, 4, 2, 1]
private const ScaleFactors:     [128] f64 = [
    1, 1, 2, 2, 2, 2, 3, 3, 3, 4, 4, 5, 6, 7, 7, 8,
    10, 11, 12, 14, 16, 18, 20, 23, 26, 30, 34, 38, 44, 50, 56, 64,
    72, 82, 93, 106, 120, 136, 155, 176, 200, 226, 257, 292, 331, 376, 427, 484,
    550, 624, 708, 804, 912, 1_035, 1_175, 1_334, 1_514, 1_718, 1_950, 2_213, 2_512, 2_851, 3_236, 3_673,
    4_169, 4_732, 5_370, 6_095, 6_918, 7_852, 8_913, 10_116, 11_482, 13_032, 14_791, 16_788, 19_055, 21_627, 24_547, 27_861,
    31_623, 35_892, 40_738, 46_238, 52_481, 59_566, 67_608, 76_736, 87_096, 98_855, 112_202, 127_350, 144_544, 164_059, 186_209, 211_349,
    239_883, 272_270, 309_030, 350_752, 398_107, 451_856, 512_861, 582_103, 660_693, 749_894, 851_138, 966_051, 1_096_478, 1_244_515, 1_412_538, 1_603_245,
    1_819_701, 2_065_380, 2_344_229, 2_660_725, 3_019_952, 3_427_678, 3_890_451, 4_415_704, 5_011_872, 5_688_529, 6_456_542, 7_328_245, 8_317_638, 0, 0, 0]

// Allocation one with the first Huffman book uses at most two bits per symbol.
private const TernaryPrefixBits = 8
private const TernarySamples    = 4
private const TernaryTable      = #run buildTernaryTable()

private func buildTernaryTable()->[1 << TernaryPrefixBits] u64
{
    var result: #returntype
    let root = cast(s32, QuantBookRoots[0, 0])
    let bias = QuantBookBias[0]
    for prefix in result.count
    {
        var consumed: u32
        var entry:    u64
        for sample in TernarySamples
        {
            var node = root
            while node >= 0
            {
                Swag.require(consumed < TernaryPrefixBits)
                let bit = (prefix >> (TernaryPrefixBits - 1 - consumed)) & 1
                node     = HuffmanNodes[node, bit]
                consumed += 1
            }

            let value = cast #bit(u8, cast(s8, (-1 - node - bias)))
            entry |= cast(u64, value) << (8 * sample)
        }

        result[prefix] = (cast(u64, consumed) << 32) | entry
    }

    return result
}

internal struct BitReader
{
    data:              [*] const u8
    byteSize:          u64
    bytePosition:      u64
    buffer:            u64
    bitsBuffered:      u32
    littleEndianWords: bool
    packed14:          bool
    overrun:           bool
}

private impl BitReader
{
    func create(packet: [..] const u8)->BitReader fail
    {
        if packet.count < 4
        {
            fail InvalidFormatError{"DTS packet header is truncated"}
        }

        var word: u32
        Memory.copy(ref word, packet.buffer, #sizeof(u32))
        var result: #returntype = {data: packet.buffer, byteSize: packet.count}
        switch Math.bigEndianToNative(word)
        {
        case 0x7FFE8001:
            break

        case 0xFE7F0180:
            result.littleEndianWords = true

        case 0x1FFFE800:
            result.packed14 = true

        case 0xFF1F00E8:
            result.packed14 = true
            result.littleEndianWords = true

        default:
            fail InvalidFormatError{"DTS packet has no core sync word"}
        }

        return result
    }

    // Keep the next bits at the low end of the buffer, in stream order. Packed words contribute
    // only their low fourteen bits. Only an unpacked big-endian stream can end in a single byte.
    mtd refill(count: u32)
    {
        // An unpacked big-endian stream can refill seven bytes at any byte boundary.
        // Leave room for the bits still buffered when loading the next word.
        if not .packed14 and
           not .littleEndianWords and
           .bitsBuffered <= 7 and
           .byteSize - .bytePosition >= 8
        {
            var word: u64
            Memory.copy(ref word, .data + .bytePosition, #sizeof(u64))
            .buffer       = (.buffer << 56) | (Math.bigEndianToNative(word) >> 8)
            .bitsBuffered += 56
            .bytePosition += 7
            return
        }

        if not .packed14 and .byteSize - .bytePosition >= 4
        {
            var bytes: u32
            Memory.copy(ref bytes, .data + .bytePosition, #sizeof(u32))
            let word = .littleEndianWords ? Math.rol(Math.littleEndianToNative(bytes), 16) : Math.bigEndianToNative(bytes)
            .buffer       = (.buffer << 32) | word
            .bitsBuffered += 32
            .bytePosition += 4
            return
        }

        let wordBits = .packed14 ? 14_u32 : 16
        let mask     = .packed14 ? 0x3FFF_u16 : 0xFFFF
        while .bitsBuffered < count and .byteSize - .bytePosition >= 2
        {
            let first  = .data[.bytePosition]
            let second = .data[.bytePosition + 1]
            let word   = .littleEndianWords ? Math.make16(second, first) : Math.make16(first, second)
            .buffer       = (.buffer << wordBits) | (word & mask)
            .bitsBuffered += wordBits
            .bytePosition += 2
        }

        if .bitsBuffered < count and
           .bytePosition < .byteSize and
           not .packed14 and
           not .littleEndianWords
        {
            .buffer       = (.buffer << 8) | .data[.bytePosition]
            .bitsBuffered += 8
            .bytePosition += 1
        }
    }

    // Reads at most 32 bits, padding a truncated field with zeros.
    #[Swag.Inline]
    mtd read(count: u32)->u32
    {
        if .bitsBuffered < count
        {
            .refill(count)
            if .bitsBuffered < count
            {
                .overrun = true
                let remaining = .bitsBuffered
                .bitsBuffered = 0
                let bits = .buffer & ((1_u64 << remaining) - 1)
                return cast(u32, (bits << (count - remaining)))
            }
        }

        .bitsBuffered -= count
        return cast(u32, ((.buffer >> .bitsBuffered) & ((1_u64 << count) - 1)))
    }

    mtd readSigned(count: u32)->s32
    {
        let raw = .read(count)
        if not count
        {
            return 0
        }

        let sign = 1_u32 << (count - 1)
        if raw & sign
        {
            return cast #bit (s32, (raw | (~0_u32 << count)))
        }

        return cast(s32, raw)
    }

    // Read the eight signed values of one directly coded subband group.
    mtd readDirectBand(width: u32, output: *[SamplesPerSubband] s32)
    {
        let position     = .bytePosition * 8 - .bitsBuffered
        let lastPairByte = (position + 6 * width) >> 3
        if .packed14 or .littleEndianWords or .overrun or lastPairByte + 8 > .byteSize
        {
            for index in SamplesPerSubband
            {
                (deref output)[index] = .readSigned(width)
            }

            return
        }

        // Even at a nonzero bit offset, two values of at most 23 bits fit in one word.
        let shift       = 64 - width
        let doubled     = 2 * width
        var bitPosition = position
        for pair in SamplesPerSubband / 2
        {
            var word: u64
            Memory.copy(ref word, .data + (bitPosition >> 3), #sizeof(word))
            let bits = Math.bigEndianToNative(word) << cast(u32, (bitPosition & 7))
            (deref output)[2 * pair]     = cast(s32, ((cast #bit(s64, bits)) >> shift))
            (deref output)[2 * pair + 1] = cast(s32, ((cast #bit(s64, (bits << width))) >> shift))
            bitPosition += doubled
        }

        // Resume small reads with the remainder of the last consumed byte.
        .bytePosition = (bitPosition + 7) >> 3
        .bitsBuffered = cast(u32, (.bytePosition * 8 - bitPosition))
        .buffer       = .data[.bytePosition - 1]
    }

    #[Swag.Inline]
    mtd readHuffman(root: u32)->s32 fail
    {
        if .bitsBuffered < HuffmanPrefixBits
        {
            .refill(HuffmanPrefixBits)
        }

        var node = cast(s32, root)
        if .bitsBuffered >= HuffmanPrefixBits and not .overrun
        {
            let prefix = (.buffer >> (.bitsBuffered - HuffmanPrefixBits)) & ((1 << HuffmanPrefixBits) - 1)
            let entry  = HuffmanCodes.prefixes[HuffmanCodes.rows[root] - 1, prefix]
            if entry >= 0
            {
                // Terminal entries store their code width in the low three bits, including 7.
                .bitsBuffered -= cast(u32, (entry & 7))
                return cast(s32, (entry >> 3))
            }

            .bitsBuffered -= HuffmanPrefixBits
            node = -1 - cast(s32, entry)
        }

        while node >= 0
        {
            let bit = .read(1)
            if .overrun
            {
                fail InvalidFormatError{"DTS Huffman code is truncated"}
            }

            node = HuffmanNodes[node, bit]
        }

        return -1 - node
    }

    // Two prefix lookups cover a band. Use the scalar reader when the padded lookahead
    // would run past the packet, so short valid codes may still end close to its boundary.
    mtd readTernaryBand(output: *[SamplesPerSubband] s32) fail
    {
        if .bitsBuffered < 2 * TernaryPrefixBits
        {
            .refill(2 * TernaryPrefixBits)
        }

        if .bitsBuffered < 2 * TernaryPrefixBits or .overrun
        {
            for index in SamplesPerSubband
            {
                (deref output)[index] = (try .readHuffman(QuantBookRoots[0, 0])) - QuantBookBias[0]
            }

            return
        }

        for group in SamplesPerSubband / TernarySamples
        {
            let prefix = (.buffer >> (.bitsBuffered - TernaryPrefixBits)) & ((1 << TernaryPrefixBits) - 1)
            let entry  = TernaryTable[prefix]
            .bitsBuffered -= cast(u32, (entry >> 32))
            for index in TernarySamples
            {
                let value = cast #bit(s8, cast(u8, ((entry >> (8 * index)) & 0xFF)))
                (deref output)[group * TernarySamples + index] = cast(s32, value)
            }
        }
    }

    mtd readScale(selector: u32, index: *s32)->f64 fail
    {
        if selector == 6
        {
            return ScaleFactors[.read(7)]
        }

        if selector < 5
        {
            deref index += (try .readHuffman(ScaleBookRoots[selector])) - 64
        }
        else
        {
            deref index = cast(s32, .read(6))
        }

        if deref index < 0 or deref index >= 64
        {
            fail InvalidFormatError{"DTS scale-factor index exceeds its table"}
        }

        if deref index == 63
        {
            return 0
        }

        return ScaleFactors[deref index * 2]
    }

    mtd skip(count: u32)
    {
        discard .read(count)
    }
}

internal struct FrameInfo
{
    frameBytes:  u64
    sampleRate:  u32
    channels:    u32
    frames:      u32
    speakerMask: u32
}

private struct FrameHeader
{
    frameBytes:       u32
    sampleRate:       u32
    frames:           u32
    mode:             u32
    channels:         u32
    primaryChannels:  u32
    bitRateIndex:     u32
    lfe:              u32
    crc:              bool
    dynamicRange:     bool
    syncSubsubframes: bool
    predictorHistory: bool
    perfectFilter:    bool
    sumDifference:    bool
    surroundSumDiff:  bool
}

private func speakerMask(mode, lfe: u32)->u32
{
    const Masks: [10] u32 = [0x0004, 0x0003, 0x0003, 0x0003, 0x0003, 0x0007, 0x0103, 0x0107, 0x0033, 0x0037]
    return Masks[mode] | (lfe ? 0x0008 : 0)
}

private func parseFrameHeader(reader: *BitReader)->FrameHeader fail
{
    if reader.read(32) != 0x7FFE8001
    {
        fail InvalidFormatError{"DTS packet has an invalid core sync word"}
    }

    // Read the packed frame shape together so the same buffered bits serve all four fields.
    let shape = reader.read(28)
    if ((shape >> 22) & 31) != 31
    {
        fail UnsupportedFormatError{"DTS packet uses a partial first sample block"}
    }

    var result: #returntype
    result.crc = (shape & (1_u32 << 21)) != 0
    let blocks = ((shape >> 14) & 127) + 1
    if blocks < 8 or blocks > MaxSubbandSamples or blocks & 7
    {
        fail InvalidFormatError{"DTS packet has an invalid sample-block count"}
    }

    result.frames = blocks * 32
    let unpackedFrameBytes = (shape & 0x3FFF) + 1
    result.frameBytes = reader.packed14 ? unpackedFrameBytes * 8 / 14 * 2 : unpackedFrameBytes

    let format = reader.read(15)
    result.mode = format >> 9
    if result.mode >= ModeChannels.count
    {
        fail UnsupportedFormatError{"DTS packet uses an unsupported channel arrangement"}
    }

    result.primaryChannels = ModeChannels[result.mode]
    result.sampleRate      = SampleRates[(format >> 5) & 15]
    if not result.sampleRate
    {
        fail InvalidFormatError{"DTS packet states a reserved sampling frequency"}
    }

    result.bitRateIndex = format & 31
    if result.bitRateIndex >= 25 and result.bitRateIndex != 29 and result.bitRateIndex != 31
    {
        fail InvalidFormatError{"DTS packet states a reserved transmission rate"}
    }

    let flags = reader.read(13)
    result.dynamicRange     = (flags & (1_u32 << 11)) != 0
    result.syncSubsubframes = (flags & 8) != 0
    result.lfe = (flags >> 1) & 3
    if result.lfe == 3
    {
        fail InvalidFormatError{"DTS packet states a reserved LFE mode"}
    }

    result.channels         = result.primaryChannels + (result.lfe ? 1 : 0)
    result.predictorHistory = (flags & 1) != 0
    if result.crc
    {
        reader.skip(16)
    }

    let trailer = reader.read(16)
    result.perfectFilter = (trailer & 0x8000) != 0
    let resolution = (trailer >> 6) & 7
    if resolution == 4 or resolution == 7
    {
        fail InvalidFormatError{"DTS packet states a reserved PCM resolution"}
    }

    result.sumDifference   = (trailer & 0x20) != 0
    result.surroundSumDiff = (trailer & 0x10) != 0
    if reader.overrun
    {
        fail InvalidFormatError{"DTS packet header is truncated"}
    }

    return result
}

internal func frameInfo(packet: [..] const u8)->FrameInfo fail
{
    var reader = try BitReader.create(packet)
    let header = try parseFrameHeader(ref reader)
    return FrameInfo{header.frameBytes, header.sampleRate, header.channels, header.frames, speakerMask(header.mode, header.lfe)}
}

internal func packetFrameCount(packet: [..] const u8)->u32 fail => (try frameInfo(packet)).frames

#[Swag.ReflectPublic]
private struct Codec
{
    using base: Audio.Codec

    sampleRate:        u32
    channels:          u32
    history:           [MaxPrimaryChannels, 2 * HistorySamples] f32
    historyStart:      [MaxPrimaryChannels] u32
    predictionHistory: [MaxPrimaryChannels, MaxSubbands, 4] f64
    lfeHistory:        [8] f64
    subbands:          Array!{f64}
}

private impl Codec
{
    mtd resetState()
    {
        Memory.set(ref .history, 0, #sizeof(.history))
        Memory.clear(ref .historyStart, #sizeof(.historyStart))
        Memory.set(ref .predictionHistory, 0, #sizeof(.predictionHistory))
        Memory.set(ref .lfeHistory, 0, #sizeof(.lfeHistory))
    }

    mtd decodeTransition(reader: *BitReader, selector: u32)->u32
    {
        if selector == 3
        {
            return reader.read(2)
        }

        // The three variable-length books share the unary code order and rotate its symbols.
        var code: u32
        while code < 3 and reader.read(1)
        {
            code += 1
        }

        return (4 + code - selector) & 3
    }

    mtd sourceDestination(mode, source, lfe: u32)->u32
    {
        if mode == 5 or mode == 7 or mode == 9
        {
            if source == 0
            {
                return 2
            }

            if source == 1
            {
                return 0
            }

            if source == 2
            {
                return 1
            }

            return source + (lfe ? 1 : 0)
        }

        if (mode == 6 or mode == 8) and source >= 2
        {
            return source + (lfe ? 1 : 0)
        }

        return source
    }

    mtd lfeDestination(header: *const FrameHeader)->u32
    {
        if header.mode <= 4
        {
            return header.primaryChannels
        }

        if header.mode == 5
        {
            return 3
        }

        if header.mode == 6
        {
            return 2
        }

        if header.mode == 7
        {
            return 3
        }

        if header.mode == 8
        {
            return 2
        }

        return 3
    }

    mtd synthesize(destination: [*] s16, header: *const FrameHeader, subbands: [*] const f64, samplesPerBand: u32)
    {
        let filter = synthesisFilter(header.perfectFilter)
        for channel in header.primaryChannels
        {
            let outputChannel = .sourceDestination(header.mode, channel, header.lfe)
            var historyStart  = .historyStart[channel]
            let channelBands  = subbands + channel * MaxSubbands * samplesPerBand
            for block in samplesPerBand / 2
            {
                // The header requires a multiple of eight blocks. Each vector lane
                // runs the DCT of one of two consecutive blocks independently.
                var transformed: [32] Simd.F64x2
                let bands = cast([*] const Simd.F64x2, channelBands + 2 * block)
                synthesisDct!{Simd.F64x2, true}(bands, samplesPerBand / 2, ref transformed)
                for lane in 2
                {
                    let sample = 2 * block + lane

                    // Mirror each block so the FIR can read a contiguous 512-sample window.
                    historyStart = (historyStart + HistorySamples - 32) & (HistorySamples - 1)
                    let history = cast([*] f32, ref .history[channel, historyStart])
                    for index in 16
                    {
                        let first  = cast(f32, transformed[index][lane])
                        let second = cast(f32, transformed[16 + index][lane])
                        history[index]                       = first
                        history[16 + index]                  = second
                        history[HistorySamples + index]      = first
                        history[HistorySamples + 16 + index] = second
                    }

                    let pcm = destination + (sample * 32 * header.channels + outputChannel)
                    synthesisFir(history, filter, pcm, header.channels)
                }
            }

            .historyStart[channel] = historyStart
        }

        if header.sumDifference or header.mode == 3
        {
            for frame in header.frames
            {
                let left  = cast(s32, destination[frame * header.channels])
                let right = cast(s32, destination[frame * header.channels + 1])
                destination[frame * header.channels]     = cast(s16, Math.clamp(left + right, -32_768, 32_767))
                destination[frame * header.channels + 1] = cast(s16, Math.clamp(left - right, -32_768, 32_767))
            }
        }

        if header.surroundSumDiff and header.mode >= 8
        {
            let leftChannel  = header.lfe ? 3 : 2
            let rightChannel = leftChannel + 1
            for frame in header.frames
            {
                let left  = cast(s32, destination[frame * header.channels + leftChannel])
                let right = cast(s32, destination[frame * header.channels + rightChannel])
                destination[frame * header.channels + leftChannel]  = cast(s16, Math.clamp(left + right, -32_768, 32_767))
                destination[frame * header.channels + rightChannel] = cast(s16, Math.clamp(left - right, -32_768, 32_767))
            }
        }
    }

    mtd synthesizeLfe(destination: [*] s16, header: *const FrameHeader, samples: [*] const f64, sampleCount: u32)
    {
        if not header.lfe
        {
            return
        }

        // Append the current samples to the preceding taps to remove history tests from the FIR.
        var history: [72] f64
        Memory.copy(ref history[0], ref .lfeHistory[0], #sizeof(.lfeHistory))
        Memory.copy(ref history[8], samples, sampleCount * #sizeof(f64))
        let output = destination + .lfeDestination(header)
        if header.lfe == 1
        {
            synthesisLfe!{128, 4}(output, header.channels, ref history[0], sampleCount)
        }
        else
        {
            synthesisLfe!{64, 8}(output, header.channels, ref history[0], sampleCount)
        }

        Memory.copy(ref .lfeHistory[0], ref history[sampleCount], #sizeof(.lfeHistory))
    }

    mtd decodeFrame(destination: [*] s16, reader: *BitReader, header: *const FrameHeader) fail
    {
        let subframes = reader.read(4) + 1
        let channels  = reader.read(3) + 1
        if channels != header.primaryChannels
        {
            fail InvalidFormatError{"DTS primary-channel count differs from its channel arrangement"}
        }

        var subbandCount:       [MaxPrimaryChannels] u32
        var vqStart:            [MaxPrimaryChannels] u32
        var joint:              [MaxPrimaryChannels] u32
        var transitionSelector: [MaxPrimaryChannels] u32
        var scaleSelector:      [MaxPrimaryChannels] u32
        var allocationSelector: [MaxPrimaryChannels] u32
        var quantSelector:      [MaxPrimaryChannels, 10] u32
        for channel in channels
        {
            subbandCount[channel] = reader.read(5) + 2
            if subbandCount[channel] > MaxSubbands
            {
                fail InvalidFormatError{"DTS subband count exceeds the core limit"}
            }
        }

        for channel in channels
        {
            vqStart[channel] = reader.read(5) + 1
        }

        for channel in channels
        {
            joint[channel] = reader.read(3)
        }

        for channel in channels
        {
            transitionSelector[channel] = reader.read(2)
        }

        for channel in channels
        {
            scaleSelector[channel] = reader.read(3)
            if scaleSelector[channel] == 7
            {
                fail InvalidFormatError{"DTS packet states a reserved scale-factor codebook"}
            }
        }

        for channel in channels
        {
            allocationSelector[channel] = reader.read(3)
            if allocationSelector[channel] == 7
            {
                fail InvalidFormatError{"DTS packet states a reserved bit-allocation codebook"}
            }
        }

        for book in 10
        {
            for channel in channels
            {
                quantSelector[channel, book] = reader.read(QuantSelectBits[book])
            }
        }

        var quantAdjust: [MaxPrimaryChannels, 10] f64
        for book in 10
        {
            for channel in channels
            {
                if quantSelector[channel, book] < QuantGroupSize[book]
                {
                    quantAdjust[channel, book] = QuantAdjustments[reader.read(2)]
                }
            }
        }

        if header.crc
        {
            reader.skip(16)
        }

        // Ignored and inactive bands start at zero. Clear only the samples this packet can use.
        let samplesPerBand    = header.frames / 32
        let samplesPerChannel = MaxSubbands * samplesPerBand
        let sampleCount       = cast(u64, channels) * samplesPerChannel
        .subbands.resize(sampleCount)
        let subbands = .subbands.storage()
        Memory.clear(subbands, sampleCount * #sizeof(f64))

        var lfeSamples: [64] f64
        var subbandPosition, lfePosition: u32
        for subframes
        {
            let subsubframes = reader.read(2) + 1
            reader.skip(3)
            let subbandSamples = subsubframes * SamplesPerSubband
            if subbandPosition + subbandSamples > header.frames / 32
            {
                fail InvalidFormatError{"DTS subframe sample table exceeds the frame"}
            }

            // Each channel's flags are contiguous, with the lowest band in the first bit.
            var prediction:      [MaxPrimaryChannels] u32
            var predictionIndex: [MaxPrimaryChannels, MaxSubbands] u32
            for channel in channels
            {
                let count = subbandCount[channel]
                prediction[channel] = reader.read(count) << (32 - count)
            }

            for channel in channels
            {
                var flags = prediction[channel]
                while flags
                {
                    let band = Math.leadingZeros(flags)
                    flags &= ~(0x8000_0000_u32 >> band)
                    predictionIndex[channel, band] = reader.read(12)
                }
            }

            var allocation: [MaxPrimaryChannels, MaxSubbands] u32
            for channel in channels
            {
                let selector = allocationSelector[channel]
                for band in Math.min(vqStart[channel], subbandCount[channel])
                {
                    if selector < 5
                    {
                        allocation[channel, band] = 1 + cast(u32, (try reader.readHuffman(AllocationBookRoots[selector])))
                    }
                    else
                    {
                        allocation[channel, band] = reader.read(selector - 1)
                    }

                    if allocation[channel, band] >= 27
                    {
                        fail InvalidFormatError{"DTS bit allocation exceeds the core limit"}
                    }
                }
            }

            var transition: [MaxPrimaryChannels, MaxSubbands] u32
            if subsubframes > 1
            {
                for channel in channels
                {
                    for band in Math.min(vqStart[channel], subbandCount[channel]) where allocation[channel, band]
                    {
                        transition[channel, band] = .decodeTransition(reader, transitionSelector[channel])
                    }
                }
            }

            var scales: [MaxPrimaryChannels, MaxSubbands, 2] f64
            for channel in channels
            {
                var scaleIndex: s32
                for band in subbandCount[channel]
                {
                    if band < vqStart[channel] and not allocation[channel, band]
                    {
                        continue
                    }

                    scales[channel, band, 0] = try reader.readScale(scaleSelector[channel], ref scaleIndex)
                    if transition[channel, band]
                    {
                        scales[channel, band, 1] = try reader.readScale(scaleSelector[channel], ref scaleIndex)
                    }
                }
            }

            for channel in channels where joint[channel]
            {
                fail UnsupportedFormatError{"DTS joint-intensity coding is not supported"}
            }

            // The dynamic range coefficient is advisory playback gain for this subframe.
            if header.dynamicRange
            {
                reader.skip(8)
            }

            if header.crc
            {
                reader.skip(16)
            }

            // One ten-bit address names the complete vector for each high-frequency subband.
            // ETSI TS 102 114 permits a constrained decoder to omit those highest bands; consume
            // the addresses so the scalar bands still reconstruct instead of rejecting the frame.
            for channel in channels
            {
                for Math.min(vqStart[channel], subbandCount[channel]) until subbandCount[channel]
                {
                    discard reader.read(10)
                }
            }

            if header.lfe
            {
                let count = 2 * header.lfe * subsubframes
                if lfePosition + count > lfeSamples.count
                {
                    fail InvalidFormatError{"DTS LFE sample table exceeds the frame"}
                }

                for index in count
                {
                    lfeSamples[lfePosition + index] = cast(f64, reader.readSigned(8))
                }

                let scaleIndex = reader.read(8)
                if scaleIndex >= ScaleFactors.count
                {
                    fail InvalidFormatError{"DTS LFE scale-factor index exceeds its table"}
                }

                let scale = ScaleFactors[scaleIndex] * 0.035
                for index in count
                {
                    lfeSamples[lfePosition + index] *= scale
                }

                lfePosition += count
            }

            for subsubframe in subsubframes
            {
                for channel in channels
                {
                    for band in Math.min(vqStart[channel], subbandCount[channel])
                    {
                        let bits       = allocation[channel, band]
                        var audio: [SamplesPerSubband] s32
                        var adjustment = 1.0_f64
                        if not bits {}
                        else if bits <= 10 and quantSelector[channel, bits - 1] < QuantGroupSize[bits - 1]
                        {
                            if bits == 1
                            {
                                try reader.readTernaryBand(ref audio)
                            }
                            else
                            {
                                let root = QuantBookRoots[bits - 1, quantSelector[channel, bits - 1]]
                                let bias = QuantBookBias[bits - 1]
                                for index in SamplesPerSubband
                                {
                                    audio[index] = (try reader.readHuffman(root)) - bias
                                }
                            }

                            adjustment = quantAdjust[channel, bits - 1]
                        }
                        else if bits <= 7
                        {
                            let levels = QuantLevels[bits]
                            let offset = cast(s32, ((levels - 1) / 2))
                            var first  = reader.read(BlockCodeBits[bits])
                            var second = reader.read(BlockCodeBits[bits])
                            for index in 4
                            {
                                audio[index]     = cast(s32, (first % levels)) - offset
                                first            /= levels
                                audio[4 + index] = cast(s32, (second % levels)) - offset
                                second           /= levels
                            }

                            if first or second
                            {
                                fail InvalidFormatError{"DTS block code exceeds its quantization levels"}
                            }
                        }
                        else
                        {
                            reader.readDirectBand(bits - 3, ref audio)
                        }

                        let scale         = transition[channel, band] and subsubframe >= transition[channel, band] ? scales[channel, band, 1] : scales[channel, band, 0]
                        let step          = header.bitRateIndex == 31 ? StepSizeLossless[bits] : StepSizeLossy[bits]
                        let adjustedScale = adjustment == 1.0 ? scale : Math.min(Math.floor(scale * adjustment), 8_388_607.0)
                        let factor        = step * adjustedScale / 4_194_304.0
                        let samples       = subbands + channel * samplesPerChannel + band * samplesPerBand + subbandPosition + subsubframe * SamplesPerSubband

                        // Dequantized residuals enter the signed 24-bit prediction and synthesis range.
                        for index in SamplesPerSubband
                        {
                            samples[index] = Math.clamp(cast(f64, audio[index]) * factor, SubbandMinimum, SubbandMaximum)
                        }
                    }
                }

                if (subsubframe == subsubframes - 1 or header.syncSubsubframes) and reader.read(16) != 0xFFFF
                {
                    fail InvalidFormatError{"DTS subsubframe sync word is invalid"}
                }
            }

            // Each predicted band needs the four most recent dequantized samples.
            for channel in channels
            {
                let endBand = Math.min(vqStart[channel], subbandCount[channel])
                var flags   = prediction[channel]
                while flags
                {
                    let band = Math.leadingZeros(flags)
                    if band >= endBand
                    {
                        break
                    }

                    flags &= ~(0x8000_0000_u32 >> band)
                    let vector       = predictionIndex[channel, band]
                    let bandSamples  = subbands + channel * samplesPerChannel + band * samplesPerBand
                    let coefficient0 = cast(f64, AdpcmCoefficients[vector, 0])
                    let coefficient1 = cast(f64, AdpcmCoefficients[vector, 1])
                    let coefficient2 = cast(f64, AdpcmCoefficients[vector, 2])
                    let coefficient3 = cast(f64, AdpcmCoefficients[vector, 3])
                    var recent0, recent1, recent2, recent3: f64
                    if subbandPosition
                    {
                        recent0 = bandSamples[subbandPosition - 1]
                        recent1 = bandSamples[subbandPosition - 2]
                        recent2 = bandSamples[subbandPosition - 3]
                        recent3 = bandSamples[subbandPosition - 4]
                    }
                    else if header.predictorHistory
                    {
                        recent0 = .predictionHistory[channel, band, 3]
                        recent1 = .predictionHistory[channel, band, 2]
                        recent2 = .predictionHistory[channel, band, 1]
                        recent3 = .predictionHistory[channel, band, 0]
                    }

                    let current = bandSamples + subbandPosition
                    for offset in subbandSamples
                    {
                        var predicted: f64
                        predicted += recent0 * coefficient0
                        predicted += recent1 * coefficient1
                        predicted += recent2 * coefficient2
                        predicted += recent3 * coefficient3
                        let sample = Math.clamp(current[offset] + predicted / 8_192.0, SubbandMinimum, SubbandMaximum)
                        current[offset] = sample
                        recent3         = recent2
                        recent2         = recent1
                        recent1         = recent0
                        recent0         = sample
                    }
                }
            }

            subbandPosition += subbandSamples
        }

        if subbandPosition != header.frames / 32
        {
            fail InvalidFormatError{"DTS subframes do not fill the declared frame"}
        }

        if reader.overrun
        {
            fail InvalidFormatError{"DTS packet is truncated"}
        }

        Memory.set(ref .predictionHistory, 0, #sizeof(.predictionHistory))
        for channel in channels
        {
            for band in subbandCount[channel]
            {
                let samples = subbands + channel * samplesPerChannel + band * samplesPerBand + subbandPosition - 4
                for sample in 4
                {
                    .predictionHistory[channel, band, sample] = samples[sample]
                }
            }
        }

        .synthesize(destination, header, subbands, samplesPerBand)
        .synthesizeLfe(destination, header, ref lfeSamples, lfePosition)
    }
}

impl IPacketCodec for Codec
{
    mtd impl canDecode(encoding: SoundFileEncoding)->bool => encoding == .Dts

    mtd impl initialize(_: [..] const u8, sampleRateHz, channels: u32) fail
    {
        if not sampleRateHz or not channels or channels > MaxChannels
        {
            fail BadParameterError{"DTS audio needs one to six channels and a non-zero sample rate"}
        }

        .sampleRate = sampleRateHz
        .channels   = channels
        .resetState()
    }

    mtd impl reset() => .resetState()

    mtd impl decodePacket(destination: [*] void, destinationSize: u64, packet: [..] const u8)->u64 fail
    {
        var reader   = try BitReader.create(packet)
        let header   = try parseFrameHeader(ref reader)
        let required = cast(u64, header.frames) * .channels * #sizeof(s16)
        if header.frameBytes > packet.count
        {
            fail InvalidFormatError{"DTS packet size does not match its core-frame header"}
        }

        if destinationSize < required
        {
            fail BadParameterError{"DTS destination buffer is too small"}
        }

        // A DTS-HD access unit can include bytes after its core. If the header prefetched
        // those bytes, read it again with the declared core boundary before decoding.
        if reader.bytePosition > header.frameBytes
        {
            reader = try BitReader.create(packet[until header.frameBytes])
            discard try parseFrameHeader(ref reader)
        }

        reader.byteSize = header.frameBytes
        if header.sampleRate != .sampleRate or header.channels != .channels
        {
            fail InvalidFormatError{"DTS packet shape differs from its container track"}
        }

        try .decodeFrame(cast([*] s16, destination), ref reader, ref header)
        return required
    }
}

internal func packetCodec()->PacketCodecDesc => describePacketCodec!{Codec}()
