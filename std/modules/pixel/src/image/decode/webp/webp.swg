//! Format: WebP image decoder component.
//! Supported: RIFF WebP containing lossy VP8 or lossless VP8L images and animations, including alpha chunks.
//! Supported: Native quarter and eighth previews for still lossy VP8 images.
//! Not supported: Unsupported alpha preprocessing or compression methods.
//! Role: This file owns RIFF chunk parsing, alpha integration, and top-level decoding.
//
#global namespace Webp
#global #[Swag.StrictSafety]

using Core, Core.Errors, Core.Math.Simd

const WEBP_FOURCC_RIFF = 0x46464952_u32
const WEBP_FOURCC_WEBP = 0x50424557_u32
const WEBP_FOURCC_VP8  = 0x20385056_u32
const WEBP_FOURCC_VP8L = 0x4C385056_u32
const WEBP_FOURCC_VP8X = 0x58385056_u32
const WEBP_FOURCC_ALPH = 0x48504C41_u32
const WEBP_FOURCC_ANIM = 0x4D494E41_u32
const WEBP_FOURCC_ANMF = 0x464D4E41_u32

const WEBP_FEATURE_ANIMATION = 0x02_u8
const WEBP_FEATURE_ALPHA     = 0x10_u8
const WEBP_RESERVED_FEATURES = 0xC1_u8

const WEBP_YUV_FIX = 6

func vp8MultiplyHigh(value, coefficient: s32)->s32 => (value * coefficient) >> 8

func vp8YuvToR(y, v: s32)->s32 => vp8Clip((vp8MultiplyHigh(y, 19077) + vp8MultiplyHigh(v, 26149) - 14234) >> WEBP_YUV_FIX, 0, 255)

func vp8YuvToG(y, u, v: s32)->s32 => vp8Clip((vp8MultiplyHigh(y, 19077) - vp8MultiplyHigh(u, 6419) - vp8MultiplyHigh(v, 13320) + 8708) >> WEBP_YUV_FIX, 0, 255)

func vp8YuvToB(y, u: s32)->s32 => vp8Clip((vp8MultiplyHigh(y, 19077) + vp8MultiplyHigh(u, 33050) - 17685) >> WEBP_YUV_FIX, 0, 255)

struct Chunk
{
    kind: u32     // Zero without a chunk.
    data: [..] const u8 = []
}

struct Container
{
    image:             Chunk
    alpha:             Chunk
    canvasWidth:       s32
    canvasHeight:      s32
    hasExtendedHeader: bool
    expectsAlpha:      bool
    animated:          bool
    loopCount:         u32
    background:        Color
    frames:            Array!{Frame}
    metadata:          Array!{ImageMetadata}
}

struct Frame
{
    image: Chunk
    alpha: Chunk
    info:  ImageFrameInfo
}

// Retains RIFF chunks borrowed from an image reader's owned input.
internal struct Decoder
{
    container: Container
}

func readU24(data: [..] const u8, offset: u64 = 0)->u32
    where never writes
{
    let bytes = data[offset until offset + 3]
    return bytes[0] | (cast(u32, bytes[1]) << 8) | (cast(u32, bytes[2]) << 16)
}

func parseContainer(buffer: [..] const u8, options: DecodeOptions = {})->Container fail
{
    if buffer.count < 12
    {
        fail InvalidFormatError{"WebP data ends before the RIFF header"}
    }

    if Math.readLittleEndian!{u32}(buffer, 0) != WEBP_FOURCC_RIFF or
       Math.readLittleEndian!{u32}(buffer, 8) != WEBP_FOURCC_WEBP
    {
        fail InvalidFormatError{"WebP data does not contain a RIFF WEBP header"}
    }

    let riffSize = cast(u64, Math.readLittleEndian!{u32}(buffer, 4))
    if riffSize < 4
    {
        fail InvalidFormatError{"WebP RIFF size does not include the WEBP form type"}
    }

    if riffSize + 8 > buffer.count
    {
        fail InvalidFormatError{"WebP data ends before the declared RIFF size"}
    }

    var result: #returntype
    var seenAnimation = false
    let riff          = buffer[0 until riffSize + 8]
    var cursor        = 12_u64
    while cursor < riff.count
    {
        if cursor + 8 > riff.count
        {
            fail InvalidFormatError{"WebP data ends inside a chunk header"}
        }

        let kind       = Math.readLittleEndian!{u32}(riff, cursor)
        let chunkSize  = cast(u64, Math.readLittleEndian!{u32}(riff, cursor + 4))
        let paddedSize = chunkSize + (chunkSize & 1)
        if paddedSize > riff.count - cursor - 8
        {
            fail InvalidFormatError{"WebP data ends before the declared chunk size"}
        }

        let chunkData = riff[cursor + 8 until cursor + 8 + chunkSize]
        switch kind
        {
        case 0x46495845, 0x20504D58, 0x50434349:
            if options.decodeMetadata
            {
                var metadata: ImageMetadata
                metadata.tag       = kind == 0x46495845 ? "Exif" : (kind == 0x20504D58 ? "XMP" : "ICC")
                metadata.signature = kind == 0x46495845 ? 1 : 0
                metadata.value     = cast(string, chunkData)
                result.metadata.add(#move metadata)
            }

        case WEBP_FOURCC_VP8X:
            if result.hasExtendedHeader
            {
                fail InvalidFormatError{"WebP data contains more than one VP8X chunk"}
            }

            if cursor != 12
            {
                fail InvalidFormatError{"WebP VP8X chunk is not the first chunk"}
            }

            if chunkSize != 10
            {
                fail InvalidFormatError{"WebP VP8X chunk size is not 10 bytes"}
            }

            if chunkData[0] & WEBP_RESERVED_FEATURES or chunkData[1] or chunkData[2] or chunkData[3]
            {
                fail InvalidFormatError{"WebP VP8X chunk sets reserved bits"}
            }

            result.animated = (chunkData[0] & WEBP_FEATURE_ANIMATION) != 0

            result.hasExtendedHeader = true
            result.expectsAlpha      = (chunkData[0] & WEBP_FEATURE_ALPHA) != 0
            result.canvasWidth       = cast(s32, readU24(chunkData, 4)) + 1
            result.canvasHeight      = cast(s32, readU24(chunkData, 7)) + 1
            if cast(u64, result.canvasWidth) * cast(u64, result.canvasHeight) > 0x1FFFFFFF
            {
                fail UnsupportedFormatError{"WebP canvas needs more than 2 GiB of decoded pixel memory"}
            }

            try options.checkImage(result.canvasWidth, result.canvasHeight, .RGBA8)

        case WEBP_FOURCC_ALPH:
            if not result.hasExtendedHeader or not result.expectsAlpha
            {
                fail InvalidFormatError{"WebP ALPH chunk is not declared by VP8X"}
            }

            if result.alpha.kind
            {
                fail InvalidFormatError{"WebP data contains more than one ALPH chunk"}
            }

            if result.image.kind
            {
                fail InvalidFormatError{"WebP ALPH chunk appears after the image data"}
            }

            result.alpha = {kind: kind, data: chunkData}

        case WEBP_FOURCC_VP8, WEBP_FOURCC_VP8L:
            if result.image.kind
            {
                fail InvalidFormatError{"WebP data contains more than one image chunk"}
            }

            if kind == WEBP_FOURCC_VP8L and result.alpha.kind
            {
                fail InvalidFormatError{"WebP lossless image also contains a separate ALPH chunk"}
            }

            result.image = {kind: kind, data: chunkData}

        case WEBP_FOURCC_ANIM:
            if not result.animated or seenAnimation or chunkSize != 6 or result.frames.count
            {
                fail InvalidFormatError{"WebP animation header is invalid or misplaced"}
            }

            seenAnimation     = true
            result.background = {r: chunkData[2], g: chunkData[1], b: chunkData[0], a: chunkData[3]}
            result.loopCount  = chunkData[4] | (cast(u32, chunkData[5]) << 8)

        case WEBP_FOURCC_ANMF:
            if not seenAnimation or chunkSize < 16
            {
                fail InvalidFormatError{"WebP animation frame has no valid animation header"}
            }

            if chunkData[15] & 0xFC
            {
                fail InvalidFormatError{"WebP animation frame sets reserved flag bits"}
            }

            try options.checkFrameCount(result.frames.count + 1)
            var frame: Frame
            frame.info = {kind: .Animation, x: cast(s32, readU24(chunkData)) * 2, y: cast(s32, readU24(chunkData, 3)) * 2, width: cast(s32, readU24(chunkData, 6)) + 1, height: cast(s32, readU24(chunkData, 9)) + 1, durationSeconds: cast(f64, readU24(chunkData, 12)) / 1000, disposal: (chunkData[15] & 1) ? .Background : .Keep, blend: (chunkData[15] & 2) ? .Replace : .Over}
            if frame.info.x > result.canvasWidth - frame.info.width or frame.info.y > result.canvasHeight - frame.info.height
            {
                fail InvalidFormatError{"WebP animation frame lies outside its canvas"}
            }

            var nested = chunkData[16 to]
            while nested.count
            {
                if nested.count < 8
                {
                    fail InvalidFormatError{"WebP animation ends inside a frame chunk header"}
                }

                let frameKind = Math.readLittleEndian!{u32}(nested, 0)
                let frameSize = cast(u64, Math.readLittleEndian!{u32}(nested, 4))
                let padded    = frameSize + (frameSize & 1)
                if padded > nested.count - 8
                {
                    fail InvalidFormatError{"WebP animation frame chunk is truncated"}
                }

                let payload = nested[8 until 8 + frameSize]
                switch frameKind
                {
                case WEBP_FOURCC_ALPH:
                    if frame.alpha.kind or frame.image.kind
                    {
                        fail InvalidFormatError{"WebP animation alpha chunk is duplicated or misplaced"}
                    }

                    frame.alpha = Chunk{frameKind, payload}

                case WEBP_FOURCC_VP8, WEBP_FOURCC_VP8L:
                    if frame.image.kind or (frameKind == WEBP_FOURCC_VP8L and frame.alpha.kind)
                    {
                        fail InvalidFormatError{"WebP animation frame has conflicting image chunks"}
                    }

                    frame.image = Chunk{frameKind, payload}
                }

                nested = nested[8 + padded to]
            }

            if not frame.image.kind
            {
                fail InvalidFormatError{"WebP animation frame has no image chunk"}
            }

            result.frames.add(#move frame)
        }

        cursor += 8 + paddedSize
    }

    if cursor != riff.count
    {
        fail InvalidFormatError{"WebP chunks do not end at the declared RIFF size"}
    }

    if result.animated
    {
        if not seenAnimation or not result.frames.count or result.image.kind or result.alpha.kind
        {
            fail InvalidFormatError{"WebP animation has missing or conflicting chunks"}
        }

        return result
    }

    if not result.image.kind
    {
        fail InvalidFormatError{"WebP data does not contain a VP8 or VP8L image chunk"}
    }

    if result.expectsAlpha and result.image.kind == WEBP_FOURCC_VP8 and not result.alpha.kind
    {
        fail InvalidFormatError{"WebP VP8X chunk declares alpha but no ALPH chunk is present"}
    }

    return result
}

func decodeLossless(container: Container, options: DecodeOptions)->Image fail
    where waits
{
    var reader:        LosslessBitReader
    var width, height: s32
    try losslessDecodeHeader(ref reader, container.image.data, ref width, ref height)

    if container.hasExtendedHeader and (width != container.canvasWidth or height != container.canvasHeight)
    {
        fail InvalidFormatError{"WebP VP8L dimensions differ from the VP8X canvas"}
    }

    var result: #returntype
    result.init(width, height, .RGBA8)
    try options.checkImage(width, height, .RGBA8)
    if not options.decodePixels
    {
        return result
    }

    var pixels: Array!{u8}
    try losslessDecodeStream(ref reader, ref pixels, width, height, bottomUp: true)
    swap(ref result.pixels, ref pixels)
    return #move result
}

// Within a row, each residual is added to the previously restored alpha sample.
private func vp8UndoHorizontalAlpha(row: [..] u8)
{
    using Math.Simd

    let zero = splat(0_u8)
    var x    = 1_u64
    while row.count - x >= 16
    {
        let block  = row[x - 1 until x + 16]
        let values = Slice.loadAt!{U8x16}(block, 1)
        let pairs  = values + align(zero, values, 15)
        let quads  = pairs + align(zero, pairs, 14)
        let octets = quads + align(zero, quads, 12)
        Slice.storeAt(block, 1, octets + align(zero, octets, 8) + splat(block[0]))
        x += 16
    }

    for i in x until row.count
    {
        row[i] += #wrap row[i - 1]
    }
}

// Restores the alpha samples of rows that `filter` coded as differences.
private func vp8UndoAlphaFilter(data: [..] u8, width: u64, filter: u8)
{
    using Math.Simd

    vp8UndoHorizontalAlpha(data[0 until width])
    if filter == 1
    {
        var start = width
        while start < data.count
        {
            let row = data[start until start + width]
            row[0] += #wrap data[start - width]
            vp8UndoHorizontalAlpha(row)
            start += width
        }
    }
    else if filter == 2
    {
        var i = width

        // All sixteen source samples precede the destination when the stride is at least sixteen.
        if width >= 16
        {
            while data.count - i >= 16
            {
                let block = data[i - width until i + 16]
                Slice.storeAt(block, width, Slice.loadAt!{U8x16}(block, width) + Slice.loadAt!{U8x16}(block, 0))
                i += 16
            }
        }

        for j in i until data.count
        {
            data[j] += #wrap data[j - width]
        }
    }
    else
    {
        var start = width
        while start < data.count
        {
            let above = data[start - width until start]
            let row   = data[start until start + width]
            row[0] += #wrap above[0]
            var left    = cast(s32, row[0])
            var topLeft = cast(s32, above[0])
            for x in 1 until width
            {
                let top        = cast(s32, above[x])
                let prediction = vp8Clip(left + top - topLeft, 0, 255)
                let sample     = losslessWrap8(row[x] + prediction)
                row[x]  = sample
                left    = sample
                topLeft = top
            }

            start += width
        }
    }
}

// Decodes the alpha chunk `source`. Returns a view into it or into the caller-owned storage `alpha`.
func vp8DecodeAlpha(source: [..] const u8, width, height: s32, alpha: *Array!{u8})->[..] const u8 fail
    where ends alpha
    where result from source or alpha
    where waits
{
    using Math.Simd

    if not source.count
    {
        fail InvalidFormatError{"WebP ALPH chunk does not contain a control byte"}
    }

    let control = source[0]
    if control & 0xC0
    {
        fail InvalidFormatError{"WebP ALPH chunk sets reserved bits"}
    }

    if ((control >> 4) & 3) > 1
    {
        fail UnsupportedFormatError{"WebP ALPH chunk uses an unsupported preprocessing method"}
    }

    let pixelCount = cast(u64, width) * cast(u64, height)
    let filter     = (control >> 2) & 3
    switch control & 3
    {
    case 0:
        if source.count - 1 != pixelCount
        {
            fail InvalidFormatError{"WebP uncompressed ALPH byte count differs from the canvas dimensions"}
        }

        if filter == 0
        {
            return source[1 to]
        }

        alpha.clear()
        alpha.add(source[1 to])

    case 1:
        let widthMinusOne  = cast(u32, width) - 1
        let heightMinusOne = cast(u32, height) - 1
        if widthMinusOne > 0x3FFF or heightMinusOne > 0x3FFF
        {
            fail InvalidFormatError{"WebP compressed ALPH dimensions exceed the VP8L header range"}
        }

        // The ALPH payload is a VP8L stream without the five-byte still-image header.
        var reader = LosslessBitReader{source: source[1 to]}
        var rgba: Array!{u8}
        try losslessDecodeStream(ref reader, ref rgba, width, height)
        #[Swag.Trusted("The two loops below write each value")]
        {
            alpha.resizeUninitialized(pixelCount)
        }

        const GreenBytes = cast(U8x16, [1_u8, 5, 9, 13, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80])
        let alphaData = alpha.toSlice()
        let rgbaData  = rgba.toSlice()
        var i: u64
        while pixelCount - i >= 4
        {
            let green = shuffle(Slice.loadAt!{U8x16}(rgbaData, i * 4), GreenBytes)
            Slice.storeAt(alphaData, i, cast #bit(U32x4, green)[0])
            i += 4
        }

        for j in i until pixelCount
        {
            alphaData[j] = rgbaData[4 * j + 1]
        }

    default:
        fail UnsupportedFormatError{"WebP ALPH chunk uses an unsupported compression method"}
    }

    if filter
    {
        vp8UndoAlphaFilter(alpha.toSlice(), cast(u64, width), filter)
    }

    return alpha.toSlice()
}

#[Swag.Inline]
private func vp8WritePixel(target: [..] u8, y, cb, cr, alpha: u8)
{
    target[0] = cast(u8, vp8YuvToR(y, cr))
    target[1] = cast(u8, vp8YuvToG(y, cb, cr))
    target[2] = cast(u8, vp8YuvToB(y, cb))
    target[3] = alpha
}

private impl Vp8Decoder
{
    // Returns a luma row of the stored macroblock row `storageY`.
    #[Swag.Inline]
    mtd const lumaRow(storageY: s32, row: u64)->[..] const u8
    {
        let stride = cast(u64, .yStride)
        let start  = (cast(u64, storageY) * 16 + row) * stride
        return .y.toSlice()[start until start + stride]
    }

    // Returns the row of `plane` that the luma row `row` shares with its neighbor.
    #[Swag.Inline]
    mtd const chromaRow(plane: *const Array!{u8}, storageY: s32, row: u64)->[..] const u8
        where result from plane
    {
        let stride = cast(u64, .cStride)
        let start  = (cast(u64, storageY) * 8 + (row >> 1)) * stride
        return plane.toSlice()[start until start + stride]
    }
}

// Converts a macroblock row. The pixels are opaque without `alpha`.
func vp8WriteRgbaRow(decoder: *Vp8Decoder, alpha: [..] const u8, result: *Image, mbY, storageY: s32)
{
    using Math.Simd

    // Convert sixteen luma samples that share eight pairs of chroma samples.
    #[Swag.Inline]
    func convertBlock(destination: [..] u8, luma: U8x16, cb, cr: u64, alpha: U8x16)
    {
        let zero = splat(0_u8)
        let cb8  = cast #bit(U8x16, splat(cb))
        let cr8  = cast #bit(U8x16, splat(cr))

        // Shifting the samples left by eight lets the high product round exactly as (sample * coefficient) >> 8.
        let yLo   = cast #bit(S16x8, mulHigh(cast #bit(U16x8, interleaveLow(zero, luma)), splat(19077_u16)))
        let yHi   = cast #bit(S16x8, mulHigh(cast #bit(U16x8, interleaveHigh(zero, luma)), splat(19077_u16)))
        let cb16  = cast #bit(U16x8, interleaveLow(zero, cb8))
        let cr16  = cast #bit(U16x8, interleaveLow(zero, cr8))
        let rBias = mulHigh(cr16, splat(26149_u16)) - 14234_u16
        let gBias = 8708_u16 - mulHigh(cb16, splat(6419_u16)) - mulHigh(cr16, splat(13320_u16))
        let bBias = mulHigh(cb16, splat(33050_u16)) - 17685_u16

        let rLo = yLo + cast #bit(S16x8, interleaveLow(rBias, rBias))
        let rHi = yHi + cast #bit(S16x8, interleaveHigh(rBias, rBias))
        let gLo = yLo + cast #bit(S16x8, interleaveLow(gBias, gBias))
        let gHi = yHi + cast #bit(S16x8, interleaveHigh(gBias, gBias))

        // Blue can exceed s16's positive range. Saturation preserves its final clip to 255.
        let bLo   = addSaturating(yLo, cast #bit(S16x8, interleaveLow(bBias, bBias)))
        let bHi   = addSaturating(yHi, cast #bit(S16x8, interleaveHigh(bBias, bBias)))
        let red   = packUnsigned(rLo >> WEBP_YUV_FIX, rHi >> WEBP_YUV_FIX)
        let green = packUnsigned(gLo >> WEBP_YUV_FIX, gHi >> WEBP_YUV_FIX)
        let blue  = packUnsigned(bLo >> WEBP_YUV_FIX, bHi >> WEBP_YUV_FIX)

        let rgLo = cast #bit(U16x8, interleaveLow(red, green))
        let rgHi = cast #bit(U16x8, interleaveHigh(red, green))
        let baLo = cast #bit(U16x8, interleaveLow(blue, alpha))
        let baHi = cast #bit(U16x8, interleaveHigh(blue, alpha))
        Slice.storeAt(destination, 0, cast #bit(U8x16, interleaveLow(rgLo, baLo)))
        Slice.storeAt(destination, 16, cast #bit(U8x16, interleaveHigh(rgLo, baLo)))
        Slice.storeAt(destination, 32, cast #bit(U8x16, interleaveLow(rgHi, baHi)))
        Slice.storeAt(destination, 48, cast #bit(U8x16, interleaveHigh(rgHi, baHi)))
    }

    let width  = cast(u64, decoder.header.width)
    let height = cast(u64, decoder.header.height)
    let firstY = cast(u64, mbY) * 16
    for y in firstY until Math.min(firstY + 16, height)
    {
        let luma = decoder.lumaRow(storageY, y - firstY)
        let cb   = decoder.chromaRow(ref decoder.cb, storageY, y - firstY)
        let cr   = decoder.chromaRow(ref decoder.cr, storageY, y - firstY)

        // VP8 planes are top-down while Image stores row zero at the bottom.
        let start  = (height - y - 1) * width * 4
        let output = result.pixels.toSlice()[start until start + width * 4]
        let shown  = alpha.count ? alpha[y * width until (y + 1) * width] : alpha
        var x: u64
        while x + 16 <= width
        {
            let opacity = shown.count ? Slice.loadAt!{U8x16}(shown, x) : splat(0xFF_u8)
            convertBlock(output[x * 4 until x * 4 + 64], Slice.loadAt!{U8x16}(luma, x), Slice.loadAt!{u64}(cb, x >> 1), Slice.loadAt!{u64}(cr, x >> 1), opacity)
            x += 16
        }

        for column in x until width
        {
            vp8WritePixel(output[column * 4 until column * 4 + 4], luma[column], cb[column >> 1], cr[column >> 1], shown.count ? shown[column] : 0xFF)
        }
    }
}

func vp8WriteReducedRgbaRow(decoder: *Vp8Decoder, alpha: [..] const u8, result: *Image, mbY, storageY, factor: s32)
{
    let scale        = cast(u64, factor)
    let width        = cast(u64, decoder.header.width)
    let height       = cast(u64, decoder.header.height)
    let outputWidth  = (width - 1) / scale + 1
    let outputHeight = (height - 1) / scale + 1
    let firstY       = cast(u64, mbY) * 16

    for y in firstY until Math.min(firstY + 16, height)
    {
        let outputY = y / scale
        if y != Math.min(outputY * scale + scale / 2, height - 1)
        {
            continue
        }

        let luma  = decoder.lumaRow(storageY, y - firstY)
        let cb    = decoder.chromaRow(ref decoder.cb, storageY, y - firstY)
        let cr    = decoder.chromaRow(ref decoder.cr, storageY, y - firstY)
        let start = (outputHeight - outputY - 1) * outputWidth * 4
        let row   = result.pixels.toSlice()[start until start + outputWidth * 4]
        for outputX in outputWidth
        {
            let sourceX = Math.min(outputX * scale + scale / 2, width - 1)
            vp8WritePixel(row[outputX * 4 until outputX * 4 + 4], luma[sourceX], cb[sourceX >> 1], cr[sourceX >> 1], alpha.count ? alpha[y * width + sourceX] : 0xFF)
        }
    }
}

#static if #os == Swag.TargetOs.Linux
{
    private func vp8PreferOutputHugePages(image: *const Image)
    {
        const LargeOutput     = 16_u64 * 1024 * 1024
        const PreferHugePages = 14_s32     // Linux MADV_HUGEPAGE.
        let allocator = image.pixels.allocator
        let runtimeType: typeinfo = Swag.Allocator
        if image.byteCount < LargeOutput or not allocator or Swag.kindOf(allocator) != runtimeType
        {
            return
        }

        // Only advise complete pages owned by this output. The kernel can
        // still supply ordinary pages when it cannot honor the preference.
        #[Swag.Trusted("The pages lie whole inside the storage of the image, and the advice changes no byte of them")]
        {
            let mask    = cast(u64, Linux.getpagesize() - 1)
            let address = cast(u64, image.pixels.storage())
            let first   = (address + mask) & ~mask
            let end     = (address + image.byteCount) & ~mask
            discard Linux.madvise(cast(*void, first), end - first, PreferHugePages)
        }
    }
}

func decodeLossy(container: Container, options: DecodeOptions, previewFactor: u32 = 1)->Image fail
    where waits
{
    var decoder: Vp8Decoder
    try vp8DecodeFrameHeader(ref decoder, container.image.data)

    if container.hasExtendedHeader and
       (decoder.header.width != container.canvasWidth or decoder.header.height != container.canvasHeight)
    {
        fail InvalidFormatError{"WebP VP8 dimensions differ from the VP8X canvas"}
    }

    let factor = cast(s32, previewFactor)
    let width  = (decoder.header.width - 1) / factor + 1
    let height = (decoder.header.height - 1) / factor + 1
    var result: #returntype
    result.init(width, height, .RGBA8)
    try options.checkImage(result.width, result.height, .RGBA8)
    if not options.decodePixels
    {
        return result
    }

    try vp8ParseHeaders(ref decoder)
    var alphaPixels: Array!{u8}
    var alpha:       [..] const u8 = []
    if container.alpha.kind
    {
        alpha = try vp8DecodeAlpha(container.alpha.data, decoder.header.width, decoder.header.height, ref alphaPixels)
    }

    if options.yuvPlacement == .Gpu and factor == 1
    {
        try decodeVp8ColorsOnHardware(ref decoder, alpha, ref result)
        return #move result
    }

    result.allocPixels()

    #static if #os == Swag.TargetOs.Linux
    {
        vp8PreferOutputHugePages(ref result)
    }

    try vp8DecodeRows(ref decoder, alpha, ref result, factor)
    return #move result
}

private func decodeFrameImage(container: Container, options: DecodeOptions)->Image fail
    where waits
{
    var result: #returntype
    if container.image.kind == WEBP_FOURCC_VP8L
    {
        result = #move try decodeLossless(container, options)
    }
    else
    {
        result = #move try decodeLossy(container, options)
    }

    return #move result
}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"WebP - Google WebP", ".webp"}

    #[Swag.Propagate]
    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        var container = #move parseContainer(buffer, options)
        if container.animated
        {
            var reader = ImageReader.decodeAnimationWith!{Decoder}(buffer, options)
            return reader.read(0)
        }

        var result = #move decodeFrameImage(container, options)
        result.metadata = #move container.metadata
        return #move result
    }
}

internal impl IImagePreviewDecoder for Decoder
{
    mtd impl decodePreview(target: *Image, _: [..] const u8, index: u32, sourceWidth, sourceHeight, maximumSide: s32, options: DecodeOptions)->bool fail
        where ends target
        where waits
    {
        if index or .container.animated or .container.image.kind != WEBP_FOURCC_VP8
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
        var image      = #move try decodeLossy(.container, options, factor)
        image.metadata = .container.metadata
        deref target   = #move image
        return true
    }
}

impl IImageSetDecoder for Decoder
{
    mtd impl open(buffer: [..] const u8, options: DecodeOptions)->ImageSetInfo fail
        where me keeps buffer
        where ends me
        where waits
    {
        var container = #move try parseContainer(buffer, options)
        var result: #returntype
        if container.animated
        {
            result.canvasWidth  = container.canvasWidth
            result.canvasHeight = container.canvasHeight
            result.loopCount    = container.loopCount
            result.background   = container.background
            for ref frame in container.frames
            {
                result.frames.add(frame.info)
            }
        }
        else
        {
            var probeOptions = options
            probeOptions.decodePixels = false
            let probe = #move try decodeFrameImage(container, probeOptions)
            result.frames.add({width: probe.width, height: probe.height, pixelFormat: probe.pixelFormat})
        }

        .container = #move container
        return result
    }

    mtd impl readFrame(index: u32, options: DecodeOptions)->Image fail
        where waits
    {
        if not .container.animated
        {
            if index
            {
                fail InvalidFormatError{"WebP image index is out of range"}
            }

            var result = #move try decodeFrameImage(.container, options)
            if options.decodeMetadata
            {
                result.metadata = .container.metadata
            }

            return #move result
        }

        if index >= .container.frames.count
        {
            fail InvalidFormatError{"WebP image index is out of range"}
        }

        let frame  = ref .container.frames[index]
        let container: Container = Container{image: frame.image, alpha: frame.alpha, canvasWidth: frame.info.width, canvasHeight: frame.info.height, hasExtendedHeader: true, expectsAlpha: frame.alpha.kind != 0}
        var result = #move try decodeFrameImage(container, options)
        if options.decodeMetadata
        {
            result.metadata = .container.metadata
        }

        return #move result
    }
}
