//! Format: Flexible Image Transport System primary image.
//! Supported: One- and two-axis monochrome images and conventional three-plane RGB images.
//! Role: Decodes native Pixel samples and preserves FITS header fields as metadata.
//
#global namespace Fits

using Core, Core.Errors, Core.Math

private const CardBytes         = 80_u64
private const BlockBytes        = 2880_u64
private const MaxHeaderBytes    = 256 * BlockBytes
private const MetadataSignature = 0x5354_4946_u32     // FITS

private enum Field
{
    None
    SampleType
    Axes
    Width
    Height
    Planes
    ColorAxis
    Scale
    Zero
    Blank
}

private struct Layout
{
    offset:  u64
    bitpix:  s32
    axes:    s32
    width:   s32
    height:  s32
    planes:  s32
    samples: u64
    colorAxis = ""
    scale     = 1.0_f64
    zero:    f64
    blank:   s64
    seen:    u32
}

private impl Layout
{
    mtd readCard(key, value: string) fail
    {
        func integer(text: string)->s64 fail
        {
            var number: s64
            catch { number = try StrConv.toS64(text) }
            {
                fail InvalidFormatError{"invalid FITS integer header value"}
            }

            return number
        }

        func dimension(text: string)->s32 fail
        {
            let number = try integer(text)
            if number <= 0
            {
                fail InvalidFormatError{"FITS image dimension must be positive"}
            }

            if number > Swag.S32.Max
            {
                fail UnsupportedFormatError{"FITS dimension exceeds the image limits"}
            }

            return cast(s32, number)
        }

        func real(text: string)->f64 fail
        {
            var expanded: Array!{u8}
            var input = text
            for index in text.count
            {
                if text[index] == 'D' or text[index] == 'd'
                {
                    expanded        = text
                    expanded[index] = 'E'
                    input           = cast(string, expanded.toSlice())
                    break
                }
            }

            var number: f64
            catch { number = try StrConv.toF64(input) }
            {
                fail InvalidFormatError{"invalid FITS real header value"}
            }

            if not Math.isFinite(number)
            {
                fail InvalidFormatError{"FITS scaling values must be finite"}
            }

            return number
        }

        var field: Field = .None
        switch key
        {
        case "BITPIX": field = .SampleType
        case "NAXIS":  field = .Axes
        case "NAXIS1": field = .Width
        case "NAXIS2": field = .Height
        case "NAXIS3": field = .Planes
        case "CTYPE3": field = .ColorAxis
        case "BSCALE": field = .Scale
        case "BZERO":  field = .Zero
        case "BLANK":  field = .Blank
        }

        let mask = 1_u32 << cast(u32, field)
        if field != .None
        {
            if .seen & mask
            {
                fail InvalidFormatError{"FITS image layout field is repeated"}
            }

            .seen |= mask
        }

        switch field
        {
        case .SampleType:
            let number = try integer(value)
            if number != 8 and
               number != 16 and
               number != 32 and
               number != 64 and
               number != -32 and
               number != -64
            {
                fail InvalidFormatError{"invalid FITS BITPIX sample type"}
            }

            .bitpix = cast(s32, number)

        case .Axes:
            let number = try integer(value)
            if number < 0
            {
                fail InvalidFormatError{"invalid FITS axis count"}
            }

            if number == 0 or number > 3
            {
                fail UnsupportedFormatError{"FITS primary image needs one to three axes"}
            }

            .axes = cast(s32, number)

        case .Width:
            .width = try dimension(value)

        case .Height:
            .height = try dimension(value)

        case .Planes:
            .planes = try dimension(value)

        case .ColorAxis:
            .colorAxis = value

        case .Scale:
            .scale = try real(value)

        case .Zero:
            .zero = try real(value)

        case .Blank:
            .blank = try integer(value)

        case .None:
            if key == "GROUPS" and value == "T"
            {
                fail UnsupportedFormatError{"FITS random groups are not supported"}
            }

            if (key == "PCOUNT" and (try integer(value)) != 0) or
               (key == "GCOUNT" and (try integer(value)) != 1)
            {
                fail UnsupportedFormatError{"FITS primary group layout is not supported"}
            }
        }
    }

    mtd finish() fail
    {
        if not .bitpix or
           not .axes or
           not .width or
           (.axes >= 2 and not .height) or
           (.axes == 3 and not .planes)
        {
            fail InvalidFormatError{"FITS image layout is incomplete"}
        }

        if .axes == 1
        {
            .height = 1
        }

        if .axes < 3
        {
            .planes = 1
        }

        if .planes != 1 and .planes != 3
        {
            fail UnsupportedFormatError{"FITS image supports one plane or three RGB planes"}
        }

        if .planes == 3 and .colorAxis.count
        {
            let axis = .colorAxis
            if axis.count < 2 or
               axis[0] != '\'' or
               axis[axis.count - 1] != '\'' or
               Latin1.trim(axis[1 until axis.count - 1]) != "RGB"
            {
                fail UnsupportedFormatError{"FITS third axis is not declared as RGB"}
            }
        }

        if .hasBlank() and .bitpix < 0
        {
            fail InvalidFormatError{"floating-point FITS data cannot use an integer BLANK value"}
        }

        .samples = cast(u64, .width) * cast(u64, .height)
    }

    mtd const hasBlank()->bool => cast(bool, .seen & (1_u32 << cast(u32, Field.Blank)))

    mtd const pixelFormat()->PixelFormat
    {
        let gray = .planes == 1
        if not .hasBlank() and .scale == 1
        {
            if .bitpix == 8 and .zero == 0
            {
                return gray ? .Gray8 : .RGB8
            }

            // FITS uses this bias to store the full unsigned 16-bit range in a signed word.
            if .bitpix == 16 and .zero == 32768
            {
                return gray ? .Gray16 : .RGB16
            }
        }

        return gray ? .GrayF32 : .RGBF32
    }
}

private func readHeader(buffer: const [..] u8, metadata: *Array!{ImageMetadata}?)->Layout fail
{
    func cardValue(text: string)->string
    {
        var quoted: bool
        for index in text.count
        {
            if text[index] == '\''
            {
                quoted = not quoted
            }
            else if text[index] == '/' and not quoted
            {
                return Latin1.trim(text[until index])
            }
        }

        return Latin1.trim(text)
    }

    var layout: Layout = {}
    for card in Math.min(MaxHeaderBytes, buffer.count) / CardBytes
    {
        let start      = card * CardBytes
        let text       = cast(string, buffer[start until start + CardBytes])
        let key        = Latin1.trim(text[until 8])
        let assignment = text[8] == '=' and text[9] == ' '
        let value      = assignment ? cardValue(text[10 to]) : Latin1.trim(text[8 to])

        if card == 0 and (key != "SIMPLE" or not assignment or value != "T")
        {
            fail InvalidFormatError{"FITS primary header does not begin with SIMPLE = T"}
        }

        if key == "END"
        {
            if value.count
            {
                fail InvalidFormatError{"invalid FITS END card"}
            }

            layout.offset = ((start + CardBytes + BlockBytes - 1) / BlockBytes) * BlockBytes
            if layout.offset > buffer.count
            {
                fail InvalidFormatError{"FITS primary header block is truncated"}
            }

            try layout.finish()
            return layout
        }

        if assignment
        {
            try layout.readCard(key, value)
        }

        if metadata and key.count
        {
            var property: ImageMetadata
            property.signature = MetadataSignature
            property.tag       = key
            property.value     = value
            metadata.add(#move property)
        }
    }

    fail InvalidFormatError{"FITS primary header is too large or not terminated"}
}

#[Swag.Inline]
private func(BitPix: s32) integerSample(data: const [*] u8)->s64
{
    #static switch BitPix
    {
    case 8:  return data[0]
    case 16: return cast #bit(s16, Math.bigEndianToNative(cast(const [*] u16, data)[0]))
    case 32: return cast #bit(s32, Math.bigEndianToNative(cast(const [*] u32, data)[0]))
    case 64: return cast #bit(s64, Math.bigEndianToNative(cast(const [*] u64, data)[0]))
    }
}

#[Swag.Safety(.NaN, false)]
private func(BitPix: s32) decodeFloats(result: *Image, source: const [*] u8, layout: const *Layout)
{
    const BytesPerSample = (BitPix < 0 ? -BitPix : BitPix) / 8
    let planes   = cast(u64, layout.planes)
    let target   = cast([*] f32, result.pixels.storage())
    let hasBlank = layout.hasBlank()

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
                value = cast(f64, cast #bit(f32, Math.bigEndianToNative(cast(const [*] u32, at)[0])))
            }
            else
            {
                value = cast #bit(f64, Math.bigEndianToNative(cast(const [*] u64, at)[0]))
            }

            target[pixel * planes + plane] = cast(f32, value * layout.scale + layout.zero)
        }
    }
}

struct Decoder {}

impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"FITS - Flexible Image Transport System", ".fits;.fts;.fit"}

    mtd impl decode(buffer: const [..] u8, options: DecodeOptions)->Image fail
    {
        var metadata: Array!{ImageMetadata}
        let layout = try readHeader(buffer, options.decodeMetadata ? &metadata : null)
        let format = layout.pixelFormat()
        if layout.width > Swag.S32.Max / cast(s32, format.bitsPerPixel() / 8)
        {
            fail UnsupportedFormatError{"FITS image row is too large"}
        }

        try options.checkImage(layout.width, layout.height, format)
        var result: Image
        result.init(layout.width, layout.height, format)
        result.metadata = #move metadata

        if not options.decodePixels
        {
            return result
        }

        let sourceBytes = cast(u64, Math.abs(layout.bitpix) / 8)
        if layout.samples > (buffer.count - layout.offset) / sourceBytes / cast(u64, layout.planes)
        {
            fail InvalidFormatError{"FITS primary raster is truncated"}
        }

        result.allocPixels()

        // FITS axis 2 already grows from the bottom, matching Pixel's row storage.
        let source = buffer.buffer + layout.offset
        let target = result.pixels.storage()
        let count  = layout.samples
        switch format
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
            let words  = cast(const [*] u16, source)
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
            case 8:   decodeFloats!{8}(&result, source, &layout)
            case 16:  decodeFloats!{16}(&result, source, &layout)
            case 32:  decodeFloats!{32}(&result, source, &layout)
            case 64:  decodeFloats!{64}(&result, source, &layout)
            case -32: decodeFloats!{-32}(&result, source, &layout)
            case -64: decodeFloats!{-64}(&result, source, &layout)
            }
        }

        return result
    }
}
