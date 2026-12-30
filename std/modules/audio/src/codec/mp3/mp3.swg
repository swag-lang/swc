//! Format: MPEG-1, MPEG-2, and MPEG-2.5 Layer III packet decoder component.
//! Supported: Layer III at every sampling frequency and bit rate of the three versions, mono, dual channel, joint stereo with mid/side and intensity coupling, long, short and mixed blocks, and the bit reservoir.
//! Not supported: Layer I, free-format streams, and the CRC the frame header may carry.
//! Role: This file owns frame headers, side information, the bit reservoir, scalefactors, entropy decoding, requantization, stereo, and PCM output.
//
#global #[Swag.StrictSafety]
#global namespace Mp3
#global internal

using Core, Core.Errors

// The largest main data a frame may reach back over, clause 2.4.2.7.
const ReservoirBytes = 511_u64

// Sampling frequencies of the three versions, by the header's own index.
const SampleRates: [3, 3] u32 = [
    [11_025, 12_000, 8_000],      // MPEG-2.5
    [22_050, 24_000, 16_000],     // MPEG-2
    [44_100, 48_000, 32_000]]     // MPEG-1

// Layer III bit rates in kilobits per second, by the header's own index.
const BitRatesMpeg1: [15] u32 = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
const BitRatesMpeg2: [15] u32 = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]

// Frame lengths vary only with the header's three table indices and padding.
private func buildFrameBytes()->[3, 3, 15] u16
{
    var sizes: #returntype
    for version in 3_u64
    {
        let factor = version == 2 ? 144_000_u32 : 72_000
        for rate in 3_u64
        {
            for bitrate in 15_u64
            {
                let kbits = version == 2 ? BitRatesMpeg1[bitrate] : BitRatesMpeg2[bitrate]
                sizes[version, rate, bitrate] = cast(u16, (factor * kbits / SampleRates[version, rate]))
            }
        }
    }

    return sizes
}

private const FrameBytes = #run buildFrameBytes()

// What the four bytes of a frame header say.
struct FrameHeader
{
    isMpeg1:       bool     // A version 1 frame carries two granules and nine-bit scalefactors.
    isMpeg25:      bool
    rateIndex:     u32     // Index into the widened band tables: 0-1 MPEG-2.5, 2-4 MPEG-2, 5-7 MPEG-1.
    sampleRate:    u32
    channels:      u32
    mode:          u32     // 0 stereo, 1 joint stereo, 2 dual channel, 3 single channel.
    modeExtension: u32
    hasCrc:        bool
    frameBytes:    u64     // Whole frame, header included.
    sideInfoBytes: u64
    frameSamples:  u32     // Sample frames one frame decodes to.
    granules:      u32
}

impl FrameHeader
{
    mtd const isMidSide()->bool   => .mode == 1 and (.modeExtension & 2) != 0
    mtd const isIntensity()->bool => .mode == 1 and (.modeExtension & 1) != 0
}

// Reads the four header bytes of a frame, or says why they are not one.
func readHeader(bytes: [..] const u8)->FrameHeader fail
{
    if bytes.count < 4
    {
        fail InvalidFormatError{"MP3 frame header is truncated"}
    }

    if bytes[0] != 0xFF or (bytes[1] & 0xE0) != 0xE0
    {
        fail InvalidFormatError{"MP3 frame has no sync word"}
    }

    let version = cast(u32, (bytes[1] >> 3)) & 3
    let layer   = cast(u32, (bytes[1] >> 1)) & 3
    if version == 1
    {
        fail InvalidFormatError{"MP3 frame states the reserved version"}
    }

    if layer != 1
    {
        fail UnsupportedFormatError{"MPEG audio frame is not Layer III"}
    }

    let rate = cast(u32, (bytes[2] >> 2)) & 3
    if rate == 3
    {
        fail InvalidFormatError{"MP3 frame states the reserved sampling frequency"}
    }

    let bitrateIndex = cast(u32, (bytes[2] >> 4)) & 15
    if not bitrateIndex
    {
        fail UnsupportedFormatError{"audio decoder does not read free-format MP3"}
    }

    if bitrateIndex == 15
    {
        fail InvalidFormatError{"MP3 frame states the reserved bit rate"}
    }

    var result: #returntype
    result.isMpeg1  = version == 3
    result.isMpeg25 = version == 0
    result.hasCrc   = (bytes[1] & 1) == 0

    // Version 2.5 halves version 2, which halves version 1.
    var versionRow = 1_u64
    if result.isMpeg1
    {
        versionRow = 2
    }
    else if result.isMpeg25
    {
        versionRow = 0
    }

    result.sampleRate = SampleRates[versionRow, cast(u64, rate)]

    // The band tables are indexed by one widened number covering all three versions.
    if result.isMpeg1
    {
        result.rateIndex = 5 + rate
    }
    else if result.isMpeg25
    {
        result.rateIndex = rate == 2 ? 1 : 0
    }
    else
    {
        result.rateIndex = 2 + rate
    }

    result.mode          = cast(u32, (bytes[3] >> 6)) & 3
    result.modeExtension = cast(u32, (bytes[3] >> 4)) & 3
    result.channels      = result.mode == 3 ? 1 : 2
    result.granules      = result.isMpeg1 ? 2 : 1
    result.frameSamples  = result.isMpeg1 ? 1152 : 576

    let padding = cast(u64, (bytes[2] >> 1)) & 1
    result.frameBytes = cast(u64, FrameBytes[versionRow, rate, bitrateIndex]) + padding
    if result.frameBytes < 4
    {
        fail InvalidFormatError{"MP3 frame states a size no frame can have"}
    }

    if result.isMpeg1
    {
        result.sideInfoBytes = result.channels == 1 ? 17 : 32
    }
    else
    {
        result.sideInfoBytes = result.channels == 1 ? 9 : 17
    }

    return result
}

// Reads syntax elements from the main data, most significant bit first.
struct BitReader
{
    #[Swag.View]
    data:   [..] const u8
    bitEnd: u64
    bitPos: u64
}

impl BitReader
{
    func create(payload: [..] const u8)->BitReader
        => BitReader{data: payload, bitEnd: payload.count * 8}

    // A guarded unaligned word covers every supported lookup and its bit offset.
    // At the end only physical bytes are loaded, with zero padding after them.
    #[Swag.Inline]
    mtd const peek(count: u32)->u32
    {
        let at        = .bitPos >> 3
        let remaining = .bitEnd >> 3
        var word: u32
        if at + 4 <= remaining
        {
            word = Math.readBigEndian!{u32}(.data, at)
        }
        else if at < remaining
        {
            for i in remaining - at
            {
                word |= cast(u32, .data[at + i]) << cast(u32, (24 - 8 * i))
            }
        }

        return (word << cast(u32, (.bitPos & 7))) >> (32 - count)
    }

    #[Swag.Inline]
    mtd consume(count: u32)
    {
        .bitPos += count
    }

    // Reads up to 24 bits.
    #[Swag.Inline]
    mtd read(count: u32)->u32
    {
        if count == 0
        {
            return 0
        }

        let value = .peek(count)
        .consume(count)
        return value
    }

    #[Swag.Inline]
    mtd readBit()->u32
    {
        let at = .bitPos
        .bitPos += 1
        if at >= .bitEnd
        {
            return 0
        }

        return (cast(u32, .data[at >> 3]) >> (7 - cast(u32, (at & 7)))) & 1
    }

    mtd seek(position: u64)
    {
        .bitPos = position
    }

    #[Swag.Inline]
    mtd readMagnitude(tables: *const SpectrumTables, value, escape: u32, gain: f32)->f32
    {
        var magnitude = value
        if value == 15 and escape
        {
            magnitude += .read(escape)
        }

        if not magnitude
        {
            return 0
        }

        let sample = tables.powers[magnitude] * gain
        let sign   = .readBit() << 31
        return cast #bit(f32, cast #bit(u32, sample) ^ sign)
    }

    mtd const overran()->bool => .bitPos > .bitEnd
}

// The side information of one granule of one channel.
struct GranuleInfo
{
    part23Length:     u32
    bigValues:        u32
    globalGain:       u32
    scalefacCompress: u32
    blockType:        u32
    mixedBlock:       bool
    tableSelect:      [3] u32
    subblockGain:     [3] u32
    regionBands:      [3] u32     // How many scalefactor bands each region spans, less one.
    preflag:          bool
    scalefacScale:    u32
    count1Table:      u32
    scfsi:            u32
    longBands:        u32     // Scalefactor bands the granule reads as long blocks.
    shortBands:       u32     // Scalefactor bands it reads as three short windows.
    bandKind:         u32     // 0 long, 1 short, 2 mixed: which band table applies.
}

impl GranuleInfo
{
    // The width of one scalefactor band of this granule, in spectral lines.
    mtd const bandWidth(rateIndex: u32, band: u64)->u32
    {
        let rate = cast(u64, rateIndex)
        if .bandKind == 1
        {
            return band < 40 ? cast(u32, ScfBandShort[rate, band]) : 0
        }

        if .bandKind == 2
        {
            return band < 40 ? cast(u32, ScfBandMixed[rate, band]) : 0
        }

        return band < 23 ? cast(u32, ScfBandLong[rate, band]) : 0
    }

    mtd const bandCount()->u64 => cast(u64, .longBands) + cast(u64, .shortBands)
}

// Reads the side information of one frame, clause 2.4.1.7.
//
// Returns how far back into the reservoir the main data of this frame starts.
func readSideInfo(header: *const FrameHeader, bytes: [..] const u8, granules: *[2, 2] GranuleInfo)->u64 fail
{
    var reader = BitReader.create(bytes)

    var mainDataBegin = 0_u64
    var scfsi         = 0_u32
    if header.isMpeg1
    {
        let shareBits   = 4 * header.channels
        let privateBits = header.channels == 1 ? 5_u32 : 3_u32
        let start       = reader.read(9 + privateBits + shareBits)
        mainDataBegin = cast(u64, start >> (privateBits + shareBits))
        scfsi         = start & ((1_u32 << shareBits) - 1)
    }
    else
    {
        let privateBits = header.channels == 1 ? 1_u32 : 2_u32
        mainDataBegin = cast(u64, reader.read(8 + privateBits) >> privateBits)
    }

    for granule in header.granules
    {
        for channel in header.channels
        {
            let info  = ref (deref granules)[cast(u64, granule), cast(u64, channel)]
            let sizes = reader.read(21)
            info.part23Length = sizes >> 9
            info.bigValues    = sizes & 511
            if info.bigValues > 288
            {
                fail InvalidFormatError{"MP3 granule codes more spectral lines than a granule holds"}
            }

            let scaleBits = header.isMpeg1 ? 4_u32 : 9_u32
            let scale     = reader.read(8 + scaleBits)
            info.globalGain       = scale >> scaleBits
            info.scalefacCompress = scale & ((1_u32 << scaleBits) - 1)

            info.longBands  = 22
            info.shortBands = 0
            info.bandKind   = 0
            if reader.readBit() != 0
            {
                let windows = reader.read(3)
                info.blockType = windows >> 1
                if not info.blockType
                {
                    fail InvalidFormatError{"MP3 granule switches windows and then states a normal block"}
                }

                info.mixedBlock = (windows & 1) != 0

                info.regionBands[0] = 7
                info.regionBands[1] = 255
                if info.blockType == 2
                {
                    if not info.mixedBlock
                    {
                        info.regionBands[0] = 8
                        info.bandKind       = 1
                        info.longBands      = 0
                        info.shortBands     = 39
                    }
                    else
                    {
                        info.bandKind   = 2
                        info.longBands  = header.isMpeg1 ? 8 : 6
                        info.shortBands = 30
                    }
                }

                let switches = reader.read(19)
                info.tableSelect[0]  = switches >> 14
                info.tableSelect[1]  = (switches >> 9) & 31
                info.tableSelect[2]  = 0
                info.subblockGain[0] = (switches >> 6) & 7
                info.subblockGain[1] = (switches >> 3) & 7
                info.subblockGain[2] = switches & 7
            }
            else
            {
                let regions = reader.read(22)
                info.blockType      = 0
                info.mixedBlock     = false
                info.tableSelect[0] = regions >> 17
                info.tableSelect[1] = (regions >> 12) & 31
                info.tableSelect[2] = (regions >> 7) & 31
                info.regionBands[0] = (regions >> 3) & 15
                info.regionBands[1] = regions & 7
                info.regionBands[2] = 255
            }

            let flags = reader.read(header.isMpeg1 ? 3 : 2)
            info.preflag       = header.isMpeg1 ? (flags & 4) != 0 : info.scalefacCompress >= 500
            info.scalefacScale = (flags >> 1) & 1
            info.count1Table   = flags & 1

            // `scfsi` says whether the second granule keeps what the first read, so the first
            // never shares, and a short block never shares either.
            var mask = 0_u32
            if granule == 1 and info.blockType != 2
            {
                mask = (scfsi >> (4 * (header.channels - 1 - channel))) & 15
            }

            info.scfsi = mask
        }
    }

    if reader.overran()
    {
        fail InvalidFormatError{"MP3 side information is truncated"}
    }

    return mainDataBegin
}

// Header and side information validated against the stream and the output buffer.
struct PreparedFrame
{
    header:        FrameHeader
    granules:      [2, 2] GranuleInfo
    payloadOffset: u64
    mainDataBegin: u64
}

func prepareFrame(packet: [..] const u8, destinationSize: u64, sampleRate, channels: u32)->PreparedFrame fail
{
    let header = try readHeader(packet)
    if packet.count < header.frameBytes
    {
        fail InvalidFormatError{"MP3 frame is shorter than its header states"}
    }

    if header.sampleRate != sampleRate or header.channels != channels
    {
        fail InvalidFormatError{"MP3 frame does not match the stream its container declared"}
    }

    if destinationSize < cast(u64, header.frameSamples) * channels * #sizeof(s16)
    {
        fail BadParameterError{"MP3 destination buffer is too small"}
    }

    let sideOffset    = 4 + (header.hasCrc ? 2_u64 : 0)
    let payloadOffset = sideOffset + header.sideInfoBytes
    if payloadOffset > header.frameBytes
    {
        fail InvalidFormatError{"MP3 frame is too short for its side information"}
    }

    var result: #returntype
    result.header        = header
    result.payloadOffset = payloadOffset
    result.mainDataBegin = try readSideInfo(ref header, packet[sideOffset until payloadOffset], ref result.granules)
    return result
}

// What a seek needs to know about the main data of a packet.
struct PacketMainData
{
    borrowed: u64     // Bytes of earlier packets it starts with.
    size:     u64     // Bytes the packet itself brings.
    granules: u32
}

func readPacketMainData(source: *ByteSource, packet: SoundPacket)->PacketMainData fail
    where ends source.window
{
    var bytes: [8] u8
    if packet.byteSize < bytes.count
    {
        fail InvalidFormatError{"MP3 frame header is truncated"}
    }

    try source.seek(packet.sourceOffset)
    try source.readExact(bytes)
    let header   = try readHeader(bytes)
    let sideInfo = 4 + (header.hasCrc ? 2_u64 : 0)
    let start    = Math.readBigEndian!{u16}(bytes, sideInfo)
    let used     = sideInfo + header.sideInfoBytes
    return {header.isMpeg1 ? start >> 7 : start >> 8, header.frameBytes - Math.min(used, header.frameBytes), header.granules}
}

// The samples one frame decodes to, one plane a channel.
alias PlaneSamples = [1152] f32
alias FrameSamples = [2] PlaneSamples

// What decodes the frames of one stream, in order, without the header of a registered codec.
struct FrameDecoder
{
    channels:      u32
    mainData:      Array!{u8}
    reservoirSize: u64
    state:         [2] ChannelState
    lines:         [2] Granule576
    scalefac:      [2, 40] u8     // The previous granule's, for the bands `scfsi` shares.
    intensityPos:  [40] u8        // Intensity stereo takes positions from the right channel.
    bandGain:      [2, 40] f32
    output:        FrameSamples
    ready:         bool
}

// Decodes one Layer III elementary stream, one frame at a time.
//
// The instance belongs to one voice: a frame reaches back into the main data of the frames before
// it, and every channel carries filter state across granules, so frames must arrive in order and a
// seek must go through `reset`.
#[Swag.ReflectPublic]
struct Codec
{
    // Every registered codec starts with the registry's own header.
    using base: Audio.Codec

    using decoder: FrameDecoder

    sampleRate: u32
}

// The largest Huffman magnitude is 15 plus a 13-bit escape value.
private func buildPowers43()->[15 + (1 << 13)] f32
{
    var powers: #returntype
    for value in powers.count
    {
        powers[value] = cast(f32, Math.pow(cast(f64, value), 4.0_f64 / 3.0_f64))
    }

    return powers
}

// A gain exponent is in quarter steps from global_gain minus 210. Mid/side subtracts two
// steps. A five-bit scalefactor can cost four steps per unit and short-window gain another
// eight per unit of its three-bit field. The long-block preemphasis fits within that bound.
private const MinGainExponent = -210 - 2 - 4 * 31 - 8 * 7
private const MaxGainExponent = 255 - 210

private func buildBandGains()->[MaxGainExponent - MinGainExponent + 1] f32
{
    var gains: #returntype
    for index in gains.count
    {
        let exponent = cast(s32, index) + MinGainExponent
        gains[index] = cast(f32, Math.pow(2.0_f64, cast(f64, exponent) / 4.0_f64))
    }

    return gains
}

private const BandGains = #run buildBandGains()

private const Count1TableA = 25_u32
private const Count1TableB = 26_u32

// The decoding tree for a resolved Huffman table number.
private func codeTree(table: u32)->[..] const s16
{
    switch table
    {
    case 1:            return Huff1Tree
    case 2:            return Huff2Tree
    case 3:            return Huff3Tree
    case 5:            return Huff5Tree
    case 6:            return Huff6Tree
    case 7:            return Huff7Tree
    case 8:            return Huff8Tree
    case 9:            return Huff9Tree
    case 10:           return Huff10Tree
    case 11:           return Huff11Tree
    case 12:           return Huff12Tree
    case 13:           return Huff13Tree
    case 15:           return Huff15Tree
    case 16:           return Huff16Tree
    case 24:           return Huff24Tree
    case Count1TableA: return Count1ATree
    case Count1TableB: return Count1BTree
    }

    return Huff1Tree
}

// How many values one axis of that table holds, which is what splits a symbol into its pair.
private func codeWidth(table: u32)->u32
{
    switch table
    {
    case 1:          return 2
    case 2, 3:       return 3
    case 5, 6:       return 4
    case 7, 8, 9:    return 6
    case 10, 11, 12: return 8
    case 13, 15, 16, 24, Count1TableA, Count1TableB: return 16
    }

    return 1
}

// A pair's magnitudes occupy two nibbles; a count1 symbol is already a four-bit mask.
#[Swag.Inline]
private func packSymbol(symbol, axis: u32)->u32
    => (symbol / axis) << 4 | (symbol % axis)

// A complete prefix reaches a negative leaf. Otherwise it names the node where
// the bitwise walk must resume.
private func walkPrefix(tree: [..] const s16, prefix, bits: u32, start = 0_s16)->struct {node: s16, length: u32}
{
    var node = start
    for length in 1 until bits + 1
    {
        let bit = (prefix >> (bits - length)) & 1
        node = tree[cast(u32, node) * 2 + bit]
        if node < 0
        {
            return {node, length}
        }
    }

    return {node, bits}
}

// Ten bits cover the longest count1 code and all four signs that can follow it.
private const Count1PrefixBits = 10_u32

private func buildCount1Tokens()->[2, 1 << Count1PrefixBits] u16
{
    var tokens: #returntype
    for table in 2_u32
    {
        let tree = codeTree(Count1TableA + table)
        for prefix in 1_u32 << Count1PrefixBits
        {
            let {node, length} = walkPrefix(tree, prefix, Count1PrefixBits)
            Swag.require(node < 0)
            let symbol = cast(u32, (-node - 1))
            var total  = length
            var values = 0_u32
            for i in 4_u32 where (symbol & (8_u32 >> i)) != 0
            {
                total += 1
                let sign = (prefix >> (Count1PrefixBits - total)) & 1
                values |= (1 | (sign << 1)) << (2 * i)
            }

            tokens[table, prefix] = cast(u16, (values | (length << 8) | (total << 12)))
        }
    }

    return tokens
}

private const Count1Tokens        = #run buildCount1Tokens()
private const SignedUnit: [4] f32 = [0.0, 1.0, 0.0, -1.0]

private const PairPrefixBits = 10_u32
private const PairTailBits   = 4_u32
private const PairTailRows   = 149_u64     // Ten-bit prefixes that still name an internal node.

// Leaf entries carry two five-bit magnitudes with signs, the four-bit code length,
// and the two-bit sign count. A sign count of three leaves the trailing bits to the
// reader. A zero code length carries a continuation row instead of magnitudes.
struct PairLookup
{
    roots: [25, 1 << PairPrefixBits] u16
    tails: [PairTailRows, 1 << PairTailBits] u16
}

private func buildPairLookup()->PairLookup
{
    var result: #returntype
    var continuation = 0_u64
    for table in 25_u32
    {
        let tree = codeTree(table)
        let axis = codeWidth(table)
        for prefix in 1_u32 << PairPrefixBits
        {
            let {node, length} = walkPrefix(tree, prefix, PairPrefixBits)
            if node >= 0
            {
                Swag.require(continuation < PairTailRows)
                result.roots[table, prefix] = cast(u16, continuation)
                for suffix in 1_u32 << PairTailBits
                {
                    let entry = walkPrefix(tree, suffix, PairTailBits, node)
                    let next  = entry.node
                    let count = entry.length
                    if next < 0
                    {
                        let pair = packSymbol(cast(u32, (-next - 1)), axis)
                        result.tails[continuation, suffix] = cast(u16, ((count << 8) | pair))
                    }
                    else
                    {
                        Swag.require(next < 256)
                        result.tails[continuation, suffix] = cast(u16, next)
                    }
                }

                continuation += 1
                continue
            }

            let pair    = packSymbol(cast(u32, (-node - 1)), axis)
            var left    = pair >> 4
            var right   = pair & 15
            let signs   = cast(u32, left != 0) + cast(u32, right != 0)
            let escapes = (table == 16 or table == 24) and (left == 15 or right == 15)
            if escapes or length + signs > PairPrefixBits
            {
                result.roots[table, prefix] = cast(u16, (right | (left << 5) | (length << 10) | (3 << 14)))
                continue
            }

            var total = length
            if left
            {
                total += 1
                left  |= ((prefix >> (PairPrefixBits - total)) & 1) << 4
            }

            if right
            {
                total += 1
                right |= ((prefix >> (PairPrefixBits - total)) & 1) << 4
            }

            result.roots[table, prefix] = cast(u16, (right | (left << 5) | (length << 10) | (signs << 14)))
        }
    }

    Swag.require(continuation == PairTailRows)
    return result
}

private func buildSignedPowers()->[32] f32
{
    var values: #returntype
    for value in values.count
    {
        let power = cast(f32, Math.pow(cast(f64, value & 15), 4.0_f64 / 3.0_f64))
        values[value] = value & 16 ? -power : power
    }

    return values
}

// What the lines of every granule are read with, made for the first one: the program does not hold these 88 KB.
struct SpectrumTables
{
    pairs:  PairLookup
    powers: [15 + (1 << 13)] f32
}

private var g_SpectrumTables: Swag.Once!{SpectrumTables}

private func spectrumTables()->*const SpectrumTables
{
    return g_SpectrumTables.get(func()->SpectrumTables => {buildPairLookup(), buildPowers43()})
}

private const SignedPowers = #run buildSignedPowers()

impl FrameDecoder
{
    // Reads the scalefactors of one granule and folds them into one gain per band.
    //
    // What the decoder needs is not the scalefactor but the factor every line of its band is
    // multiplied by, so the exponent of clause 2.4.3.4 is resolved here, once per band, rather
    // than once per line.
    mtd readScalefactors(header: *const FrameHeader, info: *const GranuleInfo, reader: *BitReader, channel: u32)
    {
        var sizes:  [4] u32
        var counts: [4] u32
        let shift = info.scalefacScale + 1

        // Long blocks, mixed blocks, and short blocks each partition their scalefactors
        // differently, and the row that says how is the same for both versions.
        var partitionRow = 0_u64
        if info.shortBands
        {
            partitionRow += 1
        }

        if not info.longBands
        {
            partitionRow += 1
        }

        var partitionAt = 0_u64
        if header.isMpeg1
        {
            let packed = cast(u32, ScfCompress[cast(u64, info.scalefacCompress)])
            sizes[0] = packed >> 2
            sizes[1] = packed >> 2
            sizes[2] = packed & 3
            sizes[3] = packed & 3
        }
        else
        {
            // A low sampling frequency granule states four lengths as one number, and the
            // partition they apply to comes out of the same division, clause 2.4.3.2.
            let intensity = header.isIntensity() and channel == 1
            var remaining = cast(s32, (info.scalefacCompress >> (intensity ? 1_u32 : 0_u32)))
            var k         = intensity ? 12_u64 : 0_u64
            for
            {
                var product = 1_s32
                var index   = 3_s32
                while index >= 0
                {
                    let modulus = cast(s32, LsfModulus[k + cast(u64, index)])
                    sizes[cast(u64, index)] = cast(u32, (remaining / product % modulus))
                    product *= modulus
                    index   -= 1
                }

                remaining -= product
                k         += 4
                if remaining < 0
                {
                    break
                }
            }

            partitionAt = k
        }

        for index in 4_u64
        {
            counts[index] = cast(u32, LsfPartitions[partitionRow, partitionAt + index])
        }

        var values: [40] u8
        let saveLsfPosition = not header.isMpeg1 and channel == 1
        var at    = 0_u64
        var share = info.scfsi
        for partition in 4_u64
        {
            let count = cast(u64, counts[partition])
            if not count
            {
                break
            }

            if header.isMpeg1 and (share & 8) != 0
            {
                // This partition keeps the values the previous granule read.
                for index in count where at + index < 40
                {
                    values[at + index] = .scalefac[cast(u64, channel), at + index]
                }
            }
            else
            {
                let bits = sizes[partition]
                let full = bits ? (1_u32 << bits) - 1 : 0_u32
                for index in count where at + index < 40
                {
                    let value = bits ? reader.read(bits) : 0_u32
                    values[at + index] = cast(u8, value)

                    // A low sampling frequency granule marks an unusable intensity position by
                    // saturating the field.
                    if saveLsfPosition
                    {
                        .intensityPos[at + index] = bits and value == full ? 255_u8 : cast(u8, value)
                    }
                }
            }

            at    += count
            share <<= 1
        }

        if header.isMpeg1 and channel == 1
        {
            let read = Math.min(at, 40)
            Slice.copy(.intensityPos[until read], values[until read])
        }

        while at < 40
        {
            values[at] = 0
            at         += 1
        }

        for index in 40_u64
        {
            .scalefac[cast(u64, channel), index] = values[index]
        }

        // Subblock gain lowers a whole short window; preemphasis raises the top long bands.
        var scaled: [40] s32
        for index in 40_u64
        {
            scaled[index] = cast(s32, values[index])
        }

        if info.shortBands
        {
            let up    = 3 - cast(s32, shift)
            var index = 0_u64
            while index < cast(u64, info.shortBands)
            {
                for window in 3_u64 where cast(u64, info.longBands) + index + window < 40
                {
                    scaled[cast(u64, info.longBands) + index + window] += cast(s32, info.subblockGain[window]) << up
                }

                index += 3
            }
        }
        else if info.preflag
        {
            for index in 10_u64 where 11 + index < 40
            {
                scaled[11 + index] += cast(s32, Preemphasis[index])
            }
        }

        // Mid/side scales both channels down by the square root of two, which the intensity path
        // takes back for the bands it owns.
        var exponent = cast(s32, info.globalGain) - 210
        if header.isMidSide()
        {
            exponent -= 2
        }

        for index in 40_u64
        {
            let power = exponent - (scaled[index] << shift)
            .bandGain[cast(u64, channel), index] = BandGains[cast(u64, (power - MinGainExponent))]
        }
    }

    // Resumes a tree walk after a complete prefix that did not reach a leaf.
    #[Swag.Inline]
    mtd const decodeSymbolTail(tree: [..] const s16, start, axis: u32, reader: *BitReader)->s32
    {
        var node = cast(s32, start)
        for _ in PairPrefixBits + PairTailBits until 32_u32
        {
            let slot = cast(u64, (node * 2)) + cast(u64, reader.readBit())
            if slot >= tree.count
            {
                return -1
            }

            let next = tree[slot]
            if next < 0
            {
                return cast(s32, packSymbol(cast(u32, (-next - 1)), axis))
            }

            node = cast(s32, next)
        }

        return -1
    }

    // Decodes the spectral lines of one granule of one channel and requantizes them.
    //
    // The lines are read as pairs while `big_values` lasts and as quadruples afterwards, and both
    // walk the same list of scalefactor bands: the band a line belongs to is what says which gain
    // multiplies it, and the walk does not restart between the two regions.
    mtd decodeSpectrum(header: *const FrameHeader, info: *const GranuleInfo, reader: *BitReader, channel: u32, limit: u64)
    {
        let lines = .lines[channel][to]
        Slice.clear(lines)

        let tables    = spectrumTables()
        var line      = 0_u64
        var band      = 0_u64
        var pairsLeft = 0_u64     // Pairs the current band still holds.
        var gain      = 0_f32
        var big       = cast(u64, info.bigValues)
        var region    = 0_u64
        var ended     = false

        while region < 3 and big and not ended
        {
            let select = info.tableSelect[region]

            // Table zero codes nothing at all: its region is a run of zero pairs that occupies no
            // bit. Reading one anyway moves the bit position and loses the rest of the granule.
            let table  = cast(u32, HuffCodeTable[cast(u64, select)])
            let empty  = table == 0
            let tree   = codeTree(table)
            let axis   = codeWidth(table)
            let escape = cast(u32, HuffLinbits[cast(u64, select)])
            var spans  = cast(s32, info.regionBands[region]) + 1
            region += 1

            while big and spans > 0
            {
                let width = info.bandWidth(header.rateIndex, band)
                if not width
                {
                    ended = true
                    break
                }

                gain  = .bandGain[cast(u64, channel), band]
                band  += 1
                spans -= 1

                pairsLeft = cast(u64, width) / 2
                let take = Math.min(big, pairsLeft)
                big       -= take
                pairsLeft -= take

                // The granule was cleared above. Each of its at most 288 big-value pairs
                // advances by two lines, including runs with no codewords.
                if empty
                {
                    line += take * 2
                    continue
                }

                for _ in take
                {
                    let token = cast(u32, tables.pairs.roots[table, reader.peek(PairPrefixBits)])
                    let bits  = (token >> 10) & 15
                    if bits
                    {
                        if reader.bitPos + bits > limit
                        {
                            return
                        }

                        let signs = token >> 14
                        if signs == 3
                        {
                            reader.consume(bits)
                            lines[line]     = reader.readMagnitude(tables, (token >> 5) & 15, escape, gain)
                            lines[line + 1] = reader.readMagnitude(tables, token & 15, escape, gain)
                        }
                        else
                        {
                            reader.consume(bits + signs)
                            lines[line]     = SignedPowers[(token >> 5) & 31] * gain
                            lines[line + 1] = SignedPowers[token & 31] * gain
                        }

                        line += 2
                        continue
                    }

                    reader.consume(PairPrefixBits)
                    let tail       = cast(u32, tables.pairs.tails[token, reader.peek(PairTailBits)])
                    let tailLength = tail >> 8
                    var symbol     = cast(s32, (tail & 255))
                    if tailLength
                    {
                        reader.consume(tailLength)
                    }
                    else
                    {
                        reader.consume(PairTailBits)
                        symbol = .decodeSymbolTail(tree, tail, axis, reader)
                    }

                    if symbol < 0 or reader.bitPos > limit
                    {
                        return
                    }

                    let pair = cast(u32, symbol)
                    lines[line]     = reader.readMagnitude(tables, pair >> 4, escape, gain)
                    lines[line + 1] = reader.readMagnitude(tables, pair & 15, escape, gain)
                    line            += 2
                }
            }
        }

        // The token includes the signs of both pairs. The code length still bounds
        // the granule independently of the sign bits.
        while line + 4 <= 576 and reader.bitPos < limit and not ended
        {
            let token = cast(u32, Count1Tokens[info.count1Table, reader.peek(Count1PrefixBits)])
            if reader.bitPos + ((token >> 8) & 15) > limit
            {
                break
            }

            reader.consume(token >> 12)

            // The scalefactor band can change between the quadruple's two pairs.
            for half in 2_u32
            {
                if not pairsLeft
                {
                    let width = info.bandWidth(header.rateIndex, band)
                    if not width
                    {
                        ended = true
                        break
                    }

                    gain      = .bandGain[cast(u64, channel), band]
                    band      += 1
                    pairsLeft = cast(u64, width) / 2
                }

                pairsLeft -= 1
                let value = token >> (half * 4)
                lines[line]     = SignedUnit[value & 3] * gain
                lines[line + 1] = SignedUnit[(value >> 2) & 3] * gain
                line            += 2
            }
        }
    }

    // Recombines the two channels of a joint stereo granule, clause 2.4.3.4.9.
    mtd processStereo(header: *const FrameHeader, info: *const GranuleInfo, lsfShift: u32)
    {
        // The pan a position states, for a version 1 stream. Position seven is illegal and the
        // band it names stays as it is.
        const Pan: [7, 2] f32 = [
            [0.0, 1.0], [0.211324865, 0.788675135], [0.366025404, 0.633974596], [0.5, 0.5],
            [0.633974596, 0.366025404], [0.788675135, 0.211324865], [1.0, 0.0]]

        let left      = .lines[0][to]
        let right     = .lines[1][to]
        let midSide   = header.isMidSide()
        let intensity = header.isIntensity()
        if not intensity
        {
            if not midSide
            {
                return
            }

            // Long and short band tables cover every line. Mixed bands may end sooner.
            if info.bandKind != 2
            {
                for group in 144_u64
                {
                    let line = group * 4
                    let a    = Slice.loadAt!{Math.Simd.F32x4}(left, line)
                    let b    = Slice.loadAt!{Math.Simd.F32x4}(right, line)
                    Slice.storeAt(left, line, a + b)
                    Slice.storeAt(right, line, a - b)
                }

                return
            }
        }

        let maxPos   = header.isMpeg1 ? 7_u32 : 64_u32
        let takeBack = midSide ? cast(f32, Math.sqrt(2.0_f64)) : 1.0_f32

        // The intensity region starts where the right channel stopped carrying anything.
        var topBand: [3] s32 = [-1, -1, -1]
        if intensity
        {
            var line = 0_u64
            for band in info.bandCount()
            {
                let width = cast(u64, info.bandWidth(header.rateIndex, band))
                if not width
                {
                    break
                }

                var index = 0_u64
                while index < width
                {
                    if line + index < 576 and right[line + index] != 0
                    {
                        topBand[band % 3] = cast(s32, band)
                        break
                    }

                    index += 1
                }

                line += width
            }

            if info.longBands
            {
                let top = Math.max(topBand[0], topBand[1], topBand[2])
                topBand[0] = top
                topBand[1] = top
                topBand[2] = top
            }

            // The last band of each window inherits a position rather than reading one.
            let blocks  = info.shortBands ? 3_u64 : 1_u64
            let count   = info.bandCount()
            let neutral = header.isMpeg1 ? 3_u8 : 0_u8
            for index in blocks
            {
                if count < blocks
                {
                    break
                }

                let top  = count - blocks + index
                let prev = cast(s64, top) - cast(s64, blocks)
                if top >= 40
                {
                    continue
                }

                if prev >= 0 and topBand[index] < cast(s32, prev)
                {
                    .intensityPos[top] = .intensityPos[cast(u64, prev)]
                }
                else
                {
                    .intensityPos[top] = neutral
                }
            }
        }

        var line = 0_u64
        for band in info.bandCount()
        {
            let width = cast(u64, info.bandWidth(header.rateIndex, band))
            if not width
            {
                break
            }

            let position = cast(u32, .intensityPos[band])
            if intensity and cast(s32, band) > topBand[band % 3] and position < maxPos
            {
                var kl = 1.0_f32
                var kr = 1.0_f32
                if header.isMpeg1
                {
                    kl = Pan[cast(u64, position), 0]
                    kr = Pan[cast(u64, position), 1]
                }
                else
                {
                    kr = cast(f32, Math.pow(2.0_f64, -cast(f64, ((position + 1) >> 1 << lsfShift)) / 4.0_f64))
                    if (position & 1) != 0
                    {
                        kl = kr
                        kr = 1.0
                    }
                }

                for index in width where line + index < 576
                {
                    let value = left[line + index]
                    left[line + index]  = value * kl * takeBack
                    right[line + index] = value * kr * takeBack
                }
            }
            else if midSide
            {
                for index in width where line + index < 576
                {
                    let a = left[line + index]
                    let b = right[line + index]
                    left[line + index]  = a + b
                    right[line + index] = a - b
                }
            }

            line += width
        }
    }

    // Turns the spectral lines of one granule of one channel into 576 samples.
    mtd synthesizeChannel(header: *const FrameHeader, info: *const GranuleInfo, channel, granule: u32)
    {
        let lines = .lines[channel][to]

        // A short block interleaves its windows, and a mixed block does so past its long bands.
        let shortBlock   = info.blockType == 2
        var longSubbands = 32_u32
        if shortBlock
        {
            longSubbands = 0
            if info.mixedBlock
            {
                longSubbands = header.rateIndex == 1 ? 4 : 2
            }

            var firstLine = 0_u32
            for band in cast(u64, info.longBands)
            {
                firstLine += info.bandWidth(header.rateIndex, band)
            }

            var widths: [40] u8
            for band in 40_u64
            {
                widths[band] = cast(u8, info.bandWidth(header.rateIndex, band))
            }

            reorderShortBlocks(lines, widths, info.longBands, firstLine)
        }

        // Only the long part was aliased.
        if longSubbands > 1
        {
            reduceAlias(lines, longSubbands)
        }

        let state       = ref .state[cast(u64, channel)]
        let overlap     = state.overlap[to]
        let previousEnd = state.overlapEnd
        var currentEnd  = 0_u32
        if longSubbands
        {
            let window = shortBlock ? 0_u32 : info.blockType
            currentEnd = inverseTransformBands(lines, overlap, 0, longSubbands, window, previousEnd)
        }

        if longSubbands < 32
        {
            let end = inverseTransformBands(lines, overlap, longSubbands, 32, 2, previousEnd)
            currentEnd = Math.max(currentEnd, end)
        }

        state.overlapEnd = currentEnd

        invertFrequencies(lines, Math.max(previousEnd, state.overlapEnd))

        let base = cast(u64, granule) * 576
        synthesizeGranule(state, lines, .output[channel][base to])
    }

    // Restores the state a decode starts from.
    mtd resetState()
        where ends .mainData
    {
        for channel in 2_u64
        {
            .state[channel].reset()
        }

        .mainData.clear()
        .reservoirSize = 0
        Slice.clear(.scalefac[0])
        Slice.clear(.scalefac[1])
        Slice.clear(.intensityPos)
        .ready = false
    }

    // Decodes a validated frame's main data into `.output`.
    mtd decodeFrame(frame: *const PreparedFrame, payload: [..] const u8)
        where ends .mainData
    {
        let header        = ref frame.header
        let mainDataBegin = frame.mainDataBegin

        // Keep only the requested tail from the preceding frame, in the same reusable buffer.
        let available = Math.min(mainDataBegin, .reservoirSize)
        if available
        {
            let data = .mainData.toSlice()
            Slice.copyOverlapping(data[until available], data[data.count - available to])
        }

        .mainData.resize(available)
        .mainData.add(payload)

        // A frame that reaches further back than what was kept cannot be decoded; every frame
        // after it can, so the stream restarts rather than failing.
        let usable = available >= mainDataBegin
        var reader = BitReader.create(.mainData.toSlice())

        if usable
        {
            for granule in header.granules
            {
                for channel in header.channels
                {
                    let info  = ref frame.granules[cast(u64, granule), cast(u64, channel)]
                    let start = reader.bitPos
                    .readScalefactors(header, info, ref reader, channel)
                    .decodeSpectrum(header, info, ref reader, channel, start + cast(u64, info.part23Length))
                    reader.seek(start + cast(u64, info.part23Length))
                }

                if header.channels == 2 and header.mode == 1
                {
                    let next = ref frame.granules[cast(u64, granule), 1]
                    .processStereo(header, ref frame.granules[cast(u64, granule), 0], next.scalefacCompress & 1)
                }

                for channel in header.channels
                {
                    .synthesizeChannel(header, ref frame.granules[cast(u64, granule), cast(u64, channel)], channel, granule)
                }
            }
        }
        else
        {
            for channel in 2_u64
            {
                .state[channel].reset()
            }

            for channel in header.channels
            {
                for index in cast(u64, header.frameSamples)
                {
                    .output[channel][index] = 0
                }
            }
        }

        // The unused suffix is the reservoir for the next frame.
        let consumed = Math.min((reader.bitPos + 7) / 8, .mainData.count)
        .reservoirSize = Math.min(.mainData.count - consumed, ReservoirBytes)
    }
}

#[Swag.Inline]
private func packPcm16(source: [..] const f32)->Math.Simd.S16x8
{
    using Math.Simd
    let low  = Math.clamp(Slice.loadAt!{F32x4}(source, 0) * 32767.0, splat(-32768.0_f32), splat(32767.0_f32))
    let high = Math.clamp(Slice.loadAt!{F32x4}(source, 4) * 32767.0, splat(-32768.0_f32), splat(32767.0_f32))
    return packSigned(truncateToS32(low), truncateToS32(high))
}

// Interleaves decoded planes of one or two channels as PCM16, eight sample frames at a time.
func writePcm16(output: [..] const PlaneSamples, channels: u32, samples: [..] s16, frames: u32)
{
    let groups = cast(u64, frames) / 8
    if channels == 1
    {
        for index in groups
        {
            let at = index * 8
            Slice.storeAt(samples, at, packPcm16(output[0][at to]))
        }
    }
    else
    {
        using Math.Simd
        for index in groups
        {
            let at    = index * 8
            let left  = cast #bit(U16x8, packPcm16(output[0][at to]))
            let right = cast #bit(U16x8, packPcm16(output[1][at to]))
            Slice.storeAt(samples, 2 * at, cast #bit(S16x8, interleaveLow(left, right)))
            Slice.storeAt(samples, 2 * at + 8, cast #bit(S16x8, interleaveHigh(left, right)))
        }
    }
}

// Interleaves decoded planes of one or two channels as Float32.
func writeFloat32(output: [..] const PlaneSamples, channels: u32, samples: [..] f32, frames: u32)
{
    for channel in cast(u64, channels)
    {
        for index in cast(u64, frames)
        {
            samples[index * channels + channel] = output[channel][index]
        }
    }
}

// Interleaves decoded planes of one or two channels in the output that `T` stands for.
#[Swag.Inline]
func writeSamples!{T}(output: [..] const PlaneSamples, channels: u32, samples: [..] T, frames: u32)
{
    #static if #typeof(T) == f32
    {
        writeFloat32(output, channels, samples, frames)
    }
    else
    {
        writePcm16(output, channels, samples, frames)
    }
}

impl IPacketCodec for Codec
{
    mtd impl canDecode(encoding: SoundFileEncoding)->bool => encoding == .Mp3

    mtd impl initialize(_: [..] const u8, sampleRateHz, channels: u32) fail
        where ends .mainData
    {
        if channels < 1 or channels > 2
        {
            fail UnsupportedFormatError{"MP3 carries one or two channels"}
        }

        .sampleRate = sampleRateHz
        .channels   = channels
        .resetState()
    }

    mtd impl reset()
        where ends me
    {
        .resetState()
    }

    mtd impl decodePacket(destination: [..] u8, packet: [..] const u8)->u64 fail
        where ends .mainData
    {
        let sampleBytes = .base.sampleBytes()
        let frame       = try prepareFrame(packet, destination.count / sampleBytes * #sizeof(s16), .sampleRate, .channels)
        .decodeFrame(ref frame, packet[frame.payloadOffset until frame.header.frameBytes])
        if .base.writesFloat32()
        {
            writeFloat32(.output, .channels, samplesOf!{f32}(destination), frame.header.frameSamples)
        }
        else
        {
            writePcm16(.output, .channels, samplesOf!{s16}(destination), frame.header.frameSamples)
        }

        return cast(u64, frame.header.frameSamples) * .channels * sampleBytes
    }
}

// Returns the number of sample frames one frame of `packet` decodes to.
//
// A container builds its packet index before any decoding happens, so this reads the version out
// of the frame header rather than decoding it.
internal func packetFrameCount(packet: [..] const u8)->u32 fail
{
    let header = try readHeader(packet)
    return header.frameSamples
}

internal func packetCodec(_: SoundFileEncoding)->PacketCodecDesc => describePacketCodec!{Codec}(canWriteFloat32: true)
