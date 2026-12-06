//! Format: VP9 intra picture uncompressed decode header and tile layout.
//! Role: Separates the compressed header and tile partitions and reads the key-picture coding state.
//
#global namespace Vp9
#global internal

using Core, Core.Errors

struct LoopFilter
{
    level:        u8
    sharpness:    u8
    deltaEnabled: bool
    refDeltas:    [4] s8 = [1, 0, -1, -1]
    modeDeltas:   [2] s8
}

struct Quantization
{
    baseIndex: u8
    yDcDelta:  s8
    uvDcDelta: s8
    uvAcDelta: s8
    lossless:  bool
}

struct SegmentFeature
{
    enabled: bool
    value:   s16
}

struct Segmentation
{
    enabled:        bool
    updateMap:      bool
    temporalUpdate: bool
    updateData:     bool
    absolute:       bool
    treeProbs:      [7] u8 = [255, 255, 255, 255, 255, 255, 255]
    predProbs:      [3] u8 = [255, 255, 255]
    features:       [8, 4] SegmentFeature     // Segment by quantizer, filter, reference and skip.
}

struct KeyFrameLayout
{
    header:              ParsedFrameHeader
    refreshFrameContext: bool
    frameParallel:       bool
    frameContextIndex:   u8
    loopFilter:          LoopFilter
    quantization:        Quantization
    segmentation:        Segmentation
    tileColumns:         u32
    tileRows:            u32
    compressedOffset:    u64
    compressedSize:      u64
}

impl KeyFrameLayout
{
    mtd const tileCursor()->TileCursor => TileCursor{offset: .compressedOffset + .compressedSize,
                                                     remaining: .tileColumns * .tileRows}
}

private func readSigned(bits: *BitReader, width: u32)->s16 fail
{
    let value = cast(s16, try bits.read(width))
    return try bits.read(1) ? -value : value
}

private func readLoopFilter(bits: *BitReader)->LoopFilter fail
{
    var result: LoopFilter
    result.level        = cast(u8, try bits.read(6))
    result.sharpness    = cast(u8, try bits.read(3))
    result.deltaEnabled = try bits.read(1) != 0
    if result.deltaEnabled and try bits.read(1)
    {
        for index in result.refDeltas.count
        {
            if try bits.read(1)
            {
                result.refDeltas[index] = cast(s8, try readSigned(bits, 6))
            }
        }

        for index in result.modeDeltas.count
        {
            if try bits.read(1)
            {
                result.modeDeltas[index] = cast(s8, try readSigned(bits, 6))
            }
        }
    }

    return result
}

private func readQuantization(bits: *BitReader)->Quantization fail
{
    func readDelta(bits: *BitReader)->s8 fail
    {
        return try bits.read(1) ? cast(s8, try readSigned(bits, 4)) : 0_s8
    }

    var result: Quantization
    result.baseIndex = cast(u8, try bits.read(8))
    result.yDcDelta  = try readDelta(bits)
    result.uvDcDelta = try readDelta(bits)
    result.uvAcDelta = try readDelta(bits)
    result.lossless  = not result.baseIndex and not result.yDcDelta and not result.uvDcDelta and not result.uvAcDelta
    return result
}

private func readSegmentation(bits: *BitReader)->Segmentation fail
{
    var result: Segmentation
    result.enabled = try bits.read(1) != 0
    if not result.enabled
    {
        return result
    }

    result.updateMap = try bits.read(1) != 0
    if result.updateMap
    {
        for index in result.treeProbs.count
        {
            if try bits.read(1)
            {
                result.treeProbs[index] = cast(u8, try bits.read(8))
            }
        }

        result.temporalUpdate = try bits.read(1) != 0
        if result.temporalUpdate
        {
            for index in result.predProbs.count
            {
                if try bits.read(1)
                {
                    result.predProbs[index] = cast(u8, try bits.read(8))
                }
            }
        }
    }

    result.updateData = try bits.read(1) != 0
    if not result.updateData
    {
        return result
    }

    result.absolute = try bits.read(1) != 0
    const Widths = [8_u32, 6, 2, 0]
    for segment in 8_u64
    {
        for width, feature in Widths
        {
            if try bits.read(1)
            {
                let value = feature < 2 ? (try readSigned(bits, width)) : cast(s16, try bits.read(width))
                result.features[segment, feature] = SegmentFeature{true, value}
            }
        }
    }

    return result
}

func parseKeyFrameLayout(bytes: [..] const u8)->KeyFrameLayout fail
{
    var bits   = BitReader{bytes: bytes}
    let header = try readFrameHeader(ref bits)
    if header.kind != .Key
    {
        fail UnsupportedFormatError{"VP9 key picture layout needs a key picture"}
    }

    return try readIntraFrameLayout(ref bits, ref header)
}

func readIntraFrameLayout(bits: *BitReader, header: *const ParsedFrameHeader)->KeyFrameLayout fail
{
    Swag.assert(header.kind == .Key or header.kind == .IntraOnly)
    return try readFrameTileLayout(bits, header, header.width)
}

func readInterFrameLayout(bits: *BitReader, header: *const ParsedFrameHeader, width: u32)->{tiles: KeyFrameLayout, highPrecisionMotion: bool, switchableInterpolation: bool} fail
{
    Swag.assert(header.kind == .Inter)
    let highPrecisionMotion     = try bits.read(1) != 0
    let switchableInterpolation = try bits.read(1) != 0
    if not switchableInterpolation
    {
        discard try bits.read(2)
    }

    return {tiles: (try readFrameTileLayout(bits, header, width)), highPrecisionMotion: highPrecisionMotion, switchableInterpolation: switchableInterpolation}
}

private func readFrameTileLayout(bits: *BitReader, header: *const ParsedFrameHeader, width: u32)->KeyFrameLayout fail
{
    var layout: KeyFrameLayout
    layout.header = deref header
    if not layout.header.errorResilient
    {
        layout.refreshFrameContext = try bits.read(1) != 0
        layout.frameParallel       = try bits.read(1) != 0
    }
    else
    {
        layout.frameParallel = true
    }

    layout.frameContextIndex = cast(u8, try bits.read(2))
    layout.loopFilter        = try readLoopFilter(bits)
    layout.quantization      = try readQuantization(bits)
    layout.segmentation      = try readSegmentation(bits)

    // VP9 tiles are at most 64 superblocks wide and, except at the right edge, at least four.
    let superblockColumns = (width + 63) / 64
    var columns = 1_u32
    while superblockColumns > columns * 64
    {
        columns *= 2
    }

    while superblockColumns / (columns * 2) >= 4 and try bits.read(1)
    {
        columns *= 2
    }

    if columns > 64
    {
        fail InvalidFormatError{"VP9 key picture exceeds 64 tile columns"}
    }

    layout.tileColumns    = columns
    layout.tileRows       = (try bits.read(1)) ? 2_u32 << (try bits.read(1)) : 1_u32
    layout.compressedSize = try bits.read(16)
    let padBits = cast(u32, (8 - (bits.position & 7)) & 7)
    if try bits.read(padBits)
    {
        fail InvalidFormatError{"VP9 key picture header padding needs zero bits"}
    }

    layout.compressedOffset = bits.position / 8
    if not layout.compressedSize or layout.compressedSize >= bits.bytes.count - layout.compressedOffset
    {
        fail InvalidFormatError{"VP9 key picture needs a compressed header followed by tile data"}
    }

    return layout
}
