//! Format: Flexible Image Transport System primary, IMAGE and compressed extension rasters.
//! Supported: One- and two-axis monochrome and conventional three-plane RGB, including Rice integer and lossless gzip tiles.
//! Role: Selects image HDUs and decodes native Pixel samples with FITS metadata.

#global #[Swag.StrictSafety]
#global namespace Fits

using Core, Core.Errors, Core.Math

#[Swag.Inline]
private func integerSample!{BitPix: s32}(data: [..] const u8, offset: u64)->s64
{
    #static switch BitPix
    {
    case 8:  return data[offset]
    case 16: return cast #bit(s16, Math.readBigEndian!{u16}(data, offset))
    case 32: return cast #bit(s32, Math.readBigEndian!{u32}(data, offset))
    case 64: return cast #bit(s64, Math.readBigEndian!{u64}(data, offset))
    }
}

#[Swag.Safety(.NaN, false)]
private func decodeFloats!{BitPix: s32}(result: *Image, source: [..] const u8, layout: *const Layout)
{
    const BytesPerSample = (BitPix < 0 ? -BitPix : BitPix) / 8
    let planes   = cast(u64, layout.planes)
    let target   = result.pixels.toSlice()
    let hasBlank = layout.hasBlank

    for plane in planes
    {
        let input = source[plane * layout.samples * BytesPerSample until (plane + 1) * layout.samples * BytesPerSample]
        for pixel in layout.samples
        {
            let at = pixel * BytesPerSample
            var value: f64
            #static if BitPix > 0
            {
                let sample = integerSample!{BitPix}(input, at)
                value = hasBlank and sample == layout.blank ? Swag.F64.NaN : cast(f64, sample)
            }
            else if BitPix == -32
            {
                value = cast(f64, cast #bit(f32, Math.readBigEndian!{u32}(input, at)))
            }
            else
            {
                value = cast #bit(f64, Math.readBigEndian!{u64}(input, at))
            }

            Slice.storeAt(target, (pixel * planes + plane) * 4, cast(f32, value * layout.scale + layout.zero))
        }
    }
}

private func hasNativeFloats(layout: *const Layout)->bool
{
    return layout.bitpix == -32 and layout.scale == 1 and layout.zero == 0
}

#[Swag.Safety(.NaN, false)]
internal func decodeDoubleSamples!{Stride: u64}(target: [..] u8, source: [..] const u8, count: u64, scale, zero: f64)
{
    if scale == 1 and zero == 0
    {
        // Preserve the sign of a stored zero when there is no physical rescaling.
        for index in count
        {
            let value = cast #bit(f64, Math.readBigEndian!{u64}(source, index * 8))
            Slice.storeAt(target, index * Stride * 4, cast(f32, value))
        }

        return
    }

    for index in count
    {
        let value = cast #bit(f64, Math.readBigEndian!{u64}(source, index * 8))
        Slice.storeAt(target, index * Stride * 4, cast(f32, value * scale + zero))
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
            let pixels = result.pixels.toSlice()[until result.byteCount]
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
            raster.resizeUninitialized(rawBytes)
            try decodeTiles(raster.toSlice(), table, layout)
            if layout.tile.quantized.mode == .None
            {
                decodeRaster(ref result, raster.toSlice(), layout)
            }
            else
            {
                var physical = deref layout
                physical.scale = 1
                physical.zero  = 0
                decodeRaster(ref result, raster.toSlice(), ref physical)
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
        decodeRaster(ref result, buffer[layout.offset to], layout)
    }

    if options.useDisplayRange and format == .GrayF32
    {
        applyDisplayRange(ref result, options.decodeMetadata)
    }

    return result
}

private func decodeNativeFloats(output: [..] u8, input: [..] const u8, count, planes: u64)
{
    if planes == 1
    {
        if BIG_ENDIAN
        {
            Slice.copy(output[until count * 4], input[until count * 4])
        }
        else
        {
            Dpx.swapSampleBytes!{32}(input[until count * 4], output[until count * 4], count)
        }

        return
    }

    using Math.Simd
    const Order = cast(U8x16, [3_u8, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 15, 14, 13, 12])
    let red   = input[until count * 4]
    let green = input[count * 4 until count * 8]
    let blue  = input[count * 8 until count * 12]
    var pixel: u64
    while count - pixel >= 4
    {
        let redWords   = Slice.loadAt!{U8x16}(red, pixel * 4)
        let greenWords = Slice.loadAt!{U8x16}(green, pixel * 4)
        let blueWords  = Slice.loadAt!{U8x16}(blue, pixel * 4)
        PackedPixel.storeTriplets!{4}(output[pixel * 12 until pixel * 12 + 48],
                                      BIG_ENDIAN ? redWords : shuffle(redWords, Order),
                                      BIG_ENDIAN ? greenWords : shuffle(greenWords, Order),
                                      BIG_ENDIAN ? blueWords : shuffle(blueWords, Order))
        pixel += 4
    }

    for tail in pixel until count
    {
        let target = output[tail * 12 until tail * 12 + 12]
        Slice.storeAt(target, 0, Math.readBigEndian!{u32}(red, tail * 4))
        Slice.storeAt(target, 4, Math.readBigEndian!{u32}(green, tail * 4))
        Slice.storeAt(target, 8, Math.readBigEndian!{u32}(blue, tail * 4))
    }
}

// Restores the unsigned 16-bit samples, which the file stores with a sign and the high byte first.
private func decodeWords(output: [..] u8, input: [..] const u8, count, planes: u64)
{
    using Math.Simd
    const Order = cast(U8x16, [1_u8, 0, 3, 2, 5, 4, 7, 6, 9, 8, 11, 10, 13, 12, 15, 14])
    const Bias  = cast(U8x16, [0_u8, 128, 0, 128, 0, 128, 0, 128, 0, 128, 0, 128, 0, 128, 0, 128])
    var pixel: u64
    if planes == 1
    {
        while not BIG_ENDIAN and count - pixel >= 16
        {
            let source = input[pixel * 2 until pixel * 2 + 32]
            let target = output[pixel * 2 until pixel * 2 + 32]
            Slice.storeAt(target, 0, shuffle(Slice.loadAt!{U8x16}(source, 0), Order) ^ Bias)
            Slice.storeAt(target, 16, shuffle(Slice.loadAt!{U8x16}(source, 16), Order) ^ Bias)
            pixel += 16
        }

        for tail in pixel until count
        {
            Slice.storeAt(output, tail * 2, Math.readBigEndian!{u16}(input, tail * 2) ^ 0x8000_u16)
        }

        return
    }

    let red   = input[until count * 2]
    let green = input[count * 2 until count * 4]
    let blue  = input[count * 4 until count * 6]
    while not BIG_ENDIAN and count - pixel >= 8
    {
        PackedPixel.storeTriplets!{2}(output[pixel * 6 until pixel * 6 + 48],
                                      shuffle(Slice.loadAt!{U8x16}(red, pixel * 2), Order) ^ Bias,
                                      shuffle(Slice.loadAt!{U8x16}(green, pixel * 2), Order) ^ Bias,
                                      shuffle(Slice.loadAt!{U8x16}(blue, pixel * 2), Order) ^ Bias)
        pixel += 8
    }

    for tail in pixel until count
    {
        let target = output[tail * 6 until tail * 6 + 6]
        Slice.storeAt(target, 0, Math.readBigEndian!{u16}(red, tail * 2) ^ 0x8000_u16)
        Slice.storeAt(target, 2, Math.readBigEndian!{u16}(green, tail * 2) ^ 0x8000_u16)
        Slice.storeAt(target, 4, Math.readBigEndian!{u16}(blue, tail * 2) ^ 0x8000_u16)
    }
}

private func decodeRaster(result: *Image, source: [..] const u8, layout: *const Layout)
{
    // FITS axis 2 already grows from the bottom, matching Pixel's row storage.
    let target = result.pixels.toSlice()
    let count  = layout.samples
    switch result.pixelFormat
    {
    case .Gray8:
        Slice.copy(target[until count], source[until count])

    case .RGB8:
        let red   = source[until count]
        let green = source[count until count * 2]
        let blue  = source[count * 2 until count * 3]
        var pixel = 0_u64
        while count - pixel >= 16
        {
            PackedPixel.storeTriplets16(target[pixel * 3 until pixel * 3 + 48],
                                        Slice.loadAt!{Simd.U8x16}(red, pixel),
                                        Slice.loadAt!{Simd.U8x16}(green, pixel),
                                        Slice.loadAt!{Simd.U8x16}(blue, pixel))
            pixel += 16
        }

        for tail in pixel until count
        {
            let output = target[tail * 3 until tail * 3 + 3]
            output[0] = red[tail]
            output[1] = green[tail]
            output[2] = blue[tail]
        }

    case .Gray16, .RGB16:
        decodeWords(target, source, count, cast(u64, layout.planes))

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
                    decodeDoubleSamples!{3}(target[plane * 4 to], source[plane * count * 8 to], count, layout.scale, layout.zero)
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
        where .bytes keeps buffer
        where ends .images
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
