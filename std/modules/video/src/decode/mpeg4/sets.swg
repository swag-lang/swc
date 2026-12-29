//! Format: MPEG-4 Part 2 (Simple and Advanced Simple Profile) decoder component.
//! Supported: Rectangular 8-bit 4:2:0 video object layers: I, P, B and GMC planes, half- and quarter-sample motion, four motion vectors a macroblock, unrestricted vectors, interlaced pictures, intra AC/DC prediction, data partitioning with reversible codes, and both the H.263 and MPEG quantisers.
//! Not supported: Static sprites, sprite brightness, scalability, reduced resolution, new prediction, complexity estimation, and arbitrary object shapes.
//! Role: This file owns bit reading, start codes, and the video object layer and plane headers.
//
#global #[Swag.StrictSafety]
#global namespace Mpeg4
#global internal

using Core, Core.Errors

// Video object plane coding types, clause 6.3.5.
const VopIntra         = 0_u32
const VopPredicted     = 1_u32
const VopBidirectional = 2_u32
const VopSprite        = 3_u32

// What `sprite_enable` selects: global motion compensation, clause 6.3.3.
const SpriteGlobalMotion = 2_u32

// Start codes this decoder acts on, clause 6.3.1.
const CodeVideoObjectSequence    = 0xB0_u32
const CodeVideoObjectSequenceEnd = 0xB1_u32
const CodeUserData               = 0xB2_u32
const CodeGroupOfVop             = 0xB3_u32
const CodeVisualObject           = 0xB5_u32
const CodeVop                    = 0xB6_u32

// Reads syntax elements most significant bit first.
//
// Part 2 has no emulation prevention: an encoder keeps start codes out of the payload itself, so
// the bit reader works straight over the bytes of the plane.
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
        where result from payload
            => BitReader{payload, payload.count * 8, 0}

    // Reads `count` bits. Past the end every bit reads as zero, and `overran` says so.
    mtd read(count: u32)->u32
    {
        let at   = .bitPos
        let byte = at >> 3
        if count and count <= 24 and byte + 4 <= (.bitEnd >> 3)
        {
            let word  = Swag.byteSwap(Slice.loadAt!{u32}(.data, byte))
            let shift = cast(u32, at & 7)
            .bitPos += count
            return (word << shift) >> (32 - count)
        }

        var result = 0_u32
        for _ in count
        {
            result = (result << 1) | .bit()
        }

        return result
    }

    #[Swag.Inline]
    mtd bit()->u32
    {
        let at = .bitPos
        .bitPos += 1
        if at >= .bitEnd
        {
            return 0
        }

        let byte = .data[at >> 3]
        return (cast(u32, byte) >> (7 - cast(u32, at & 7))) & 1
    }

    // Reads the marker bit the format inserts to keep start codes out of a header.
    mtd marker() fail
    {
        if .bit() != 1
        {
            fail InvalidFormatError{"MPEG-4 marker bit is not set"}
        }
    }

    mtd const overran()->bool => .bitPos > .bitEnd

    // Walks one variable length code through its tree and returns the entry it reaches.
    mtd decode(tree: [..] const s16)->s32
    {
        // No code is longer than the walk below allows, so one 32-bit window holds a whole
        // code wherever four bytes remain, and the walk reads its bits from a register.
        let at = .bitPos
        if at + 32 <= .bitEnd
        {
            var window = Swag.byteSwap(Slice.loadAt!{u32}(.data, at >> 3)) << cast(u32, at & 7)
            var slot   = 0_u64
            for depth in 24_u64
            {
                slot   += cast(u64, window >> 31)
                window <<= 1
                if slot >= tree.count
                {
                    .bitPos = at + depth + 1
                    return -1
                }

                let next = tree[slot]
                if next <= 0
                {
                    .bitPos = at + depth + 1
                    return next ? cast(s32, (-next - 1)) : -1
                }

                slot = cast(u64, next) * 2
            }

            .bitPos = at + 24
            return -1
        }

        var node = 0_s32
        for _ in 24_u32
        {
            let slot = cast(u64, (node * 2)) + cast(u64, .bit())
            if slot >= tree.count
            {
                return -1
            }

            let next = tree[slot]
            if not next
            {
                return -1
            }

            if next < 0
            {
                return cast(s32, (-next - 1))
            }

            node = cast(s32, next)
        }

        return -1
    }

    // Reads one variable length code, answering from `prefixes` when the next eight bits hold
    // the whole code and walking `tree` otherwise.
    #[Swag.Inline]
    mtd decodePrefixed(prefixes: [..] const u16, tree: [..] const s16)->s32
    {
        let at = .bitPos
        if at + 16 <= .bitEnd
        {
            let word = cast(u32, Swag.byteSwap(Slice.loadAt!{u16}(.data, at >> 3)))
            let code = cast(u32, prefixes[cast(u64, (word >> (8 - cast(u32, at & 7))) & 255)])
            if code
            {
                .bitPos = at + (code >> 8)
                return cast(s32, code & 255)
            }
        }

        return .decode(tree)
    }
}

// The codes of one tree that fit in eight bits, indexed by the eight bits a code starts with:
// the entry in the low byte and the code length above it, or zero where the tree must decide.
alias CodePrefixes = [256] u16

func buildCodePrefixes(tree: [..] const s16)->CodePrefixes
{
    var result: #returntype
    for prefix in 256_u32
    {
        var node = 0_u64
        for depth in 8_u32
        {
            let slot = node * 2 + cast(u64, (prefix >> (7 - depth)) & 1)
            if slot >= tree.count
            {
                break
            }

            let next = tree[slot]
            if next <= 0
            {
                if next
                {
                    result[prefix] = cast(u16, ((depth + 1) << 8) | cast(u32, (-next - 1)))
                }

                break
            }

            node = cast(u64, next)
        }
    }

    return result
}

const McbpcIPrefixes:   CodePrefixes = #run buildCodePrefixes(McbpcITree)
const McbpcPPrefixes:   CodePrefixes = #run buildCodePrefixes(McbpcPTree)
const CbpyPrefixes:     CodePrefixes = #run buildCodePrefixes(CbpyTree)
const MvdPrefixes:      CodePrefixes = #run buildCodePrefixes(MvdTree)
const DcLumaPrefixes:   CodePrefixes = #run buildCodePrefixes(DcLumaTree)
const DcChromaPrefixes: CodePrefixes = #run buildCodePrefixes(DcChromaTree)

private const ExtendedAspect = 15_u32

// Sample aspect ratios by code, table 6-12. The first one is forbidden, those past the last reserved.
private const SampleAspects: [6] struct { width, height: u32 } = [{0, 0}, {1, 1}, {12, 11}, {10, 11}, {16, 11}, {40, 33}]

// What the setup headers of one video object layer state.
struct Layer
{
    versionId:          u32  = 1
    shape:              u32
    width:              u32     // Visible luma samples.
    height:             u32
    sampleAspectWidth:  u32     // Declared sample spacing, or zero when the stream leaves it unstated.
    sampleAspectHeight: u32
    mbWidth:            u32     // Macroblocks across the coded picture.
    mbHeight:           u32
    timeIncrementBits:  u32  = 1
    timeResolution:     u32  = 30
    statedResolution:   u32     // What the layer states when its planes use another resolution, or zero.
    quantType:          u32
    quantPrecision:     u32  = 5
    bitsPerPixel:       u32  = 8
    intraMatrix:        [64] u8
    interMatrix:        [64] u8
    intraPairs:         [64] u16     // The same weights where a block stored in pairs holds them.
    interPairs:         [64] u16
    interlaced:         bool
    obmcDisabled:       bool = true
    spriteEnable:       u32
    warpPoints:         u32     // Points whose motion a global motion plane states.
    warpAccuracy:       u32     // Global motion is in halves, quarters, eighths or sixteenths of a sample.
    quarterSample:      bool
    lowDelay:           bool
    complexityDisabled: bool = true
    dataPartitioned:    bool
    reversibleCodes:    bool
    resyncDisabled:     bool
    configured:         bool
}

impl Layer
{
    // Installs the quantiser weights a layer that states none inherits.
    mtd useDefaultMatrices()
    {
        for index in 64_u64
        {
            .intraMatrix[index] = DefaultIntraMatrix[index]
            .interMatrix[index] = DefaultInterMatrix[index]
        }

        .pairMatrices()
    }

    // Lays both matrices out the way the inverse quantiser of a paired block reads them.
    mtd pairMatrices()
    {
        for index in 64_u64
        {
            let at = pairedPosition(index & 7, index / 8)
            .intraPairs[at] = cast(u16, .intraMatrix[index])
            .interPairs[at] = cast(u16, .interMatrix[index])
        }
    }

    // Reads one custom quantiser matrix, clause 6.2.3.
    //
    // The weights arrive in scan order and stop at the first zero, after which the last weight
    // read fills the rest.
    private mtd readMatrix(reader: *BitReader, target: *[64] u8)
    {
        var last  = 0_u32
        var index = 0_u64
        while index < 64
        {
            let value = reader.read(8)
            if not value
            {
                break
            }

            last  = value
            (deref target)[cast(u64, ScanZigzag[index])] = cast(u8, value)
            index += 1
        }

        // Everything the stream did not state repeats the last weight it did.
        while index < 64
        {
            (deref target)[cast(u64, ScanZigzag[index])] = cast(u8, last)
            index += 1
        }
    }

    // Reads a video object layer header, clause 6.2.3.
    mtd readVideoObjectLayer(reader: *BitReader) fail
    {
        discard reader.bit()       // random_accessible_vol
        discard reader.read(8)     // video_object_type_indication

        .versionId = 1
        if reader.bit() != 0
        {
            .versionId = reader.read(4)
            discard reader.read(3)     // video_object_layer_priority
        }

        let aspect = reader.read(4)
        .sampleAspectWidth  = aspect < SampleAspects.count ? SampleAspects[aspect].width : 0
        .sampleAspectHeight = aspect < SampleAspects.count ? SampleAspects[aspect].height : 0
        if aspect == ExtendedAspect
        {
            .sampleAspectWidth  = reader.read(8)
            .sampleAspectHeight = reader.read(8)
        }

        if reader.bit() != 0
        {
            if reader.read(2) != 1
            {
                fail UnsupportedFormatError{"video decoder does not read MPEG-4 chroma formats other than 4:2:0"}
            }

            .lowDelay = reader.bit() != 0
            if reader.bit() != 0
            {
                // The buffer parameters describe a decoder's own timing and change no sample.
                discard reader.read(15)
                try reader.marker()
                discard reader.read(15)
                try reader.marker()
                discard reader.read(15)
                try reader.marker()
                discard reader.read(3)
                discard reader.read(11)
                try reader.marker()
                discard reader.read(15)
                try reader.marker()
            }
        }

        .shape = reader.read(2)
        if .shape != 0
        {
            fail UnsupportedFormatError{"video decoder reads rectangular MPEG-4 Part 2 objects only"}
        }

        try reader.marker()
        let fittedResolution = .timeResolution
        let fittedBits       = .timeIncrementBits
        .timeResolution = reader.read(16)
        try reader.marker()
        if not .timeResolution
        {
            fail InvalidFormatError{"MPEG-4 layer states a zero time resolution"}
        }

        // The plane header spends as many bits on its time as the resolution needs.
        .timeIncrementBits = 1
        while (1_u32 << .timeIncrementBits) < .timeResolution and .timeIncrementBits < 16
        {
            .timeIncrementBits += 1
        }

        if reader.bit() != 0
        {
            discard reader.read(.timeIncrementBits)     // fixed_vop_time_increment
        }

        // A layer that is stated again keeps what its planes were found to use.
        if .statedResolution == .timeResolution
        {
            .timeResolution    = fittedResolution
            .timeIncrementBits = fittedBits
        }
        else
        {
            .statedResolution = 0
        }

        try reader.marker()
        .width = reader.read(13)
        try reader.marker()
        .height = reader.read(13)
        try reader.marker()
        if not .width or not .height
        {
            fail InvalidFormatError{"MPEG-4 layer states an empty picture"}
        }

        if .width > 4096 or .height > 4096
        {
            fail UnsupportedFormatError{"MPEG-4 picture exceeds the supported size"}
        }

        .interlaced   = reader.bit() != 0
        .obmcDisabled = reader.bit() != 0
        if not .obmcDisabled
        {
            fail UnsupportedFormatError{"video decoder does not read overlapped block motion compensation"}
        }

        .spriteEnable = .versionId == 1 ? reader.bit() : reader.read(2)
        if .spriteEnable == SpriteGlobalMotion
        {
            .warpPoints   = reader.read(6)
            .warpAccuracy = reader.read(2)
            if .warpPoints > 3
            {
                fail UnsupportedFormatError{"video decoder does not read perspective MPEG-4 global motion"}
            }

            if reader.bit() != 0
            {
                fail UnsupportedFormatError{"video decoder does not read MPEG-4 sprite brightness changes"}
            }
        }
        else if .spriteEnable
        {
            fail UnsupportedFormatError{"video decoder does not read MPEG-4 static sprites"}
        }

        if reader.bit() != 0
        {
            .quantPrecision = reader.read(4)
            .bitsPerPixel   = reader.read(4)
            fail UnsupportedFormatError{"video decoder reads eight-bit MPEG-4 Part 2 only"}
        }

        .quantType = reader.bit()
        .useDefaultMatrices()
        if .quantType != 0
        {
            if reader.bit() != 0
            {
                .readMatrix(reader, ref .intraMatrix)
            }

            if reader.bit() != 0
            {
                .readMatrix(reader, ref .interMatrix)
            }

            .pairMatrices()
        }

        .quarterSample      = .versionId != 1 and reader.bit() != 0
        .complexityDisabled = reader.bit() != 0
        if not .complexityDisabled
        {
            fail UnsupportedFormatError{"video decoder does not read MPEG-4 complexity estimation"}
        }

        .resyncDisabled  = reader.bit() != 0
        .dataPartitioned = reader.bit() != 0
        .reversibleCodes = .dataPartitioned and reader.bit() != 0
        if .versionId != 1
        {
            if reader.bit() != 0
            {
                fail UnsupportedFormatError{"video decoder does not read MPEG-4 new prediction"}
            }

            if reader.bit() != 0
            {
                fail UnsupportedFormatError{"video decoder does not read reduced resolution MPEG-4 Part 2"}
            }
        }

        .mbWidth    = (.width + 15) / 16
        .mbHeight   = (.height + 15) / 16
        .configured = true
        if reader.overran()
        {
            fail InvalidFormatError{"MPEG-4 video object layer header is truncated"}
        }
    }
}

impl Layer
{
    // Corrects the width of the plane time when the planes use another one than the layer states.
    //
    // Some encoders write a layer that does not fit the stream, and the marker after the time is then
    // missing. The width is the first one with a plausible header behind it: the marker, a coded plane
    // and the threshold of zero that encoders use.
    mtd fitTimeIncrement(reader: *const BitReader, codingType: u32)
    {
        var probe = deref reader
        discard probe.read(.timeIncrementBits)
        if probe.bit()
        {
            return
        }

        // A plane that predicts forward states its rounding, of either value, before the threshold.
        let isForward = codingType == VopPredicted or (codingType == VopSprite and .spriteEnable == SpriteGlobalMotion)
        for bits in 1_u32 to 15
        {
            probe = deref reader
            discard probe.read(bits)
            let end = probe.read(isForward ? 6 : 5)
            if isForward ? (end & 0x37) == 0x30 : end == 0x18
            {
                .statedResolution  = .statedResolution ? .statedResolution : .timeResolution
                .timeIncrementBits = bits
                .timeResolution    = Math.max(.timeResolution, 1_u32 << bits)
                return
            }
        }
    }
}

// What one video object plane header states.
struct PlaneHeader
{
    codingType:       u32
    coded:            bool
    rounding:         u32
    intraDcThreshold: u32
    quant:            u32
    fcodeForward:     u32 = 1
    fcodeBackward:    u32 = 1
    timeIncrement:    u32
    moduloTime:       u32
    topFieldFirst:    bool
    alternateScan:    bool     // Every block is read in the alternate vertical scan.
    warp:             Warp     // The motion of a global motion plane.
}

impl PlaneHeader
{
    // Whether the plane predicts from the anchor before it alone.
    mtd const isForward()->bool => .codingType == VopPredicted or .codingType == VopSprite
}

// Reads a video object plane header, clause 6.2.5.
func readPlaneHeader(layer: *Layer, reader: *BitReader, header: *PlaneHeader) fail
{
    deref header      = {}
    header.codingType = reader.read(2)

    // The time base advances by one for every set bit before the zero that closes it.
    var guard = 0_u32
    while reader.bit() != 0
    {
        header.moduloTime += 1
        guard += 1
        if guard > 64
        {
            fail InvalidFormatError{"MPEG-4 plane header states an unbounded time base"}
        }
    }

    try reader.marker()
    layer.fitTimeIncrement(reader, header.codingType)
    header.timeIncrement = reader.read(layer.timeIncrementBits)
    if header.timeIncrement >= layer.timeResolution
    {
        fail InvalidFormatError{"MPEG-4 plane time increment needs a value below its time resolution"}
    }

    try reader.marker()

    header.coded = reader.bit() != 0
    if not header.coded
    {
        return
    }

    if header.codingType == VopSprite and layer.spriteEnable != SpriteGlobalMotion
    {
        fail UnsupportedFormatError{"video decoder does not read MPEG-4 sprite planes"}
    }

    if header.isForward()
    {
        header.rounding = reader.bit()
    }

    header.intraDcThreshold = reader.read(3)
    if layer.interlaced
    {
        header.topFieldFirst = reader.bit() != 0
        header.alternateScan = reader.bit() != 0
    }

    if header.codingType == VopSprite
    {
        try header.warp.read(layer, reader)
    }

    header.quant = reader.read(layer.quantPrecision)
    if not header.quant
    {
        fail InvalidFormatError{"MPEG-4 plane states a zero quantiser"}
    }

    if header.codingType != VopIntra
    {
        header.fcodeForward = reader.read(3)
        if not header.fcodeForward
        {
            fail InvalidFormatError{"MPEG-4 plane states a zero forward code"}
        }
    }

    if header.codingType == VopBidirectional
    {
        header.fcodeBackward = reader.read(3)
        if not header.fcodeBackward
        {
            fail InvalidFormatError{"MPEG-4 plane states a zero backward code"}
        }
    }

    if reader.overran()
    {
        fail InvalidFormatError{"MPEG-4 plane header is truncated"}
    }
}

// Finds the start of the next complete four-byte start code at or after `at`.
//
// Returns the size of `bytes` when none is left.
func nextStartCode(bytes: [..] const u8, at: u64)->u64
{
    if at >= bytes.count or bytes.count - at < 4
    {
        return bytes.count
    }

    // Most samples have a code immediately at the current position.
    if bytes[at] == 0 and bytes[at + 1] == 0 and bytes[at + 2] == 1
    {
        return at
    }

    const Lanes = #sizeof(Math.Simd.U8x16)
    let zero  = Math.Simd.splat(0_u8)
    let one   = Math.Simd.splat(1_u8)
    var index = at + 1
    while bytes.count - index >= Lanes + 3
    {
        let first  = Slice.loadAt!{Math.Simd.U8x16}(bytes, index) == zero
        let second = Slice.loadAt!{Math.Simd.U8x16}(bytes, index + 1) == zero
        let third  = Slice.loadAt!{Math.Simd.U8x16}(bytes, index + 2) == one
        let mask   = Math.Simd.bitmask(first & second & third)
        if mask
        {
            return index + Math.trailingZeros(mask)
        }

        index += Lanes
    }

    while bytes.count - index >= 4
    {
        if bytes[index] == 0 and bytes[index + 1] == 0 and bytes[index + 2] == 1
        {
            return index
        }

        index += 1
    }

    return bytes.count
}
