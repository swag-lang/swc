//! Format: Graphics Interchange Format (GIF87a/GIF89a) decoder component.
//! Supported: Global/local palettes, transparency, interlacing, disposal, timing, loops, and sequential animation frames.
//! Not supported: Unknown extension labels and malformed or truncated sub-block streams.
//! Role: This file owns decoder state and top-level GIF parsing.
//
// @LICENCE: LicenseRef-Public-Domain
// @ORIGIN: gifdec, https://github.com/lecram/gifdec
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /THIRDPARTY.md#gifdec

#global namespace Gif

using Swag, Core, Core.Errors

private
{
    struct Palette
    {
        size:   s32
        colors: maybe [*] const u8
    }

    struct Gce
    {
        delay:        u16
        tindex:       u8
        disposal:     u8
        input:        s32
        transparency: s32
    }
}

// Decodes GIF images and retains animation state for sequential frames.
//
// Treat the structure as opaque. Use it through [[Pixel.IImageDecoder]] or the
// GIF animation operations exposed by this module.
#[Swag.Opaque]
public struct Decoder
{
    // Decoding state: the logical screen, the frame being assembled, and the input cursor.
    // Drive the decoder through its methods; every field below is one step of that work.

    private
    {
        width:     u16            // Width of the logical screen.
        height:    u16            // Height of the logical screen.
        loopCount: u16            // Loop count from the animation extension, zero for endless.
        gce:       Gce            // Graphic control extension attached to the next frame.
        gct:       Palette        // Global color table of the stream.
        hasImage:  bool           // At least one image descriptor was read.
        bgIndex:   u8             // Background color index of the logical screen.
        frame:     Array!{u8}     // Palette indices of the frame in encoded row order.

        #[Swag.View]
        stream:           [..] const u8 = []     // The bytes not read yet.
        hasLoopExtension: bool
        reader:           ImageReader
        nextIndex:        u32
    }
}

impl Decoder
{
    // Takes the next `len` bytes.
    #[Swag.Inline]
    mtd takeBytes(len: u64)->[..] const u8 fail
        where result from .stream
    {
        if len > .stream.count
        {
            fail InvalidFormatError{"read error"}
        }

        let result = .stream[until len]
        .stream = .stream[len to]
        return result
    }
}

public impl Decoder
{
    // Opens an animated GIF for sequential frame decoding.
    //
    // The decoder owns a copy of `buffer`; the caller may release its input after this call.
    mtd open(buffer: [..] const u8) fail
        where .reader keeps buffer
        where ends me
    {
        var reader = try ImageReader.decodeAnimationWith!{SetDecoder}(buffer, {})
        Swag.drop(me, 1)
        Swag.init(me, 1)
        .reader = #move reader
    }

    #[Swag.Propagate]
    internal mtd init(buffer: [..] const u8) fail
        where .gct.colors keeps buffer
        where .stream keeps buffer
        where ends .frame
    {
        Swag.drop(me, 1)
        Swag.init(me, 1)

        .stream = buffer

        // Header
        if not Slice.equals(.takeBytes(3), "GIF")
        {
            fail InvalidFormatError{"invalid signature"}
        }

        // Version
        let version = .takeBytes(3)
        if not Slice.equals(version, "89a") and not Slice.equals(version, "87a")
        {
            fail InvalidFormatError{"invalid version"}
        }

        // Width x Height
        .width  = .readU16()
        .height = .readU16()

        // FDSZ
        let fdsz = .readU8()

        // Ignore sort flag
        // GCT Size
        .gct.size = fdsz & 0x80 ? 1 << ((fdsz & 0x07) + 1) : 0

        // Background color index
        .bgIndex = .readU8()

        // Aspect ratio
        discard .readU8()

        .gct.colors = .stream.buffer
        .seek(3_u64 * cast(u64, .gct.size))
    }

    // Decodes the next composited frame into `image`.
    //
    // The image is allocated or reconfigured as needed. Returns false after the GIF
    // trailer has been reached.
    mtd nextFrame(img: *Image)->bool fail
        where ends img
    {
        Swag.assert(.reader.isOpen())
        if .nextIndex >= .reader.info.frames.count
        {
            return false
        }

        deref img  = try .reader.read(.nextIndex)
        .nextIndex += 1
        return true
    }

    // Returns the number of frames indexed when the GIF was opened.
    mtd frameCount()->s32 fail
    {
        Swag.assert(.reader.isOpen())
        return cast(s32, .reader.info.frames.count)
    }

    // Rewinds frame iteration to the first frame.
    mtd rewind()
    {
        Swag.assert(.reader.isOpen())
        .nextIndex = 0
    }
}

public impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"GIF - Graphics Interchange Format", ".gif"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        var reader = try ImageReader.decodeAnimationWith!{SetDecoder}(buffer, options)
        let frame  = reader.info.frames[0]

        // An opaque still covering its canvas can retain the decoded RGB pixels directly.
        let opaqueStill = options.decodePixels and
                          reader.info.frames.count == 1 and
                          frame.pixelFormat == .RGB8 and
                          frame.width == reader.info.canvasWidth and
                          frame.height == reader.info.canvasHeight
        var result: #returntype = try reader.readFrame(0, composeAnimation: not opaqueStill)
        if options.decodePixels and not opaqueStill and frame.pixelFormat == .RGB8
        {
            result.convertTo(.RGB8)
        }

        .reader    = #move reader
        .nextIndex = 1
        return result
    }
}

enum LzwMode
{
    PackedPhrases
    CopyPrefixes
    DenseLiterals
}

struct IndexedFrame
{
    data:         maybe [*] const u8
    palette:      Palette
    control:      Gce
    x:            u16
    y:            u16
    width:        u16
    height:       u16
    minKeySize:   u8
    interlaced:   bool
    lzwMode:      LzwMode
    storedWidth:  u16     // Size of the encoded rectangle, before the canvas clips it.
    storedHeight: u16
}

impl IndexedFrame
{
    mtd const isClipped()->bool => .width != .storedWidth or .height != .storedHeight

    // The indices of a clipped frame are decoded at the stored size.
    mtd const check(options: DecodeOptions) fail
    {
        if .isClipped()
        {
            try options.checkImage(.storedWidth, .storedHeight, .RGBA8)
        }
    }
}

struct SetDecoder
{
    decoder: Decoder
    frames:  Array!{IndexedFrame}
    validatedThrough: s32 = -1
}

private func clearTransparentMargins(canvas: *Image, frame: *const IndexedFrame)
{
    let pixels = canvas.pixels.storage()
    let stride = cast(u64, canvas.rowStride)
    let below  = cast(u64, (canvas.height - frame.y - frame.height))
    let start  = pixels + below * stride
    Memory.clear(pixels, below * stride)
    Memory.clear(start + frame.height * stride, frame.y * stride)

    let left  = cast(u64, frame.x) * 4
    let end   = left + cast(u64, frame.width) * 4
    let right = stride - end
    if left or right
    {
        for y in frame.height
        {
            let row = start + y * stride
            Memory.clear(row, left)
            Memory.clear(row + end, right)
        }
    }
}

impl IImageDecoder for SetDecoder
{
    mtd impl format()->ImageFormat => {"GIF - Graphics Interchange Format", ".gif"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        let background = try .openCanvas(buffer, options)
        var first: IndexedFrame
        while not first.width
        {
            if not (try .decoder.getFrame(ref first))
            {
                fail InvalidFormatError{"image container has no representative image"}
            }

            try first.check(options)
        }

        // Later frame descriptors still participate in container validation and limits.
        var count = 1_u64
        try options.checkFrameCount(count)
        var skipped: IndexedFrame
        while try .decoder.getFrame(ref skipped)
        {
            try skipped.check(options)
            count += skipped.width ? 1 : 0
            try options.checkFrameCount(count)
        }

        let indexed = ref first
        let format: PixelFormat = options.decodePixels and not indexed.control.transparency ? .RGB8 : .RGBA8
        var result: #returntype
        result.init(.decoder.width, .decoder.height, format)
        if not options.decodePixels
        {
            return result
        }

        try .decoder.decodeIndices(indexed)
        result.allocPixels()
        if indexed.width != .decoder.width or indexed.height != .decoder.height
        {
            // The first transparent frame starts on a transparent black canvas.
            if result.pixelFormat == .RGBA8
            {
                clearTransparentMargins(ref result, indexed)
            }
            else
            {
                result.fill(background)
            }
        }

        // The decoded rectangle can be expanded directly into the final, bottom-up canvas.
        let bottom = result.height - indexed.y - indexed.height
        let target = result.pixels.storage() + cast(u64, bottom) * cast(u64, result.rowStride) + cast(u64, indexed.x) * result.bytesPerPixel
        try .decoder.writePixels(indexed, target, result.rowStride, result.pixelFormat == .RGBA8, clearTransparent: true)
        return result
    }
}

impl IImageSetDecoder for SetDecoder
{
    mtd impl open(buffer: [..] const u8, options: DecodeOptions)->ImageSetInfo fail
    {
        .validatedThrough = -1
        var result: #returntype
        result.background   = try .openCanvas(buffer, options)
        result.canvasWidth  = .decoder.width
        result.canvasHeight = .decoder.height

        var indexed: IndexedFrame
        while try .decoder.getFrame(ref indexed)
        {
            let control = indexed.control
            if not indexed.width
            {
                // A frame outside the canvas shows nothing, but its delay still runs.
                if result.frames.count
                {
                    result.frames[result.frames.count - 1].durationSeconds += cast(f64, control.delay) / 100
                }

                continue
            }

            try indexed.check(options)
            try options.checkFrameCount(.frames.count + 1)
            .frames.add(indexed)
            var disposal: ImageDisposal
            if control.disposal == 3
            {
                disposal = .Previous
            }
            else if control.disposal == 2
            {
                disposal = .Background
            }
            else
            {
                disposal = .Keep
            }

            let frame: ImageFrameInfo = ImageFrameInfo{
                kind: .Animation,
                width: indexed.width,
                height: indexed.height,
                x: indexed.x,
                y: indexed.y,
                pixelFormat: control.transparency ? .RGBA8 : .RGB8,
                durationSeconds: cast(f64, control.delay) / 100,
                disposal: disposal,
                blend: .Over}
            result.frames.add(frame)
            if result.frames.count == 1 and control.transparency
            {
                result.background = {a: 0}
            }
        }

        result.loopCount = .decoder.hasLoopExtension ? (.decoder.loopCount ? cast(u32, .decoder.loopCount) + 1 : 0) : 1
        return result
    }

    mtd impl readFrame(index: u32, options: DecodeOptions)->Image fail
    {
        if index >= .frames.count
        {
            fail InvalidFormatError{"GIF frame index is out of range"}
        }

        let indexed = ref .frames[index]
        var result: #returntype
        result.init(indexed.width, indexed.height, indexed.control.transparency ? .RGBA8 : .RGB8)
        if options.decodePixels
        {
            try .decoder.decodeIndices(indexed)
            result.allocPixels()
            try .decoder.writePixels(indexed, result.pixels.storage(), result.rowStride, result.pixelFormat == .RGBA8, clearTransparent: false)
        }

        return result
    }
}

impl SetDecoder
{
    #[Swag.Inline]
    private mtd openCanvas(buffer: [..] const u8, options: DecodeOptions)->Color fail
    {
        .frames.clear()
        try .decoder.init(buffer)
        try options.checkImage(.decoder.width, .decoder.height, .RGBA8)
        if .decoder.bgIndex < .decoder.gct.size
        {
            let color = cast([*] const u8, unwrap .decoder.gct.colors) + cast(u32, .decoder.bgIndex) * 3
            return {r: color[0], g: color[1], b: color[2], a: 255}
        }

        return {a: 0}
    }
}

#[Swag.Inline]
private func writeGatheredColors!{HAS_ALPHA: bool}(target: [*] u8, table: [*] const s32, keys: Math.Simd.U32x4)
{
    let pixels = cast #bit(Math.Simd.U8x16, Math.Simd.gather(table, keys))
    #static if HAS_ALPHA
    {
        Math.Simd.store(target, pixels)
    }
    else
    {
        Image.storeLow12(Swag.makeSlice(target, 12), Math.Simd.shuffle(pixels, PackedPixel.PaletteDropAlpha))
    }
}

impl Decoder
{
    #[Swag.NoInline]
    private mtd compactPaletteSize!{ALLOW_32: bool}(indexed: *const IndexedFrame)->s32
    {
        let paletteSize = indexed.palette.size
        let count       = .frame.count
        if paletteSize <= 16 or indexed.lzwMode != .CopyPrefixes or indexed.width < 64 or count < 8192
        {
            return paletteSize
        }

        // Highly compressed frames can use just the first colors of a larger padded palette.
        let indices = .frame.storage()
        let zero    = Math.Simd.splat(0_u8)
        const Limit = ALLOW_32 ? 32 : 16
        let high     = Math.Simd.splat(ALLOW_32 ? 0xE0_u8 : 0xF0_u8)
        var combined = zero
        var offset: u64
        while count - offset >= 64
        {
            let group = Math.Simd.load(indices + offset) | Math.Simd.load(indices + offset + 16) |
                        Math.Simd.load(indices + offset + 32) | Math.Simd.load(indices + offset + 48)
            if Math.Simd.anyTrue((group & high) != zero)
            {
                return paletteSize
            }

            combined |= group
            offset   += 64
        }

        var tail: u8
        for pixel in offset until count
        {
            tail |= indices[pixel]
        }

        if tail >= Limit
        {
            return paletteSize
        }

        #static if ALLOW_32
        {
            let needsSecondBank = tail >= 16 or Math.Simd.anyTrue((combined & Math.Simd.splat(16_u8)) != zero)
            return needsSecondBank ? 32 : 16
        }
        else
        {
            return 16
        }
    }

    mtd writePixels(indexed: *const IndexedFrame, pixels: [*] u8, stride: s32, hasAlpha, clearTransparent: bool) fail
    {
        let palette     = ref indexed.palette
        let paletteSize = .compactPaletteSize!{true}(indexed)
        let colors      = cast([*] const u8, unwrap palette.colors)
        let alphaMask   = hasAlpha ? 0xFF000000_u32 : 0
        var packed: [256] u32
        for paletteIndex in paletteSize
        {
            let color = colors + paletteIndex * 3
            packed[paletteIndex] = cast(u32, color[0]) | (cast(u32, color[1]) << 8) |
                                   (cast(u32, color[2]) << 16) | alphaMask
        }

        if hasAlpha
        {
            packed[indexed.control.tindex] &= clearTransparent ? 0 : 0xFFFFFF
        }

        let width  = cast(s32, indexed.width)
        let height = cast(s32, indexed.height)
        if paletteSize <= 16 and width >= 32 and cast(u64, width) * cast(u64, height) >= 256
        {
            var reduced = deref indexed
            reduced.palette.size = paletteSize
            try .writeSmallPalettePixels(ref reduced, pixels, stride, hasAlpha, cast([*] const u32, ref packed[0]))
            return
        }

        // A full palette covers every possible index and needs no separate range scan.
        if paletteSize == 256 and width >= 64
        {
            let table = cast([*] const u32, ref packed[0])
            if hasAlpha
            {
                .writeFullPalettePixels!{true}(indexed, pixels, stride, table)
            }
            else
            {
                .writeFullPalettePixels!{false}(indexed, pixels, stride, table)
            }

            return
        }

        if paletteSize == 32 and width >= 64 and cast(u64, width) * cast(u64, height) >= 256
        {
            let table = cast([*] const u32, ref packed[0])
            if hasAlpha
            {
                try .writeBankedPalettePixels!{true}(indexed, pixels, stride, table)
            }
            else
            {
                try .writeBankedPalettePixels!{false}(indexed, pixels, stride, table)
            }

            return
        }

        let indices         = .frame.storage()
        var combinedIndices = 0_u8
        for y in height
        {
            let source = indices + cast(u64, y) * cast(u64, width)
            let row    = indexed.interlaced and not indexed.isClipped() ? Decoder.interlacedLineIndex(height, y) : y
            let target = pixels + cast(u64, (height - row - 1)) * cast(u64, stride)
            if hasAlpha
            {
                let words = cast([*] u32, target)
                for x in width
                {
                    let paletteIndex = source[x]
                    words[x]        = packed[paletteIndex]
                    combinedIndices |= paletteIndex
                }
            }
            else
            {
                // Each wide store overlaps the next pixel. Write exactly three bytes at the row end.
                let lastX = width - 1
                for x in lastX
                {
                    let paletteIndex = source[x]
                    cast([*] u32, (target + x * 3))[0] = packed[paletteIndex]
                    combinedIndices |= paletteIndex
                }

                let paletteIndex = source[lastX]
                let color        = packed[paletteIndex]
                let last         = target + lastX * 3
                cast([*] u16, last)[0] = cast(u16, (color & 0xFFFF))
                last[2]                = cast(u8, (color >> 16))
                combinedIndices        |= paletteIndex
            }
        }

        // GIF palette sizes are powers of two, so any index with a high bit is out of range.
        if combinedIndices >= palette.size
        {
            fail InvalidFormatError{"GIF palette index is out of range"}
        }
    }

    #[Swag.NoInline]
    private mtd writeSmallPalettePixels(indexed: *const IndexedFrame, pixels: [*] u8, stride: s32, hasAlpha: bool, packed: [*] const u32) fail
    {
        let paletteSize = indexed.palette.size
        let width       = cast(s32, indexed.width)
        let height      = cast(s32, indexed.height)
        let indices     = .frame.storage()
        let step        = hasAlpha ? 4 : 3

        var tables = PackedPixel.smallPaletteTables(Swag.makeSlice(packed, cast(u64, paletteSize)))
        var combinedIndices = 0_u8
        var combinedVectors = Math.Simd.splat(0_u8)
        for y in height
        {
            let source = indices + cast(u64, y) * cast(u64, width)
            let row    = indexed.interlaced and not indexed.isClipped() ? Decoder.interlacedLineIndex(height, y) : y
            let target = pixels + cast(u64, (height - row - 1)) * cast(u64, stride)
            let start  = hasAlpha ? PackedPixel.writeSmallPaletteRow!{true}(Swag.makeSlice(source, cast(u64, width)), Swag.makeSlice(target, cast(u64, width) * 4), width, tables, ref combinedVectors) :
                         PackedPixel.writeSmallPaletteRow!{false}(Swag.makeSlice(source, cast(u64, width)), Swag.makeSlice(target, cast(u64, width) * 3), width, tables, ref combinedVectors)
            for x in start until width
            {
                let paletteIndex = source[x]
                let color        = packed[paletteIndex]
                let destination  = target + x * step
                if hasAlpha
                {
                    cast([*] u32, destination)[0] = color
                }
                else
                {
                    cast([*] u16, destination)[0] = cast(u16, (color & 0xFFFF))
                    destination[2] = cast(u8, (color >> 16))
                }

                combinedIndices |= paletteIndex
            }
        }

        let invalidBits = ~cast(u8, (paletteSize - 1))
        if combinedIndices >= paletteSize or Math.Simd.anyTrue((combinedVectors & invalidBits) != Math.Simd.splat(0_u8))
        {
            fail InvalidFormatError{"GIF palette index is out of range"}
        }
    }

    #[Swag.NoInline]
    private mtd writeFullPalettePixels!{HAS_ALPHA: bool}(indexed: *const IndexedFrame, pixels: [*] u8, stride: s32, packed: [*] const u32)
    {
        const Step = HAS_ALPHA ? 4 : 3
        let width   = cast(s32, indexed.width)
        let height  = cast(s32, indexed.height)
        let indices = .frame.storage()
        let table   = cast([*] const s32, packed)
        for y in height
        {
            let source = indices + cast(u64, y) * cast(u64, width)
            let row    = indexed.interlaced and not indexed.isClipped() ? Decoder.interlacedLineIndex(height, y) : y
            let target = pixels + cast(u64, (height - row - 1)) * cast(u64, stride)
            var x      = 0
            while width - x >= 16
            {
                let keys        = Math.Simd.load(source + x)
                let lo          = Math.Simd.widenLow(keys)
                let hi          = Math.Simd.widenHigh(keys)
                let destination = target + x * Step
                writeGatheredColors!{HAS_ALPHA}(destination, table, Math.Simd.widenLow(lo))
                writeGatheredColors!{HAS_ALPHA}(destination + 4 * Step, table, Math.Simd.widenHigh(lo))
                writeGatheredColors!{HAS_ALPHA}(destination + 8 * Step, table, Math.Simd.widenLow(hi))
                writeGatheredColors!{HAS_ALPHA}(destination + 12 * Step, table, Math.Simd.widenHigh(hi))
                x += 16
            }

            for i in x until width
            {
                let color       = packed[source[i]]
                let destination = target + i * Step
                #static if HAS_ALPHA
                {
                    cast([*] u32, destination)[0] = color
                }
                else
                {
                    cast([*] u16, destination)[0] = cast(u16, (color & 0xFFFF))
                    destination[2] = cast(u8, (color >> 16))
                }
            }
        }
    }
}

impl SetDecoder
{
    // Expand directly on the animation canvas. GIF alpha either replaces or retains a pixel.
    mtd compositeFrame(index: u32, canvas: *Image) fail
    {
        Swag.assert(canvas.pixelFormat == .RGBA8)
        let indexed = ref .frames[index]
        try .decoder.decodeIndices(indexed)
        let bottom    = canvas.height - indexed.y - indexed.height
        let target    = canvas.pixels.storage() + cast(u64, bottom) * cast(u64, canvas.rowStride) + cast(u64, indexed.x) * 4
        var rectangle = indexed
        var reduced: IndexedFrame
        if not indexed.control.transparency and
           indexed.lzwMode == .CopyPrefixes and
           indexed.palette.size > 16
        {
            let paletteSize = .decoder.compactPaletteSize!{false}(indexed)
            if paletteSize < indexed.palette.size
            {
                reduced   = deref indexed
                reduced.palette.size = paletteSize
                rectangle = ref reduced
            }
        }

        try .decoder.compositeCanvasPixels(rectangle, target, canvas.rowStride)
        .validatedThrough = Math.max(.validatedThrough, cast(s32, index))
    }

    // Only a validated frame that fills the canvas opaquely can skip earlier updates.
    // Previous disposal would still need the preceding canvas when reading its successor.
    mtd replayFrame(index, next: s32)->s32
    {
        var candidate = Math.min(index, .validatedThrough)
        while candidate > next
        {
            let frame = ref .frames[candidate]
            if not frame.control.transparency and
               frame.control.disposal != 3 and
               frame.width == .decoder.width and
               frame.height == .decoder.height
            {
                return candidate
            }

            candidate -= 1
        }

        return next
    }
}

#[Swag.Inline]
private func compositeGatheredColors(target: [*] u32, table: [*] const s32, keys: Math.Simd.U32x4)
{
    let colors = cast #bit(Math.Simd.U32x4, Math.Simd.gather(table, keys))
    let opaque = (colors >> 24) == Math.Simd.splat(255_u32)
    if Math.Simd.allTrue(opaque)
    {
        Math.Simd.store(target, colors)
    }
    else
    {
        let previous = Math.Simd.load(target)
        let visible  = (previous >> 24) != Math.Simd.splat(0_u32)
        Math.Simd.store(target, (colors & opaque) | (previous & visible & ~opaque))
    }
}

impl Decoder
{
    #[Swag.NoInline]
    private mtd hasMostlyTransparentBlocks(indexed: *const IndexedFrame)->bool
    {
        if not indexed.control.transparency or indexed.width < 64 or .frame.count < 8192
        {
            return false
        }

        let indices     = .frame.storage()
        let transparent = Math.Simd.splat(indexed.control.tindex)
        let sampleStep  = .frame.count / 8
        var empty       = 0_u32
        for probe in 8
        {
            let offset = sampleStep * probe + sampleStep / 2
            empty += cast(u32, Math.Simd.allTrue(Math.Simd.load(indices + offset) == transparent))
        }

        return empty >= 6
    }

    mtd compositeCanvasPixels(indexed: *const IndexedFrame, pixels: [*] u8, stride: s32) fail
    {
        let palette = ref indexed.palette
        let colors  = cast([*] const u8, unwrap palette.colors)
        var packed: [256] u32
        for paletteIndex in palette.size
        {
            let color = colors + paletteIndex * 3
            packed[paletteIndex] = cast(u32, color[0]) | (cast(u32, color[1]) << 8) |
                                   (cast(u32, color[2]) << 16) | 0xFF000000
        }

        let width  = cast(s32, indexed.width)
        let height = cast(s32, indexed.height)
        let table  = cast([*] const u32, ref packed[0])
        if indexed.control.transparency
        {
            packed[indexed.control.tindex] = 0
        }
        else
        {
            if palette.size <= 16 and width >= 32 and cast(u64, width) * cast(u64, height) >= 256
            {
                try .writeSmallPalettePixels(indexed, pixels, stride, true, table)
                return
            }

            if palette.size == 256 and width >= 64
            {
                .writeFullPalettePixels!{true}(indexed, pixels, stride, table)
                return
            }
        }

        if .hasMostlyTransparentBlocks(indexed)
        {
            if palette.size == 256
            {
                try .compositePalettePixels!{false, true}(indexed, pixels, stride, table)
            }
            else
            {
                try .compositePalettePixels!{true, true}(indexed, pixels, stride, table)
            }

            return
        }

        if palette.size == 256
        {
            try .compositePalettePixels!{false, false}(indexed, pixels, stride, table)
        }
        else
        {
            try .compositePalettePixels!{true, false}(indexed, pixels, stride, table)
        }
    }

    #[Swag.NoInline]
    private mtd compositePalettePixels!{CHECK_BOUNDS: bool, SKIP_TRANSPARENT: bool}(indexed: *const IndexedFrame, pixels: [*] u8, stride: s32, packed: [*] const u32) fail
    {
        let width           = cast(s32, indexed.width)
        let height          = cast(s32, indexed.height)
        let indices         = .frame.storage()
        let table           = cast([*] const s32, packed)
        let transparent     = Math.Simd.splat(indexed.control.tindex)
        var combinedVectors = Math.Simd.splat(0_u8)
        var combinedTail: u8
        for y in height
        {
            let source = indices + cast(u64, y) * cast(u64, width)
            let row    = indexed.interlaced and not indexed.isClipped() ? Decoder.interlacedLineIndex(height, y) : y
            let target = cast([*] u32, pixels + cast(u64, (height - row - 1)) * cast(u64, stride))
            var x      = 0
            while width >= 64 and width - x >= 16
            {
                let keys = Math.Simd.load(source + x)
                #static if CHECK_BOUNDS
                {
                    combinedVectors |= keys
                }

                #static if SKIP_TRANSPARENT
                {
                    // GIF starts with canonical transparent black and never writes hidden RGB.
                    if Math.Simd.allTrue(keys == transparent)
                    {
                        x += 16
                        continue
                    }
                }

                let lo = Math.Simd.widenLow(keys)
                let hi = Math.Simd.widenHigh(keys)
                compositeGatheredColors(target + x, table, Math.Simd.widenLow(lo))
                compositeGatheredColors(target + x + 4, table, Math.Simd.widenHigh(lo))
                compositeGatheredColors(target + x + 8, table, Math.Simd.widenLow(hi))
                compositeGatheredColors(target + x + 12, table, Math.Simd.widenHigh(hi))
                x += 16
            }

            for i in x until width
            {
                let key = source[i]
                #static if CHECK_BOUNDS
                {
                    combinedTail |= key
                }

                let color = packed[key]
                if color >> 24
                {
                    target[i] = color
                }
                else if target[i] >> 24 == 0
                {
                    target[i] = 0
                }
            }
        }

        #static if CHECK_BOUNDS
        {
            let paletteSize = indexed.palette.size
            let invalidBits = ~cast(u8, paletteSize - 1)
            if combinedTail >= paletteSize or Math.Simd.anyTrue((combinedVectors & invalidBits) != Math.Simd.splat(0_u8))
            {
                fail InvalidFormatError{"GIF palette index is out of range"}
            }
        }
    }
}

impl Decoder
{
    #[Swag.NoInline]
    private mtd writeBankedPalettePixels!{HAS_ALPHA: bool}(indexed: *const IndexedFrame, pixels: [*] u8, stride: s32, packed: [*] const u32) fail
    {
        const Step = HAS_ALPHA ? 4 : 3
        let width       = cast(s32, indexed.width)
        let height      = cast(s32, indexed.height)
        let indices     = .frame.storage()
        let low         = PackedPixel.smallPaletteTables(Swag.makeSlice(packed, 16))
        let high        = PackedPixel.smallPaletteTables(Swag.makeSlice(packed + 16, 16))
        let transparent = Math.Simd.splat(indexed.control.tindex)
        let allOpaque   = Math.Simd.splat(indexed.control.transparency ? 0_u8 : 255_u8)
        let highBit     = Math.Simd.splat(128_u8)
        let zero        = Math.Simd.splat(0_u8)
        var combined    = zero
        var combinedTail: u8
        for y in height
        {
            let source = indices + cast(u64, y) * cast(u64, width)
            let row    = indexed.interlaced and not indexed.isClipped() ? Decoder.interlacedLineIndex(height, y) : y
            let target = pixels + cast(u64, (height - row - 1)) * cast(u64, stride)
            var x      = 0
            while width - x >= 16
            {
                let keys = Math.Simd.load(source + x)
                combined |= keys

                // The shuffle zeroes positions with bit 7 set and looks up the low nibble.
                let bankBits = cast #bit(Math.Simd.U16x8, keys) << 3
                let lo       = keys | (cast #bit(Math.Simd.U8x16, bankBits) & highBit)
                let hi       = lo ^ highBit
                let red      = Math.Simd.shuffle(low[0], lo) | Math.Simd.shuffle(high[0], hi)
                let green    = Math.Simd.shuffle(low[1], lo) | Math.Simd.shuffle(high[1], hi)
                let blue     = Math.Simd.shuffle(low[2], lo) | Math.Simd.shuffle(high[2], hi)
                let alpha    = HAS_ALPHA ? ((keys != transparent) | allOpaque) : zero
                let output   = target + x * Step
                PackedPixel.writeSmallPaletteHalf!{HAS_ALPHA}(Swag.makeSlice(output, 8 * Step), Math.Simd.interleaveLow(red, green), Math.Simd.interleaveLow(blue, alpha))
                PackedPixel.writeSmallPaletteHalf!{HAS_ALPHA}(Swag.makeSlice(output + 8 * Step, 8 * Step), Math.Simd.interleaveHigh(red, green), Math.Simd.interleaveHigh(blue, alpha))
                x += 16
            }

            for tail in x until width
            {
                let key    = source[tail]
                let color  = packed[key]
                let output = target + tail * Step
                #static if HAS_ALPHA
                {
                    cast([*] u32, output)[0] = color
                }
                else
                {
                    cast([*] u16, output)[0] = cast(u16, color & 0xFFFF)
                    output[2] = cast(u8, color >> 16)
                }

                combinedTail |= key
            }
        }

        if combinedTail >= 32 or Math.Simd.anyTrue((combined & Math.Simd.splat(0xE0_u8)) != zero)
        {
            fail InvalidFormatError{"GIF palette index is out of range"}
        }
    }
}
