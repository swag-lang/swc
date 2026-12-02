//! Format: JPEG 2000 JP2 files and J2K codestreams.
//! Supported: Full-resolution grayscale and RGB up to 16 bits, with optional straight alpha.
//! Role: Checks image geometry and packs the decoded component planes into a Pixel image.
//

#global namespace Jp2
#global private

using Core, Core.Errors

const Signature: [12] u8 = [0, 0, 0, 12, 'j', 'P', ' ', ' ', 0x0D, 0x0A, 0x87, 0x0A]

internal struct Decoder {}

struct Layout
{
    width, height: s32
    format: PixelFormat
    bits: u32
}

func layout(picture: const *Picture, options: DecodeOptions)->Layout fail
{
    if picture.x1 <= picture.x0 or picture.y1 <= picture.y0 or
       picture.x1 - picture.x0 > Swag.S32.Max or picture.y1 - picture.y0 > Swag.S32.Max
    {
        fail InvalidFormatError{"JPEG 2000 image dimensions are invalid"}
    }

    if not picture.count or picture.count > 4 or not picture.components
    {
        fail UnsupportedFormatError{"JPEG 2000 needs one to four image components"}
    }

    let width  = picture.x1 - picture.x0
    let height = picture.y1 - picture.y0
    let components = picture.components
    var bits = 8_u32
    for component in components[until picture.count]
    {
        if not component.precision or component.precision > 16 or
           component.dx != 1 or component.dy != 1 or component.width != width or component.height != height or
           component.x0 != picture.x0 or component.y0 != picture.y0
        {
            fail UnsupportedFormatError{"JPEG 2000 needs full-resolution components of up to 16 bits"}
        }

        if component.precision > 8 { bits = 16 }
    }

    let wide = bits == 16
    var format: PixelFormat
    switch picture.count
    {
    case 1: format = wide ? .Gray16 : .Gray8
    case 2: format = wide ? .GrayAlpha16 : .GrayAlpha8
    case 3: format = wide ? .RGB16 : .RGB8
    case 4: format = wide ? .RGBA16 : .RGBA8
    }

    if width > cast(u32, Swag.S32.Max) / (format.bitsPerPixel() / 8)
    {
        fail UnsupportedFormatError{"JPEG 2000 decoded row is too large"}
    }

    let result = Layout{cast(s32, width), cast(s32, height), format, bits}
    try options.checkImage(result.width, result.height, result.format)
    return result
}

func checkColor(picture: const *Picture) fail
{
    // OpenJPEG applies JP2 channel definitions while decoding. Its reported color space
    // distinguishes RGB from the YCC and CMYK interpretations of the same plane counts.
    let colors = picture.count <= 2 ? 1_u32 : 3_u32
    if picture.colorSpace < 0 or picture.colorSpace > 2 or
       (picture.colorSpace == 1 and colors != 3) or (picture.colorSpace == 2 and colors != 1)
    {
        fail UnsupportedFormatError{"JPEG 2000 color space is unsupported"}
    }

    let components = unwrap picture.components
    for component, channel in components[until picture.count]
    {
        let expectedAlpha = cast(u32, channel) == colors
        if (expectedAlpha and component.alpha != 1) or (not expectedAlpha and component.alpha)
        {
            fail UnsupportedFormatError{"JPEG 2000 needs explicitly identified straight alpha"}
        }

        if not component.data
        {
            fail InvalidFormatError{"JPEG 2000 decoded component is empty"}
        }
    }
}

#[Swag.Inline]
func pack8(source: const [*] s32)->Math.Simd.U8x16
{
    using Math.Simd
    return packUnsigned(packSigned(load(source), load(source + 4)),
                        packSigned(load(source + 8), load(source + 12)))
}

func topDownRow(image: *Image, y: u64)->[*] u8
{
    let bottomUp = cast(u64, image.height) - 1 - y
    return cast([*] u8, image.pixels.storage()) + bottomUp * cast(u64, image.rowStride)
}

func writeRgb8(image: *Image, picture: const *Picture)
{
    let components = unwrap picture.components
    let red = unwrap components[0].data
    let green = unwrap components[1].data
    let blue = unwrap components[2].data
    let width = cast(u64, image.width)
    for y in cast(u64, image.height)
    {
        let target = topDownRow(image, y)
        let first = y * width
        var x = 0_u64
        while width - x >= 16
        {
            let at = first + x
            PackedPixel.storeTriplets16(target + x * 3, pack8(red + at), pack8(green + at), pack8(blue + at))
            x += 16
        }

        while x < width
        {
            let at = first + x
            target[x * 3]     = cast(u8, red[at])
            target[x * 3 + 1] = cast(u8, green[at])
            target[x * 3 + 2] = cast(u8, blue[at])
            x += 1
        }
    }
}

func(T) writeSamples(image: *Image, picture: const *Picture, bits: u32)
{
    let components = unwrap picture.components
    let width = cast(u64, image.width)
    let outputMax = (1_u32 << bits) - 1
    for channel in picture.count
    {
        let component = &components[channel]
        let source = unwrap component.data
        let bias = component.signed == 0 ? 0 : 1 << (component.precision - 1)
        let inputMax = (1_u32 << component.precision) - 1
        for y in cast(u64, image.height)
        {
            let row = source + y * width
            let target = cast([*] T, topDownRow(image, y)) + channel
            for x in width
            {
                let value = cast(u32, Math.clamp(row[x] + bias, 0, cast(s32, inputMax)))
                target[x * picture.count] = cast(T, (value * outputMax + inputMax / 2) / inputMax)
            }
        }
    }
}

impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"JPEG 2000", ".jp2;.j2k;.j2c;.jpc"}

    mtd impl decode(bytes: const [..] u8, options: DecodeOptions)->Image fail
    {
        if bytes.count > cast(u64, Swag.S64.Max) or (options.maxInputBytes and bytes.count > options.maxInputBytes)
        {
            fail UnsupportedFormatError{"JPEG 2000 exceeds the encoded byte limit"}
        }

        let raw = bytes.count >= 4 and bytes[0] == 0xFF and bytes[1] == 0x4F and bytes[2] == 0xFF and bytes[3] == 0x51
        if not raw and (bytes.count < Signature.count or not Slice.equals(bytes[until Signature.count], Signature))
        {
            fail InvalidFormatError{"JPEG 2000 signature is invalid"}
        }

        var input = Input{bytes}
        var reader: Reader
        try reader.start(&input, raw)
        let picture = unwrap reader.picture
        var shape = try layout(picture, options)
        if not options.decodePixels
        {
            return Image.describe(shape.width, shape.height, shape.format)
        }

        try reader.decode()
        shape = try layout(picture, options)
        try checkColor(picture)
        var image = Image.create(shape.width, shape.height, shape.format)
        let components = unwrap picture.components
        if shape.format == .RGB8 and components[0].precision == 8 and components[1].precision == 8 and
           components[2].precision == 8 and not (components[0].signed | components[1].signed | components[2].signed)
        {
            writeRgb8(&image, picture)
        }
        else if shape.bits == 8
        {
            writeSamples!{u8}(&image, picture, shape.bits)
        }
        else
        {
            writeSamples!{u16}(&image, picture, shape.bits)
        }

        if options.decodeMetadata and picture.icc and picture.iccLength
        {
            var profile: ImageMetadata
            profile.tag = "ICC"
            let profileBytes = picture.icc
            profile.value.add(profileBytes[until picture.iccLength])
            image.metadata.add(#move profile)
        }

        return #move image
    }
}
