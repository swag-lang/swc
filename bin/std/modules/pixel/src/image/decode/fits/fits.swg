//! Format: Flexible Image Transport System primary, IMAGE and compressed extension rasters.
//! Supported: One- and two-axis monochrome and conventional three-plane RGB, including Rice integer and lossless gzip tiles.
//! Role: Selects image HDUs and decodes native Pixel samples with FITS metadata.

#global namespace Fits

using Core, Core.Errors, Core.Math

private const DisplayRangeTag = "DisplayRange"

// Copies the finite physical endpoints used by [[Pixel.DecodeOptions.useFitsDisplayRange]].
// Returns false without writing the endpoints if display metadata was disabled, the image
// did not use the projection, or the source had no finite values.
#[Swag.Safety(.NaN, false)]
public func readDisplayRange(metadata: [..] const ImageMetadata, minimum, maximum: *f32)->bool
{
    for ref record in metadata
    {
        if record.signature != MetadataSignature or
           not record.isTag(DisplayRangeTag) or
           record.value.count != 8
        {
            continue
        }

        let bits = cast([*] const u32, record.value.storage())
        let low  = cast #bit(f32, Math.littleEndianToNative(bits[0]))
        let high = cast #bit(f32, Math.littleEndianToNative(bits[1]))
        if Math.isFinite(low) and Math.isFinite(high) and low <= high
        {
            deref minimum = low
            deref maximum = high
            return true
        }
    }

    return false
}

#[Swag.Safety(.NaN, false)]
private func applyDisplayRange(image: *Image, preserveRange: bool)
{
    let samples = cast([*] f32, image.pixels.storage())
    let count   = image.byteCount / 4
    var low     = Swag.F32.Max
    var high    = -Swag.F32.Max
    for index in count
    {
        let value = samples[index]
        if Math.isFinite(value)
        {
            low  = Math.min(low, value)
            high = Math.max(high, value)
        }
    }

    // Compute in double precision so values spanning the full finite f32 range
    // do not overflow. Undefined and constant images have no visible contrast.
    if low < high
    {
        let origin = cast(f64, low)
        let width  = cast(f64, high) - origin
        for index in count
        {
            let value = samples[index]
            samples[index] = Math.isFinite(value) ? cast(f32, (cast(f64, value) - origin) / width) : 0
        }
    }
    else
    {
        Memory.clear(image.pixels.storage(), image.byteCount)
    }

    if preserveRange and low <= high
    {
        let bounds: [2] u32 = [Math.nativeToLittleEndian(cast #bit(u32, low)), Math.nativeToLittleEndian(cast #bit(u32, high))]
        var record: ImageMetadata
        record.signature = MetadataSignature
        record.tag       = DisplayRangeTag
        record.value.add(Swag.makeSlice(cast([*] const u8, bounds.buffer), 8))
        image.metadata.add(#move record)
    }
}

#[Swag.Inline]
private func integerSample!{BitPix: s32}(data: [*] const u8)->s64
{
    #static switch BitPix
    {
    case 8:  return data[0]
    case 16: return cast #bit(s16, Math.bigEndianToNative(cast([*] const u16, data)[0]))
    case 32: return cast #bit(s32, Math.bigEndianToNative(cast([*] const u32, data)[0]))
    case 64: return cast #bit(s64, Math.bigEndianToNative(cast([*] const u64, data)[0]))
    }
}

#[Swag.Safety(.NaN, false)]
private func decodeFloats!{BitPix: s32}(result: *Image, source: [*] const u8, layout: *const Layout)
{
    const BytesPerSample = (BitPix < 0 ? -BitPix : BitPix) / 8
    let planes   = cast(u64, layout.planes)
    let target   = cast([*] f32, result.pixels.storage())
    let hasBlank = layout.hasBlank

    for plane in planes
    {
        let input = source + plane * layout.samples * BytesPerSample
        for pixel in layout.samples
        {
            let at = input + pixel * BytesPerSample
            var value: f64
            #static if BitPix > 0
            {
                let sample = integerSample!{BitPix}(at)
                value = hasBlank and sample == layout.blank ? Swag.F64.NaN : cast(f64, sample)
            }
            else if BitPix == -32
            {
                value = cast(f64, cast #bit(f32, Math.bigEndianToNative(cast([*] const u32, at)[0])))
            }
            else
            {
                value = cast #bit(f64, Math.bigEndianToNative(cast([*] const u64, at)[0]))
            }

            target[pixel * planes + plane] = cast(f32, value * layout.scale + layout.zero)
        }
    }
}

private func hasNativeFloats(layout: *const Layout)->bool
{
    return layout.bitpix == -32 and layout.scale == 1 and layout.zero == 0
}

#[Swag.Safety(.NaN, false)]
internal func decodeDoubleSamples!{Stride: u64}(target: [*] u8, source: [*] const u8, count: u64, scale, zero: f64)
{
    let input  = cast([*] const u64, source)
    let output = cast([*] f32, target)
    if scale == 1 and zero == 0
    {
        // Preserve the sign of a stored zero when there is no physical rescaling.
        for index in count
        {
            let value = cast #bit(f64, Math.bigEndianToNative(input[index]))
            output[index * Stride] = cast(f32, value)
        }

        return
    }

    for index in count
    {
        let value = cast #bit(f64, Math.bigEndianToNative(input[index]))
        output[index * Stride] = cast(f32, value * scale + zero)
    }
}

private func decodeImage(buffer: [..] const u8, layout: *const Layout, options: DecodeOptions)->Image fail
{
    let format = try layout.checkedFormat(options)
    var result: Image
    result.init(layout.width, layout.height, format)
    if options.decodeMetadata
    {
        result.metadata = readMetadata(buffer, layout)
    }

    if not options.decodePixels
    {
        return result
    }

    if layout.tile.compression != .None
    {
        let table           = try readTileTable(buffer, layout)
        let nativeWords     = format == .Gray16 and (layout.tile.compression == .Rice or layout.tile.compression == .Plio)
        let quantizedFloats = format == .GrayF32 and layout.tile.quantized.mode != .None
        let nativeFloats    = format == .GrayF32 and hasNativeFloats(layout) and not quantizedFloats
        let doubleTiles     = (format == .GrayF32 or format == .RGBF32) and
                              layout.bitpix == -64 and
                              layout.tile.quantized.mode == .None
        result.allocPixels()
        if format == .Gray8 or
           nativeWords or
           nativeFloats or
           doubleTiles or
           quantizedFloats or
           nativePlioFloats(layout)
        {
            let pixels = result.pixels.storage()
            try decodeTiles(pixels, table, layout, nativeWords, doubleTiles)
            if nativeFloats and not BIG_ENDIAN
            {
                Dpx.swapSampleBytes!{32}(pixels, pixels, layout.samples)
            }
        }
        else
        {
            let rawBytes = layout.samples * cast(u64, layout.planes) * cast(u64, Math.abs(layout.bitpix) / 8)
            var raster: Array!{u8}
            raster.reserve(rawBytes)
            try decodeTiles(raster.storage(), table, layout)
            if layout.tile.quantized.mode == .None
            {
                decodeRaster(ref result, raster.storage(), layout)
            }
            else
            {
                var physical = deref layout
                physical.scale = 1
                physical.zero  = 0
                decodeRaster(ref result, raster.storage(), ref physical)
            }
        }
    }
    else
    {
        let sourceBytes = cast(u64, Math.abs(layout.bitpix) / 8)
        if layout.samples > (buffer.count - layout.offset) / sourceBytes / cast(u64, layout.planes)
        {
            fail InvalidFormatError{"FITS image raster is truncated"}
        }

        result.allocPixels()
        decodeRaster(ref result, buffer.buffer + layout.offset, layout)
    }

    if options.useFitsDisplayRange and format == .GrayF32
    {
        applyDisplayRange(ref result, options.decodeMetadata)
    }

    return result
}

private func decodeNativeFloats(output: [*] u8, input: [*] const u8, count, planes: u64)
{
    if planes == 1
    {
        if BIG_ENDIAN
        {
            Memory.copy(output, input, count * 4)
        }
        else
        {
            Dpx.swapSampleBytes!{32}(input, output, count)
        }

        return
    }

    using Math.Simd
    const Order = cast(U8x16, [3_u8, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 15, 14, 13, 12])
    let green = input + count * 4
    let blue  = green + count * 4
    var pixel: u64
    while count - pixel >= 4
    {
        let redWords   = load(input + pixel * 4)
        let greenWords = load(green + pixel * 4)
        let blueWords  = load(blue + pixel * 4)
        PackedPixel.storeTriplets!{4}(output + pixel * 12,
                                      BIG_ENDIAN ? redWords : shuffle(redWords, Order),
                                      BIG_ENDIAN ? greenWords : shuffle(greenWords, Order),
                                      BIG_ENDIAN ? blueWords : shuffle(blueWords, Order))
        pixel += 4
    }

    let target     = cast([*] u32, output)
    let redWords   = cast([*] const u32, input)
    let greenWords = cast([*] const u32, green)
    let blueWords  = cast([*] const u32, blue)
    for tail in pixel until count
    {
        target[tail * 3]     = Math.bigEndianToNative(redWords[tail])
        target[tail * 3 + 1] = Math.bigEndianToNative(greenWords[tail])
        target[tail * 3 + 2] = Math.bigEndianToNative(blueWords[tail])
    }
}

private func decodeRaster(result: *Image, source: [*] const u8, layout: *const Layout)
{
    // FITS axis 2 already grows from the bottom, matching Pixel's row storage.
    let target = result.pixels.storage()
    let count  = layout.samples
    switch result.pixelFormat
    {
    case .Gray8:
        Memory.copy(target, source, count)

    case .RGB8:
        let green = source + count
        let blue  = green + count
        var pixel = 0_u64
        while count - pixel >= 16
        {
            PackedPixel.storeTriplets16(target + pixel * 3,
                                        Simd.load(source + pixel),
                                        Simd.load(green + pixel),
                                        Simd.load(blue + pixel))
            pixel += 16
        }

        for tail in pixel until count
        {
            target[tail * 3]     = source[tail]
            target[tail * 3 + 1] = green[tail]
            target[tail * 3 + 2] = blue[tail]
        }

    case .Gray16, .RGB16:
        let words  = cast([*] const u16, source)
        let output = cast([*] u16, target)
        let planes = cast(u64, layout.planes)
        for plane in planes
        {
            let input = words + plane * count
            for pixel in count
            {
                output[pixel * planes + plane] = Math.bigEndianToNative(input[pixel]) ^ 0x8000_u16
            }
        }

    default:
        switch layout.bitpix
        {
        case 8:
            decodeFloats!{8}(result, source, layout)

        case 16:
            decodeFloats!{16}(result, source, layout)

        case 32:
            decodeFloats!{32}(result, source, layout)

        case 64:
            decodeFloats!{64}(result, source, layout)

        case -32:
            if hasNativeFloats(layout)
            {
                decodeNativeFloats(target, source, count, cast(u64, layout.planes))
            }
            else
            {
                decodeFloats!{-32}(result, source, layout)
            }

        case -64:
            if layout.planes == 1
            {
                decodeDoubleSamples!{1}(target, source, count, layout.scale, layout.zero)
            }
            else
            {
                for plane in 3
                {
                    decodeDoubleSamples!{3}(target + plane * 4, source + plane * count * 8, count, layout.scale, layout.zero)
                }
            }
        }
    }
}

private func frameName(hdu: *const Hdu, ordinal: u64)->String
{
    if not ordinal
    {
        return "Primary"
    }

    if hdu.name.count
    {
        if hdu.version
        {
            return Format.toString("% (%)", hdu.name, hdu.version)
        }

        return hdu.name
    }

    return Format.toString("HDU %", ordinal + 1)
}

struct Decoder
{
    bytes:  maybe [..] const u8
    images: Array!{Layout}
}

impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"FITS - Flexible Image Transport System", ".fits;.fts;.fit;.fz"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        var offset: u64
        while offset < buffer.count
        {
            let hdu = try readHdu(buffer, offset)
            if hdu.layout.width
            {
                return try decodeImage(buffer, ref hdu.layout, options)
            }

            // A geometry probe can receive only the header of an unsupported primary array.
            if not offset and
               not options.decodePixels and
               hdu.dataBytes > buffer.count - hdu.layout.offset
            {
                break
            }

            offset = try nextHdu(ref hdu, buffer.count)
        }

        if not buffer.count
        {
            fail InvalidFormatError{"FITS header is empty"}
        }

        fail UnsupportedFormatError{"FITS file has no image HDU with a supported raster"}
    }
}

impl IImageSetDecoder for Decoder
{
    mtd impl open(buffer: [..] const u8, options: DecodeOptions)->ImageSetInfo fail
    {
        var result: #returntype
        var images: Array!{Layout}
        var offset, ordinal: u64
        while offset < buffer.count
        {
            let hdu = try readHdu(buffer, offset)
            if hdu.layout.width
            {
                try options.checkFrameCount(images.count + 1)
                let format = try hdu.layout.checkedFormat(options)
                result.frames.add(ImageFrameInfo{kind: .Page, width: hdu.layout.width, height: hdu.layout.height,
                                                 pixelFormat: format, name: frameName(ref hdu, ordinal)})
                images.add(hdu.layout)
            }

            offset  = try nextHdu(ref hdu, buffer.count)
            ordinal += 1
        }

        if images.isEmpty()
        {
            fail UnsupportedFormatError{"FITS file has no image HDU with a supported raster"}
        }

        if images.count == 1
        {
            result.frames[0].kind = .Still
        }

        .bytes  = buffer
        .images = #move images
        return #move result
    }

    mtd impl readFrame(index: u32, options: DecodeOptions)->Image fail
    {
        if index >= .images.count or not .bytes
        {
            fail InvalidFormatError{"FITS image index is out of range"}
        }

        return try decodeImage(.bytes, ref .images[index], options)
    }
}
