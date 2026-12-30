using Swag, Core, Core.Errors

#[Swag.Inline]
internal func normalizedByteLanes(samples: Math.Simd.U32x4)->Math.Simd.F32x4
{
    using Math.Simd
    let integer = cast #bit(F32x4, (samples | splat(0x4B00_0000_u32))) - splat(8388608_f32)
    return integer / splat(255_f32)
}

// Meaning of an image within its container.
public enum ImageFrameKind
{
    Still         // A representative still image.
    Animation     // A timed update to the animation canvas.
    Page          // An independent document page.
    Variant       // An alternative image, such as an icon size.
    Layer         // A document layer.
    Texture       // A texture level, array layer, cube face, or depth slice.
    Mask          // The grayscale mask of the document layer with the same layer index.
    Channel       // An extra grayscale channel of a document picture, such as a saved selection or a spot ink.
}

// How a document layer combines with the layers below it.
public enum ImageLayerBlend
{
    Normal
    PassThrough     // A group whose layers blend with the picture below the group.
    Dissolve
    Darken
    Multiply
    ColorBurn
    LinearBurn
    DarkerColor
    Lighten
    Screen
    ColorDodge
    LinearDodge
    LighterColor
    Overlay
    SoftLight
    HardLight
    VividLight
    LinearLight
    PinLight
    HardMix
    Difference
    Exclusion
    Subtract
    Divide
    Hue
    Saturation
    Color
    Luminosity
    Unknown     // The document names a mode that is not listed here.
}

// Describes how a document shows one of its layers. Decoded layers and masks keep their stored samples.
public struct ImageLayerState
{
    public
    {
        opacity:        f32 = 1     // Opacity of the whole layer, from zero to one.
        fillOpacity:    f32 = 1     // Opacity of the pixels without the layer's effects, from zero to one.
        blend:          ImageLayerBlend
        isHidden:       bool        // The layer itself is hidden. A visible layer can still be in a hidden group.
        isClipped:      bool        // The layer shows only over the first layer below it that is not clipped.
        hasEffects:     bool        // The document stores effects, such as shadows, that decoding does not apply.
        isMaskDisabled: bool        // The document stores a mask and does not apply it.
        isMaskInverted: bool        // The mask hides the pixels where it is white.
        isMaskJoined:   bool        // The mask includes the vector mask of the layer.
        isMaskAdjusted: bool        // The document fades or softens a mask, which decoding does not apply.
        maskOutside:    f32 = 1     // Value of the mask outside its rectangle, from zero to one.

        maskDensity:       f32 = 1     // Strength of the painted mask, from zero to one.
        maskFeather:       f32         // Blur of the painted mask, in pixels.
        vectorMaskDensity: f32 = 1     // Strength of the vector mask, from zero to one.
        vectorMaskFeather: f32         // Blur of the vector mask, in pixels.
    }
}

// Describes what a document uses an extra channel of its picture for. Decoded channels keep their stored samples.
public struct ImageChannelState
{
    public
    {
        isInk:    bool                 // The channel prints a spot ink. White samples are bare paper. Other channels are selections.
        isMasked: bool                 // The document paints the color over the areas that the selection leaves out.
        color:    Color = {a: 255}     // Color that shows the ink or the selection, black when the document does not tell.
        opacity:  f32   = 1            // Opacity of that color, from zero to one. A clear ink lets the inks below it through.
    }
}

// Canvas operation performed after an animation frame's duration expires.
public enum ImageDisposal
{
    Keep           // Retain the displayed frame.
    Background     // Clear the frame rectangle to the animation background.
    Previous       // Restore the canvas from before the frame.
}

// How an animation frame updates its rectangle.
public enum ImageBlend
{
    Replace     // Replace every pixel, including transparent pixels.
    Over        // Composite straight alpha over the preceding canvas.
}

// Source selected to create a bounded image preview.
public enum ImagePreviewDecodeKind
{
    NativeReduced          // The codec decoded reduced samples before any final resize.
    FullDecodeFallback     // The codec decoded the full image; a resize may have followed.
}

// Owns a bounded image preview and reports how the codec produced it.
public struct ImagePreview
{
    public
    {
        image:      Image     // Owned preview pixels and metadata.
        decodeKind: ImagePreviewDecodeKind     // Whether the codec reduced samples before resizing.
    }
}

// Describes one image without allocating its pixels.
public struct ImageFrameInfo
{
    public
    {
        kind:            ImageFrameKind           // Role in the container; only Animation frames are timed.
        width:           s32                      // Width of the decoded frame rectangle in pixels.
        height:          s32                      // Height of the decoded frame rectangle in pixels.
        x:               s32                      // Left edge in canvas coordinates, measured from the top left.
        y:               s32                      // Top edge in canvas coordinates, measured from the top left.
        pixelFormat:     PixelFormat = .RGBA8     // Storage format returned by the frame decoder.
        durationSeconds: f64                      // Encoded display duration; zero means unspecified.
        disposal:        ImageDisposal            // Operation after displaying an animation frame.
        blend:           ImageBlend               // Operation when displaying an animation frame.
        level:           u32                      // Zero-based texture mip level.
        layer:           u32                      // Zero-based texture array layer, document layer or document channel.
        face:            u32                      // Cube face in +X, -X, +Y, -Y, +Z, -Z order.
        depthSlice:      u32                      // Zero-based slice at this mip level.
        name:            String                   // Optional owned page, layer, or part name.
        layerState:      ImageLayerState          // Opacity, blending and mask rules of a Layer or Mask frame.
        channelState:    ImageChannelState        // Role and color of a Channel frame.
    }
}

// Owns a container's image index and animation presentation rules.
public struct ImageSetInfo
{
    public
    {
        frames:              Array!{ImageFrameInfo}     // Images in encoded order, with texture indices identifying subresources.
        canvasWidth:         s32                        // Animation canvas width; zero for an independent image set.
        canvasHeight:        s32                        // Animation canvas height; zero for an independent image set.
        loopCount:           u32   = 1                  // Total animation plays; zero means unlimited.
        background:          Color = {a: 0}             // Color used when clearing an animation canvas; transparent by default.
        representativeIndex: u32                        // Image selected by a still-image view of the container.
        isAnimationDropped:  bool                       // Whether damaged animation data was ignored, which leaves the still picture.
    }
}

// Optional decoder interface for containers with multiple images.
//
// Register the same type through [[Pixel.Image.registerDecoder]]. The reader owns the
// encoded storage and keeps this decoder at a stable address until it closes.
public interface IImageSetDecoder
{
    // Indexes all images without decoding their pixels, borrowing `buffer` until the next open or destruction.
    mtd open(buffer: [..] const u8, options: DecodeOptions)->ImageSetInfo fail
        where me keeps buffer
        where ends me
        where waits

    // Decodes an indexed image rectangle, without animation compositing; any valid index may be requested.
    mtd readFrame(index: u32, options: DecodeOptions)->Image fail
        where ends me
        where waits
}

struct ImageRegion
{
    x, y: s32
    width, height: s32
    step: s32
}

impl ImageRegion
{
    mtd const sampleWidth()->s32        => (.width - 1) / .step + 1
    mtd const sampleHeight()->s32       => (.height - 1) / .step + 1
    mtd const sampleX(column: s32)->s32 => .x + cast(s32, Math.min(cast(s64, column) * .step + .step / 2, .width - 1))
    mtd const sampleY(row: s32)->s32    => .y + cast(s32, Math.min(cast(s64, row) * .step + .step / 2, .height - 1))
}

interface IImageRegionDecoder
{
    mtd const supportsRegion(buffer: [..] const u8, index: u32)->bool
    mtd const decodeRegion(buffer: [..] const u8, index: u32, region: ImageRegion, options: DecodeOptions)->Image fail
}

interface IImageCompressedTextureDecoder
{
    mtd readCompressed(target: *CompressedTextureSource, buffer: [..] const u8, index: u32, frame: ImageFrameInfo, options: DecodeOptions)->bool fail
        where ends target.blocks
        where ends me
}

interface IImagePreviewDecoder
{
    // Returns false without changing `target` when native preview decoding is unavailable.
    mtd decodePreview(target: *Image, buffer: [..] const u8, index: u32, sourceWidth, sourceHeight, maximumSide: s32, options: DecodeOptions)->bool fail
        where target keeps me
        where ends target
        where waits
}

internal func decodedPixelByteCount(width, height: s32, format: PixelFormat)->u64 fail
{
    let pixels = cast(u64, width) * cast(u64, height)
    switch format
    {
    case .Yuv420, .Yuv422, .Yuv444:
        let chromaWidth  = cast(u64, format.chromaWidth(width))
        let chromaHeight = cast(u64, format.chromaHeight(height))
        return pixels + 2 * chromaWidth * chromaHeight

    default:
        let bytesPerPixel = cast(u64, format.bitsPerPixel() / 8)
        if bytesPerPixel and pixels > Swag.U64.Max / bytesPerPixel
        {
            fail UnsupportedFormatError{"image exceeds the retained byte limit"}
        }

        return pixels * bytesPerPixel
    }
}

// Owns encoded input and decodes individual images through a format-neutral interface.
//
// Animation reads return complete composited canvases. Independent pages, variants,
// layers, and texture subresources retain their own dimensions and pixel format.
// Forward animation reads reuse the preceding canvas; seeking backwards replays from
// the beginning. Decoded frames are not cached. Returned images own their pixels and
// survive subsequent reads or closing the reader. A failed read resets animation state.
//
// ```swag
// var reader = try ImageReader.load("animation.webp")
// for index in reader.info.frames.count
// {
//     var image = try reader.read(cast(u32, index))
// }
// ```
#[Swag.NoCopy]
public struct ImageReader
{
    public readonly info: ImageSetInfo     // Indexed images; valid until close or replacement of the reader.
    bytes:                Array!{u8}
    mapping:              File.MappedRegion
    decoder:              maybe *void
    decoderType:          maybe *const TypeInfoStruct
    decoderAllocator:     maybe IAllocator
    single:               maybe IImageDecoder
    multiple:             maybe IImageSetDecoder
    options:              DecodeOptions     // What the decoder receives.
    colors:               DecodeOptions     // What the caller asked for.
    canvas:               Image
    previous:             Array!{u8}
    lastIndex:            s32 = -1
}

impl ImageReader
{
    mtd const addRetainedBytes(total: *u64, bytes: u64) fail
    {
        if bytes > Swag.U64.Max - deref total
        {
            fail UnsupportedFormatError{"image exceeds the retained byte limit"}
        }

        deref total += bytes
    }

    mtd const retainedBytes()->u64 fail
    {
        var total = .mapping.isOpen() ? .encoded().count : .bytes.capacity
        if let decoderType = .decoderType
        {
            try .addRetainedBytes(ref total, cast(u64, decoderType.sizeof))
        }

        let frameSize = cast(u64, #sizeof(ImageFrameInfo))
        if .info.frames.capacity > Swag.U64.Max / frameSize
        {
            fail UnsupportedFormatError{"image exceeds the retained byte limit"}
        }

        try .addRetainedBytes(ref total, .info.frames.capacity * frameSize)
        for frame in .info.frames
        {
            try .addRetainedBytes(ref total, frame.name.capacity)
        }

        try .addRetainedBytes(ref total, .canvas.pixels.capacity)
        try .addRetainedBytes(ref total, .previous.capacity)
        let metadataSize = cast(u64, #sizeof(ImageMetadata))
        if .canvas.metadata.count > Swag.U64.Max / metadataSize
        {
            fail UnsupportedFormatError{"image exceeds the retained byte limit"}
        }

        try .addRetainedBytes(ref total, .canvas.metadata.count * metadataSize)
        for record in .canvas.metadata
        {
            try .addRetainedBytes(ref total, record.tag.capacity)
            try .addRetainedBytes(ref total, record.value.capacity)
        }

        return total
    }

    mtd const checkAdditionalRetainedBytes(bytes: u64) fail
    {
        try .options.checkRetainedBytes(try .retainedBytes(), bytes)
    }

    mtd const checkFrameAllocation(frame: ImageFrameInfo) fail
    {
        if .options.decodePixels
        {
            try .checkAdditionalRetainedBytes(try decodedPixelByteCount(frame.width, frame.height, frame.pixelFormat))
        }
    }

    mtd const checkDecodedFrame(image: *const Image) fail
    {
        let value         = deref image
        let pixelBytes    = .options.decodePixels ? value.pixels.capacity : 0_u64
        let metadataBytes = try .metadataByteCount(value.metadata.toSlice())
        if metadataBytes > Swag.U64.Max - pixelBytes
        {
            fail UnsupportedFormatError{"image exceeds the retained byte limit"}
        }

        try .options.checkRetainedBytes(try .retainedBytes(), pixelBytes + metadataBytes)
    }

    mtd const metadataByteCount(metadata: [..] const ImageMetadata)->u64 fail
    {
        let recordSize = cast(u64, #sizeof(ImageMetadata))
        if metadata.count > Swag.U64.Max / recordSize
        {
            fail UnsupportedFormatError{"image exceeds the retained byte limit"}
        }

        var bytes = metadata.count * recordSize
        for record in metadata
        {
            if record.tag.capacity > Swag.U64.Max - bytes
            {
                fail UnsupportedFormatError{"image exceeds the retained byte limit"}
            }

            bytes += record.tag.capacity
            if record.value.capacity > Swag.U64.Max - bytes
            {
                fail UnsupportedFormatError{"image exceeds the retained byte limit"}
            }

            bytes += record.value.capacity
        }

        return bytes
    }

    mtd const checkMetadataAllocation(metadata: [..] const ImageMetadata) fail
    {
        let bytes = try .metadataByteCount(metadata)
        if bytes > Swag.U64.Max / 2
        {
            fail UnsupportedFormatError{"image exceeds the retained byte limit"}
        }

        try .checkAdditionalRetainedBytes(bytes * 2)
    }

    mtd const encoded()->[..] const u8
    {
        return .mapping.isOpen() ? .mapping.bytes() : .bytes.toSlice()
    }

    mtd release()
        where ends .decoder
    {
        if .decoder
        {
            let type = unwrap .decoderType
            if type.opDrop
            {
                type.opDrop(.decoder)
            }

            Memory.free(.decoder, cast(u64, type.sizeof), .decoderAllocator)
            .decoder = null
            .decoderAllocator = null
        }
    }

    mtd clearRectangle(frame: ImageFrameInfo)
    {
        let bottom = .canvas.height - frame.y - frame.height
        let stride = cast(u64, .canvas.rowStride)
        let size   = cast(u64, .canvas.bytesPerPixel)
        let target = .canvas.pixels.toSlice()[cast(u64, bottom) * stride + cast(u64, frame.x) * size to]
        let color  = .info.background
        if .canvas.pixelFormat == .RGBA8
        {
            let packed = cast(u32, color.r) | (cast(u32, color.g) << 8) |
                         (cast(u32, color.b) << 16) | (cast(u32, color.a) << 24)
            for y in frame.height
            {
                let row = target[cast(u64, y) * stride to][until cast(u64, frame.width) * 4]
                for x in row.count / 4
                {
                    Slice.storeAt(row, x * 4, packed)
                }
            }

            return
        }

        let value = .canvas.sampleValue(color)
        for y in frame.height
        {
            let row = target[cast(u64, y) * stride to][until cast(u64, frame.width) * size]
            for x in frame.width
            {
                writePixelValue(row[cast(u64, x) * size to][until size], .canvas.pixelFormat, value)
            }
        }
    }

    mtd copyPreviousRectangle!{SAVE: bool}(frame: ImageFrameInfo) fail
    {
        let bottom   = .canvas.height - frame.y - frame.height
        let stride   = cast(u64, .canvas.rowStride)
        let rowBytes = cast(u64, frame.width) * .canvas.bytesPerPixel
        let bytes    = rowBytes * cast(u64, frame.height)
        let canvas   = .canvas.pixels.storage() + cast(u64, bottom) * stride + cast(u64, frame.x) * .canvas.bytesPerPixel

        #static if SAVE
        {
            if bytes > .previous.capacity
            {
                try .checkAdditionalRetainedBytes(bytes - .previous.capacity)
            }

            .previous.resizeUninitialized(bytes)
            try .checkAdditionalRetainedBytes(0)
        }

        let previous = .previous.storage()
        if rowBytes == stride
        {
            #static if SAVE
            {
                Memory.copy(previous, canvas, bytes)
            }
            else
            {
                Memory.copy(canvas, previous, bytes)
            }

            return
        }

        for y in cast(u64, frame.height)
        {
            let canvasRow   = canvas + y * stride
            let previousRow = previous + y * rowBytes
            #static if SAVE
            {
                Memory.copy(previousRow, canvasRow, rowBytes)
            }
            else
            {
                Memory.copy(canvasRow, previousRow, rowBytes)
            }
        }
    }

    #[Swag.Inline]
    func blendOver(source, behind: PixelValue)->PixelValue
    {
        let remainder = behind.a * (1 - source.a)
        let alpha     = source.a + remainder
        if alpha > 0
        {
            let red   = (source.r * source.a + behind.r * remainder) / alpha
            let green = (source.g * source.a + behind.g * remainder) / alpha
            let blue  = (source.b * source.a + behind.b * remainder) / alpha
            return {red, green, blue, alpha}
        }

        return {0, 0, 0, 0}
    }

    #[Swag.Inline]
    func blendRgba8Divide!{Shift: u32}(source, behind, sourceWeight, behindWeight, divisor, reciprocal, bias: Math.Simd.U32x4)->Math.Simd.U32x4
    {
        let sourceByte = (source >> Shift) & 255_u32
        let behindByte = (behind >> Shift) & 255_u32
        let numerator  = sourceByte * sourceWeight + behindByte * behindWeight + bias

        // The rounded numerator is below 2^24 and at most 255.5 times
        // the divisor, so its product with the Q24 reciprocal fits in a dword.
        let estimate = (numerator * reciprocal) >> 24
        let residual = numerator - estimate * divisor
        return (estimate - (residual >= divisor)) << Shift
    }

    #[Swag.Inline]
    func blendRgba8Lanes(source, behind: Math.Simd.U32x4)->Math.Simd.U32x4
    {
        using Math.Simd
        let sourceAlpha  = source >> 24
        let behindAlpha  = behind >> 24
        let sourceWeight = sourceAlpha * 255_u32
        let behindWeight = behindAlpha * (splat(255_u32) - sourceAlpha)
        let alpha        = sourceWeight + behindWeight
        let divisor      = Swag.max(alpha, splat(1_u32))
        let lanes        = cast([4] u32, divisor)
        const ReciprocalScale = 0x00FF_FFFF_u32
        let reciprocal = cast(U32x4, [ReciprocalScale / lanes[0], ReciprocalScale / lanes[1],
                                      ReciprocalScale / lanes[2], ReciprocalScale / lanes[3]])
        let bias = alpha >> 1

        // The input to the multiply is at most 65,152, within the exact range of division by 255.
        let roundedAlpha = ((alpha + 127_u32) * 0x8081_u32) >> 23
        return blendRgba8Divide!{0}(source, behind, sourceWeight, behindWeight, divisor, reciprocal, bias) |
               blendRgba8Divide!{8}(source, behind, sourceWeight, behindWeight, divisor, reciprocal, bias) |
               blendRgba8Divide!{16}(source, behind, sourceWeight, behindWeight, divisor, reciprocal, bias) |
               (roundedAlpha << 24)
    }

    #[Swag.Inline]
    func blendRgba8Channel!{Shift: u32}(source, behind, sourceWeight, behindWeight, alpha: u32)->u32
    {
        let sourceByte = (source >> Shift) & 255
        let behindByte = (behind >> Shift) & 255
        let numerator  = sourceByte * sourceWeight + behindByte * behindWeight
        return ((numerator + alpha / 2) / alpha) << Shift
    }

    #[Swag.Inline]
    func blendRgba8Pixel(source, behind: u32)->u32
    {
        let sourceAlpha = source >> 24
        let behindAlpha = behind >> 24
        if not sourceAlpha
        {
            return behindAlpha ? behind : 0
        }

        if sourceAlpha == 255 or not behindAlpha
        {
            return source
        }

        // The weights share a denominator of 255 squared. Cancel it for each color so
        // exact half-byte values round up regardless of floating-point contraction.
        let sourceWeight = sourceAlpha * 255
        let behindWeight = behindAlpha * (255 - sourceAlpha)
        let alpha        = sourceWeight + behindWeight
        return blendRgba8Channel!{0}(source, behind, sourceWeight, behindWeight, alpha) |
               blendRgba8Channel!{8}(source, behind, sourceWeight, behindWeight, alpha) |
               blendRgba8Channel!{16}(source, behind, sourceWeight, behindWeight, alpha) |
               (((alpha + 127) / 255) << 24)
    }

    func blendRgba8Row(source: [..] const u8, target: [..] u8, width: u64)
    {
        let zero    = Math.Simd.splat(0_u32)
        let maximum = Math.Simd.splat(255_u32)
        var x: u64
        while width - x >= 4
        {
            let colors = Slice.loadAt!{Math.Simd.U32x4}(source, x * 4)
            let alpha  = colors >> 24
            let opaque = alpha == maximum
            let behind = Slice.loadAt!{Math.Simd.U32x4}(target, x * 4)
            if Math.Simd.bitmask(opaque | (alpha == zero)) == 0xF
            {
                // A transparent source retains visible destination colors and clears hidden RGB.
                let visible = (behind >> 24) != zero
                Slice.storeAt(target, x * 4, (colors & opaque) | (behind & visible & ~opaque))
            }
            else
            {
                Slice.storeAt(target, x * 4, blendRgba8Lanes(colors, behind))
            }

            x += 4
        }

        for pixel in x until width
        {
            Slice.storeAt(target, pixel * 4, blendRgba8Pixel(Slice.loadAt!{u32}(source, pixel * 4), Slice.loadAt!{u32}(target, pixel * 4)))
        }
    }

    // Source-over on clear pixels only needs to discard RGB for fully transparent source pixels.
    func copyOverTransparentRgba8(source: [..] const u8, target: [..] u8, width: u64)
    {
        using Math.Simd
        let zero = splat(0_u32)
        var x: u64
        while width - x >= 4
        {
            let colors = Slice.loadAt!{U32x4}(source, x * 4)
            Slice.storeAt(target, x * 4, colors & ((colors >> 24) != zero))
            x += 4
        }

        for pixel in x until width
        {
            let color = Slice.loadAt!{u32}(source, pixel * 4)
            Slice.storeAt(target, pixel * 4, color >> 24 ? color : 0_u32)
        }
    }

    mtd composite(frame: ImageFrameInfo, image: Image, transparentBackground = false) fail
    {
        try .validateDecodedFrame(frame, image)
        let linear  = image.colorEncoding == .Linear
        let encodes = linear and not .canvas.pixelFormat.isFloat()
        if linear and not encodes
        {
            .canvas.setColorEncoding(.Linear)
        }

        let bottom       = .canvas.height - frame.y - frame.height
        let stride       = cast(u64, .canvas.rowStride)
        let size         = cast(u64, .canvas.bytesPerPixel)
        let width        = cast(u64, frame.width)
        let start        = .canvas.pixels.toSlice()[cast(u64, bottom) * stride + cast(u64, frame.x) * size to]
        let pixels       = image.pixels.toSlice()
        let packedCanvas = .canvas.pixelFormat == .RGBA8 and image.alphaMode == .Straight
        for y in frame.height
        {
            let source = pixels[cast(u64, y) * cast(u64, image.rowStride) to][until image.rowStride]
            let target = start[cast(u64, y) * stride to][until width * size]
            if packedCanvas and image.pixelFormat == .RGBA8
            {
                if frame.blend == .Replace
                {
                    Slice.copy(target, source)
                }
                else if transparentBackground
                {
                    copyOverTransparentRgba8(source, target, width)
                }
                else
                {
                    blendRgba8Row(source, target, width)
                }

                continue
            }

            if packedCanvas and image.pixelFormat == .RGB8
            {
                expandRgb8Alpha(source, target, width, false)
                continue
            }

            for x in width
            {
                let input  = source[x * image.bytesPerPixel to][until image.bytesPerPixel]
                let output = target[x * size to][until size]
                var value  = readLogicalPixelValue(input, image.pixelFormat, image.alphaMode)
                if encodes
                {
                    value = encodeLight(value, .canvas.pixelFormat)
                }

                if frame.blend == .Over and value.a < 1
                {
                    value = blendOver(value, readPixelValue(output, .canvas.pixelFormat))
                }

                writePixelValue(output, .canvas.pixelFormat, value)
            }
        }
    }

    mtd validateDecodedFrame(frame: ImageFrameInfo, image: Image) fail
    {
        if image.width != frame.width or
           image.height != frame.height or
           image.pixelFormat != frame.pixelFormat or
           (.options.decodePixels and not image.isValid())
        {
            fail InvalidFormatError{"decoded frame does not match its image index"}
        }
    }

    mtd const animationCanvasFormat()->PixelFormat
    {
        for frame in .info.frames where frame.kind == .Animation and frame.pixelFormat.bitDepth() > 8
        {
            return .RGBA16
        }

        return .RGBA8
    }
}

public impl ImageReader
{
    // Releases the decoder and all owned storage automatically.
    mtd opDrop() { .release() }

    // Closes the reader; repeated calls are harmless.
    mtd close()
        where ends me
    {
        Swag.drop(me, 1)
        Swag.init(me, 1)
    }

    // Reports whether encoded input is open.
    mtd const isOpen()->bool => .decoder != null

    // Indexes an owned copy of encoded bytes, selecting the decoder by content and the `fileName` hint.
    //
    // A unique registered signature takes precedence over the extension; the extension breaks ties
    // and is the fallback for formats without a distinctive signature. Unsupported, ambiguous, or
    // malformed input reports `fail`. Still-only registered decoders automatically appear as a
    // one-image set. Limits apply before frame decoding. The first frame represents animated containers;
    // icon containers retain their largest-entry representative selection.
    // [[Pixel.DecodeOptions.maxRetainedBytes]] estimates the reader's encoded input, public index,
    // decoder value, and active animation buffers. Decoder-private indexes and scratch storage
    // are not included.
    func decode(fileName: string, bytes: [..] const u8, options: DecodeOptions = {})->ImageReader fail
        where result from nothing
    {
        try checkEncodedInput(bytes.count, options)

        let found = try Image.selectDecoder(fileName, bytes)

        var result: #returntype
        result.bytes.add(bytes)
        try options.checkRetainedBytes(result.bytes.capacity, 0)
        try result.indexImages(found.type, options)
        return result
    }

    // Indexes the images without decoding their pixels or embedded metadata.
    //
    // The encoded bytes are borrowed for this call. The returned index owns its frame information.
    func probe(fileName: string, bytes: [..] const u8, options: DecodeOptions = {})->ImageSetInfo fail
        where result from nothing
    {
        try checkEncodedInput(bytes.count, options)
        let found = try Image.selectDecoder(fileName, bytes)
        var headerOptions = options
        headerOptions.decodePixels   = false
        headerOptions.decodeMetadata = false
        var reader: ImageReader
        try reader.indexImages(found.type, headerOptions, bytes)
        return #move reader.info
    }

    private func checkEncodedInput(size: u64, options: DecodeOptions) fail
    {
        if options.maxInputBytes and size > options.maxInputBytes
        {
            fail UnsupportedFormatError{"image exceeds the encoded byte limit"}
        }

        try options.checkRetainedBytes(0, size)
    }

    internal func decodeAnimationWith!{T}(bytes: [..] const u8, options: DecodeOptions)->ImageReader fail
        where result from nothing
    {
        if options.maxInputBytes and bytes.count > options.maxInputBytes
        {
            fail UnsupportedFormatError{"image exceeds the encoded byte limit"}
        }

        var result: #returntype
        result.bytes.add(bytes)
        let decoder = result.createDecoder(#typeof(T), options)
        result.multiple = cast(*T, decoder)
        try result.indexImages()
        return result
    }

    private mtd createDecoder(decoderType: *const TypeInfoStruct, options: DecodeOptions)->*void
    {
        .options          = options.withoutDisplayColors()
        .colors           = options
        .decoderType      = decoderType
        .decoderAllocator = Swag.getContext().allocator
        .decoder          = Memory.new(decoderType, .decoderAllocator)
        return .decoder
    }

    internal mtd indexImages(decoderType: *const TypeInfoStruct, options: DecodeOptions, borrowed: maybe [..] const u8 = null) fail
        where .decoderType keeps decoderType
    {
        let decoder = .createDecoder(decoderType, options)
        .multiple = Swag.makeInterface(decoder, decoderType, IImageSetDecoder)
        if not .multiple
        {
            .single = unwrap Swag.makeInterface(decoder, decoderType, IImageDecoder)
        }

        try .indexImages(borrowed)
    }

    private mtd indexImages(borrowed: maybe [..] const u8 = null) fail
    {
        let bytes      = borrowed orelse .encoded()
        let inputBytes = borrowed != null ? bytes.count : 0_u64
        try .checkAdditionalRetainedBytes(inputBytes)
        if .multiple
        {
            .info = try .multiple.open(bytes, .options)
        }
        else
        {
            var probeOptions = .options
            probeOptions.decodePixels   = false
            probeOptions.decodeMetadata = false
            let probe = try (unwrap .single).decode(bytes, probeOptions)
            .info.frames.add({width: probe.width, height: probe.height, pixelFormat: probe.pixelFormat})
        }

        if .info.frames.isEmpty() or .info.representativeIndex >= .info.frames.count
        {
            fail InvalidFormatError{"image container has no representative image"}
        }

        try .options.checkFrameCount(.info.frames.count)
        for frame in .info.frames
        {
            try .options.checkImage(frame.width, frame.height, frame.pixelFormat)
            if frame.kind == .Animation
            {
                try .options.checkImage(.info.canvasWidth, .info.canvasHeight, frame.pixelFormat.bitDepth() > 8 ? .RGBA16 : .RGBA8)
                if frame.x < 0 or
                   frame.y < 0 or
                   frame.x > .info.canvasWidth - frame.width or
                   frame.y > .info.canvasHeight - frame.height
                {
                    fail InvalidFormatError{"animation frame lies outside its canvas"}
                }
            }
        }

        try .checkAdditionalRetainedBytes(inputBytes)
    }

    // Loads a file into owned storage and indexes its images using content and the filename hint.
    #[Swag.Propagate]
    func load(fileName: string, options: DecodeOptions = {})->ImageReader fail
        where result from nothing
    {
        var file = File.MappedFile.open(fileName)
        if options.maxInputBytes and file.size() > options.maxInputBytes
        {
            fail UnsupportedFormatError{"image exceeds the encoded byte limit"}
        }

        options.checkRetainedBytes(0, file.size())

        let region = file.mapAll()
        return decode(fileName, region.bytes(), options)
    }

    // Indexes a read-only file mapping without copying the encoded input into heap storage.
    //
    // On Windows the mapping allows replacement of the path and prevents opening the backing
    // file for writing until the reader closes. On Linux the reader maps an owned temporary
    // snapshot which is copied at open and reclaimed on close. The file must stay unchanged
    // while a snapshot is taken. The mapped content selects the decoder, with the extension as a
    // tie-breaker and fallback. Use [[Pixel.ImageReader.load]] to own a heap copy.
    func map(fileName: string, options: DecodeOptions = {})->ImageReader fail
        where result from nothing
    {
        var file = try File.MappedFile.open(fileName, share: .Read | .Delete)
        let size = try file.size()
        if options.maxInputBytes and size > options.maxInputBytes
        {
            fail UnsupportedFormatError{"image exceeds the encoded byte limit"}
        }

        try options.checkRetainedBytes(0, size)

        #static if #os == Swag.TargetOs.Linux
        {
            let limit = options.maxInputBytes ? Math.min(options.maxInputBytes, Swag.U64.Max - 1) + 1 : Swag.U64.Max
            file = try File.MappedFile.openSnapshot(fileName, limit)
            if options.maxInputBytes and try file.size() > options.maxInputBytes
            {
                fail UnsupportedFormatError{"image exceeds the encoded byte limit"}
            }
        }

        var result: #returntype
        result.mapping = try file.mapAll()
        try options.checkRetainedBytes(result.mapping.bytes().count, 0)
        let found = try Image.selectDecoder(fileName, result.mapping.bytes())
        try result.indexImages(found.type, options)
        return result
    }

    // Reports whether `index` supports decoding individual regions without decoding the entire image.
    //
    // Returns false if the reader is closed, pixel decoding is disabled, or the index is out of range.
    mtd const canReadRegion(index: u32)->bool
    {
        if not .decoder or not .options.decodePixels or index >= .info.frames.count
        {
            return false
        }

        let decoder = Swag.makeInterface(.decoder, unwrap .decoderType, IImageRegionDecoder)
        return decoder != null and decoder.supportsRegion(.encoded(), index)
    }

    // Decodes pixels in a rectangle measured from the indexed image's top-left corner.
    //
    // The result owns its pixels. Its metadata holds the color profile at most. `step` selects the centre
    // pixel in each `step`-wide and `step`-high block, clamped to the last pixel of a partial
    // block. Output dimensions round up. The full rectangle must be inside the image and
    // all dimensions and `step` must be positive. Fails if regional decoding is unavailable,
    // an argument is invalid, or the requested data is malformed or truncated.
    // Concurrent region reads are safe while the reader stays open and unchanged.
    mtd const readRegion(index: u32, x, y, width, height: s32, step = 1_s32)->Image fail
    {
        if not .canReadRegion(index)
        {
            fail UnsupportedFormatError{"image does not support regional decoding"}
        }

        let frame = ref .info.frames[index]
        if x < 0 or
           y < 0 or
           width <= 0 or
           height <= 0 or
           step <= 0 or
           x > frame.width - width or
           y > frame.height - height
        {
            fail InvalidFormatError{"region lies outside the image"}
        }

        if .options.decodePixels
        {
            let outputWidth  = (width - 1) / step + 1
            let outputHeight = (height - 1) / step + 1
            let bytes        = try decodedPixelByteCount(outputWidth, outputHeight, frame.pixelFormat)
            try .checkAdditionalRetainedBytes(bytes)
        }

        let decoder = unwrap Swag.makeInterface(.decoder, unwrap .decoderType, IImageRegionDecoder)
        var image   = try decoder.decodeRegion(.encoded(), index, {x, y, width, height, step}, .options)
        try .checkDecodedFrame(ref image)
        .colors.finishColors(ref image)
        return image
    }

    // Decodes an image and fits it inside a square pixel bound without upscaling.
    //
    // A codec may decode reduced samples natively; unsupported layouts use a full-decode resize
    // fallback. The result reports the selected path in `decodeKind`. Native previews may use an
    // additional resize to fit `maximumSide`, and their pixels need not match a full decode followed
    // by resizing. This operation is distinct from [[Pixel.ImageReader.readRegion]], which samples
    // centre pixels from a requested rectangle. Pixel decoding must be enabled in the reader's
    // [[Pixel.DecodeOptions]]. The result owns its pixels and metadata.
    mtd readPreview(index: u32, maximumSide: s32, mode = Image.ResizeMode.Bicubic)->ImagePreview fail
    {
        if not .decoder or index >= .info.frames.count
        {
            fail InvalidFormatError{"image index is outside the open container"}
        }

        if maximumSide <= 0
        {
            fail InvalidFormatError{"preview maximum side must be positive"}
        }

        if not .options.decodePixels
        {
            fail UnsupportedFormatError{"preview decoding requires pixel decoding"}
        }

        let frame          = ref .info.frames[index]
        var image: Image
        var decodeKind     = ImagePreviewDecodeKind.FullDecodeFallback
        let previewDecoder = Swag.makeInterface(.decoder, unwrap .decoderType, IImagePreviewDecoder)
        if previewDecoder
        {
            let reducedWidth  = (frame.width - 1) / 4 + 1
            let reducedHeight = (frame.height - 1) / 4 + 1
            let reducedBytes  = try decodedPixelByteCount(reducedWidth, reducedHeight, frame.pixelFormat)
            try .checkAdditionalRetainedBytes(reducedBytes)

            if try previewDecoder.decodePreview(ref image, .encoded(), index, frame.width, frame.height, maximumSide, .options)
            {
                if not image.isValid() or
                   image.width > frame.width or
                   image.height > frame.height or
                   image.pixelFormat != frame.pixelFormat
                {
                    fail InvalidFormatError{"preview decoder returned inconsistent image data"}
                }

                try .checkDecodedFrame(ref image)
                .colors.finishColors(ref image)
                decodeKind = ImagePreviewDecodeKind.NativeReduced
            }
            else
            {
                image = try .readFrame(index, composeAnimation: true)
            }
        }
        else
        {
            image = try .readFrame(index, composeAnimation: true)
        }

        if Math.max(image.width, image.height) > maximumSide
        {
            let outputWidth = image.width >= image.height ? maximumSide :
                              Math.max(1, cast(s32, cast(s64, image.width) * maximumSide / image.height))
            let outputHeight = image.height >= image.width ? maximumSide :
                               Math.max(1, cast(s32, cast(s64, image.height) * maximumSide / image.width))
            let sourceBytes     = try decodedPixelByteCount(image.width, image.height, image.pixelFormat)
            let outputBytes     = try decodedPixelByteCount(outputWidth, outputHeight, image.pixelFormat)
            var additionalBytes = sourceBytes
            try .addRetainedBytes(ref additionalBytes, outputBytes)
            try .addRetainedBytes(ref additionalBytes, try .metadataByteCount(image.metadata.toSlice()))
            try .checkAdditionalRetainedBytes(additionalBytes)
            image.fitInside(maximumSide, maximumSide, mode)
        }

        var result: #returntype
        result.image      = #move image
        result.decodeKind = decodeKind
        return result
    }

    // Decodes a zero-based image index, failing for a closed reader or an out-of-range index.
    mtd read(index: u32)->Image fail => try .readFrame(index, composeAnimation: true)

    // Copies one block-compressed texture subresource into owned compressed storage.
    //
    // The returned blocks remain valid after this reader closes. DDS DXT1/DXT3/DXT5, unsigned
    // BC4U/ATI1 and BC5U/ATI2, and DXGI 71/72 (BC1), 74/75 (BC2), 77/78 (BC3), 80 (BC4),
    // 83 (BC5), and 98/99 (BC7) are exposed; 72, 75, 78, and 99 are sRGB variants. KTX2 exposes
    // BC1 through BC5 and BC7 levels, Vulkan 147/148 (ETC2 RGB8), 151/152 (ETC2 RGBA8), and
    // 157/158 (ASTC 4x4) levels, including Zstandard/ZLIB supercompression and available sRGB
    // variants, and transcodes BasisLZ (ETC1S) and UASTC images to the block format
    // [[Pixel.DecodeOptions.transcodeTarget]] selects. Other formats, unsupported KTX2 supercompression, or ordinary image containers
    // fail with [[Core.Errors.UnsupportedFormatError]].
    // KTX2 BC1 RGB/RGBA variants and DDS DXT1 alpha declarations are retained, along with alpha
    // association metadata. The payload allocation is checked against [[Pixel.DecodeOptions.maxRetainedBytes]].
    mtd const readCompressedTexture(index: u32)->CompressedTextureSource fail
    {
        if not .decoder or index >= .info.frames.count
        {
            fail InvalidFormatError{"image index is outside the open container"}
        }

        let decoder = Swag.makeInterface(.decoder, unwrap .decoderType, IImageCompressedTextureDecoder)
        if not decoder
        {
            fail UnsupportedFormatError{"image container does not expose supported compressed texture blocks"}
        }

        let frame = ref .info.frames[index]

        // Sixteen-byte blocks are the largest currently exposed, so this conservative limit check
        // happens before the decoder copies any payload.
        let expectedBytes = try compressedTextureMaxByteCount(frame.width, frame.height)
        try .checkAdditionalRetainedBytes(expectedBytes)

        var result: CompressedTextureSource
        if not try decoder.readCompressed(ref result, .encoded(), index, frame, .options)
        {
            fail UnsupportedFormatError{"image subresource does not expose supported compressed texture blocks"}
        }

        try .checkAdditionalRetainedBytes(result.retainedCapacity())
        return result
    }

    internal mtd readFrame(index: u32, composeAnimation: bool)->Image fail
    {
        if not .decoder or index >= .info.frames.count
        {
            fail InvalidFormatError{"image index is outside the open container"}
        }

        let multiple = .multiple
        if not multiple
        {
            let single = unwrap .single
            try .checkFrameAllocation(.info.frames[index])
            var image = try single.decode(.encoded(), .options)
            try .checkDecodedFrame(ref image)
            try .validateDecodedFrame(.info.frames[index], image)
            .colors.finishColors(ref image)
            return image
        }

        if not composeAnimation or .info.frames[index].kind != .Animation
        {
            try .checkFrameAllocation(.info.frames[index])
            var image = try multiple.readFrame(index, .options)
            try .checkDecodedFrame(ref image)
            try .validateDecodedFrame(.info.frames[index], image)
            .colors.finishColors(ref image)
            return image
        }

        if not .options.decodePixels
        {
            let frame = try multiple.readFrame(index, .options)
            try .checkDecodedFrame(ref frame)
            try .validateDecodedFrame(.info.frames[index], frame)
            try .options.checkRetainedBytes(try .retainedBytes(), try .metadataByteCount(frame.metadata.toSlice()))
            var result: #returntype
            result.init(.info.canvasWidth, .info.canvasHeight, .animationCanvasFormat())
            result.metadata = frame.metadata
            return result
        }

        var succeeded = false
        defer if not succeeded
        {
            .lastIndex = -1
        }

        let gif    = .decoderType == #typeof(Gif.SetDecoder) ? cast(*Gif.SetDecoder, .decoder) : null
        let png    = .decoderType == #typeof(Png.Decoder) ? cast(*Png.Decoder, .decoder) : null
        let target = cast(s32, index)
        let reset  = .lastIndex < 0 or target < .lastIndex
        let next   = reset ? 0 : .lastIndex + 1
        var replay = next
        if next < target
        {
            if let decoder = gif
            {
                replay = decoder.replayFrame(target, next)
            }
            else if let decoder = png
            {
                replay = decoder.replayFrame(target, next)
            }
        }

        if reset
        {
            let format      = .animationCanvasFormat()
            let canvasBytes = try decodedPixelByteCount(.info.canvasWidth, .info.canvasHeight, format)
            try .checkAdditionalRetainedBytes(canvasBytes)
            .canvas = Image.create(.info.canvasWidth, .info.canvasHeight, format)
            try .checkAdditionalRetainedBytes(0)
            if replay == next
            {
                .canvas.fill(.info.background)
            }

            .lastIndex = -1
        }

        if replay > next
        {
            if let decoder = gif
            {
                try decoder.compositeFrame(cast(u32, replay), ref .canvas)
                .canvas.metadata.clear()
            }
            else
            {
                try .checkFrameAllocation(.info.frames[replay])
                var image = try multiple.readFrame(cast(u32, replay), .options)
                try .checkDecodedFrame(ref image)
                .colors.finishColors(ref image)
                try .composite(.info.frames[replay], image)
                try .checkMetadataAllocation(image.metadata.toSlice())
                .canvas.metadata = image.metadata
                try .checkDecodedFrame(ref image)
            }

            .lastIndex = replay
        }

        while .lastIndex < cast(s32, index)
        {
            var transparentBackground = .lastIndex < 0 and not .info.background.a
            if .lastIndex >= 0
            {
                let prior = ref .info.frames[cast(u32, .lastIndex)]
                switch prior.disposal
                {
                case .Keep:
                    break

                case .Background:
                    .clearRectangle(deref prior)
                    transparentBackground = not .info.background.a and
                                            prior.x == 0 and
                                            prior.y == 0 and
                                            prior.width == .canvas.width and
                                            prior.height == .canvas.height

                case .Previous:
                    try .copyPreviousRectangle!{false}(deref prior)
                }
            }

            let current    = cast(u32, (.lastIndex + 1))
            let descriptor = ref .info.frames[current]
            if descriptor.disposal == .Previous
            {
                try .copyPreviousRectangle!{true}(deref descriptor)
            }

            if gif
            {
                try gif.compositeFrame(current, ref .canvas)
                .canvas.metadata.clear()
            }
            else
            {
                try .checkFrameAllocation(deref descriptor)
                var image = try multiple.readFrame(current, .options)
                try .checkDecodedFrame(ref image)
                .colors.finishColors(ref image)
                try .composite(deref descriptor, image, transparentBackground)
                try .checkMetadataAllocation(image.metadata.toSlice())
                .canvas.metadata = image.metadata
                try .checkDecodedFrame(ref image)
            }

            .lastIndex += 1
        }

        succeeded = true
        try .checkAdditionalRetainedBytes(0)
        return .canvas
    }
}
