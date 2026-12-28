//! Format: JPEG.
//! Supported: One-quarter and one-eighth linear scale for interleaved sequential previews.
//! Role: Reduces complete DCT blocks directly to preview samples.

#global namespace Jpg

using Swag, Core, Core.Errors, Core.Math

private const ReducedWeightBits = 13_u32

// A quarter-size output sample is the average of a 4x4 cell. Averaging the
// cosine basis leaves frequency zero and the odd frequencies. Opposite cells
// share the DC term and negate the odd basis, so four projections suffice.
#[Swag.Inline]
private func reducedPair(source: [*] s16, destination: [*] u8)
{
    using Math.Simd
    const Axis   = cast(S16x8, [0_s16, 928, 0, -326, 0, 218, 0, -185])
    const Cross1 = cast(S16x8, [0_s16, 841, 0, -295, 0, 197, 0, -167])
    const Cross3 = cast(S16x8, [0_s16, -295, 0, 104, 0, -69, 0, 59])
    const Cross5 = cast(S16x8, [0_s16, 197, 0, -69, 0, 46, 0, -39])
    const Cross7 = cast(S16x8, [0_s16, -167, 0, 59, 0, -39, 0, 33])
    let dc = cast(s32, source[0]) << 10
    let x  = cast(s32, source[8]) * 928 - cast(s32, source[24]) * 326 +
             cast(s32, source[40]) * 218 - cast(s32, source[56]) * 185
    let y  = sum(mulAddPairs(load(source), Axis))
    let xy = sum(mulAddPairs(load(source + 8), Cross1) +
                 mulAddPairs(load(source + 24), Cross3) +
                 mulAddPairs(load(source + 40), Cross5) +
                 mulAddPairs(load(source + 56), Cross7))

    destination[0] = clamp(descale(dc + x + y + xy, ReducedWeightBits) + 128)
    destination[1] = clamp(descale(dc - x + y - xy, ReducedWeightBits) + 128)
    destination[2] = clamp(descale(dc + x - y - xy, ReducedWeightBits) + 128)
    destination[3] = clamp(descale(dc - x - y + xy, ReducedWeightBits) + 128)
}

// A block at one-eighth scale is just its average. At one-quarter scale DC-only
// blocks still need only that average; the other blocks have four samples.
internal func reducedBlock!{Factor: u32}(source: [*] s16, destination: [*] u8, hasAc: bool)
{
    #static if Factor == 8
    {
        destination[0] = clamp(descale(cast(s32, source[0]), 3) + 128)
    }
    else
    {
        if hasAc
        {
            reducedPair(source, destination)
        }
        else
        {
            let average = clamp(descale(cast(s32, source[0]), 3) + 128)
            Math.Simd.storeLow4(destination, Math.Simd.splat(average))
        }
    }
}

#[Swag.Inline]
private func joinLowFour(left, right: Math.Simd.U8x16)->Math.Simd.U8x16
{
    using Math.Simd
    return cast #bit(U8x16, interleaveLow(cast #bit(U32x4, left), cast #bit(U32x4, right)))
}

// Every lane comes from a compact decoded block in the same or following MCU.
// Chroma indices repeat because two adjacent luma samples share each value.
#[Swag.Inline]
private func writeReduced422Group!{Factor: u32}(source: [*] u8, row: s32, destination: [*] u8)
{
    using Math.Simd
    var y, cb, cr: U8x16
    #static if Factor == 4
    {
        const Luma = cast(U8x16, [0_u8, 1, 4, 5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        const Blue = cast(U8x16, [8_u8, 8, 9, 9, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        const Red  = cast(U8x16, [12_u8, 12, 13, 13, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        let left  = load(source + row * 2)
        let right = load(source + row * 2 + 16)
        y  = joinLowFour(shuffle(left, Luma), shuffle(right, Luma))
        cb = joinLowFour(shuffle(left, Blue), shuffle(right, Blue))
        cr = joinLowFour(shuffle(left, Red), shuffle(right, Red))
    }
    else
    {
        const Luma = cast(U8x16, [0_u8, 1, 4, 5, 8, 9, 12, 13, 0, 0, 0, 0, 0, 0, 0, 0])
        const Blue = cast(U8x16, [2_u8, 2, 6, 6, 10, 10, 14, 14, 0, 0, 0, 0, 0, 0, 0, 0])
        const Red  = cast(U8x16, [3_u8, 3, 7, 7, 11, 11, 15, 15, 0, 0, 0, 0, 0, 0, 0, 0])
        let lanes = load(source)
        y  = shuffle(lanes, Luma)
        cb = shuffle(lanes, Blue)
        cr = shuffle(lanes, Red)
    }

    storeColorSamples!{false}(destination, y, chromaBias8Samples(cb, cr))
}

private func writeReduced422Row!{Factor: u32}(samples, output: [*] u8, row, width: s32)
{
    // Eight output pixels cover four blocks per MCU and at most four MCUs.
    const SourceBytesPerGroup = 128 / Factor
    var source      = samples
    var destination = output
    for _ in width / 8
    {
        writeReduced422Group!{Factor}(source, row, destination)
        source      += SourceBytesPerGroup
        destination += 24
    }

    let tail = width % 8
    if tail
    {
        var last: [24] u8
        writeReduced422Group!{Factor}(source, row, last)
        Memory.copy(destination, last, cast(u64, tail) * 3)
    }
}

impl Decoder
{
    mtd decodeReducedPixels!{Factor: u32}(image: *Image) fail
        where ends .metadata
    {
        const Side       = cast(s32, 8 / Factor)
        const BlockBytes = Side * Side
        let horizontal = .maxMcuSizeX / 8
        let vertical   = .maxMcuSizeY / 8
        let mcuWidth   = horizontal * Side
        let mcuHeight  = vertical * Side
        let mcuBytes   = .maxBlocksPerMcu * BlockBytes
        let packed422  = .scanType == YH2V1 and .maxMcuSizeY == 8

        // Sample coordinates within one MCU stay the same between MCUs and rows.
        var rowOffsets, columnOffsets: [8][3] s32
        var blockBase = 0
        for component in .compsInFrame
        {
            let samplingH = .compsInFrame == 1 ? 1 : .compSampH[component]
            let samplingV = .compsInFrame == 1 ? 1 : .compSampV[component]
            for row in mcuHeight
            {
                let y = row * samplingV / vertical
                rowOffsets[row][component] = (blockBase + (y / Side) * samplingH) * BlockBytes + (y % Side) * Side
            }

            for column in mcuWidth
            {
                let x = column * samplingH / horizontal
                columnOffsets[column][component] = (x / Side) * BlockBytes + x % Side
            }

            blockBase += samplingH * samplingV
        }

        var y = 0
        for _ in .maxMcusPerCol
        {
            try .decodeNextRow!{Factor}()
            let rows = Math.min(image.height - y, mcuHeight)
            for row in rows
            {
                var out = image.pixels.storage() + cast(u64, image.height - 1 - y) * cast(u64, image.rowStride)
                if packed422
                {
                    writeReduced422Row!{Factor}(.safeSampleBuf(), out, cast(s32, row), image.width)
                    y += 1
                    continue
                }

                var mcu   = .safeSampleBuf()
                let base0 = rowOffsets[row][0]
                let base1 = rowOffsets[row][1]
                let base2 = rowOffsets[row][2]
                for index in .maxMcusPerRow
                {
                    let columns = Math.min(image.width - index * mcuWidth, mcuWidth)
                    for column in columns
                    {
                        let sample = mcu[base0 + columnOffsets[column][0]]
                        if .compsInFrame == 1
                        {
                            out[0] = sample
                            if image.pixelFormat == .BGR8
                            {
                                out[1] = sample
                                out[2] = sample
                            }
                        }
                        else if .scanType == RGBH1V1 or .scanType == RgbGeneric
                        {
                            out[0] = mcu[base2 + columnOffsets[column][2]]
                            out[1] = mcu[base1 + columnOffsets[column][1]]
                            out[2] = sample
                        }
                        else
                        {
                            let cb   = cast(s32, mcu[base1 + columnOffsets[column][1]]) - 128
                            let cr   = cast(s32, mcu[base2 + columnOffsets[column][2]]) - 128
                            let luma = cast(s32, sample)
                            out[0] = clamp(luma + descale(cb * (2 * FixCbToB), 16))
                            out[1] = clamp(luma + descale(cb * FixCbToG + cr * FixCrToG, 15))
                            out[2] = clamp(luma + descale(cr * (2 * FixCrToR), 16))
                        }

                        out += image.bytesPerPixel
                    }

                    mcu += mcuBytes
                }

                y += 1
            }
        }

        try .findEoi()
    }
}

// Decodes an approximate whole-image JPEG preview at one-quarter or one-eighth linear scale.
//
// The output dimensions are the encoded dimensions rounded up after division by `factor`.
// This filtered preview is not pixel-equivalent to full decoding followed by a resize, and it
// does not implement [[Pixel.ImageReader.readRegion]]'s centre-point sampling contract. Fails
// when `factor` is not 4 or 8, the JPEG uses an unsupported scan layout, or the input is invalid.
// Pixel allocation follows `options.decodePixels`; image geometry and encoded-byte limits are
// checked before decoding.
public func decodePreview(bytes: [..] const u8, factor: u32, options: DecodeOptions = {})->Image fail
{
    if factor != 4 and factor != 8
    {
        fail InvalidFormatError{"JPEG preview factor must be 4 or 8"}
    }

    var result: Image
    if not try decodeReduced(ref result, bytes, factor, options.withoutDisplayColors())
    {
        fail UnsupportedFormatError{"JPEG scan layout does not support reduced previews"}
    }

    options.finishColors(ref result)
    return result
}

// Decode a JPEG preview at one-quarter or one-eighth linear scale. Returns false
// for other scales or unsupported scan layouts. On failure or when returning false,
// the caller retains its target image. Geometry and storage limits apply to the
// reduced result. The input is validated through the end marker when decoding pixels.
internal func decodeReduced(target: *Image, bytes: [..] const u8, factor: u32, options: DecodeOptions)->bool fail
{
    if factor != 4 and factor != 8
    {
        return false
    }

    if bytes.count > cast(u64, S32.Max) or (options.maxInputBytes and bytes.count > options.maxInputBytes)
    {
        fail UnsupportedFormatError{"image exceeds the encoded byte limit"}
    }

    var decoder: Decoder
    try decoder.init(bytes, options)
    if decoder.progressiveFlag or decoder.losslessFlag or decoder.compsInFrame == 4
    {
        return false
    }

    let format = options.keepJpegGrayscale and decoder.compsInFrame == 1 ? PixelFormat.Gray8 : PixelFormat.BGR8
    let scale  = cast(s32, factor)
    let width  = (decoder.imageSizeX + scale - 1) / scale
    let height = (decoder.imageSizeY + scale - 1) / scale
    try options.checkImage(width, height, format)
    try decoder.start()
    if decoder.progressiveFlag
    {
        return false
    }

    for component in decoder.compsInScan where decoder.compList[component] != component
    {
        return false
    }

    var result: Image
    result.init(width, height, format)
    if options.decodePixels
    {
        result.allocPixels()
        switch factor
        {
        case 4: try decoder.decodeReducedPixels!{4}(ref result)
        case 8: try decoder.decodeReducedPixels!{8}(ref result)
        }
    }

    result.metadata = #move decoder.metadata
    deref target    = #move result
    return true
}

internal impl IImagePreviewDecoder for Decoder
{
    mtd impl decodePreview(target: *Image, buffer: [..] const u8, index: u32, sourceWidth, sourceHeight, maximumSide: s32, options: DecodeOptions)->bool fail
    {
        if index != 0
        {
            return false
        }

        let sourceSide  = Math.max(sourceWidth, sourceHeight)
        let quarterSide = (sourceSide - 1) / 4 + 1
        if quarterSide < maximumSide
        {
            return false
        }

        let eighthSide = (sourceSide - 1) / 8 + 1
        let factor     = eighthSide >= maximumSide ? 8_u32 : 4_u32
        return try decodeReduced(target, buffer, factor, options)
    }
}
