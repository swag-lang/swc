//! Format: WebP still-image decoder component.
//! Supported: RIFF WebP containing lossy VP8 or lossless VP8L still images, including supported alpha chunks.
//! Not supported: Animated WebP and unsupported alpha preprocessing or compression methods.
//! Role: This file owns VP8 frame headers, entropy partitions, and macroblock traversal.
//
#global namespace Webp
#global #[Swag.StrictSafety]

using Core, Core.Errors

// @LICENCE: BSD-3-Clause
// @ORIGIN: Go x/image VP8 decoder, https://github.com/golang/image/tree/master/vp8
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /THIRDPARTY.md#go-x-image

const VP8_UNIFORM_PROB     = 128_u8
const VP8_SEGMENTS         = 4
const VP8_TOKEN_PLANES     = 4
const VP8_TOKEN_BANDS      = 8
const VP8_TOKEN_CONTEXTS   = 3
const VP8_TOKEN_PROBS      = 11
const VP8_TOKEN_PROB_COUNT = VP8_TOKEN_PLANES * VP8_TOKEN_BANDS * VP8_TOKEN_CONTEXTS * VP8_TOKEN_PROBS

const VP8_DEQUANT_DC: [128] u16 = [
    4, 5, 6, 7, 8, 9, 10, 10, 11, 12, 13, 14, 15, 16, 17, 17,
    18, 19, 20, 20, 21, 21, 22, 22, 23, 23, 24, 25, 25, 26, 27, 28,
    29, 30, 31, 32, 33, 34, 35, 36, 37, 37, 38, 39, 40, 41, 42, 43,
    44, 45, 46, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58,
    59, 60, 61, 62, 63, 64, 65, 66, 67, 68, 69, 70, 71, 72, 73, 74,
    75, 76, 76, 77, 78, 79, 80, 81, 82, 83, 84, 85, 86, 87, 88, 89,
    91, 93, 95, 96, 98, 100, 101, 102, 104, 106, 108, 110, 112, 114, 116, 118,
    122, 124, 126, 128, 130, 132, 134, 136, 138, 140, 143, 145, 148, 151, 154, 157]

const VP8_DEQUANT_AC: [128] u16 = [
    4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19,
    20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35,
    36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51,
    52, 53, 54, 55, 56, 57, 58, 60, 62, 64, 66, 68, 70, 72, 74, 76,
    78, 80, 82, 84, 86, 88, 90, 92, 94, 96, 98, 100, 102, 104, 106, 108,
    110, 112, 114, 116, 119, 122, 125, 128, 131, 134, 137, 140, 143, 146, 149, 152,
    155, 158, 161, 164, 167, 170, 173, 177, 181, 185, 189, 193, 197, 201, 205, 209,
    213, 217, 221, 225, 229, 234, 239, 245, 249, 254, 259, 264, 269, 274, 279, 284]

struct Vp8Partition
{
    data:          [..] const u8 = []
    offset:        u64
    rangeM1:       u32
    bits:          u64     // Valid bits start at the most significant bit.
    bitCount:      s32     // Available bits beyond the next decision byte.
    unexpectedEnd: bool
}

impl Vp8Partition
{
    mtd init(data: [..] const u8)
        where .data keeps data
    {
        .data          = data
        .offset        = 0
        .rangeM1       = 254
        .bits          = 0
        .bitCount      = -8
        .unexpectedEnd = false
    }

    mtd refill()->bool
    {
        let remaining = .data.count - .offset
        if remaining >= 8
        {
            // Keep seven bytes so the refill fits even when the buffer has seven live bits.
            let word = Slice.loadAt!{u64}(.data, .offset)
            .bits     |= (Math.byteSwap(word) & 0xFFFFFFFFFFFFFF00_u64) >> (8 + .bitCount)
            .offset   += 7
            .bitCount += 56
        }
        else if remaining
        {
            .bits     |= cast(u64, .data[.offset]) << (48 - .bitCount)
            .offset   += 1
            .bitCount += 8
        }
        else
        {
            .unexpectedEnd = true
            return false
        }

        return true
    }

    #[Swag.Inline]
    mtd readBit(probability: u8)->bool
    {
        if .bitCount < 0 and not .refill()
        {
            return false
        }

        var rangeM1  = .rangeM1
        var bits     = .bits
        var bitCount = .bitCount
        let bit      = vp8AdvanceBit(probability)
        .rangeM1  = rangeM1
        .bits     = bits
        .bitCount = bitCount
        return bit
    }

    #[Swag.Inline]
    mtd readCoefficientSign(value: s32)->s32
    {
        if .bitCount < 0 and not .refill()
        {
            return value
        }

        var rangeM1     = .rangeM1
        var bits        = .bits
        var bitCount    = .bitCount
        let signedValue = vp8AdvanceSign(value)
        .rangeM1  = rangeM1
        .bits     = bits
        .bitCount = bitCount
        return signedValue
    }

    mtd readUint(probability, count: u8)->u32
    {
        var result: #returntype
        var remaining = count
        while remaining
        {
            remaining -= 1
            if .readBit(probability)
            {
                result |= 1 << remaining
            }
        }

        return result
    }

    mtd readInt(probability, count: u8)->s32
    {
        let value = cast(s32, .readUint(probability, count))
        return .readBit(probability) ? -value : value
    }

    mtd readOptionalInt(probability, count: u8)->s32
    {
        if not .readBit(probability)
        {
            return 0
        }

        return .readInt(probability, count)
    }
}

// Restore the normalized interval and its matching bit reservoir.
#[Swag.Mixin]
func vp8NormalizeRange(width: u32)
{
    let #uniq6 = width
    let #uniq7 = Math.leadingZeros(#uniq6) - 24
    bits     <<= #uniq7
    rangeM1  = (#uniq6 << #uniq7) - 1
    bitCount -= cast(s32, #uniq7)
}

// Update the caller's rangeM1, bits and bitCount after a successful refill.
#[Swag.Mixin]
func vp8AdvanceBit(probability: u8)->bool
{
    // The split is the last code in the lower interval.
    let #uniq0 = (rangeM1 * probability) >> 8
    if cast(u32, bits >> 56) > #uniq0
    {
        bits -= cast(u64, (#uniq0 + 1)) << 56
        Webp.vp8NormalizeRange(rangeM1 - #uniq0)
        return true
    }

    Webp.vp8NormalizeRange(#uniq0 + 1)
    return false
}

// A coefficient sign follows a magnitude token. Either half normalizes by one bit.
#[Swag.Mixin]
func vp8AdvanceSign(value: s32)->s32
{
    let #uniq0 = rangeM1 >> 1
    let #uniq1 = (cast(s32, #uniq0) - cast(s32, bits >> 56)) >> 31
    let #uniq2 = (#uniq0 + 1) & cast #bit(u32, #uniq1)
    bits     = (bits - (cast(u64, #uniq2) << 56)) << 1
    rangeM1  = (rangeM1 - cast(u32, -#uniq1)) | 1
    bitCount -= 1
    return (value ^ #uniq1) - #uniq1
}

struct Vp8FrameHeader
{
    version:       u8
    firstPartSize: u32
    width:         s32
    height:        s32
}

struct Vp8SegmentHeader
{
    useSegment:     bool
    updateMap:      bool
    relativeDelta:  bool
    quantizer:      [VP8_SEGMENTS] s8
    filterStrength: [VP8_SEGMENTS] s8
    probability:    [3] u8
}

struct Vp8FilterHeader
{
    simple:         bool
    level:          s8
    sharpness:      u8
    useDelta:       bool
    referenceDelta: [4] s8
    modeDelta:      [4] s8
}

struct Vp8Macroblock
{
    predictor: [4] u8
    nzMask:    u8
    nzY16:     u8
}

struct Vp8Quant
{
    y1: [2] u16
    y2: [2] u16
    uv: [2] u16
}

struct Vp8FilterParam
{
    level:  u8
    iLevel: u8
    hLevel: u8
    inner:  bool
}

// The picture under construction, and the state kept for the row above.
struct Vp8Planes
{
    y:       Array!{u8}
    cb:      Array!{u8}
    cr:      Array!{u8}
    yStride: s32
    cStride: s32
    perMbFilterParams: Array!{Vp8FilterParam}
    upMb:    Array!{Vp8Macroblock}
}

// What a decoder keeps from one picture of a video to the next.
struct Vp8State
{
    header:         Vp8FrameHeader
    mbWidth:        s32
    mbHeight:       s32
    colorSpace:     bool
    refreshEntropy: bool

    segmentHeader:  Vp8SegmentHeader
    filterHeader:   Vp8FilterHeader
    otherPartCount: s32
    quant:          [VP8_SEGMENTS] Vp8Quant
    tokenProb:      [VP8_TOKEN_PROB_COUNT] u8
    useSkipProb:    bool
    skipProb:       u8

    filterParams: [VP8_SEGMENTS][2] Vp8FilterParam
    segment:      s32
    leftMb:       Vp8Macroblock

    nzDcMask:   u32
    nzAcMask:   u32
    usePredY16: bool
    predY16:    u8
    predC8:     u8
    predY4:     [4][4] u8

    coeff:        [400] s16
    ybr:          [26][32] u8
    using planes: Vp8Planes
}

struct Vp8Decoder
{
    source:      [..] const u8 = []
    firstPart:   Vp8Partition
    otherParts:  [8] Vp8Partition
    using state: Vp8State
}

func vp8Clip(value, minimum, maximum: s32)->s32 => Math.min(Math.max(value, minimum), maximum)

func vp8DecodeFrameHeader(decoder: *Vp8Decoder, source: [..] const u8, displayedOnly = true) fail
    where decoder.source keeps source
{
    if source.count < 10
    {
        fail InvalidFormatError{"VP8 data ends before the frame header"}
    }

    decoder.source = source
    let data = source[0 until 10]
    if data[0] & 1
    {
        fail UnsupportedFormatError{"VP8 predicted pictures are unsupported"}
    }

    decoder.header.version       = (data[0] >> 1) & 7
    decoder.header.firstPartSize = (cast(u32, data[0]) >> 5) | (cast(u32, data[1]) << 3) | (cast(u32, data[2]) << 11)
    if decoder.header.version > 3
    {
        fail UnsupportedFormatError{"VP8 frame uses a reserved version"}
    }

    if displayedOnly and (data[0] & 0x10) == 0
    {
        fail UnsupportedFormatError{"VP8 frame is not marked for display"}
    }

    if data[3] != 0x9D or data[4] != 0x01 or data[5] != 0x2A
    {
        fail InvalidFormatError{"VP8 frame does not start with the key-frame code"}
    }

    decoder.header.width  = data[6] | (cast(s32, (data[7] & 0x3F)) << 8)
    decoder.header.height = data[8] | (cast(s32, (data[9] & 0x3F)) << 8)
    if decoder.header.width == 0 or decoder.header.height == 0
    {
        fail InvalidFormatError{"VP8 frame has an empty image"}
    }

    if cast(u64, decoder.header.width) * cast(u64, decoder.header.height) > 0x1FFFFFFF
    {
        fail UnsupportedFormatError{"VP8 picture needs more than 2 GiB of decoded pixel memory"}
    }

    if decoder.header.firstPartSize > source.count - 10
    {
        fail InvalidFormatError{"VP8 data ends inside the control partition"}
    }

    decoder.mbWidth      = (decoder.header.width + 15) >> 4
    decoder.mbHeight     = (decoder.header.height + 15) >> 4
    decoder.filterHeader = {}

    // Until a picture states them, the values of the segments are null offsets, section 9.3.
    decoder.segmentHeader = {relativeDelta: true, probability: [0xFF, 0xFF, 0xFF]}
    decoder.segment       = 0
    for i in VP8_TOKEN_PROB_COUNT
    {
        decoder.tokenProb[i] = VP8_DEFAULT_TOKEN_PROB[i]
    }
}

func vp8ParseSegmentHeader(decoder: *Vp8Decoder)
{
    let part = ref decoder.firstPart
    decoder.segmentHeader.useSegment = part.readBit(VP8_UNIFORM_PROB)
    if not decoder.segmentHeader.useSegment
    {
        decoder.segmentHeader.updateMap = false
        return
    }

    decoder.segmentHeader.updateMap = part.readBit(VP8_UNIFORM_PROB)
    if part.readBit(VP8_UNIFORM_PROB)
    {
        decoder.segmentHeader.relativeDelta = not part.readBit(VP8_UNIFORM_PROB)
        for i in VP8_SEGMENTS
        {
            decoder.segmentHeader.quantizer[i] = cast(s8, part.readOptionalInt(VP8_UNIFORM_PROB, 7))
        }

        for i in VP8_SEGMENTS
        {
            decoder.segmentHeader.filterStrength[i] = cast(s8, part.readOptionalInt(VP8_UNIFORM_PROB, 6))
        }
    }

    if not decoder.segmentHeader.updateMap
    {
        return
    }

    for i in 3
    {
        decoder.segmentHeader.probability[i] = part.readBit(VP8_UNIFORM_PROB)
                                               ? cast(u8, part.readUint(VP8_UNIFORM_PROB, 8))
                                               : 0xFF
    }
}

func vp8ParseFilterHeader(decoder: *Vp8Decoder)
{
    let part = ref decoder.firstPart
    decoder.filterHeader.simple    = part.readBit(VP8_UNIFORM_PROB)
    decoder.filterHeader.level     = cast(s8, part.readUint(VP8_UNIFORM_PROB, 6))
    decoder.filterHeader.sharpness = cast(u8, part.readUint(VP8_UNIFORM_PROB, 3))
    decoder.filterHeader.useDelta  = part.readBit(VP8_UNIFORM_PROB)
    if decoder.filterHeader.useDelta and part.readBit(VP8_UNIFORM_PROB)
    {
        for i in 4 where part.readBit(VP8_UNIFORM_PROB)
        {
            decoder.filterHeader.referenceDelta[i] = cast(s8, part.readInt(VP8_UNIFORM_PROB, 6))
        }

        for i in 4 where part.readBit(VP8_UNIFORM_PROB)
        {
            decoder.filterHeader.modeDelta[i] = cast(s8, part.readInt(VP8_UNIFORM_PROB, 6))
        }
    }
}

func vp8ParseOtherPartitions(decoder: *Vp8Decoder, offset: u32) fail
    where decoder.otherParts keeps decoder.source
{
    decoder.otherPartCount = 1 << decoder.firstPart.readUint(VP8_UNIFORM_PROB, 2)
    let lengthBytes = cast(u32, (3 * (decoder.otherPartCount - 1)))
    if offset + lengthBytes > decoder.source.count
    {
        fail InvalidFormatError{"VP8 data ends inside the partition table"}
    }

    var lengths: [8] u32
    let source    = decoder.source
    var start     = cast(u64, offset) + lengthBytes
    var remaining = cast(u32, source.count - start)
    for i in decoder.otherPartCount - 1
    {
        let length = readU24(source, offset + 3 * cast(u64, i))
        if length > remaining
        {
            fail InvalidFormatError{"VP8 partition length exceeds the image data"}
        }

        lengths[i] = length
        remaining  -= length
    }

    lengths[decoder.otherPartCount - 1] = remaining
    if remaining >= 1 << 24
    {
        fail UnsupportedFormatError{"VP8 coefficient partition is too large"}
    }

    var parts: [8] Vp8Partition
    for i in decoder.otherPartCount
    {
        parts[i].init(source[start until start + lengths[i]])
        start += lengths[i]
    }

    decoder.otherParts = parts
}

func vp8ParseQuant(decoder: *Vp8Decoder)
{
    let part   = ref decoder.firstPart
    let baseQ0 = cast(s32, part.readUint(VP8_UNIFORM_PROB, 7))
    let dY1Dc  = part.readOptionalInt(VP8_UNIFORM_PROB, 4)
    let dY2Dc  = part.readOptionalInt(VP8_UNIFORM_PROB, 4)
    let dY2Ac  = part.readOptionalInt(VP8_UNIFORM_PROB, 4)
    let dUvDc  = part.readOptionalInt(VP8_UNIFORM_PROB, 4)
    let dUvAc  = part.readOptionalInt(VP8_UNIFORM_PROB, 4)

    for i in VP8_SEGMENTS
    {
        var q = baseQ0
        if decoder.segmentHeader.useSegment
        {
            q = decoder.segmentHeader.relativeDelta
                ? q + decoder.segmentHeader.quantizer[i]
                : decoder.segmentHeader.quantizer[i]
        }

        let y1Dc = vp8Clip(q + dY1Dc, 0, 127)
        let y1Ac = vp8Clip(q, 0, 127)
        let y2Dc = vp8Clip(q + dY2Dc, 0, 127)
        let y2Ac = vp8Clip(q + dY2Ac, 0, 127)
        let uvDc = vp8Clip(q + dUvDc, 0, 117)
        let uvAc = vp8Clip(q + dUvAc, 0, 127)
        decoder.quant[i].y1[0] = VP8_DEQUANT_DC[y1Dc]
        decoder.quant[i].y1[1] = VP8_DEQUANT_AC[y1Ac]
        decoder.quant[i].y2[0] = VP8_DEQUANT_DC[y2Dc] * 2
        decoder.quant[i].y2[1] = Math.max(8_u16, cast(u16, (VP8_DEQUANT_AC[y2Ac] * 155 / 100)))
        decoder.quant[i].uv[0] = VP8_DEQUANT_DC[uvDc]
        decoder.quant[i].uv[1] = VP8_DEQUANT_AC[uvAc]
    }
}

func vp8ParseTokenProbabilities(decoder: *Vp8Decoder)
{
    for i in VP8_TOKEN_PROB_COUNT
    {
        if decoder.firstPart.readBit(VP8_TOKEN_UPDATE_PROB[i])
        {
            decoder.tokenProb[i] = cast(u8, decoder.firstPart.readUint(VP8_UNIFORM_PROB, 8))
        }
    }
}

func vp8ParseHeaders(decoder: *Vp8Decoder) fail
    where decoder.firstPart.data keeps decoder.source
    where decoder.otherParts keeps decoder.source
{
    let firstOffset = 10_u32
    decoder.firstPart.init(decoder.source[firstOffset until firstOffset + decoder.header.firstPartSize])
    decoder.colorSpace = decoder.firstPart.readBit(VP8_UNIFORM_PROB)
    discard decoder.firstPart.readBit(VP8_UNIFORM_PROB)
    vp8ParseSegmentHeader(decoder)
    vp8ParseFilterHeader(decoder)
    vp8ComputeFilterParams(decoder)
    try vp8ParseOtherPartitions(decoder, firstOffset + decoder.header.firstPartSize)
    vp8ParseQuant(decoder)

    decoder.refreshEntropy = decoder.firstPart.readBit(VP8_UNIFORM_PROB)
    vp8ParseTokenProbabilities(decoder)
    vp8ParseSkipProbability(decoder)
    if decoder.firstPart.unexpectedEnd
    {
        fail InvalidFormatError{"VP8 data ends inside the control partition"}
    }
}

func vp8ParseSkipProbability(decoder: *Vp8Decoder)
{
    decoder.useSkipProb = decoder.firstPart.readBit(VP8_UNIFORM_PROB)
    if decoder.useSkipProb
    {
        decoder.skipProb = cast(u8, decoder.firstPart.readUint(VP8_UNIFORM_PROB, 8))
    }
}

func vp8CheckPartitions(decoder: *const Vp8Decoder) fail
{
    if decoder.firstPart.unexpectedEnd
    {
        fail InvalidFormatError{"VP8 data ends inside the control partition"}
    }

    for index in decoder.otherPartCount
    {
        if decoder.otherParts[index].unexpectedEnd
        {
            fail InvalidFormatError{"VP8 data ends inside a coefficient partition"}
        }
    }
}

impl Vp8Planes
{
    // Makes room for `rows` rows of `width` macroblocks.
    mtd allocate(width, rows: s32)
        where ends me
    {
        .yStride = width * 16
        .cStride = width * 8
        .y.resize(cast(u64, .yStride) * cast(u64, rows) * 16)
        .cb.resize(cast(u64, .cStride) * cast(u64, rows) * 8)
        .cr.resize(cast(u64, .cStride) * cast(u64, rows) * 8)
        .upMb.resize(width)
        .perMbFilterParams.resize(cast(u64, width) * cast(u64, rows))
    }
}
