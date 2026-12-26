#global #[Swag.StrictSafety]

//! Format: FITS tiled image compression metadata.
//! Role: Identifies image rasters in binary tables and validates their tile geometry.

#global namespace Fits

using Swag, Core, Core.Errors, Core.Math

internal enum TileCompression
{
    None
    Rice
    Gzip
    ShuffledGzip
    HCompress
    Plio
}

internal enum TileQuantization
{
    None
    Nearest
    Dither
    PreserveZero
}

internal struct TileReference
{
    column, descriptorBytes: u64
    elementBytes = 1_u64
}

internal struct TileScalar
{
    column, bytes: u64
}

internal struct QuantizedTiles
{
    mode:               TileQuantization
    scale, zero, blank: TileScalar
    hasBlank:           bool
    defaultBlank:       s32
    ditherSeed:         u32
    gzip:               TileReference
}

internal struct TiledLayout
{
    compression:              TileCompression
    size:                     [3] u64
    rowSize, heap, dataBytes: u64
    payload:                  TileReference
    quantized:                QuantizedTiles
    riceBlock, riceBytes:     u32
    hSmooth, plioUnsigned:    bool
}

private struct TileField
{
    name   = ""
    format = ""
}

private struct TileHeader
{
    axes:       u64
    dimensions: [3] u64
    tileSize:   [3] u64 = [Swag.U64.Max, 1, 1]
    heap:       u64
    fields:     u64
    bitpix:     s64
    primary:    bool
    colorAxis           = ""
    quantization        = ""
    parameterName       = ""
    parameterValue      = ""
    parameterName2      = ""
    parameterValue2     = ""
    ditherSeed: u64     = 1
    riceBlock:  u64
    riceBytes:  u64     = 4
    oldRice:    bool
    zblank:     s64
    hasZblank:  bool
    masked:     bool
    columns:    [MaxAxes] TileField
}

private func indexedTableKey(key, prefix: string)->u32
{
    if key.count <= prefix.count or key[until prefix.count] != prefix
    {
        return 0
    }

    var index: u32
    for at in prefix.count until key.count
    {
        let digit = key[at]
        if digit < '0' or digit > '9'
        {
            return 0
        }

        index = index * 10 + digit - '0'
    }

    return index <= MaxAxes ? index : 0
}

private struct TableFormat
{
    width, repeat: u64
    kind, element: u8
}

private func tableFormat(format: string)->TableFormat fail
{
    var cursor, repeat: u64
    while cursor < format.count and format[cursor] >= '0' and format[cursor] <= '9'
    {
        let digit = cast(u64, format[cursor] - '0')
        if repeat > (Swag.U64.Max - digit) / 10
        {
            fail InvalidFormatError{"FITS binary table column width is out of range"}
        }

        repeat = repeat * 10 + digit
        cursor += 1
    }

    if cursor == format.count
    {
        fail InvalidFormatError{"FITS binary table column has no type"}
    }

    if not cursor
    {
        repeat = 1
    }

    let kind = format[cursor]
    if kind == 'X'
    {
        return {repeat / 8 + cast(u64, repeat % 8 != 0), repeat, kind}
    }

    var width: u64
    switch kind
    {
    case 'A', 'B', 'L':      width = 1
    case 'I':                width = 2
    case 'E', 'J':           width = 4
    case 'C', 'D', 'K', 'P': width = 8
    case 'M', 'Q':           width = 16
    default:                 fail InvalidFormatError{"FITS binary table column has an invalid type"}
    }

    var element: u8
    if kind == 'P' or kind == 'Q'
    {
        if cursor + 1 == format.count
        {
            fail InvalidFormatError{"FITS binary table descriptor has no element type"}
        }

        element = format[cursor + 1]
    }

    return {try multiplySize(repeat, width), repeat, kind, element}
}

internal func readTileHeader(buffer: [..] const u8, hdu: *Hdu, compression: TileCompression, rowSize, rows: u64) fail
    where hdu.name keeps buffer
{
    let layout     = ref hdu.layout
    var header     = TileHeader{}
    let tableBytes = rowSize * rows
    header.heap = tableBytes
    for index in (layout.headerEnd - layout.headerStart) / CardBytes
    {
        let card = readCard(buffer, layout.headerStart + index * CardBytes)
        if not card.assignment
        {
            continue
        }

        switch card.key
        {
        case "ZNAXIS":
            header.axes = try nonnegativeInteger(card.value())

        case "ZNAXIS1":
            header.dimensions[0] = try nonnegativeInteger(card.value())

        case "ZNAXIS2":
            header.dimensions[1] = try nonnegativeInteger(card.value())

        case "ZNAXIS3":
            header.dimensions[2] = try nonnegativeInteger(card.value())

        case "ZTILE1":
            header.tileSize[0] = try nonnegativeInteger(card.value())

        case "ZTILE2":
            header.tileSize[1] = try nonnegativeInteger(card.value())

        case "ZTILE3":
            header.tileSize[2] = try nonnegativeInteger(card.value())

        case "ZBITPIX":
            header.bitpix = try integer(card.value())

        case "ZSIMPLE":
            header.primary = card.value() == "T"

        case "ZQUANTIZ":
            header.quantization = stringValue(card.value())

        case "ZDITHER0":
            header.ditherSeed = try nonnegativeInteger(card.value())

        case "ZMASKCMP":
            header.masked = true

        case "ZNAME1":
            header.parameterName = stringValue(card.value())

        case "ZVAL1":
            if compression == .Rice
            {
                header.riceBlock = try nonnegativeInteger(card.value())
            }
            else
            {
                header.parameterValue = card.value()
            }

        case "ZVAL2":
            if compression == .Rice
            {
                header.riceBytes = try nonnegativeInteger(card.value())
            }
            else if compression == .HCompress
            {
                header.parameterValue2 = card.value()
            }

        case "ZNAME2":
            if compression == .Rice
            {
                header.oldRice = stringValue(card.value()) == "NOISEBIT"
            }
            else if compression == .HCompress
            {
                header.parameterName2 = stringValue(card.value())
            }

        case "TFIELDS":
            header.fields = try nonnegativeInteger(card.value())

        case "THEAP":
            header.heap = try nonnegativeInteger(card.value())

        case "CTYPE3":
            header.colorAxis = stringValue(card.value())

        case "BSCALE":
            layout.scale = try real(card.value())

        case "BZERO":
            layout.zero = try real(card.value())

        case "BLANK":
            layout.blank    = try integer(card.value())
            layout.hasBlank = true

        case "ZBLANK":
            header.zblank    = try integer(card.value())
            header.hasZblank = true

        case "EXTNAME":
            hdu.name = stringValue(card.value())

        case "EXTVER":
            hdu.version = try nonnegativeInteger(card.value())

        default:
            let typeIndex = indexedTableKey(card.key, "TTYPE")
            let formIndex = indexedTableKey(card.key, "TFORM")
            if typeIndex
            {
                header.columns[typeIndex - 1].name = stringValue(card.value())
            }
            else if formIndex
            {
                if header.columns[formIndex - 1].format.count
                {
                    fail InvalidFormatError{"FITS binary table column type is repeated"}
                }

                header.columns[formIndex - 1].format = stringValue(card.value())
            }
        }
    }

    let bitpix = header.bitpix
    if bitpix != 8 and
       bitpix != 16 and
       bitpix != 32 and
       bitpix != 64 and
       bitpix != -32 and
       bitpix != -64
    {
        fail InvalidFormatError{"invalid FITS tile sample type"}
    }

    let sampleBytes = cast(u64, Math.abs(bitpix)) / 8
    let riceBytes   = header.oldRice ? 4_u64 : header.riceBytes
    if compression == .Rice and
       (bitpix == 64 or
        (bitpix > 0 and riceBytes < sampleBytes) or
        (riceBytes != 1 and riceBytes != 2 and riceBytes != 4))
    {
        return
    }

    if header.masked or (bitpix == 64 and (compression == .HCompress or compression == .Plio))
    {
        return
    }

    if compression == .Rice and (not header.riceBlock or header.riceBlock > Swag.U32.Max)
    {
        fail InvalidFormatError{"invalid FITS Rice compression block size"}
    }

    if not header.axes or header.axes > 3
    {
        return
    }

    let width  = header.dimensions[0]
    let height = header.axes >= 2 ? header.dimensions[1] : 1_u64
    let planes = header.axes == 3 ? header.dimensions[2] : 1_u64
    if not width or
       not height or
       width > Swag.S32.Max or
       height > Swag.S32.Max or
       (planes != 1 and planes != 3)
    {
        return
    }

    if planes == 3 and (not header.primary or header.colorAxis.count) and header.colorAxis != "RGB"
    {
        return
    }

    let tileWidth  = Math.min(width, header.tileSize[0])
    let tileHeight = Math.min(height, header.tileSize[1])
    let tilePlanes = Math.min(planes, header.tileSize[2])
    if not tileWidth or
       not tileHeight or
       not tilePlanes or
       not header.fields or
       header.fields > MaxAxes or
       header.heap < tableBytes or
       header.heap > hdu.dataBytes
    {
        fail InvalidFormatError{"invalid FITS tile table dimensions or heap offset"}
    }

    let tilesAcross = 1 + (width - 1) / tileWidth
    let tilesDown   = 1 + (height - 1) / tileHeight
    let tileGroups  = 1 + (planes - 1) / tilePlanes
    if tilesAcross * tilesDown * tileGroups != rows
    {
        fail InvalidFormatError{"FITS tile table row count does not match the image geometry"}
    }

    var hSmooth: bool
    if compression == .HCompress
    {
        // HCOMPRESS packets describe a single plane.
        if tilePlanes != 1
        {
            return
        }

        let smooth = header.parameterName == "SMOOTH" ? header.parameterValue :
                     header.parameterName2 == "SMOOTH" ? header.parameterValue2 : ""
        switch smooth
        {
        case "", "F", "0": break
        case "T", "1":     hSmooth = true
        default:           fail InvalidFormatError{"FITS HCOMPRESS smoothing flag is invalid"}
        }
    }

    var payload   = TileReference{}
    var quantized = QuantizedTiles{}
    var offset: u64
    for index in header.fields
    {
        let field  = ref header.columns[index]
        let format = try tableFormat(field.format)
        if format.width > rowSize - offset
        {
            fail InvalidFormatError{"FITS binary table columns exceed the row width"}
        }

        switch field.name
        {
        case "COMPRESSED_DATA", "GZIP_COMPRESSED_DATA":
            let mainTile = field.name == "COMPRESSED_DATA"
            let selected = mainTile ? ref payload : ref quantized.gzip
            let plio     = mainTile and compression == .Plio
            if selected.descriptorBytes or
               (format.kind != 'P' and format.kind != 'Q') or
               format.repeat != 1 or
               format.element != (plio ? 'I' : 'B')
            {
                fail InvalidFormatError{"FITS compressed image has an invalid data column"}
            }

            deref selected = {offset, format.width, plio ? 2 : 1}

        case "ZSCALE", "ZZERO":
            let selected = field.name == "ZSCALE" ? ref quantized.scale : ref quantized.zero
            if selected.bytes or format.repeat != 1 or (format.kind != 'D' and format.kind != 'E')
            {
                fail InvalidFormatError{"FITS compressed image has an invalid quantization column"}
            }

            deref selected = {offset, format.width}

        case "ZBLANK":
            if quantized.blank.bytes or format.repeat != 1 or format.kind != 'J'
            {
                fail InvalidFormatError{"FITS compressed image has an invalid null value column"}
            }

            quantized.blank = {offset, format.width}

        case "NULL_PIXEL_MASK":
            return
        }

        offset += format.width
    }

    if not payload.descriptorBytes or offset != rowSize
    {
        fail InvalidFormatError{"FITS tile table row layout is incomplete"}
    }

    let hasScale = quantized.scale.bytes or quantized.zero.bytes

    // Astropy records an explicit zero quantization level for lossless gzip images.
    let lossless = bitpix < 0 and
                   (compression == .Gzip or compression == .ShuffledGzip) and
                   not hasScale and
                   header.quantization == "NO_DITHER" and
                   header.parameterName == "NOISEBIT" and
                   header.parameterValue.count and
                   (try real(header.parameterValue)) == 0
    if bitpix < 0 and (hasScale or (header.quantization.count and header.quantization != "NONE" and not lossless))
    {
        if not quantized.scale.bytes or not quantized.zero.bytes
        {
            fail InvalidFormatError{"FITS quantized image is missing its scale or zero column"}
        }

        switch header.quantization
        {
        case "", "NO_DITHER":        quantized.mode = .Nearest
        case "SUBTRACTIVE_DITHER_1": quantized.mode = .Dither
        case "SUBTRACTIVE_DITHER_2": quantized.mode = .PreserveZero
        default: return
        }

        if compression == .Rice and riceBytes != 4
        {
            return
        }

        if quantized.mode != .Nearest and (not header.ditherSeed or header.ditherSeed > 10000)
        {
            fail InvalidFormatError{"FITS dither seed is outside its defined range"}
        }

        quantized.ditherSeed = cast(u32, header.ditherSeed)
        quantized.hasBlank   = header.hasZblank or layout.hasBlank or quantized.blank.bytes
        let blank = header.hasZblank ? header.zblank : layout.blank
        if blank < Swag.S32.Min or blank > Swag.S32.Max
        {
            fail InvalidFormatError{"FITS quantized null value is outside the encoded sample range"}
        }

        quantized.defaultBlank = cast(s32, blank)
    }
    else if hasScale or
            quantized.blank.bytes or
            (bitpix < 0 and (compression == .Rice or compression == .HCompress or compression == .Plio))
    {
        return
    }

    // Lossless floating-point tiles carry undefined values in their IEEE samples.
    if bitpix < 0
    {
        layout.hasBlank = false
    }
    else if header.hasZblank
    {
        layout.hasBlank = true
        layout.blank    = header.zblank
    }

    let plioUnsigned = compression == .Plio and bitpix == 16 and layout.zero == 32768
    if plioUnsigned
    {
        // The inverse line list stores unsigned labels regardless of the FITS zero offset.
        layout.zero *= layout.scale
    }

    layout.bitpix  = cast(s32, bitpix)
    layout.width   = cast(s32, width)
    layout.height  = cast(s32, height)
    layout.planes  = cast(s32, planes)
    layout.samples = width * height
    layout.tile    = {compression: compression,
                      size: [tileWidth, tileHeight, tilePlanes], rowSize: rowSize,
                      payload: payload, quantized: quantized, heap: header.heap, dataBytes: hdu.dataBytes,
                      riceBlock: cast(u32, header.riceBlock), riceBytes: cast(u32, riceBytes), hSmooth: hSmooth, plioUnsigned: plioUnsigned}
}
