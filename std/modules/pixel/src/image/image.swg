#global #[Swag.StrictSafety]
#global public

using Swag, Core, Core.Serialization

// Owns a two-dimensional, tightly packed pixel buffer.
//
// Pixels are stored row by row without padding in the format given by [[Pixel.PixelFormat]].
// The buffer is bottom-up: its first row is the bottom row of the picture. Coordinates taken by
// image operations, such as [[Pixel.Image.pixelColor]] and [[Pixel.Image.crop]], are top-left.
// Copying an image copies its owned byte array; temporary working storage is never shared.
//
// ## Example
//
// ```swag
// var image = Image.create(64, 64, .RGBA8)
// image.fill(Color.fromRgb(18, 24, 32))
// ```
struct Image
{
    public
    {
        #[Core.Serialization.Key("pixels")]
        pixels: Array!{u8}     // Owned pixel bytes, bottom row first.

        #[Core.Serialization.Key("metadata")]
        metadata: Array!{ImageMetadata}     // Format-specific metadata preserved by compatible codecs and image-copying transforms.

        // Geometry and encoding of the pixel buffer. They are established together by 'create' and
        // the decoders, and every one of them is derived from the others: writing one on its own
        // would describe a buffer that does not exist.
        //
        // Explicit serialization keys keep these persisted names independent from future source
        // renames.

        readonly
        {
            #[Core.Serialization.Key("byteCount")]
            byteCount: u64     // Total pixel-buffer size, in bytes.

            #[Core.Serialization.Key("width")]
            width: s32     // Image width, in pixels.

            #[Core.Serialization.Key("height")]
            height: s32     // Image height, in pixels.

            #[Core.Serialization.Key("rowStride")]
            rowStride: s32     // Byte stride of one tightly packed row.

            #[Core.Serialization.Key("pixelFormat")]
            pixelFormat: PixelFormat     // Encoding of each pixel.

            #[Core.Serialization.Key("alphaMode")]
            alphaMode: AlphaMode     // Relationship between stored RGB and alpha samples.

            #[Core.Serialization.Key("colorEncoding")]
            colorEncoding: ColorEncoding     // What the color samples measure, as [[Pixel.Image.setColorEncoding]] states.

            #[Core.Serialization.Key("bitsPerPixel")]
            bitsPerPixel: u8     // Number of bits per pixel.

            #[Core.Serialization.Key("bytesPerPixel")]
            bytesPerPixel: u8     // Number of bytes per pixel.
        }
    }

    // Pixels that the last transform replaced, for the result of the next one. A copy of the image does not take them.
    #[Core.Serialization.NoSerialize]
    #[Swag.Owns]
    workingBuffer: maybe *Array!{u8}
}

// Size and format of an image, without its pixels. See [[Pixel.Image.transformPixels]].
struct ImageLayout
{
    width:         s32             // Image width, in pixels.
    height:        s32             // Image height, in pixels.
    rowStride:     s32             // Byte stride of one tightly packed row.
    pixelFormat:   PixelFormat     // Encoding of each pixel.
    alphaMode:     AlphaMode       // Relationship between stored RGB and alpha samples.
    bytesPerPixel: u8              // Number of bytes per pixel.
}

// One logical pixel in the representation used between storage formats.
// Integer formats map their full range to zero through one; floating-point formats retain
// finite values outside that range so HDR conversions do not clip until an integer target asks.
internal struct PixelValue
{
    r: f32
    g: f32
    b: f32
    a: f32 = 1
}

#[Swag.Inline]
internal func colorPixelValue(color: Color)->PixelValue => PixelValue{color.r / 255.0, color.g / 255.0, color.b / 255.0, color.a / 255.0}

internal func hslPixelValue(hue, saturation, lightness: f32)->PixelValue
{
    func hueComponent(m1, m2, hue: f32)->f32
    {
        var h = hue
        if h < 0
        {
            h += 1
        }

        if h > 1
        {
            h -= 1
        }

        if 6 * h < 1
        {
            return m1 + (m2 - m1) * h * 6
        }

        if 2 * h < 1
        {
            return m2
        }

        if 3 * h < 2
        {
            return m1 + (m2 - m1) * ((2.0 / 3.0) - h) * 6
        }

        return m1
    }

    let h = Math.saturate(hue)
    let s = Math.saturate(saturation)
    let l = Math.saturate(lightness)
    if s == 0
    {
        return PixelValue{l, l, l, 1}
    }

    let m2 = l < 0.5 ? l * (1 + s) : (l + s) - l * s
    let m1 = 2 * l - m2
    return PixelValue{hueComponent(m1, m2, h + 1.0 / 3.0), hueComponent(m1, m2, h), hueComponent(m1, m2, h - 1.0 / 3.0), 1}
}

#[Swag.Inline]
internal func normalizedToU8(value: f32)->u8
{
    if value != value
    {
        return 0
    }

    return cast(u8, Math.round(Math.clamp(value, 0.0, 1.0) * 255.0))
}

#[Swag.Inline]
internal func normalizedToU16(value: f32)->u16
{
    if value != value
    {
        return 0
    }

    return cast(u16, Math.round(Math.clamp(value, 0.0, 1.0) * 65535.0))
}

#[Swag.Inline]
internal func readPixelValue(source: [..] const u8, format: PixelFormat)->PixelValue
{
    var result: #returntype
    switch #complete format
    {
    case .Gray8:
        let value = cast(f32, source[0]) / 255.0
        result = PixelValue{value, value, value, 1}

    case .GrayAlpha8:
        let value = cast(f32, source[0]) / 255.0
        result = PixelValue{value, value, value, cast(f32, source[1]) / 255.0}

    case .Gray16, .GrayAlpha16:
        let value = cast(f32, Slice.loadAt!{u16}(source, 0)) / 65535.0
        result = PixelValue{value, value, value, format == .GrayAlpha16 ? cast(f32, Slice.loadAt!{u16}(source, 2)) / 65535.0 : 1}

    case .GrayF16, .GrayAlphaF16:
        let value = halfToFloat(Slice.loadAt!{u16}(source, 0))
        result = PixelValue{value, value, value, format == .GrayAlphaF16 ? halfToFloat(Slice.loadAt!{u16}(source, 2)) : 1}

    case .GrayF32, .GrayAlphaF32:
        let value = Slice.loadAt!{f32}(source, 0)
        result = PixelValue{value, value, value, format == .GrayAlphaF32 ? Slice.loadAt!{f32}(source, 4) : 1}

    case .BGR8:
        result = PixelValue{cast(f32, source[2]) / 255.0, cast(f32, source[1]) / 255.0, cast(f32, source[0]) / 255.0, 1}

    case .BGRA8:
        result = PixelValue{cast(f32, source[2]) / 255.0, cast(f32, source[1]) / 255.0, cast(f32, source[0]) / 255.0, cast(f32, source[3]) / 255.0}

    case .RGB8:
        result = PixelValue{cast(f32, source[0]) / 255.0, cast(f32, source[1]) / 255.0, cast(f32, source[2]) / 255.0, 1}

    case .RGBA8:
        result = PixelValue{cast(f32, source[0]) / 255.0, cast(f32, source[1]) / 255.0, cast(f32, source[2]) / 255.0, cast(f32, source[3]) / 255.0}

    case .RGB16:
        result = PixelValue{cast(f32, Slice.loadAt!{u16}(source, 0)) / 65535.0,
                            cast(f32, Slice.loadAt!{u16}(source, 2)) / 65535.0,
                            cast(f32, Slice.loadAt!{u16}(source, 4)) / 65535.0,
                            1}

    case .RGBA16:
        result = PixelValue{cast(f32, Slice.loadAt!{u16}(source, 0)) / 65535.0,
                            cast(f32, Slice.loadAt!{u16}(source, 2)) / 65535.0,
                            cast(f32, Slice.loadAt!{u16}(source, 4)) / 65535.0,
                            cast(f32, Slice.loadAt!{u16}(source, 6)) / 65535.0}

    case .RGBF16:
        result = PixelValue{halfToFloat(Slice.loadAt!{u16}(source, 0)),
                            halfToFloat(Slice.loadAt!{u16}(source, 2)),
                            halfToFloat(Slice.loadAt!{u16}(source, 4)),
                            1}

    case .RGBAF16:
        result = PixelValue{halfToFloat(Slice.loadAt!{u16}(source, 0)),
                            halfToFloat(Slice.loadAt!{u16}(source, 2)),
                            halfToFloat(Slice.loadAt!{u16}(source, 4)),
                            halfToFloat(Slice.loadAt!{u16}(source, 6))}

    case .RGBF32:
        result = PixelValue{Slice.loadAt!{f32}(source, 0), Slice.loadAt!{f32}(source, 4), Slice.loadAt!{f32}(source, 8), 1}

    case .RGBAF32:
        result = PixelValue{Slice.loadAt!{f32}(source, 0), Slice.loadAt!{f32}(source, 4), Slice.loadAt!{f32}(source, 8), Slice.loadAt!{f32}(source, 12)}

    case .Yuv420, .Yuv422, .Yuv444:
        Swag.assert(false, "a planar pixel cannot be read from packed storage")
    }

    return result
}

#[Swag.Inline]
internal func writePixelValue(destination: [..] u8, format: PixelFormat, value: PixelValue)
{
    switch #complete format
    {
    case .Gray8, .GrayAlpha8:
        destination[0] = normalizedToU8(value.r * 0.2126 + value.g * 0.7152 + value.b * 0.0722)
        if format == .GrayAlpha8
        {
            destination[1] = normalizedToU8(value.a)
        }

    case .Gray16, .GrayAlpha16:
        Slice.storeAt(destination, 0, normalizedToU16(value.r * 0.2126 + value.g * 0.7152 + value.b * 0.0722))
        if format == .GrayAlpha16
        {
            Slice.storeAt(destination, 2, normalizedToU16(value.a))
        }

    case .GrayF16, .GrayAlphaF16:
        Slice.storeAt(destination, 0, floatToHalf(value.r * 0.2126 + value.g * 0.7152 + value.b * 0.0722))
        if format == .GrayAlphaF16
        {
            Slice.storeAt(destination, 2, floatToHalf(value.a))
        }

    case .GrayF32, .GrayAlphaF32:
        Slice.storeAt(destination, 0, value.r * 0.2126 + value.g * 0.7152 + value.b * 0.0722)
        if format == .GrayAlphaF32
        {
            Slice.storeAt(destination, 4, value.a)
        }

    case .BGR8:
        destination[0] = normalizedToU8(value.b)
        destination[1] = normalizedToU8(value.g)
        destination[2] = normalizedToU8(value.r)

    case .BGRA8:
        destination[0] = normalizedToU8(value.b)
        destination[1] = normalizedToU8(value.g)
        destination[2] = normalizedToU8(value.r)
        destination[3] = normalizedToU8(value.a)

    case .RGB8, .RGBA8:
        destination[0] = normalizedToU8(value.r)
        destination[1] = normalizedToU8(value.g)
        destination[2] = normalizedToU8(value.b)
        if format == .RGBA8
        {
            destination[3] = normalizedToU8(value.a)
        }

    case .RGB16, .RGBA16:
        Slice.storeAt(destination, 0, normalizedToU16(value.r))
        Slice.storeAt(destination, 2, normalizedToU16(value.g))
        Slice.storeAt(destination, 4, normalizedToU16(value.b))
        if format == .RGBA16
        {
            Slice.storeAt(destination, 6, normalizedToU16(value.a))
        }

    case .RGBF16, .RGBAF16:
        Slice.storeAt(destination, 0, floatToHalf(value.r))
        Slice.storeAt(destination, 2, floatToHalf(value.g))
        Slice.storeAt(destination, 4, floatToHalf(value.b))
        if format == .RGBAF16
        {
            Slice.storeAt(destination, 6, floatToHalf(value.a))
        }

    case .RGBF32, .RGBAF32:
        Slice.storeAt(destination, 0, value.r)
        Slice.storeAt(destination, 4, value.g)
        Slice.storeAt(destination, 8, value.b)
        if format == .RGBAF32
        {
            Slice.storeAt(destination, 12, value.a)
        }

    case .Yuv420, .Yuv422, .Yuv444:
        Swag.assert(false, "a planar pixel cannot be written to packed storage")
    }
}

#[Swag.Inline]
internal func readLogicalPixelValue(source: [..] const u8, format: PixelFormat, alphaMode: AlphaMode)->PixelValue
{
    var result: #returntype = readPixelValue(source, format)
    if alphaMode == .Premultiplied
    {
        if result.a > 0
        {
            result.r /= result.a
            result.g /= result.a
            result.b /= result.a
        }
        else
        {
            result.r = 0
            result.g = 0
            result.b = 0
        }
    }

    return result
}

#[Swag.Inline]
// Reads a pixel of any packed format as a straight-alpha 8-bit color.
internal func logicalColorAt(source: [..] const u8, format: PixelFormat, alphaMode: AlphaMode, encoding: ColorEncoding)->Color
{
    var value = readLogicalPixelValue(source, format, alphaMode)
    if encoding == .Linear
    {
        value = encodeLight(value, .RGBA8)
    }

    with var result: #returntype
    {
        .r = normalizedToU8(value.r)
        .g = normalizedToU8(value.g)
        .b = normalizedToU8(value.b)
        .a = normalizedToU8(value.a)
    }

    return result
}

internal func writeLogicalPixelValue(destination: [..] u8, format: PixelFormat, alphaMode: AlphaMode, value: PixelValue)
{
    var stored = value
    if alphaMode == .Premultiplied
    {
        stored.r *= stored.a
        stored.g *= stored.a
        stored.b *= stored.a
    }

    writePixelValue(destination, format, stored)
}

impl Image
{
    // Reports whether the image has complete packed pixel storage matching its geometry.
    #[Swag.Inline]
    mtd const isValid()->bool
        where never writes
    {
        if not .pixels.buffer or
           .width <= 0 or
           .height <= 0 or
           not .pixelFormat.isPacked() or
           (not .pixelFormat.hasAlpha() and .alphaMode != .Straight) or
           (.colorEncoding == .Linear and not .pixelFormat.isFloat())
        {
            return false
        }

        let bitsPerPixel = .pixelFormat.bitsPerPixel()
        if bitsPerPixel == 0 or bitsPerPixel % 8 != 0
        {
            return false
        }

        let bytesPerPixel = cast(u8, bitsPerPixel / 8)
        if .bitsPerPixel != bitsPerPixel or .bytesPerPixel != bytesPerPixel
        {
            return false
        }

        let rowBytes = cast(u64, .width) * cast(u64, bytesPerPixel)
        if rowBytes > Swag.S32.Max or .rowStride != cast(s32, rowBytes)
        {
            return false
        }

        let byteCount = rowBytes * cast(u64, .height)
        return .byteCount == byteCount and .pixels.count == byteCount
    }

    // Creates a tightly packed image with positive dimensions.
    //
    // When `buffer` is provided, its bytes are copied into the new image, bottom row first. Its
    // length must exactly match the byte count implied by the dimensions and format. Otherwise
    // the pixel bytes are left uninitialized.
    // The function panics if the dimensions, format, alpha mode, or buffer length is invalid.
    //
    // ## Example
    //
    // ```swag
    // let pixels: [4] u8 = [255, 0, 0, 255]
    // let image = Image.create(1, 1, .RGBA8, pixels)
    // ```
    func create(width, height: s32, pixelFormat: PixelFormat, buffer: maybe [..] const u8 = null, alphaMode = AlphaMode.Straight)->Image
    {
        var result: #returntype
        result.init(width, height, pixelFormat, alphaMode)
        if buffer
        {
            if buffer.count != result.byteCount
            {
                Swag.panic("pixel buffer size does not match image geometry", #curlocation)
            }
        }

        result.allocPixels()
        if buffer
        {
            Slice.copy(result.pixels.toSlice(), buffer)
        }

        return result
    }

    // Converts an owned GPU readback in RGBA8, sRGB RGBA8 or RGBA32F to an image.
    //
    // Samples keep their native encoding. Pass `bottomUp` for rows already ordered like a
    // [[Pixel.Image]], such as a [[Gpu.IDevice.readTargetTexels]] result. They are adopted
    // without copying. Top-first rows, such as a [[Gpu.IDevice.readTextureTexels]] result,
    // are reversed. Fails if the format, geometry or byte count cannot form a packed image.
    func fromTexelReadback(readback: #move Gpu.TexelReadback, bottomUp: bool)->Image fail
    {
        var format: PixelFormat
        switch readback.format
        {
        case .Rgba8, .Rgba8Srgb: format = .RGBA8
        case .Rgba32Float:       format = .RGBAF32
        default: fail Errors.BadParameterError{"the readback format has no packed RGBA image representation"}
        }

        let rowBytes = cast(u64, readback.width) * readback.format.bytesPerTexel()
        if not readback.width or
           not readback.height or
           rowBytes > Swag.S32.Max or
           readback.height > Swag.S32.Max or
           readback.bytes.count != rowBytes * readback.height
        {
            fail Errors.BadParameterError{"the readback bytes do not match a packed image"}
        }

        var image = describe(cast(s32, readback.width), cast(s32, readback.height), format)
        image.pixels = #move readback.bytes
        if bottomUp
        {
            return image
        }

        return image.flipped()
    }

    // Describes a packed image without allocating pixel storage.
    //
    // Use this to return geometry from an [[Pixel.IImageDecoder]] when pixel decoding is disabled.
    // The function panics if the dimensions, format, or alpha mode is invalid.
    func describe(width, height: s32, pixelFormat: PixelFormat, alphaMode = AlphaMode.Straight)->Image
    {
        var result: #returntype
        result.init(width, height, pixelFormat, alphaMode)
        return result
    }

    // Allocates an image with the pixel format, alpha mode and color encoding of this one.
    internal mtd const createSimilar(width, height: s32)->Image
    {
        var result: #returntype = create(width, height, .pixelFormat, alphaMode: me.alphaMode)
        result.colorEncoding = .colorEncoding
        return result
    }

    // Releases temporary working storage when the image leaves scope.
    mtd opDrop()
        where drops Array!{u8}
        where ends .workingBuffer
    {
        Memory.delete(.workingBuffer)
    }

    // Detaches temporary working storage after copying the image.
    mtd opPostCopy()
    {
        .workingBuffer = null
    }

    // Visits every pixel in storage order.
    //
    // The injected `pixel` value is the address of the current pixel and `index` is
    // its zero-based ordinal in the buffer, bottom row first.
    #[Swag.Macro]
    func opVisit!{ptr: bool}(me, stmt: #code(var pixel, var index: u64))
    {
        var scan = pixels.buffer
        for idx in width * height
        {
            #inject(stmt, pixel = scan, index = idx)

            scan += bytesPerPixel
        }
    }

    // Initializes image geometry without allocating pixels.
    //
    // This resets `pixels`, metadata, and temporary storage. Call [[Pixel.Image.allocPixels]]
    // afterward, or supply storage through a higher-level creation operation.
    internal mtd init(width, height: s32, pixelFormat: PixelFormat, alphaMode = AlphaMode.Straight)
        where ends me
    {
        if width <= 0 or height <= 0
        {
            Swag.panic("invalid image dimensions", #curlocation)
        }

        let bitsPerPixel = pixelFormat.bitsPerPixel()
        if not pixelFormat.isPacked()
        {
            Swag.panic("an image requires a packed pixel format", #curlocation)
        }

        if not pixelFormat.hasAlpha() and alphaMode != .Straight
        {
            Swag.panic("a format without alpha cannot be premultiplied", #curlocation)
        }

        let bytesPerPixel = cast(u8, (bitsPerPixel >> 3))
        if width > 0x7FFFFFFF_s32 / cast(s32, bytesPerPixel)
        {
            Swag.panic("image row is too large", #curlocation)
        }

        .release()
        .width         = width
        .height        = height
        .pixelFormat   = pixelFormat
        .alphaMode     = alphaMode
        .bitsPerPixel  = bitsPerPixel
        .bytesPerPixel = bytesPerPixel
        .rowStride     = .width * .bytesPerPixel
        .byteCount     = cast(u64, .rowStride) * cast(u64, .height)
    }

    // Allocates the pixel buffer without initializing its bytes.
    internal mtd allocPixels()
        where ends .pixels
    {
        Swag.assert(.byteCount != 0)

        // Do not use pixels.resize to avoid initializing all the pixels
        // Pixels are not defined after a call to 'allocPixels', as design
        #[Swag.Trusted("The pixels are numbers, and each caller writes those that it shows")]
        {
            .pixels.resizeUninitialized(.byteCount)
        }
    }

    // Returns an image for the result of a transformation, with the geometry and the format of this one. Its pixels
    // are not cleared. [[applyWorkingImage]] puts the result in place of the current pixels.
    internal mtd takeWorkingImage()->Image
        where ends .workingBuffer
    {
        return .takeWorkingImage(.width, .height, .pixelFormat, .alphaMode)
    }

    internal mtd takeWorkingImage(newWidth, newHeight: s32, newPixelFormat: PixelFormat)->Image
        where ends .workingBuffer
    {
        return .takeWorkingImage(newWidth, newHeight, newPixelFormat, newPixelFormat.hasAlpha() ? .alphaMode : .Straight)
    }

    // The pixels of the last transformation serve again when they have the requested size.
    internal mtd takeWorkingImage(newWidth, newHeight: s32, newPixelFormat: PixelFormat, newAlphaMode: AlphaMode)->Image
        where ends .workingBuffer
    {
        var result = Image.describe(newWidth, newHeight, newPixelFormat, newAlphaMode)
        result.colorEncoding = .colorEncoding
        if .workingBuffer and .workingBuffer.count == result.byteCount
        {
            swap(ref result.pixels, .workingBuffer)
        }
        else
        {
            .freeWorkingBuffer()
            result.allocPixels()
        }

        return #move result
    }

    // Releases the pixels kept for the next transformation, if any.
    internal mtd freeWorkingBuffer()
        where ends .workingBuffer
    {
        if .workingBuffer
        {
            .workingBuffer.free()
            Memory.free(.workingBuffer, #sizeof(Array!{u8}))
            .workingBuffer = null
        }
    }

    // Visits every complete 16-byte block of the pixel buffer in parallel.
    #[Swag.Macro]
    internal mtd visitVectorBytes(contextData: maybe *void = null, stmt: #code(block, data))
    {
        const VectorSize = #sizeof(Math.Simd.U8x16)
        let runs   = Swag.partsOf(.pixels.toSlice()[until .byteCount - .byteCount % VectorSize], 256 * VectorSize)
        let opaque = contextData
        parallel for |runs, opaque| run in runs.count()
        {
            let bytes = runs[run]
            for vector in bytes.count / VectorSize
            {
                #inject(stmt, block = bytes[vector * VectorSize to][until VectorSize], data = opaque)
            }
        }
    }

    // Takes the pixels and the geometry of `working`, which becomes empty, and keeps the previous pixels for the next
    // transformation. Metadata remains attached to the current image.
    internal mtd applyWorkingImage(working: *Image)
        where ends .pixels
        where ends .workingBuffer
        where ends working
    {
        .pixelFormat   = working.pixelFormat
        .alphaMode     = working.alphaMode
        .colorEncoding = working.colorEncoding
        .width         = working.width
        .height        = working.height
        .bitsPerPixel  = working.bitsPerPixel
        .bytesPerPixel = working.bytesPerPixel
        .byteCount     = working.byteCount
        .rowStride     = working.rowStride
        swap(ref .pixels, ref working.pixels)
        if not .workingBuffer
        {
            .workingBuffer = Memory.new!{Array!{u8}}()
        }

        swap(.workingBuffer, ref working.pixels)
        working.release()
    }

    // Visits pixel indexes `0`, `stride`, `2 * stride`, and so on while they remain in the image.
    //
    // `stride` must be positive. Each injected invocation receives:
    //
    // - `pix`, the address of the pixel;
    // - `image`, the processed image;
    // - `index`, the ordinal of the pixel in the buffer;
    // - `x` and `y`, its column and buffer row, where row zero is the bottom of the picture;
    // - `userData`, the `pixelUserData` passed to the macro.
    //
    // The invocations run in parallel. One that writes `pix` can read no other pixel of the image: use
    // [[Pixel.Image.transformPixels]], which does not give them.
    // Panics if the image storage is invalid or `stride` is not positive.
    #[Swag.Macro]
    mtd visitPixels(pixelUserData: maybe *void = null, stride: s32 = 1, stmt: #code(var pix, image, index: u64, x: s32, y: s32, userData))
    {
        if stride <= 0
        {
            Swag.panic("pixel visit stride must be positive", #curlocation)
        }

        // This validation is expanded at the call site with the macro, so keep the checks here
        // instead of calling an internal helper that would not be visible to the caller module.
        let checked: *const Image = me
        if not checked.pixels.buffer or
           checked.width <= 0 or
           checked.height <= 0 or
           not checked.bytesPerPixel or
           not checked.pixelFormat.isPacked()
        {
            Swag.panic("cannot visit pixels of an invalid image", #curlocation)
        }

        let rowBytes = cast(u64, checked.width) * cast(u64, checked.bytesPerPixel)
        if rowBytes > Swag.S32.Max or
           checked.rowStride != cast(s32, rowBytes) or
           checked.byteCount != rowBytes * cast(u64, checked.height) or
           checked.pixels.count != checked.byteCount or
           checked.bytesPerPixel != checked.pixelFormat.bitsPerPixel() / 8
        {
            Swag.panic("image pixel storage does not match its geometry", #curlocation)
        }

        let self: *const Image = me
        let step = cast(u64, stride < 1 ? 1 : stride)
        const VisitsPerRun = 64_u64
        let runs   = Swag.partsOf(.pixels.toSlice(), VisitsPerRun * step * .bytesPerPixel)
        let opaque = pixelUserData
        parallel for |self, runs, step, opaque| run in runs.count()
        {
            let bytes = runs[run]
            let width = cast(u64, self.width)
            let size  = step * self.bytesPerPixel
            for visit in (bytes.count + size - 1) / size
            {
                let pixPtr   = bytes.buffer + visit * size
                let pixIndex = (run * VisitsPerRun + visit) * step
                #inject(stmt,
                        pix = pixPtr,
                        image = self,
                        index = pixIndex,
                        x = cast(s32, pixIndex % width),
                        y = cast(s32, pixIndex / width),
                        userData = opaque)
            }
        }
    }

    // Changes each pixel in parallel, from its own value and its place.
    //
    // Each injected invocation receives:
    //
    // - `pix`, the bytes of the pixel, which it can read and write;
    // - `layout`, the size and the format of the image, as an [[Pixel.ImageLayout]];
    // - `index`, the ordinal of the pixel in the buffer;
    // - `x` and `y`, its column and buffer row, where row zero is the bottom of the picture;
    // - `userData`, the `pixelUserData` passed to the macro, which the invocations only read.
    //
    // The other pixels are out of reach, since other invocations write them at the same time. A source with [[Swag.StrictSafety]] can
    // use it. Panics if the image storage is invalid.
    //
    // ```swag
    // image.transformPixels()
    // {
    //     pix[0] = cast(u8, 255 - pix[0])
    // }
    // ```
    #[Swag.Macro]
    mtd transformPixels(pixelUserData: maybe *void = null, stmt: #code(pix, layout, index: u64, x: s32, y: s32, userData))
    {
        let shape  = .layout()
        let row    = Math.max(cast(u64, shape.width) * shape.bytesPerPixel, 1)
        let rows   = Swag.partsOf(.pixels.toSlice(), row)
        let opaque = pixelUserData
        parallel for |const shape, rows, opaque| line in rows.count()
        {
            let bytes = rows[line]
            let width = cast(u64, shape.width)
            let size  = cast(u64, shape.bytesPerPixel)
            for column in width
            {
                let pixel = bytes[column * size to][until size]
                #inject(stmt,
                        pix = pixel,
                        layout = ref shape,
                        index = line * width + column,
                        x = cast(s32, column),
                        y = cast(s32, line),
                        userData = opaque)
            }
        }
    }

    // Returns the size and the format of the image. Panics if its storage does not match them.
    mtd const layout()->ImageLayout
    {
        let rowBytes = cast(u64, Math.max(.width, 0)) * .bytesPerPixel
        if not .pixels.buffer or not rowBytes or .height <= 0 or not .pixelFormat.isPacked()
        {
            Swag.panic("an image without pixels has no layout", #curlocation)
        }

        if rowBytes > Swag.S32.Max or
           .rowStride != cast(s32, rowBytes) or
           .byteCount != rowBytes * cast(u64, .height) or
           .pixels.count != .byteCount or
           .bytesPerPixel != .pixelFormat.bitsPerPixel() / 8
        {
            Swag.panic("image pixel storage does not match its geometry", #curlocation)
        }

        return {.width, .height, .rowStride, .pixelFormat, .alphaMode, .bytesPerPixel}
    }

    // Returns the size and the format of the image, without its pixels: what the turns of a loop read while they write the rows.
    internal mtd const geometry()->Image
    {
        var result: #returntype
        result.width         = .width
        result.height        = .height
        result.pixelFormat   = .pixelFormat
        result.alphaMode     = .alphaMode
        result.bitsPerPixel  = .bitsPerPixel
        result.bytesPerPixel = .bytesPerPixel
        result.rowStride     = .rowStride
        result.byteCount     = .byteCount
        return result
    }

    // Returns the stored rows, the bottom one first. Each one is apart, for a parallel loop that writes them.
    internal mtd storedRows()->Swag.Parts!{u8} => Swag.partsOf(.pixels.toSlice()[until .byteCount], Math.max(cast(u64, .rowStride), 1))

    // Returns the stored rows in parts of `rows`. The first part has the bottom rows; the last one, with the top rows, can be shorter.
    internal mtd storedBands(rows: u64)->Swag.Parts!{u8}
        => Swag.partsOf(.pixels.toSlice()[until .byteCount], Math.max(cast(u64, .rowStride) * rows, 1))

    // Copies the first stored row in all the others, in parallel.
    internal mtd repeatFirstRow()
        where lends me
    {
        let stride = cast(u64, .rowStride)
        let pixels = .pixels.toSlice()
        if pixels.count <= stride
        {
            return
        }

        var first: Array!{u8}
        first.add(pixels[until stride])
        let rows = Swag.partsOf(pixels[stride until], stride)
        parallel for |const first, rows| row in rows.count()
        {
            Slice.copy(rows[row], first.toSlice())
        }
    }

    // Selects the packed 8-bit color path with unassociated alpha.
    internal mtd const hasStraightByteColors()->bool
    {
        return (.pixelFormat == .BGR8 or
                .pixelFormat == .BGRA8 or
                .pixelFormat == .RGB8 or
                .pixelFormat == .RGBA8) and
               .alphaMode == .Straight
    }

    // Visits logical RGBA values in parallel and writes them back through the image's storage
    // format and alpha association. This is the common scalar fallback for filters whose packed
    // 8-bit specialization cannot represent a high-precision or grayscale image.
    #[Swag.Macro]
    internal mtd transformLogicalPixels(pixelUserData: maybe *void = null,
                                        stmt: #code(value: *PixelValue, image: *const Image, x: s32, y: s32, userData))
    {
        let shape  = .geometry()
        let rows   = .storedRows()
        let opaque = pixelUserData
        parallel for |const shape, rows, opaque| row in rows.count()
        {
            let image: *const Image = ref shape
            let start = rows[row]
            let size  = cast(u64, image.bytesPerPixel)
            for column in image.width
            {
                let pixel   = start[cast(u64, column) * size to][until size]
                var logical = readLogicalPixelValue(pixel, image.pixelFormat, image.alphaMode)
                #inject(stmt, value = ref logical, image = image, x = column, y = cast(s32, row), userData = opaque)
                writeLogicalPixelValue(pixel, image.pixelFormat, image.alphaMode, logical)
            }
        }
    }

    // Releases all owned image content and restores an empty value.
    mtd release()
        where ends me
    {
        deref me = {}
    }

    // Sets every byte of the pixel buffer to zero.
    mtd clear()
    {
        Swag.assert(.isValid(), "image is invalid")
        Slice.clear(.pixels.toSlice()[until .byteCount])
    }

    // Writes the low twelve bytes of a packed value without touching adjacent pixels.
    #[Swag.Inline]
    internal func storeLow12(destination: [..] u8, value: Math.Simd.U8x16)
    {
        Slice.storeAt(destination, 0, cast #bit(Math.Simd.U64x2, value)[0])
        Slice.storeAt(destination, 8, cast #bit(Math.Simd.U32x4, value)[2])
    }

    // Applies one lookup table per color channel while preserving any alpha channel.
    internal mtd applyColorLuts(channel0, channel1, channel2: *const ([256] u8))
        where lends channel0
        where lends channel1
        where lends channel2
        where lends me
    {
        let width = .width
        let size  = .bytesPerPixel
        let rows  = .storedRows()
        parallel for |rows, width, size, channel0, channel1, channel2| row in rows.count()
        {
            let first  = channel0
            let second = channel1
            let third  = channel2
            let step   = cast(u64, size)
            let bytes  = rows[row]
            for column in cast(u64, width)
            {
                let pixel = bytes[column * step to][until 3]
                pixel[0] = (deref first)[pixel[0]]
                pixel[1] = (deref second)[pixel[1]]
                pixel[2] = (deref third)[pixel[2]]
            }
        }
    }

    // Writes RGBA components to `pixDst` using the compile-time pixel format.
    internal func convertToRGBA8!{PF: PixelFormat}(pixDst: [..] u8, r, g, b, a: u8)
    {
        #static if PF == .BGR8
        {
            pixDst[0] = b
            pixDst[1] = g
            pixDst[2] = r
        }

        #static if PF == .BGRA8
        {
            pixDst[0] = b
            pixDst[1] = g
            pixDst[2] = r
            pixDst[3] = a
        }

        #static if PF == .RGB8
        {
            pixDst[0] = r
            pixDst[1] = g
            pixDst[2] = b
        }

        #static if PF == .RGBA8
        {
            pixDst[0] = r
            pixDst[1] = g
            pixDst[2] = b
            pixDst[3] = a
        }
    }

    // Reads one clamped pixel using the compile-time pixel format.
    #[Swag.Inline]
    internal mtd const pixelColorDirect!{PF: PixelFormat}(pixX, pixY: s32)->Color
    {
        var result: #returntype
        let x = Math.clamp(pixX, 0, .width - 1)
        var y = Math.clamp(pixY, 0, .height - 1)
        y = .height - y - 1

        #static switch PF
        {
        case .RGBA8:
            let pix = .pixels.toSlice()[cast(u64, (x * 4) + (y * .width * 4)) to][until 4]
            result.r = pix[0]
            result.g = pix[1]
            result.b = pix[2]
            result.a = pix[3]

        case .RGB8:
            let pix = .pixels.toSlice()[cast(u64, (x * 3) + (y * .width * 3)) to][until 3]
            result.r = pix[0]
            result.g = pix[1]
            result.b = pix[2]
            result.a = 255

        case .BGRA8:
            let pix = .pixels.toSlice()[cast(u64, (x * 4) + (y * .width * 4)) to][until 4]
            result.b = pix[0]
            result.g = pix[1]
            result.r = pix[2]
            result.a = pix[3]

        case .BGR8:
            let pix = .pixels.toSlice()[cast(u64, (x * 3) + (y * .width * 3)) to][until 3]
            result.b = pix[0]
            result.g = pix[1]
            result.r = pix[2]
            result.a = 255
        }

        return result
    }

    #[Swag.Inline]
    private mtd const logicalPixelColor(pixX, pixY: s32)->Color
    {
        let x      = Math.clamp(pixX, 0, .width - 1)
        let y      = .height - Math.clamp(pixY, 0, .height - 1) - 1
        let source = .pixels.toSlice()[cast(u64, y) * cast(u64, .rowStride) + cast(u64, x) * .bytesPerPixel to][until .bytesPerPixel]
        return logicalColorAt(source, .pixelFormat, .alphaMode, .colorEncoding)
    }

    // Returns the color at a top-left pixel coordinate, clamped to the image bounds.
    //
    // Pixels of any format and alpha association are returned as straight-alpha 8-bit colors.
    // Linear light is clipped at one and encoded as sRGB.
    mtd const pixelColor(pixX, pixY: s32)->Color
    {
        Swag.assert(.isValid(), "image is invalid")
        if .alphaMode == .Premultiplied
        {
            return .logicalPixelColor(pixX, pixY)
        }

        switch #complete .pixelFormat
        {
        case .Gray8, .GrayAlpha8, .Gray16, .GrayAlpha16, .GrayF16, .GrayAlphaF16, .GrayF32,
             .GrayAlphaF32, .RGB16, .RGBA16, .RGBF16, .RGBAF16, .RGBF32, .RGBAF32:
            return .logicalPixelColor(pixX, pixY)

        case .RGBA8:
            return .pixelColorDirect!{RGBA8}(pixX, pixY)

        case .RGB8:
            return .pixelColorDirect!{RGB8}(pixX, pixY)

        case .BGRA8:
            return .pixelColorDirect!{BGRA8}(pixX, pixY)

        case .BGR8:
            return .pixelColorDirect!{BGR8}(pixX, pixY)

        case .Yuv420, .Yuv422, .Yuv444:

            // An image never holds a planar format; 'create' refuses one.
            break
        }

        unreachable
    }

    // Returns the width divided by the height.
    mtd const aspectRatio()->f32
    {
        Swag.assert(.isValid(), "image is invalid")
        return cast(f32, .width) / cast(f32, .height)
    }

    // Reports whether the image owns pixels and has equal width and height.
    mtd const isSquare()->bool => .isValid() and .width == .height
}
