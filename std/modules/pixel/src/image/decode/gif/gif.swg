//! Format: Graphics Interchange Format (GIF87a/GIF89a) decoder component.
//! Supported: Global/local palettes, transparency, interlacing, disposal, timing, loops, and sequential animation frames.
//! Not supported: Unknown extension labels and malformed or truncated sub-block streams.
//! Role: This file owns decoder state and top-level GIF parsing.
//
// @LICENCE: LicenseRef-Public-Domain
// @ORIGIN: gifdec, https://github.com/lecram/gifdec
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /THIRDPARTY.md#gifdec

#global #[Swag.StrictSafety]
#global namespace Gif

using Swag, Core, Core.Errors

private
{
    struct Palette
    {
        size: s32

        #[Swag.View]
        colors: [..] const u8 = []     // Three bytes per color.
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
    private
    {
        reader:    ImageReader
        nextIndex: u32     // Frame that the next call gives.
    }
}

public impl Decoder
{
    // Opens an animated GIF for sequential frame decoding.
    //
    // The decoder owns a copy of `buffer`; the caller may release its input after this call.
    mtd open(buffer: [..] const u8) fail
        where ends me
    {
        var reader = try ImageReader.decodeAnimationWith!{SetDecoder}(buffer, {})
        Swag.drop(me, 1)
        Swag.init(me, 1)
        .reader = #move reader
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
        where ends .reader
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
    data:         [..] const u8 = []     // The first sub-block of the indices, and all that follows it.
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
    // Count of the indices that the stream stores.
    mtd const storedSize()->u64 => cast(u64, .storedWidth) * .storedHeight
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

// Reads the blocks of a stream: the logical screen, then one frame after the other.
struct Parser
{
    width:     u16         // Width of the logical screen.
    height:    u16         // Height of the logical screen.
    loopCount: u16         // Loop count from the animation extension, zero for endless.
    gce:       Gce         // Graphic control extension attached to the next frame.
    gct:       Palette     // Global color table of the stream.
    hasImage:  bool        // At least one image descriptor was read.
    bgIndex:   u8          // Background color index of the logical screen.

    #[Swag.View]
    stream: [..] const u8 = []     // The bytes not read yet.
    hasLoopExtension: bool
}

impl Parser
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

    #[Swag.Propagate]
    mtd init(buffer: [..] const u8) fail
        where .gct.colors keeps buffer
        where .stream keeps buffer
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

        let start = buffer.count - .stream.count
        let size  = 3_u64 * cast(u64, .gct.size)
        .seek(size)
        .gct.colors = buffer[start until start + size]
    }

    #[Swag.Inline]
    mtd openCanvas(buffer: [..] const u8, options: DecodeOptions)->Color fail
        where .stream keeps buffer
        where .gct.colors keeps buffer
    {
        try .init(buffer)
        try options.checkImage(.width, .height, .RGBA8)
        if .bgIndex < .gct.size
        {
            let color = .gct.colors[cast(u64, .bgIndex) * 3 to]
            return {r: color[0], g: color[1], b: color[2], a: 255}
        }

        return {a: 0}
    }
}

struct SetDecoder
{
    parser:  Parser
    frames:  Array!{IndexedFrame}
    indices: Array!{u8}     // Palette indices of the last decoded frame, in encoded row order.
    validatedThrough: s32 = -1
}

private func clearTransparentMargins(canvas: *Image, frame: *const IndexedFrame)
{
    let pixels = canvas.pixels.toSlice()
    let stride = cast(u64, canvas.rowStride)
    let below  = cast(u64, (canvas.height - frame.y - frame.height))
    let start  = pixels[below * stride until (below + frame.height) * stride]
    Slice.clear(pixels[0 until below * stride])
    Slice.clear(pixels[(below + frame.height) * stride until (below + frame.height + frame.y) * stride])

    let left = cast(u64, frame.x) * 4
    let end  = left + cast(u64, frame.width) * 4
    if left or end != stride
    {
        for y in frame.height
        {
            let row = start[y * stride until (y + 1) * stride]
            Slice.clear(row[0 until left])
            Slice.clear(row[end until stride])
        }
    }
}

impl IImageDecoder for SetDecoder
{
    mtd impl format()->ImageFormat => {"GIF - Graphics Interchange Format", ".gif"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        // The parser shows the buffer, which this decoder must not keep.
        var set:   SetDecoder
        let background = try set.parser.openCanvas(buffer, options)
        var first: IndexedFrame
        while not first.width
        {
            let next = try set.parser.getFrame()
            if not next.valid
            {
                fail InvalidFormatError{"image container has no representative image"}
            }

            first = next.frame
            try first.check(options)
        }

        // Later frame descriptors still participate in container validation and limits.
        var count = 1_u64
        try options.checkFrameCount(count)
        while true
        {
            let skipped = try set.parser.getFrame()
            if not skipped.valid
            {
                break
            }

            try skipped.frame.check(options)
            count += skipped.frame.width ? 1 : 0
            try options.checkFrameCount(count)
        }

        let indexed = ref first
        let format: PixelFormat = options.decodePixels and not indexed.control.transparency ? .RGB8 : .RGBA8
        var result: #returntype
        result.init(set.parser.width, set.parser.height, format)
        if not options.decodePixels
        {
            return result
        }

        set.frames.add(first)
        try set.decodeFrame(0)
        result.allocPixels()
        if indexed.width != set.parser.width or indexed.height != set.parser.height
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
        let target = result.pixels[cast(u64, bottom) * cast(u64, result.rowStride) + cast(u64, indexed.x) * result.bytesPerPixel to]
        try IndexedFrame.writePixels(set.indices.toSlice(), indexed, target, result.rowStride, result.pixelFormat == .RGBA8, clearTransparent: true)
        return result
    }
}

impl IImageSetDecoder for SetDecoder
{
    mtd impl open(buffer: [..] const u8, options: DecodeOptions)->ImageSetInfo fail
        where ends .frames
        where .frames keeps buffer
        where .parser.stream keeps buffer
        where .parser.gct.colors keeps buffer
    {
        .validatedThrough = -1
        var frames: Array!{IndexedFrame}
        var result: #returntype
        result.background   = try .parser.openCanvas(buffer, options)
        result.canvasWidth  = .parser.width
        result.canvasHeight = .parser.height

        while true
        {
            let next = try .parser.getFrame()
            if not next.valid
            {
                break
            }

            let indexed = next.frame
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
            try options.checkFrameCount(frames.count + 1)
            frames.add(indexed)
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

        .frames = #move frames
        result.loopCount = .parser.hasLoopExtension ? (.parser.loopCount ? cast(u32, .parser.loopCount) + 1 : 0) : 1
        return result
    }

    mtd impl readFrame(index: u32, options: DecodeOptions)->Image fail
        where ends .indices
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
            try .decodeFrame(index)
            result.allocPixels()
            try IndexedFrame.writePixels(.indices.toSlice(), indexed, result.pixels.toSlice(), result.rowStride, result.pixelFormat == .RGBA8, clearTransparent: false)
        }

        return result
    }
}

impl SetDecoder
{
    // Reads the indices of the part of a frame that lies on the canvas.
    private mtd decodeFrame(index: u32) fail
        where ends .indices
    {
        .indices.resizeUninitialized(.frames[index].storedSize() + 3)
        try IndexedFrame.decodeIndices(.indices.toSlice(), ref .frames[index])
        if .frames[index].isClipped()
        {
            .indices = IndexedFrame.clipIndices(.indices.toSlice(), ref .frames[index])
        }
        else
        {
            .indices.truncate(.frames[index].storedSize())
        }
    }
}

#[Swag.Inline]
private func writeGatheredColors!{HAS_ALPHA: bool}(target: [..] u8, offset: u64, table: [..] const u32, keys: Math.Simd.U32x4)
{
    let pixels = cast #bit(Math.Simd.U8x16, Slice.gather(table, keys))
    #static if HAS_ALPHA
    {
        Slice.storeAt(target, offset, pixels)
    }
    else
    {
        Image.storeLow12(target[offset until offset + 12], Math.Simd.shuffle(pixels, PackedPixel.PaletteDropAlpha))
    }
}

impl IndexedFrame
{
    #[Swag.NoInline]
    private func compactPaletteSize!{ALLOW_32: bool}(indices: [..] const u8, indexed: *const IndexedFrame)->s32
    {
        let paletteSize = indexed.palette.size
        let count       = indices.count
        if paletteSize <= 16 or indexed.lzwMode != .CopyPrefixes or indexed.width < 64 or count < 8192
        {
            return paletteSize
        }

        // Highly compressed frames can use just the first colors of a larger padded palette.
        let zero = Math.Simd.splat(0_u8)
        const Limit = ALLOW_32 ? 32 : 16
        let high     = Math.Simd.splat(ALLOW_32 ? 0xE0_u8 : 0xF0_u8)
        var combined = zero
        var offset: u64
        while count - offset >= 64
        {
            let block = indices[offset until offset + 64]
            let group = Slice.loadAt!{Math.Simd.U8x16}(block, 0) | Slice.loadAt!{Math.Simd.U8x16}(block, 16) |
                        Slice.loadAt!{Math.Simd.U8x16}(block, 32) | Slice.loadAt!{Math.Simd.U8x16}(block, 48)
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

    func writePixels(indices: [..] const u8, indexed: *const IndexedFrame, pixels: [..] u8, stride: s32, hasAlpha, clearTransparent: bool) fail
    {
        let palette     = ref indexed.palette
        let paletteSize = IndexedFrame.compactPaletteSize!{true}(indices, indexed)
        let colors      = palette.colors
        let alphaMask   = hasAlpha ? 0xFF000000_u32 : 0
        var packed: [256] u32
        for paletteIndex in paletteSize
        {
            let color = colors[cast(u64, paletteIndex) * 3 until cast(u64, paletteIndex) * 3 + 3]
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
            try IndexedFrame.writeSmallPalettePixels(indices, ref reduced, pixels, stride, hasAlpha, packed)
            return
        }

        // A full palette covers every possible index and needs no separate range scan.
        if paletteSize == 256 and width >= 64
        {
            let table = packed[0 to]
            if hasAlpha
            {
                IndexedFrame.writeFullPalettePixels!{true}(indices, indexed, pixels, stride, table)
            }
            else
            {
                IndexedFrame.writeFullPalettePixels!{false}(indices, indexed, pixels, stride, table)
            }

            return
        }

        if paletteSize == 32 and width >= 64 and cast(u64, width) * cast(u64, height) >= 256
        {
            let table = packed[0 to]
            if hasAlpha
            {
                try IndexedFrame.writeBankedPalettePixels!{true}(indices, indexed, pixels, stride, table)
            }
            else
            {
                try IndexedFrame.writeBankedPalettePixels!{false}(indices, indexed, pixels, stride, table)
            }

            return
        }

        var combinedIndices = 0_u8
        for y in height
        {
            let source = indices[cast(u64, y) * cast(u64, width) until cast(u64, y + 1) * cast(u64, width)]
            let row    = indexed.interlaced and not indexed.isClipped() ? IndexedFrame.interlacedLineIndex(height, y) : y
            let first  = cast(u64, height - row - 1) * cast(u64, stride)
            let target = pixels[first until first + cast(u64, width) * (hasAlpha ? 4_u64 : 3_u64)]
            if hasAlpha
            {
                for x in width
                {
                    let paletteIndex = source[x]
                    Slice.storeAt(target, cast(u64, x) * 4, packed[paletteIndex])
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
                    Slice.storeAt(target, cast(u64, x) * 3, packed[paletteIndex])
                    combinedIndices |= paletteIndex
                }

                let paletteIndex = source[lastX]
                let color        = packed[paletteIndex]
                let last         = target[cast(u64, lastX) * 3 until cast(u64, lastX) * 3 + 3]
                Slice.storeAt(last, 0, cast(u16, color & 0xFFFF))
                last[2]         = cast(u8, (color >> 16))
                combinedIndices |= paletteIndex
            }
        }

        // GIF palette sizes are powers of two, so any index with a high bit is out of range.
        if combinedIndices >= palette.size
        {
            fail InvalidFormatError{"GIF palette index is out of range"}
        }
    }

    #[Swag.NoInline]
    private func writeSmallPalettePixels(indices: [..] const u8, indexed: *const IndexedFrame, pixels: [..] u8, stride: s32, hasAlpha: bool, packed: [..] const u32) fail
    {
        let paletteSize = indexed.palette.size
        let width       = cast(s32, indexed.width)
        let height      = cast(s32, indexed.height)
        let step        = hasAlpha ? 4_u64 : 3_u64

        var tables = PackedPixel.smallPaletteTables(packed[0 until cast(u64, paletteSize)])
        var combinedIndices = 0_u8
        var combinedVectors = Math.Simd.splat(0_u8)
        for y in height
        {
            let source = indices[cast(u64, y) * cast(u64, width) until cast(u64, y + 1) * cast(u64, width)]
            let row    = indexed.interlaced and not indexed.isClipped() ? IndexedFrame.interlacedLineIndex(height, y) : y
            let first  = cast(u64, height - row - 1) * cast(u64, stride)
            let target = pixels[first until first + cast(u64, width) * step]
            let start  = hasAlpha ? PackedPixel.writeSmallPaletteRow!{true}(source, target, width, tables, ref combinedVectors) :
                         PackedPixel.writeSmallPaletteRow!{false}(source, target, width, tables, ref combinedVectors)
            for x in start until width
            {
                let paletteIndex = source[x]
                let color        = packed[paletteIndex]
                let destination  = target[cast(u64, x) * step until (cast(u64, x) + 1) * step]
                if hasAlpha
                {
                    Slice.storeAt(destination, 0, color)
                }
                else
                {
                    Slice.storeAt(destination, 0, cast(u16, color & 0xFFFF))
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
    private func writeFullPalettePixels!{HAS_ALPHA: bool}(indices: [..] const u8, indexed: *const IndexedFrame, pixels: [..] u8, stride: s32, packed: [..] const u32)
    {
        const Step = HAS_ALPHA ? 4_u64 : 3_u64
        let width  = cast(s32, indexed.width)
        let height = cast(s32, indexed.height)
        for y in height
        {
            let source = indices[cast(u64, y) * cast(u64, width) until cast(u64, y + 1) * cast(u64, width)]
            let row    = indexed.interlaced and not indexed.isClipped() ? IndexedFrame.interlacedLineIndex(height, y) : y
            let first  = cast(u64, height - row - 1) * cast(u64, stride)
            let target = pixels[first until first + cast(u64, width) * Step]
            var x      = 0
            while width - x >= 16
            {
                let keys        = Slice.loadAt!{Math.Simd.U8x16}(source, x)
                let lo          = Math.Simd.widenLow(keys)
                let hi          = Math.Simd.widenHigh(keys)
                let destination = target[cast(u64, x) * Step until (cast(u64, x) + 16) * Step]
                writeGatheredColors!{HAS_ALPHA}(destination, 0, packed, Math.Simd.widenLow(lo))
                writeGatheredColors!{HAS_ALPHA}(destination, 4 * Step, packed, Math.Simd.widenHigh(lo))
                writeGatheredColors!{HAS_ALPHA}(destination, 8 * Step, packed, Math.Simd.widenLow(hi))
                writeGatheredColors!{HAS_ALPHA}(destination, 12 * Step, packed, Math.Simd.widenHigh(hi))
                x += 16
            }

            for i in x until width
            {
                let color       = packed[source[i]]
                let destination = target[cast(u64, i) * Step until (cast(u64, i) + 1) * Step]
                #static if HAS_ALPHA
                {
                    Slice.storeAt(destination, 0, color)
                }
                else
                {
                    Slice.storeAt(destination, 0, cast(u16, color & 0xFFFF))
                    destination[2] = cast(u8, (color >> 16))
                }
            }
        }
    }
}

impl SetDecoder
{
    private func compositeIndices(indices: [..] const u8, frame: IndexedFrame, canvas: *Image) fail
    {
        Swag.assert(canvas.pixelFormat == .RGBA8)
        var indexed = frame
        let bottom  = canvas.height - indexed.y - indexed.height
        let target  = canvas.pixels[cast(u64, bottom) * cast(u64, canvas.rowStride) + cast(u64, indexed.x) * 4 to]
        if not indexed.control.transparency and
           indexed.lzwMode == .CopyPrefixes and
           indexed.palette.size > 16
        {
            // Fewer colors are enough when every index is small.
            indexed.palette.size = IndexedFrame.compactPaletteSize!{false}(indices, ref indexed)
        }

        try IndexedFrame.compositeCanvasPixels(indices, ref indexed, target, canvas.rowStride)
    }

    // Expand directly on the animation canvas. GIF alpha either replaces or retains a pixel.
    mtd compositeFrame(index: u32, canvas: *Image) fail
        where ends .indices
    {
        try .decodeFrame(index)
        try SetDecoder.compositeIndices(.indices.toSlice(), .frames[index], canvas)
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
               frame.width == .parser.width and
               frame.height == .parser.height
            {
                return candidate
            }

            candidate -= 1
        }

        return next
    }
}

#[Swag.Inline]
private func compositeGatheredColors(target: [..] u8, offset: u64, table: [..] const u32, keys: Math.Simd.U32x4)
{
    let colors = cast #bit(Math.Simd.U32x4, Slice.gather(table, keys))
    let opaque = (colors >> 24) == Math.Simd.splat(255_u32)
    if Math.Simd.allTrue(opaque)
    {
        Slice.storeAt(target, offset, colors)
    }
    else
    {
        let previous = Slice.loadAt!{Math.Simd.U32x4}(target, offset)
        let visible  = (previous >> 24) != Math.Simd.splat(0_u32)
        Slice.storeAt(target, offset, (colors & opaque) | (previous & visible & ~opaque))
    }
}

impl IndexedFrame
{
    #[Swag.NoInline]
    private func hasMostlyTransparentBlocks(indices: [..] const u8, indexed: *const IndexedFrame)->bool
    {
        if not indexed.control.transparency or indexed.width < 64 or indices.count < 8192
        {
            return false
        }

        let transparent = Math.Simd.splat(indexed.control.tindex)
        let sampleStep  = indices.count / 8
        var empty       = 0_u32
        for probe in 8
        {
            let offset = sampleStep * probe + sampleStep / 2
            empty += cast(u32, Math.Simd.allTrue(Slice.loadAt!{Math.Simd.U8x16}(indices, offset) == transparent))
        }

        return empty >= 6
    }

    func compositeCanvasPixels(indices: [..] const u8, indexed: *const IndexedFrame, pixels: [..] u8, stride: s32) fail
    {
        let palette = ref indexed.palette
        let colors  = palette.colors
        var packed: [256] u32
        for paletteIndex in palette.size
        {
            let color = colors[cast(u64, paletteIndex) * 3 until cast(u64, paletteIndex) * 3 + 3]
            packed[paletteIndex] = cast(u32, color[0]) | (cast(u32, color[1]) << 8) |
                                   (cast(u32, color[2]) << 16) | 0xFF000000
        }

        let width  = cast(s32, indexed.width)
        let height = cast(s32, indexed.height)
        let table  = packed[0 to]
        if indexed.control.transparency
        {
            packed[indexed.control.tindex] = 0
        }
        else
        {
            if palette.size <= 16 and width >= 32 and cast(u64, width) * cast(u64, height) >= 256
            {
                try IndexedFrame.writeSmallPalettePixels(indices, indexed, pixels, stride, true, table)
                return
            }

            if palette.size == 256 and width >= 64
            {
                IndexedFrame.writeFullPalettePixels!{true}(indices, indexed, pixels, stride, table)
                return
            }
        }

        if IndexedFrame.hasMostlyTransparentBlocks(indices, indexed)
        {
            if palette.size == 256
            {
                try IndexedFrame.compositePalettePixels!{false, true}(indices, indexed, pixels, stride, table)
            }
            else
            {
                try IndexedFrame.compositePalettePixels!{true, true}(indices, indexed, pixels, stride, table)
            }

            return
        }

        if palette.size == 256
        {
            try IndexedFrame.compositePalettePixels!{false, false}(indices, indexed, pixels, stride, table)
        }
        else
        {
            try IndexedFrame.compositePalettePixels!{true, false}(indices, indexed, pixels, stride, table)
        }
    }

    #[Swag.NoInline]
    private func compositePalettePixels!{CHECK_BOUNDS: bool, SKIP_TRANSPARENT: bool}(indices: [..] const u8, indexed: *const IndexedFrame, pixels: [..] u8, stride: s32, packed: [..] const u32) fail
    {
        let width           = cast(s32, indexed.width)
        let height          = cast(s32, indexed.height)
        let transparent     = Math.Simd.splat(indexed.control.tindex)
        var combinedVectors = Math.Simd.splat(0_u8)
        var combinedTail: u8
        for y in height
        {
            let source = indices[cast(u64, y) * cast(u64, width) until cast(u64, y + 1) * cast(u64, width)]
            let row    = indexed.interlaced and not indexed.isClipped() ? IndexedFrame.interlacedLineIndex(height, y) : y
            let first  = cast(u64, height - row - 1) * cast(u64, stride)
            let target = pixels[first until first + cast(u64, width) * 4]
            var x      = 0
            while width >= 64 and width - x >= 16
            {
                let keys = Slice.loadAt!{Math.Simd.U8x16}(source, x)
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

                let lo    = Math.Simd.widenLow(keys)
                let hi    = Math.Simd.widenHigh(keys)
                let block = target[cast(u64, x) * 4 until cast(u64, x) * 4 + 64]
                compositeGatheredColors(block, 0, packed, Math.Simd.widenLow(lo))
                compositeGatheredColors(block, 16, packed, Math.Simd.widenHigh(lo))
                compositeGatheredColors(block, 32, packed, Math.Simd.widenLow(hi))
                compositeGatheredColors(block, 48, packed, Math.Simd.widenHigh(hi))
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
                    Slice.storeAt(target, cast(u64, i) * 4, color)
                }
                else if target[cast(u64, i) * 4 + 3] == 0
                {
                    Slice.storeAt(target, cast(u64, i) * 4, 0_u32)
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

impl IndexedFrame
{
    #[Swag.NoInline]
    private func writeBankedPalettePixels!{HAS_ALPHA: bool}(indices: [..] const u8, indexed: *const IndexedFrame, pixels: [..] u8, stride: s32, packed: [..] const u32) fail
    {
        const Step = HAS_ALPHA ? 4_u64 : 3_u64
        let width       = cast(s32, indexed.width)
        let height      = cast(s32, indexed.height)
        let low         = PackedPixel.smallPaletteTables(packed[0 until 16])
        let high        = PackedPixel.smallPaletteTables(packed[16 until 32])
        let transparent = Math.Simd.splat(indexed.control.tindex)
        let allOpaque   = Math.Simd.splat(indexed.control.transparency ? 0_u8 : 255_u8)
        let highBit     = Math.Simd.splat(128_u8)
        let zero        = Math.Simd.splat(0_u8)
        var combined    = zero
        var combinedTail: u8
        for y in height
        {
            let source = indices[cast(u64, y) * cast(u64, width) until cast(u64, y + 1) * cast(u64, width)]
            let row    = indexed.interlaced and not indexed.isClipped() ? IndexedFrame.interlacedLineIndex(height, y) : y
            let first  = cast(u64, height - row - 1) * cast(u64, stride)
            let target = pixels[first until first + cast(u64, width) * Step]
            var x      = 0
            while width - x >= 16
            {
                let keys = Slice.loadAt!{Math.Simd.U8x16}(source, x)
                combined |= keys

                // The shuffle zeroes positions with bit 7 set and looks up the low nibble.
                let bankBits = cast #bit(Math.Simd.U16x8, keys) << 3
                let lo       = keys | (cast #bit(Math.Simd.U8x16, bankBits) & highBit)
                let hi       = lo ^ highBit
                let red      = Math.Simd.shuffle(low[0], lo) | Math.Simd.shuffle(high[0], hi)
                let green    = Math.Simd.shuffle(low[1], lo) | Math.Simd.shuffle(high[1], hi)
                let blue     = Math.Simd.shuffle(low[2], lo) | Math.Simd.shuffle(high[2], hi)
                let alpha    = HAS_ALPHA ? ((keys != transparent) | allOpaque) : zero
                let output   = target[cast(u64, x) * Step until (cast(u64, x) + 16) * Step]
                PackedPixel.writeSmallPaletteHalf!{HAS_ALPHA}(output[0 until 8 * Step], Math.Simd.interleaveLow(red, green), Math.Simd.interleaveLow(blue, alpha))
                PackedPixel.writeSmallPaletteHalf!{HAS_ALPHA}(output[8 * Step until 16 * Step], Math.Simd.interleaveHigh(red, green), Math.Simd.interleaveHigh(blue, alpha))
                x += 16
            }

            for tail in x until width
            {
                let key    = source[tail]
                let color  = packed[key]
                let output = target[cast(u64, tail) * Step until (cast(u64, tail) + 1) * Step]
                #static if HAS_ALPHA
                {
                    Slice.storeAt(output, 0, color)
                }
                else
                {
                    Slice.storeAt(output, 0, cast(u16, color & 0xFFFF))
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
