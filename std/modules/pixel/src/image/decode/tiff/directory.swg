//! Format: Tagged Image File Format (TIFF) decoder component.
//! Supported: Classic and BigTIFF headers, directory chains, and integer, rational and floating-point fields in both byte orders.
//! Role: This file owns the file layout, the directory index and checked field access.
//
#global namespace Tiff

using Core, Core.Errors

// Baseline and extension tags
const TAG_NEW_SUBFILE_TYPE  = 254
const TAG_IMAGE_WIDTH       = 256
const TAG_IMAGE_LENGTH      = 257
const TAG_BITS_PER_SAMPLE   = 258
const TAG_COMPRESSION       = 259
const TAG_PHOTOMETRIC       = 262
const TAG_FILL_ORDER        = 266
const TAG_STRIP_OFFSETS     = 273
const TAG_ORIENTATION       = 274
const TAG_SAMPLES_PER_PIXEL = 277
const TAG_ROWS_PER_STRIP    = 278
const TAG_STRIP_BYTE_COUNTS = 279
const TAG_PLANAR_CONFIG     = 284
const TAG_PAGE_NAME         = 285
const TAG_T4_OPTIONS        = 292
const TAG_PAGE_NUMBER       = 297
const TAG_PREDICTOR         = 317
const TAG_COLOR_MAP         = 320
const TAG_TILE_WIDTH        = 322
const TAG_TILE_LENGTH       = 323
const TAG_TILE_OFFSETS      = 324
const TAG_TILE_BYTE_COUNTS  = 325
const TAG_INK_SET           = 332
const TAG_EXTRA_SAMPLES     = 338
const TAG_SAMPLE_FORMAT     = 339
const TAG_JPEG_TABLES       = 347
const TAG_JPEG_PROCESS      = 512
const TAG_JPEG_OFFSET       = 513
const TAG_JPEG_BYTE_COUNT   = 514
const TAG_JPEG_RESTART      = 515
const TAG_JPEG_QUANTIZERS   = 519
const TAG_JPEG_DC_TABLES    = 520
const TAG_JPEG_AC_TABLES    = 521
const TAG_YCC_COEFFICIENTS  = 529
const TAG_YCC_SUBSAMPLING   = 530
const TAG_REFERENCE_LEVELS  = 532
const TAG_XMP               = 700
const TAG_PIXEL_SCALE       = 33550
const TAG_ICC_PROFILE       = 34675
const TAG_GEO_KEYS          = 34735
const TAG_NO_DATA           = 42113
const TAG_LERC_PARAMETERS   = 50674

// Field types
const TYPE_BYTE      = 1
const TYPE_ASCII     = 2
const TYPE_SHORT     = 3
const TYPE_LONG      = 4
const TYPE_RATIONAL  = 5
const TYPE_UNDEFINED = 7
const TYPE_FLOAT     = 11
const TYPE_DOUBLE    = 12
const TYPE_IFD       = 13
const TYPE_LONG8     = 16
const TYPE_IFD8      = 18

func rd16(p: [*] const u8, le: bool)->u32
    where never writes
{
    if le
    {
        return cast(u32, p[0]) | (cast(u32, p[1]) << 8)
    }

    return (cast(u32, p[0]) << 8) | cast(u32, p[1])
}

func rd32(p: [*] const u8, le: bool)->u32
    where never writes
{
    if le
    {
        return cast(u32, p[0]) | (cast(u32, p[1]) << 8) | (cast(u32, p[2]) << 16) | (cast(u32, p[3]) << 24)
    }

    return (cast(u32, p[0]) << 24) | (cast(u32, p[1]) << 16) | (cast(u32, p[2]) << 8) | cast(u32, p[3])
}

func rd64(p: [*] const u8, le: bool)->u64
{
    let first  = cast(u64, rd32(p, le))
    let second = cast(u64, rd32(p + 4, le))
    return le ? first | (second << 32) : (first << 32) | second
}

// Integer types keep their size. Rational and floating-point fields have their own reader.
private func integerSize(type: u32)->u32
{
    switch type
    {
    case TYPE_BYTE:             return 1
    case TYPE_SHORT:            return 2
    case TYPE_LONG, TYPE_IFD:   return 4
    case TYPE_LONG8, TYPE_IFD8: return 8
    default:                    return 0
    }
}

// Byte order and offset width shared by every directory of one file.
struct FileLayout
{
    bytes:          [..] const u8
    littleEndian:   bool
    big:            bool     // BigTIFF stores 64-bit counts and offsets.
    firstDirectory: u64
}

// One directory entry. Values that fit in the offset field are stored there.
struct Entry
{
    type:  u32
    count: u64
    data:  [*] const u8     // address of the value/offset field
}

impl Entry
{
    // Returns the field with its first value only.
    mtd const first()->Entry
        where result from .data =>
    {.type, 1, .data}
}

// Validated integers of one field.
struct Values
{
    data:         [*] const u8
    count:        u64
    type:         u32
    littleEndian: bool
}

impl Values
{
    #[Swag.Inline]
    mtd const read(index: u64)->u64
    {
        switch .type
        {
        case TYPE_BYTE:  return .data[index]
        case TYPE_SHORT: return rd16(.data + index * 2, .littleEndian)
        case TYPE_LONG8, TYPE_IFD8: return rd64(.data + index * 8, .littleEndian)
        default:         return rd32(.data + index * 4, .littleEndian)
        }
    }
}

impl FileLayout
{
    // Reads the file header: byte order, classic or BigTIFF magic, and the first directory offset.
    func parse(bytes: [..] const u8)->FileLayout fail
    {
        if bytes.count < 8
        {
            fail InvalidFormatError{"invalid source buffer"}
        }

        let order = (cast(u32, bytes[0]) << 8) | bytes[1]
        if order != 0x4949 and order != 0x4D4D
        {
            fail InvalidFormatError{"not a tiff"}
        }

        let littleEndian = order == 0x4949
        let base         = bytes.buffer
        switch rd16(base + 2, littleEndian)
        {
        case 42:
            return {bytes, littleEndian, false, rd32(base + 4, littleEndian)}

        case 43:
            if bytes.count < 16 or rd16(base + 4, littleEndian) != 8 or rd16(base + 6, littleEndian)
            {
                fail InvalidFormatError{"BigTIFF header is invalid"}
            }

            return {bytes, littleEndian, true, rd64(base + 8, littleEndian)}

        default:
            fail InvalidFormatError{"not a tiff"}
        }
    }

    // Returns `size` bytes at `offset`, both of which come from the file.
    mtd const view(offset, size: u64)->[..] const u8 fail
    {
        if offset > .bytes.count or size > .bytes.count - offset
        {
            fail InvalidFormatError{"invalid source buffer"}
        }

        return Swag.makeSlice(.bytes.buffer + offset, size)
    }

    #[Swag.Inline]
    mtd const entrySize()->u64 => .big ? 20_u64 : 12_u64

    #[Swag.Inline]
    mtd const countSize()->u64 => .big ? 8_u64 : 2_u64

    #[Swag.Inline]
    mtd const readOffset(p: [*] const u8)->u64 => .big ? rd64(p, .littleEndian) : rd32(p, .littleEndian)

    // Returns the complete entry table of the directory at `offset`.
    mtd const entries(offset: u64)->[..] const u8 fail
    {
        let head  = try .view(offset, .countSize())
        let count = .big ? rd64(head.buffer, .littleEndian) : cast(u64, rd16(head.buffer, .littleEndian))
        if count > .bytes.count / .entrySize()
        {
            fail InvalidFormatError{"invalid source buffer"}
        }

        return try .view(offset + .countSize(), count * .entrySize())
    }

    // Returns the offset of the directory that follows the one at `offset`, or zero after the last.
    mtd const nextDirectory(offset: u64)->u64 fail
    {
        let table = try .entries(offset)
        let link  = try .view(offset + .countSize() + table.count, .big ? 8 : 4)
        return .readOffset(link.buffer)
    }

    mtd const readEntry(field: [*] const u8)->Entry
        where result from field
    {
        let type = rd16(field + 2, .littleEndian)
        return {type, .readOffset(field + 4), field + (.big ? 12 : 8)}
    }

    // Returns the bytes of a field with `size`-byte values, stored inline or at an offset.
    mtd const fieldBytes(entry: Entry, size: u32)->[..] const u8 fail
        where result from me or entry
    {
        if entry.count > .bytes.count / size
        {
            fail InvalidFormatError{"invalid source buffer"}
        }

        let bytes = entry.count * size
        if bytes <= (.big ? 8 : 4)
        {
            return Swag.makeSlice(entry.data, bytes)
        }

        return try .view(.readOffset(entry.data), bytes)
    }

    // Validates the complete field even if the caller needs only its first value.
    mtd const readValues(field: [*] const u8)->Values fail
        where result from me or field
    {
        let entry = .readEntry(field)
        let size  = integerSize(entry.type)
        if not size
        {
            fail UnsupportedFormatError{"unsupported field type"}
        }

        let bytes = try .fieldBytes(entry, size)
        return {bytes.buffer, entry.count, entry.type, .littleEndian}
    }
}

// The first occurrence of each known tag in one directory.
struct Directory
{
    fields:     [TAG_REFERENCE_LEVELS - TAG_IMAGE_WIDTH + 1] maybe [*] const u8
    iccProfile: maybe [*] const u8
    xmp:        maybe [*] const u8
    noData:     maybe [*] const u8     // GDAL text for the value of missing samples.
    lerc:       maybe [*] const u8     // Version and outer compression of LERC blocks.
    geographic: bool     // The page has a GeoTIFF scale or coordinate system.
}

impl Directory
{
    // Index the field addresses in one pass. Keep the first value of a
    // duplicate tag, including in files with unordered directories.
    mtd init(layout: FileLayout, offset: u64) fail
        where .fields keeps layout
        where .iccProfile keeps layout
        where .lerc keeps layout
        where .noData keeps layout
        where .xmp keeps layout
    {
        let table = try layout.entries(offset)
        var field = table.buffer
        for _ in table.count / layout.entrySize()
        {
            let tag = rd16(field, layout.littleEndian)
            if tag >= TAG_IMAGE_WIDTH and tag <= TAG_REFERENCE_LEVELS
            {
                let index = tag - TAG_IMAGE_WIDTH
                if not .fields[index]
                {
                    .fields[index] = field
                }
            }
            else if tag == TAG_ICC_PROFILE and not .iccProfile
            {
                .iccProfile = field
            }
            else if tag == TAG_XMP and not .xmp
            {
                .xmp = field
            }
            else if tag == TAG_NO_DATA and not .noData
            {
                .noData = field
            }
            else if tag == TAG_LERC_PARAMETERS and not .lerc
            {
                .lerc = field
            }
            else if tag == TAG_PIXEL_SCALE or tag == TAG_GEO_KEYS
            {
                .geographic = true
            }

            field += layout.entrySize()
        }
    }

    mtd const find(tag: u32)->maybe [*] const u8 => .fields[tag - TAG_IMAGE_WIDTH]

    // Returns the text of an ASCII field without its terminator, or nothing when the tag is absent.
    mtd const readText(layout: FileLayout, tag: u32)->string fail
        where result from me or layout
    {
        let field = .find(tag)
        if not field
        {
            return ""
        }

        let entry = layout.readEntry(field)
        if entry.type != TYPE_ASCII
        {
            return ""
        }

        let bytes = try layout.fieldBytes(entry, 1)
        var count: u64
        while count < bytes.count and bytes[count]
        {
            count += 1
        }

        return cast(string, bytes[until count])
    }

    // Returns the first value of an integer field, or `defValue` when the tag is absent.
    mtd const readScalar(layout: FileLayout, tag, defValue: u32)->u32 fail
    {
        let field = .find(tag)
        if not field
        {
            return defValue
        }

        let values = try layout.readValues(field)
        if not values.count
        {
            return defValue
        }

        let value = values.read(0)
        if value > Swag.U32.Max
        {
            fail UnsupportedFormatError{"TIFF field value exceeds the supported range"}
        }

        return cast(u32, value)
    }

    // Fills `result` from a rational, floating-point or integer field. An absent tag keeps the defaults.
    mtd const readReals(layout: FileLayout, tag: u32, result: [..] f32) fail
    {
        let field = .find(tag)
        if not field
        {
            return
        }

        let entry = layout.readEntry(field)
        if entry.count < result.count
        {
            fail InvalidFormatError{"TIFF color field has too few values"}
        }

        let le = layout.littleEndian
        switch entry.type
        {
        case TYPE_RATIONAL:
            let data = try layout.fieldBytes(entry, 8)
            for ref value, index in result
            {
                let numerator   = rd32(data.buffer + index * 8, le)
                let denominator = rd32(data.buffer + index * 8 + 4, le)
                if not denominator
                {
                    fail InvalidFormatError{"TIFF rational value has a zero denominator"}
                }

                deref value = cast(f32, cast(f64, numerator) / cast(f64, denominator))
            }

        case TYPE_FLOAT:
            let data = try layout.fieldBytes(entry, 4)
            for ref value, index in result
            {
                deref value = cast #bit(f32, rd32(data.buffer + index * 4, le))
            }

        default:
            let values = try layout.readValues(field)
            for ref value, index in result
            {
                deref value = cast(f32, values.read(index))
            }
        }
    }

    mtd const readIccProfile(layout: FileLayout, options: DecodeOptions)->ImageMetadata fail
    {
        let entry = layout.readEntry(unwrap .iccProfile)
        if (entry.type != TYPE_UNDEFINED and entry.type != TYPE_BYTE) or not entry.count
        {
            fail InvalidFormatError{"TIFF ICC profile entry is invalid"}
        }

        try options.checkRetainedBytes(0, entry.count)
        var profile: #returntype
        profile.tag = "ICC"
        profile.value.add(try layout.fieldBytes(entry, 1))
        return profile
    }
}
