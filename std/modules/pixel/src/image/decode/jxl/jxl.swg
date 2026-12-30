//! Format: JPEG XL codestreams and ISO/IEC 18181-2 containers.
//! Role: Reads the bitstream, decodes frames in order, and exposes the displayed pictures.

#global #[Swag.StrictSafety]
#global namespace Jxl
#global private

using Swag, Core, Core.Errors

internal const Format: ImageFormat = {"JPEG XL", ".jxl"}

internal struct BitInput
{
    #[Swag.View]
    source: [..] const u8 = ""
    offset: u64
}

impl BitInput
{
    #[Swag.Inline]
    internal mtd remaining()->u64 => .source.count * 8 - .offset

    #[Swag.Inline]
    internal mtd peek(width: u32)->u32
    {
        let start     = .offset >> 3
        let phase     = cast(u32, .offset & 7)
        let need      = (phase + width + 7) >> 3
        let available = .source.count - start
        var word: u64
        if available >= 8
        {
            word = Math.readLittleEndian!{u64}(.source, start)
        }
        else
        {
            for i in Math.min(available, need)
            {
                word |= cast(u64, .source[start + i]) << (8 * i)
            }
        }

        return cast(u32, (word >> phase) & ((1_u64 << width) - 1))
    }

    #[Swag.Inline]
    internal mtd skip(width: u32) fail
    {
        if width > .remaining()
        {
            fail InvalidFormatError{"JPEG XL bitstream is truncated"}
        }

        .offset += width
    }

    #[Swag.Inline]
    internal mtd read(width: u32)->u32 fail
    {
        let value = .peek(width)
        try .skip(width)
        return value
    }

    internal mtd align() fail
    {
        let padding = (8 - cast(u32, .offset & 7)) & 7
        if try .read(padding)
        {
            fail InvalidFormatError{"JPEG XL padding is nonzero"}
        }
    }

    internal mtd variable()->u32 fail
    {
        if not try .read(1)
        {
            return 0
        }

        let width = try .read(4)
        return (1_u32 << width) + try .read(width)
    }

    // Reads a binary16 value, which must be finite.
    internal mtd readHalf()->f32 fail
    {
        let bits = cast(u16, try .read(16))
        if (bits & 0x7C00) == 0x7C00
        {
            fail InvalidFormatError{"JPEG XL floating-point field is not finite"}
        }

        return halfToFloat(bits)
    }

    // Reads a variable-length value of up to 64 bits.
    internal mtd readWide()->u64 fail
    {
        switch try .read(2)
        {
        case 0:  return 0
        case 1:  return 1 + try .read(4)
        case 2:  return 17 + try .read(8)
        default: break
        }

        var value = cast(u64, try .read(12))
        var shift = 12_u32
        while try .read(1)
        {
            if shift == 60
            {
                return value | (cast(u64, try .read(4)) << shift)
            }

            value |= cast(u64, try .read(8)) << shift
            shift += 8
        }

        return value
    }

    internal mtd tier(tiers: [..] const Tier)->u32 fail
    {
        let selection = tiers[try .read(2)]
        let value     = try .read(selection.width)
        if value > Swag.U32.Max - selection.offset
        {
            fail InvalidFormatError{"JPEG XL field does not fit in 32 bits"}
        }

        return selection.offset + value
    }
}

internal func groupLanes(pixels, groups: u64)->u32
{
    if pixels < 256 * 256 or not Memory.workerAllocator()
    {
        return 1
    }

    // The calling thread runs the first lane. The limit bounds the scratch buffers of the lanes.
    return Math.max(1_u32, Math.min(Swag.workerCount() + 1, 16_u32, cast(u32, groups)))
}

// An opened codestream positioned on its first frame.
internal struct Codestream
{
    header:   ImageHeader
    playback: Playback
    coding:   OutputCoding
    format:   PixelFormat
    mode:     AlphaMode
    alpha:    u32     // Index of the displayed alpha extra channel.
    encoding: Pixel.ColorEncoding
    offset:   u64     // Bits read before the next frame.
    metadata: Array!{ImageMetadata}
}

func selectFormat(header: *const ImageHeader, stream: *Codestream) fail
{
    var hasAlpha = false
    var depth    = header.depth
    for ref extra, index in header.extras
    {
        if extra.kind == .Alpha and not hasAlpha
        {
            hasAlpha     = true
            stream.alpha = cast(u32, index)
            stream.mode  = extra.associated ? .Premultiplied : .Straight
            if extra.depth.bits > depth.bits
            {
                depth.bits = extra.depth.bits
            }
        }
    }

    let gray     = not header.color.rgb
    let transfer = header.color.transfer
    if depth.exponent or transfer == .Pq or transfer == .Hlg
    {
        // High dynamic range pictures become linear light, which exceeds one above the diffuse white.
        let half = depth.bits <= 16
        stream.format = gray ? (hasAlpha ? (half ? .GrayAlphaF16 : .GrayAlphaF32) : (half ? .GrayF16 : .GrayF32))
                        : (hasAlpha ? (half ? .RGBAF16 : .RGBAF32) : (half ? .RGBF16 : .RGBF32))

        // A gamma of one, in units of 1e-7, codes linear light. The other curves stay applied.
        let isLinear = transfer == .Pq or
                       transfer == .Hlg or
                       (transfer == .Gamma and header.color.gamma == 10_000_000)
        stream.encoding = isLinear ? .Linear : .Unspecified
    }
    else
    {
        let wide = depth.bits > 8
        stream.format = gray ? (hasAlpha ? (wide ? .GrayAlpha16 : .GrayAlpha8) : (wide ? .Gray16 : .Gray8))
                        : (hasAlpha ? (wide ? .RGBA16 : .RGBA8) : (wide ? .RGB16 : .RGB8))
    }
}

impl Codestream
{
    internal mtd open(bytes, exif, xmp: [..] const u8, options: DecodeOptions) fail
        where ends me
    {
        var input = BitInput{source: bytes}
        .header = try readImageHeader(ref input)
        let header = ref .header
        if header.extras.count > MaximumExtraChannels
        {
            fail UnsupportedFormatError{"JPEG XL image has too many extra channels"}
        }

        let color = ref header.color
        try selectFormat(header, me)
        .coding = try prepareOutput(header)
        let strideLimit = cast(u32, Swag.S32.Max) / (.format.bitsPerPixel() / 8)
        if header.width > strideLimit or
           header.height > Swag.S32.Max or
           (header.orientation >= 5 and header.height > strideLimit)
        {
            fail UnsupportedFormatError{"JPEG XL dimensions exceed image limits"}
        }

        try options.checkImage(cast(s32, header.width), cast(s32, header.height), .format)
        if color.hasIcc
        {
            // Internal colors are converted to sRGB, and black ink is mixed with the others, which makes
            // the source profile irrelevant.
            var isSource = not header.xyb
            for ref extra in header.extras
            {
                isSource = isSource and extra.kind != .Black
            }

            var profile = try readIcc(ref input, options.decodeMetadata and isSource)
            if profile.count
            {
                var entry: ImageMetadata
                entry.tag   = "ICC"
                entry.value = #move profile
                .metadata.add(#move entry)
            }
        }

        if options.decodeMetadata and exif.count
        {
            var entry: ImageMetadata
            entry.tag       = "Exif"
            entry.signature = 1
            entry.value.add(exif)
            .metadata.add(#move entry)

            // The codestream orientation defines the upright raster.
            Exif.resetOrientation(ref .metadata)
        }

        if options.decodeMetadata and xmp.count
        {
            .metadata.add(Metadata.xmpRecord(xmp))
        }

        let isLinear = color.transfer == .Pq or color.transfer == .Hlg
        if options.decodeMetadata and (color.transfer == .Gamma or isLinear)
        {
            // Preserve the transfer of the picture with the same integer units as the PNG gAMA field.
            let gamma = Math.nativeToBigEndian(isLinear ? 100_000_u32 : (color.gamma + 50) / 100)
            var entry: ImageMetadata
            entry.tag = "gAMA"
            entry.value.add(Slice.asBytes(Slice.ofValue(ref gamma)))
            .metadata.add(#move entry)
        }

        try input.align()
        if header.preview[0]
        {
            discard try readFrameEntry(ref input, header, true)
        }

        .offset = input.offset
    }

    mtd const width()->s32  => cast(s32, .header.orientation >= 5 ? .header.height : .header.width)
    mtd const height()->s32 => cast(s32, .header.orientation >= 5 ? .header.width : .header.height)

    // Decodes frames until one is displayed. The picture is built only when requested.
    mtd readPicture(bytes: [..] const u8, wanted: bool, options: DecodeOptions)->Image fail
        where ends .playback
    {
        var input = BitInput{bytes, .offset}
        for
        {
            let entry = try readFrameEntry(ref input, ref .header, false)
            .offset = input.offset
            let shown = entry.header.isDisplayed()
            if shown
            {
                .playback.visible += 1
                .playback.hidden  = 0
            }
            else
            {
                .playback.hidden += 1
            }

            var work: FrameWork
            try work.read(ref .header, ref entry.header, bytes, entry.sections.toSlice(), ref .playback)
            let direct = work.isDirect(ref .header, ref entry.header)
            if not direct
            {
                try work.reconstruct(ref .header, ref entry.header, ref .coding, ref .playback)
            }

            if not shown
            {
                continue
            }

            if not wanted
            {
                return {}
            }

            var image = Image.create(cast(s32, .header.width), cast(s32, .header.height), .format, alphaMode: me.mode)
            image.setColorEncoding(.encoding)
            try storeImage(ref image, ref .header, ref work, direct, .alpha)
            if options.decodeMetadata
            {
                image.metadata = .metadata
            }

            image.orient(.header.orientation, keepWorkingBuffer: false)
            return #move image
        }
    }

    // Returns the picture description without decoding any frame.
    mtd describe()->Image
    {
        var image = Image.describe(.width(), .height(), .format, .mode)
        image.setColorEncoding(.encoding)
        image.metadata = .metadata
        return #move image
    }
}

internal struct Decoder
{
    #[Swag.View]
    source: [..] const u8 = ""

    stream:    Codestream
    joined:    Array!{u8}
    container: Container
    options:   DecodeOptions
    count:     u32     // Displayed pictures.
    next:      u32     // Index of the next picture in the opened stream.
}

impl Decoder
{
    mtd const bytes()->[..] const u8
        where result from .source or .joined
    {
        return .container.bytes(.source, ref .joined)
    }

    mtd rewind() fail
        where ends .stream
    {
        var stream: Codestream
        try stream.open(.bytes(), .container.exif.toSlice(), .container.xmp.toSlice(), .options)
        .stream = #move stream
        .next   = 0
    }
}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => Format

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        var joined: Array!{u8}
        let container = try openContainer(buffer, ref joined, options)
        let bytes     = container.bytes(buffer, ref joined)
        var stream: Codestream
        try stream.open(bytes, container.exif.toSlice(), container.xmp.toSlice(), options)
        return options.decodePixels ? try stream.readPicture(bytes, true, options) : stream.describe()
    }
}

internal impl IImageSetDecoder for Decoder
{
    mtd impl open(buffer: [..] const u8, options: DecodeOptions)->ImageSetInfo fail
        where ends me
        where me keeps buffer
    {
        .source    = buffer
        .container = try openContainer(buffer, ref .joined, options)
        .options   = options
        try .rewind()
        let header = ref .stream.header
        let model  = ImageFrameInfo{width: .stream.width(), height: .stream.height(), pixelFormat: .stream.format}
        var result: #returntype
        if not header.animated
        {
            result.frames.add(model)
            .count = 1
            return result
        }

        result.canvasWidth  = model.width
        result.canvasHeight = model.height
        result.loopCount    = header.loops
        var input = BitInput{.bytes(), .stream.offset}
        for
        {
            let entry = try readFrameEntry(ref input, header, false)
            if entry.header.isDisplayed()
            {
                // Every picture is returned composited, so it replaces the whole canvas.
                var frame = model
                frame.kind  = .Animation
                frame.blend = .Replace
                frame.durationSeconds = cast(f64, entry.header.duration) / header.tickRate
                frame.name  = entry.header.name
                result.frames.add(#move frame)
                try options.checkFrameCount(result.frames.count)
            }

            if entry.header.last
            {
                break
            }
        }

        .count = cast(u32, result.frames.count)
        return result
    }

    mtd impl readFrame(index: u32, options: DecodeOptions)->Image fail
        where ends .stream
    {
        if index >= .count
        {
            fail InvalidFormatError{"JPEG XL image index is out of range"}
        }

        .options = options
        if .next > index
        {
            try .rewind()
        }

        if not options.decodePixels
        {
            return .stream.describe()
        }

        var stream = #move .stream
        defer .stream = #move stream
        let bytes = .bytes()
        while .next < index
        {
            discard try stream.readPicture(bytes, false, options)
            .next += 1
        }

        .next += 1
        return try stream.readPicture(bytes, true, options)
    }
}
