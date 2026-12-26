#global #[Swag.StrictSafety]

//! Format: FITS header and data units.
//! Role: Validates HDU extents and identifies the layouts of supported image arrays.

#global namespace Fits

using Core, Core.Errors, Core.Math

internal const CardBytes         = 80_u64
private const BlockBytes         = 2880_u64
private const MaxHeaderBytes     = 256 * BlockBytes
internal const MetadataSignature = 0x5354_4946_u32     // FITS
internal const MaxAxes           = 999

private enum Field
{
    None
    SampleType
    Axes
    Parameters
    Groups
    RandomGroups
    ColorAxis
    Scale
    Zero
    Blank
    Name
    Version
}

internal struct Layout
{
    offset, headerStart, headerEnd: u64
    bitpix:   s32
    width, height, planes: s32
    samples:  u64
    scale = 1.0_f64
    zero:     f64
    blank:    s64
    hasBlank: bool
    tile:     TiledLayout
}

internal impl Layout
{
    mtd const checkedFormat(options: DecodeOptions)->PixelFormat fail
    {
        let gray   = .planes == 1
        var format = gray ? PixelFormat.GrayF32 : PixelFormat.RGBF32
        if not .hasBlank and .scale == 1
        {
            if .bitpix == 8 and .zero == 0
            {
                format = gray ? .Gray8 : .RGB8
            }
            else if .bitpix == 16 and .zero == 32768
            {
                // Bias preserves the full unsigned range in a signed FITS word.
                format = gray ? .Gray16 : .RGB16
            }
        }

        if .width > Swag.S32.Max / cast(s32, format.bitsPerPixel() / 8)
        {
            fail UnsupportedFormatError{"FITS image row is too large"}
        }

        try options.checkImage(.width, .height, format)
        return format
    }
}

internal struct Hdu
{
    layout:    Layout
    dataBytes: u64
    image:     bool
    name = ""
    version:   u64
}

internal struct Card
{
    text, key:  string
    assignment: bool
}

internal impl Card
{
    mtd const value()->string
    {
        if not .assignment
        {
            return Latin1.trim(.text[8 to])
        }

        var quoted: bool
        for index in 10 until CardBytes
        {
            if .text[index] == '\''
            {
                quoted = not quoted
            }
            else if .text[index] == '/' and not quoted
            {
                return Latin1.trim(.text[10 until index])
            }
        }

        return Latin1.trim(.text[10 to])
    }
}

internal func readCard(buffer: [..] const u8, offset: u64)->Card
{
    let text = cast(string, buffer[offset until offset + CardBytes])
    return {text, Latin1.trim(text[until 8]), text[8] == '=' and text[9] == ' '}
}

internal func integer(value: string)->s64 fail
{
    return catch StrConv.toS64(value)
    {
        fail InvalidFormatError{"invalid FITS integer header value"}
    }
}

internal func nonnegativeInteger(value: string)->u64 fail
{
    let number = try integer(value)
    if number < 0
    {
        fail InvalidFormatError{"FITS HDU sizes must be nonnegative"}
    }

    return cast(u64, number)
}

internal func real(value: string)->f64 fail
{
    // FITS also writes the exponent with a 'D'.
    var expanded: Array!{u8}
    expanded = value
    let exponent = Math.min(Slice.findLinear(value, 'D'), Slice.findLinear(value, 'd'))
    if exponent < value.count
    {
        expanded[exponent] = 'E'
    }

    let number = catch StrConv.toF64(cast(string, expanded.toSlice()))
    {
        fail InvalidFormatError{"invalid FITS real header value"}
    }

    if not Math.isFinite(number)
    {
        fail InvalidFormatError{"FITS scaling values must be finite"}
    }

    return number
}

internal func stringValue(value: string)->string
{
    return value.count >= 2 and value[0] == '\'' and value[value.count - 1] == '\'' ?
           Latin1.trim(value[1 until value.count - 1]) : ""
}

private func axisNumber(key: string)->u32
{
    if key.count <= 5 or key[until 5] != "NAXIS"
    {
        return 0
    }

    var number: u32
    for index in 5 until key.count
    {
        let digit = key[index]
        if digit < '0' or digit > '9'
        {
            return 0
        }

        number = number * 10 + digit - '0'
    }

    return number
}

private func fieldMask(field: Field)->u32 => 1_u32 << cast(u32, field)

internal func multiplySize(a, b: u64)->u64 fail
{
    if b and a > Swag.U64.Max / b
    {
        fail InvalidFormatError{"FITS HDU size overflows the file range"}
    }

    return a * b
}

private struct Header
{
    hdu:          Hdu
    dimensions:   [MaxAxes] u64
    seenAxes:     [(MaxAxes + 63) / 64] u64
    axes:         u32
    fields:       u32
    parameters:   u64
    groups:       u64 = 1
    randomGroups: bool
    binaryTable, compressedImage: bool
    compression:  TileCompression
    colorAxis         = ""
}

private impl Header
{
    mtd assignment(card: Card) fail
    {
        let key = card.key
        var field: Field
        switch key
        {
        case "BITPIX":  field = .SampleType
        case "NAXIS":   field = .Axes
        case "PCOUNT":  field = .Parameters
        case "GCOUNT":  field = .Groups
        case "GROUPS":  field = .RandomGroups
        case "CTYPE3":  field = .ColorAxis
        case "BSCALE":  field = .Scale
        case "BZERO":   field = .Zero
        case "BLANK":   field = .Blank
        case "EXTNAME": field = .Name
        case "EXTVER":  field = .Version
        }

        if field == .None
        {
            let axis = axisNumber(key)
            if axis
            {
                let index = axis - 1
                let mask  = 1_u64 << (index & 63)
                if .seenAxes[index / 64] & mask
                {
                    fail InvalidFormatError{"FITS axis length is repeated"}
                }

                .seenAxes[index / 64] |= mask
                .dimensions[index]    = try nonnegativeInteger(card.value())
            }

            return
        }

        if not .hdu.image and cast(u32, field) >= cast(u32, Field.ColorAxis)
        {
            return
        }

        let mask = fieldMask(field)
        if .fields & mask
        {
            fail InvalidFormatError{"FITS HDU layout field is repeated"}
        }

        .fields |= mask
        let value = card.value()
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

            .hdu.layout.bitpix = cast(s32, number)

        case .Axes:
            let count = try nonnegativeInteger(value)
            if count > MaxAxes
            {
                fail InvalidFormatError{"invalid FITS axis count"}
            }

            .axes = cast(u32, count)

        case .Parameters:
            .parameters = try nonnegativeInteger(value)

        case .Groups:
            .groups = try nonnegativeInteger(value)

        case .RandomGroups:
            if value != "T" and value != "F"
            {
                fail InvalidFormatError{"invalid FITS GROUPS value"}
            }

            .randomGroups = value == "T"

        case .ColorAxis:
            .colorAxis = value

        case .Scale:
            .hdu.layout.scale = try real(value)

        case .Zero:
            .hdu.layout.zero = try real(value)

        case .Blank:
            .hdu.layout.blank    = try integer(value)
            .hdu.layout.hasBlank = true

        case .Name:
            .hdu.name = stringValue(value)

        case .Version:
            .hdu.version = try nonnegativeInteger(value)

        case .None:
            break
        }
    }

    mtd finish(primary: bool) fail
    {
        let groupFields = fieldMask(.Parameters) | fieldMask(.Groups)
        var required    = fieldMask(.SampleType) | fieldMask(.Axes)
        if not primary or .randomGroups
        {
            required |= groupFields
        }

        if (.fields & required) != required or not .groups
        {
            fail InvalidFormatError{"FITS HDU layout is incomplete"}
        }

        if .randomGroups and (not primary or .axes < 2 or .dimensions[0] != 0)
        {
            fail InvalidFormatError{"invalid FITS random groups layout"}
        }

        if .hdu.image and not .randomGroups and (.parameters or .groups != 1)
        {
            fail InvalidFormatError{"invalid FITS image PCOUNT or GCOUNT"}
        }

        let first    = .randomGroups ? 1_u32 : 0_u32
        var hasArray = .axes != 0
        for axis in .axes
        {
            if not (.seenAxes[axis / 64] & (1_u64 << (axis & 63)))
            {
                fail InvalidFormatError{"FITS HDU is missing an axis length"}
            }

            if axis >= first
            {
                hasArray = hasArray and .dimensions[axis] != 0
            }
        }

        var samples = hasArray ? 1_u64 : 0_u64
        if hasArray
        {
            for axis in first until .axes
            {
                samples = try multiplySize(samples, .dimensions[axis])
            }
        }

        if samples > Swag.U64.Max - .parameters
        {
            fail InvalidFormatError{"FITS HDU size overflows the file range"}
        }

        let sampleBytes = cast(u64, Math.abs(.hdu.layout.bitpix) / 8)
        .hdu.dataBytes = try multiplySize(try multiplySize(samples + .parameters, .groups), sampleBytes)
        if not .hdu.image or .randomGroups or not samples or .axes > 3
        {
            return
        }

        let width  = .dimensions[0]
        let height = .axes >= 2 ? .dimensions[1] : 1_u64
        let planes = .axes == 3 ? .dimensions[2] : 1_u64
        if width > Swag.S32.Max or height > Swag.S32.Max or (planes != 1 and planes != 3)
        {
            return
        }

        // A primary array keeps the existing unlabelled RGB convention. An extension
        // with three planes needs a color axis to distinguish RGB from three observations.
        if planes == 3 and (not primary or .colorAxis.count) and stringValue(.colorAxis) != "RGB"
        {
            return
        }

        if .hdu.layout.hasBlank and .hdu.layout.bitpix < 0
        {
            fail InvalidFormatError{"floating-point FITS data cannot use an integer BLANK value"}
        }

        .hdu.layout.width   = cast(s32, width)
        .hdu.layout.height  = cast(s32, height)
        .hdu.layout.planes  = cast(s32, planes)
        .hdu.layout.samples = width * height
    }
}

internal func readHdu(buffer: [..] const u8, start: u64)->Hdu fail
{
    var header: Header
    let primary = start == 0
    let count   = Math.min(MaxHeaderBytes, buffer.count - start) / CardBytes
    for index in count
    {
        let position = start + index * CardBytes
        let card     = readCard(buffer, position)
        if not index
        {
            if primary
            {
                if card.key != "SIMPLE" or not card.assignment or card.value() != "T"
                {
                    fail InvalidFormatError{"FITS primary header does not begin with SIMPLE = T"}
                }

                header.hdu.image = true
            }
            else
            {
                let extension = stringValue(card.value())
                if card.key != "XTENSION" or not card.assignment or not extension.count
                {
                    fail InvalidFormatError{"FITS extension header does not begin with XTENSION"}
                }

                header.hdu.image   = extension == "IMAGE"
                header.binaryTable = extension == "BINTABLE"
            }

            continue
        }

        if card.key == "END"
        {
            if card.value().count
            {
                fail InvalidFormatError{"invalid FITS END card"}
            }

            let bytes  = (index + 1) * CardBytes
            let padded = ((bytes + BlockBytes - 1) / BlockBytes) * BlockBytes
            if padded > buffer.count - start
            {
                fail InvalidFormatError{"FITS header block is truncated"}
            }

            try header.finish(primary)
            header.hdu.layout.headerStart = start
            header.hdu.layout.headerEnd   = position
            header.hdu.layout.offset      = start + padded
            if header.compressedImage and header.compression != .None
            {
                if header.axes != 2 or header.hdu.layout.bitpix != 8 or header.groups != 1
                {
                    fail InvalidFormatError{"invalid FITS compressed binary table header"}
                }

                try readTileHeader(buffer, ref header.hdu, header.compression, header.dimensions[0], header.dimensions[1])
            }

            return #move header.hdu
        }

        if card.assignment
        {
            if header.binaryTable
            {
                if card.key == "ZIMAGE"
                {
                    header.compressedImage = card.value() == "T"
                }
                else if card.key == "ZCMPTYPE"
                {
                    switch stringValue(card.value())
                    {
                    case "RICE_1", "RICE_ONE": header.compression = .Rice
                    case "GZIP_1":             header.compression = .Gzip
                    case "GZIP_2":             header.compression = .ShuffledGzip
                    case "HCOMPRESS_1":        header.compression = .HCompress
                    case "PLIO_1":             header.compression = .Plio
                    }
                }
            }

            try header.assignment(card)
        }
    }

    fail InvalidFormatError{"FITS header is too large or not terminated"}
}

internal func nextHdu(hdu: *const Hdu, length: u64)->u64 fail
{
    if hdu.dataBytes > length - hdu.layout.offset
    {
        fail InvalidFormatError{"FITS HDU data is truncated"}
    }

    let end       = hdu.layout.offset + hdu.dataBytes
    let remainder = hdu.dataBytes % BlockBytes
    let padding   = remainder ? BlockBytes - remainder : 0_u64
    return end + Math.min(padding, length - end)
}

internal func readMetadata(buffer: [..] const u8, layout: *const Layout)->Array!{ImageMetadata}
{
    var result: #returntype
    for index in (layout.headerEnd - layout.headerStart) / CardBytes
    {
        let card = readCard(buffer, layout.headerStart + index * CardBytes)
        if card.key.count
        {
            var property: ImageMetadata
            property.signature = MetadataSignature
            property.tag       = card.key
            property.value     = card.value()
            result.add(#move property)
        }
    }

    return result
}
