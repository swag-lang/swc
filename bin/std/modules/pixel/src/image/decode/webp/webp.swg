//! Format: WebP image decoder component.
//! Supported: RIFF WebP containing lossy VP8 or lossless VP8L images and animations, including alpha chunks.
//! Supported: Native quarter and eighth previews for still lossy VP8 images.
//! Not supported: Unsupported alpha preprocessing or compression methods.
//! Role: This file owns RIFF chunk parsing, alpha integration, and top-level decoding.
//
#global namespace Webp

using Core, Core.Errors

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

func vp8YuvToR(y, v: s32)->u8 => vp8Clip8((vp8MultiplyHigh(y, 19077) + vp8MultiplyHigh(v, 26149) - 14234) >> WEBP_YUV_FIX)

func vp8YuvToG(y, u, v: s32)->u8 => vp8Clip8((vp8MultiplyHigh(y, 19077) - vp8MultiplyHigh(u, 6419) - vp8MultiplyHigh(v, 13320) + 8708) >> WEBP_YUV_FIX)

func vp8YuvToB(y, u: s32)->u8 => vp8Clip8((vp8MultiplyHigh(y, 19077) + vp8MultiplyHigh(u, 33050) - 17685) >> WEBP_YUV_FIX)

struct Chunk
{
    kind: u32
    data: maybe [*] const u8
    size: u32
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

func readU24(data: [*] const u8)->u32 => data[0] | (cast(u32, data[1]) << 8) | (cast(u32, data[2]) << 16)

func readU32(data: [*] const u8)->u32 => data[0] | (cast(u32, data[1]) << 8) | (cast(u32, data[2]) << 16) | (cast(u32, data[3]) << 24)

func parseContainer(buffer: [..] const u8, options: DecodeOptions = {})->Container fail
{
    if buffer.count < 12
    {
        fail InvalidFormatError{"WebP data ends before the RIFF header"}
    }

    let source = buffer.buffer
    if readU32(source) != WEBP_FOURCC_RIFF or readU32(source + 8) != WEBP_FOURCC_WEBP
    {
        fail InvalidFormatError{"WebP data does not contain a RIFF WEBP header"}
    }

    let riffSize = cast(u64, readU32(source + 4))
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
    let riffEnd       = source + riffSize + 8
    var cursor        = source + 12
    while cursor < riffEnd
    {
        if cursor + 8 > riffEnd
        {
            fail InvalidFormatError{"WebP data ends inside a chunk header"}
        }

        let kind       = readU32(cursor)
        let chunkSize  = readU32(cursor + 4)
        let chunkData  = cursor + 8
        let paddedSize = cast(u64, chunkSize) + (chunkSize & 1)
        if chunkData + paddedSize > riffEnd
        {
            fail InvalidFormatError{"WebP data ends before the declared chunk size"}
        }

        switch kind
        {
        case 0x46495845, 0x20504D58, 0x50434349:
            if options.decodeMetadata
            {
                var metadata: ImageMetadata
                metadata.tag       = kind == 0x46495845 ? "Exif" : (kind == 0x20504D58 ? "XMP" : "ICC")
                metadata.signature = kind == 0x46495845 ? 1 : 0
                metadata.value     = cast(string, Swag.makeSlice(chunkData, chunkSize))
                result.metadata.add(#move metadata)
            }

        case WEBP_FOURCC_VP8X:
            if result.hasExtendedHeader
            {
                fail InvalidFormatError{"WebP data contains more than one VP8X chunk"}
            }

            if cursor != source + 12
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
            result.canvasWidth       = cast(s32, readU24(chunkData + 4)) + 1
            result.canvasHeight      = cast(s32, readU24(chunkData + 7)) + 1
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

            if result.alpha.data
            {
                fail InvalidFormatError{"WebP data contains more than one ALPH chunk"}
            }

            if result.image.data
            {
                fail InvalidFormatError{"WebP ALPH chunk appears after the image data"}
            }

            result.alpha = {kind: kind, data: chunkData, size: chunkSize}

        case WEBP_FOURCC_VP8, WEBP_FOURCC_VP8L:
            if result.image.data
            {
                fail InvalidFormatError{"WebP data contains more than one image chunk"}
            }

            if kind == WEBP_FOURCC_VP8L and result.alpha.data
            {
                fail InvalidFormatError{"WebP lossless image also contains a separate ALPH chunk"}
            }

            result.image = {kind: kind, data: chunkData, size: chunkSize}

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
            frame.info = {kind: .Animation, x: cast(s32, readU24(chunkData)) * 2, y: cast(s32, readU24(chunkData + 3)) * 2, width: cast(s32, readU24(chunkData + 6)) + 1, height: cast(s32, readU24(chunkData + 9)) + 1, durationSeconds: cast(f64, readU24(chunkData + 12)) / 1000, disposal: (chunkData[15] & 1) ? .Background : .Keep, blend: (chunkData[15] & 2) ? .Replace : .Over}
            if frame.info.x > result.canvasWidth - frame.info.width or frame.info.y > result.canvasHeight - frame.info.height
            {
                fail InvalidFormatError{"WebP animation frame lies outside its canvas"}
            }

            var nested   = chunkData + 16
            let frameEnd = chunkData + chunkSize
            while nested < frameEnd
            {
                if frameEnd - nested < 8
                {
                    fail InvalidFormatError{"WebP animation ends inside a frame chunk header"}
                }

                let frameKind = readU32(nested)
                let frameSize = readU32(nested + 4)
                let payload   = nested + 8
                let padded    = cast(u64, frameSize) + (frameSize & 1)
                if padded > cast(u64, (frameEnd - payload))
                {
                    fail InvalidFormatError{"WebP animation frame chunk is truncated"}
                }

                switch frameKind
                {
                case WEBP_FOURCC_ALPH:
                    if frame.alpha.data or frame.image.data
                    {
                        fail InvalidFormatError{"WebP animation alpha chunk is duplicated or misplaced"}
                    }

                    frame.alpha = Chunk{frameKind, payload, frameSize}

                case WEBP_FOURCC_VP8, WEBP_FOURCC_VP8L:
                    if frame.image.data or (frameKind == WEBP_FOURCC_VP8L and frame.alpha.data)
                    {
                        fail InvalidFormatError{"WebP animation frame has conflicting image chunks"}
                    }

                    frame.image = Chunk{frameKind, payload, frameSize}
                }

                nested = payload + padded
            }

            if not frame.image.data
            {
                fail InvalidFormatError{"WebP animation frame has no image chunk"}
            }

            result.frames.add(#move frame)
        }

        cursor = chunkData + paddedSize
    }

    if cursor != riffEnd
    {
        fail InvalidFormatError{"WebP chunks do not end at the declared RIFF size"}
    }

    if result.animated
    {
        if not seenAnimation or not result.frames.count or result.image.data or result.alpha.data
        {
            fail InvalidFormatError{"WebP animation has missing or conflicting chunks"}
        }

        return result
    }

    if not result.image.data
    {
        fail InvalidFormatError{"WebP data does not contain a VP8 or VP8L image chunk"}
    }

    if result.expectsAlpha and result.image.kind == WEBP_FOURCC_VP8 and not result.alpha.data
    {
        fail InvalidFormatError{"WebP VP8X chunk declares alpha but no ALPH chunk is present"}
    }

    return result
}

func decodeLossless(container: Container, options: DecodeOptions)->Image fail
{
    let imageData = Swag.makeSlice(cast([*] const u8, unwrap container.image.data), container.image.size)
    var reader:        LosslessBitReader
    var width, height: s32
    try losslessDecodeHeader(ref reader, imageData, ref width, ref height)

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

// Returns a view into the input chunk or into the caller-owned alpha storage.
func vp8DecodeAlpha(container: Container, width, height: s32, alpha: *Array!{u8})->maybe [*] const u8 fail
{
    using Math.Simd

    if not container.alpha.data
    {
        return null
    }

    if container.alpha.size == 0
    {
        fail InvalidFormatError{"WebP ALPH chunk does not contain a control byte"}
    }

    let source  = cast([*] const u8, container.alpha.data)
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
        if container.alpha.size - 1 != pixelCount
        {
            fail InvalidFormatError{"WebP uncompressed ALPH byte count differs from the canvas dimensions"}
        }

        if filter == 0
        {
            return source + 1
        }

        alpha.grow(pixelCount)
        alpha.count = pixelCount
        Memory.copy(cast([*] u8, alpha.storage()), source + 1, pixelCount)

    case 1:
        let widthMinusOne  = cast(u32, width) - 1
        let heightMinusOne = cast(u32, height) - 1
        if widthMinusOne > 0x3FFF or heightMinusOne > 0x3FFF
        {
            fail InvalidFormatError{"WebP compressed ALPH dimensions exceed the VP8L header range"}
        }

        // The ALPH payload is a VP8L stream without the five-byte still-image header.
        var reader = LosslessBitReader{ptr: source + 1, last: source + container.alpha.size}
        var rgba: Array!{u8}
        try losslessDecodeStream(ref reader, ref rgba, width, height)
        alpha.grow(pixelCount)
        alpha.count = pixelCount

        const GreenBytes = cast(U8x16, [1_u8, 5, 9, 13, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80])
        let alphaData = alpha.storage()
        let rgbaData  = rgba.storage()
        var i: u64
        while pixelCount - i >= 4
        {
            let green = shuffle(load(rgbaData + i * 4), GreenBytes)
            cast([*] u32, alphaData + i)[0] = cast #bit(U32x4, green)[0]
            i += 4
        }

        for j in i until pixelCount
        {
            alphaData[j] = rgbaData[4 * j + 1]
        }

    default:
        fail UnsupportedFormatError{"WebP ALPH chunk uses an unsupported compression method"}
    }

    let data = cast([*] u8, alpha.storage())
    if filter == 0
    {
        return data
    }

    // Within a row, each residual is added to the previously restored alpha sample.
    func undoHorizontal(row: [*] u8, width: s32)
    {
        let zero = splat(0_u8)
        var x    = 1
        while width - x >= 16
        {
            let values = load(row + x)
            let pairs  = values + align(zero, values, 15)
            let quads  = pairs + align(zero, pairs, 14)
            let octets = quads + align(zero, quads, 12)
            store(row + x, octets + align(zero, octets, 8) + splat(row[x - 1]))
            x += 16
        }

        for i in x until width
        {
            row[i] += #wrap row[i - 1]
        }
    }

    undoHorizontal(data, width)

    let stride = cast(u64, width)
    if filter == 1
    {
        for y in height - 1
        {
            let row = cast(u64, y + 1) * stride
            data[row] = losslessWrap8(cast(s32, data[row]) + cast(s32, data[row - stride]))
            undoHorizontal(data + row, width)
        }
    }
    else if filter == 2
    {
        var i = stride

        // All sixteen source samples precede the destination when the stride is at least sixteen.
        if width >= 16
        {
            while pixelCount - i >= 16
            {
                store(data + i, load(data + i) + load(data + i - stride))
                i += 16
            }
        }

        for j in i until pixelCount
        {
            data[j] += #wrap data[j - stride]
        }
    }
    else
    {
        for y in height - 1
        {
            let row   = data + cast(u64, y + 1) * stride
            let above = row - stride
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
        }
    }

    return data
}

func vp8WriteRgbaRow(decoder: *Vp8Decoder, alpha: maybe [*] const u8, result: *Image, mbY, storageY: s32)
{
    using Math.Simd

    // Convert sixteen luma samples that share eight pairs of chroma samples.
    #[Swag.Inline]
    func convertBlock(destination: [*] u8, y, cb, cr: [*] const u8, alpha: U8x16)
    {
        let zero = splat(0_u8)
        let luma = load(y)
        let cb8  = cast #bit(U8x16, splat(cast([*] const u64, cb)[0]))
        let cr8  = cast #bit(U8x16, splat(cast([*] const u64, cr)[0]))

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
        store(destination, cast #bit(U8x16, interleaveLow(rgLo, baLo)))
        store(destination + 16, cast #bit(U8x16, interleaveHigh(rgLo, baLo)))
        store(destination + 32, cast #bit(U8x16, interleaveLow(rgHi, baHi)))
        store(destination + 48, cast #bit(U8x16, interleaveHigh(rgHi, baHi)))
    }

    let yData   = cast([*] u8, decoder.y.storage())
    let cbData  = cast([*] u8, decoder.cb.storage())
    let crData  = cast([*] u8, decoder.cr.storage())
    let outData = cast([*] u8, result.pixels.storage())
    let aData   = alpha
    let width   = decoder.header.width
    let height  = decoder.header.height

    let firstY = mbY * 16
    for y in firstY until Math.min(firstY + 16, height)
    {
        let storedY = storageY * 16 + y - firstY
        let luma    = yData + storedY * decoder.yStride
        let cb      = cbData + (storedY >> 1) * decoder.cStride
        let cr      = crData + (storedY >> 1) * decoder.cStride
        let aOffset = cast(u64, y) * cast(u64, width)

        // VP8 planes are top-down while Image stores row zero at the bottom.
        var destination = outData + cast(u64, (height - y - 1)) * cast(u64, width) * 4
        var x = 0
        while x + 16 <= width
        {
            let opacity = aData ? load(aData + aOffset + x) : splat(0xFF_u8)
            convertBlock(destination, luma + x, cb + (x >> 1), cr + (x >> 1), opacity)
            destination += 64
            x += 16
        }

        while x < width
        {
            let yValue  = cast(s32, luma[x])
            let cbValue = cast(s32, cb[x >> 1])
            let crValue = cast(s32, cr[x >> 1])
            destination[0] = vp8YuvToR(yValue, crValue)
            destination[1] = vp8YuvToG(yValue, cbValue, crValue)
            destination[2] = vp8YuvToB(yValue, cbValue)
            destination[3] = aData ? aData[aOffset + cast(u64, x)] : 0xFF
            destination    += 4
            x += 1
        }
    }
}

func vp8WriteReducedRgbaRow(decoder: *Vp8Decoder, alpha: maybe [*] const u8, result: *Image,
                            mbY, storageY, factor: s32)
{
    let yData       = cast([*] const u8, decoder.y.storage())
    let cbData      = cast([*] const u8, decoder.cb.storage())
    let crData      = cast([*] const u8, decoder.cr.storage())
    let outData     = cast([*] u8, result.pixels.storage())
    let width       = decoder.header.width
    let height      = decoder.header.height
    let outputWidth = (width - 1) / factor + 1
    let outputHeight = (height - 1) / factor + 1
    let firstY      = mbY * 16

    for y in firstY until Math.min(firstY + 16, height)
    {
        let outputY = y / factor
        if y != Math.min(outputY * factor + factor / 2, height - 1)
        {
            continue
        }

        let storedY = storageY * 16 + y - firstY
        let luma    = yData + storedY * decoder.yStride
        let cb      = cbData + (storedY >> 1) * decoder.cStride
        let cr      = crData + (storedY >> 1) * decoder.cStride
        let aOffset = cast(u64, y) * cast(u64, width)
        let row     = outData + cast(u64, outputHeight - outputY - 1) * cast(u64, outputWidth) * 4

        for outputX in outputWidth
        {
            let sourceX = Math.min(outputX * factor + factor / 2, width - 1)
            let yValue  = cast(s32, luma[sourceX])
            let cbValue = cast(s32, cb[sourceX >> 1])
            let crValue = cast(s32, cr[sourceX >> 1])
            let target  = row + outputX * 4
            target[0] = vp8YuvToR(yValue, crValue)
            target[1] = vp8YuvToG(yValue, cbValue, crValue)
            target[2] = vp8YuvToB(yValue, cbValue)
            target[3] = alpha ? alpha[aOffset + cast(u64, sourceX)] : 0xFF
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
        let mask    = cast(u64, Linux.getpagesize() - 1)
        let address = cast(u64, image.pixels.storage())
        let first   = (address + mask) & ~mask
        let end     = (address + image.byteCount) & ~mask
        discard Linux.madvise(cast(*void, first), end - first, PreferHugePages)
    }
}

func decodeLossy(container: Container, options: DecodeOptions, previewFactor: u32 = 1)->Image fail
{
    let imageData = Swag.makeSlice(cast([*] const u8, unwrap container.image.data), container.image.size)
    var decoder: Vp8Decoder = Vp8Decoder{source: imageData.buffer}
    try vp8DecodeFrameHeader(ref decoder, imageData)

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
    let alpha = try vp8DecodeAlpha(container, decoder.header.width, decoder.header.height, ref alphaPixels)
    result.allocPixels()

    #static if #os == Swag.TargetOs.Linux
    {
        vp8PreferOutputHugePages(ref result)
    }

    // Reconstruct before filtering the row above, which still supplies unfiltered prediction
    // samples. Once that filter runs, the preceding row cannot change and can be written out.
    const WindowRows = 8
    vp8AllocatePlanes(ref decoder, Math.min(decoder.mbHeight, WindowRows))
    let yRowBytes = cast(u64, decoder.yStride) * 16
    let cRowBytes = cast(u64, decoder.cStride) * 8
    var storageY  = 0
    for mbY in decoder.mbHeight
    {
        if storageY == WindowRows
        {
            // Keep the previous two rows contiguous for the next horizontal boundary filter.
            Memory.copy(decoder.y.storage(), decoder.y.storage() + yRowBytes * (WindowRows - 2), yRowBytes * 2)
            Memory.copy(decoder.cb.storage(), decoder.cb.storage() + cRowBytes * (WindowRows - 2), cRowBytes * 2)
            Memory.copy(decoder.cr.storage(), decoder.cr.storage() + cRowBytes * (WindowRows - 2), cRowBytes * 2)
            let params = decoder.perMbFilterParams.storage()
            Memory.copy(params + decoder.mbWidth, params + (WindowRows - 1) * decoder.mbWidth, cast(u64, decoder.mbWidth) * #sizeof(Vp8FilterParam))
            storageY = 2
        }

        vp8DecodeMacroblockRow!{false}(ref decoder, mbY, storageY)

        if mbY >= 1
        {
            vp8ApplyFilter(ref decoder, storageY - 1)
        }

        if mbY >= 2
        {
            if previewFactor == 1
            {
                vp8WriteRgbaRow(ref decoder, alpha, ref result, mbY - 2, storageY - 2)
            }
            else
            {
                vp8WriteReducedRgbaRow(ref decoder, alpha, ref result, mbY - 2, storageY - 2, factor)
            }
        }

        storageY += 1
    }

    try vp8CheckPartitions(ref decoder)

    vp8ApplyFilter(ref decoder, storageY - 1)
    let remaining = Math.min(decoder.mbHeight, 2)
    for index in remaining
    {
        let row = decoder.mbHeight - remaining + index
        let rowStorage = storageY - remaining + index
        if previewFactor == 1
        {
            vp8WriteRgbaRow(ref decoder, alpha, ref result, row, rowStorage)
        }
        else
        {
            vp8WriteReducedRgbaRow(ref decoder, alpha, ref result, row, rowStorage, factor)
        }
    }

    return #move result
}

private func decodeFrameImage(container: Container, options: DecodeOptions)->Image fail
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
    mtd impl decodePreview(target: *Image, _: [..] const u8, index: u32,
                           sourceWidth, sourceHeight, maximumSide: s32, options: DecodeOptions)->bool fail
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
    {
        .container = try parseContainer(buffer, options)
        var result: #returntype
        if .container.animated
        {
            result.canvasWidth  = .container.canvasWidth
            result.canvasHeight = .container.canvasHeight
            result.loopCount    = .container.loopCount
            result.background   = .container.background
            for frame in .container.frames
            {
                result.frames.add(frame.info)
            }
        }
        else
        {
            var probeOptions = options
            probeOptions.decodePixels = false
            let probe = #move try decodeFrameImage(.container, probeOptions)
            result.frames.add({width: probe.width, height: probe.height, pixelFormat: probe.pixelFormat})
        }

        return result
    }

    mtd impl readFrame(index: u32, options: DecodeOptions)->Image fail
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
        let container: Container = Container{image: frame.image, alpha: frame.alpha, canvasWidth: frame.info.width, canvasHeight: frame.info.height, hasExtendedHeader: true, expectsAlpha: frame.alpha.data != null}
        var result = #move try decodeFrameImage(container, options)
        if options.decodeMetadata
        {
            result.metadata = .container.metadata
        }

        return #move result
    }
}
