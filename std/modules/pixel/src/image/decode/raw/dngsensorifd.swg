//! Format: Camera samples and profile fields from classic TIFF DNG directories.
//! Role: Reads bounded integer, byte, and rational fields for a developed DNG preview.

#global namespace Raw
#global #[Swag.StrictSafety]

using Core, Core.Errors

internal struct DngSensorField
{
    #[Swag.View]
    reader: *const Reader
    data:   u64
    kind:   u32
    count:  u32
}

internal impl DngSensorField
{
    mtd const readInteger(index: u32)->u32 fail
    {
        if index >= .count
        {
            fail InvalidFormatError{"DNG field has too few values"}
        }

        switch .kind
        {
        case 1, 7: return .reader.bytes[.data + index]
        case 3:    return .reader.read16(.data + cast(u64, index) * 2)
        case 4:    return .reader.read32(.data + cast(u64, index) * 4)
        }

        fail InvalidFormatError{"DNG field needs an unsigned integer type"}
    }

    mtd const readNumber(index: u32)->f32 fail
    {
        if .kind != 5 and .kind != 10
        {
            return cast(f32, try .readInteger(index))
        }

        if index >= .count
        {
            fail InvalidFormatError{"DNG field has too few values"}
        }

        let position    = .data + cast(u64, index) * 8
        let numerator   = .reader.read32(position)
        let denominator = .reader.read32(position + 4)
        if not denominator
        {
            fail InvalidFormatError{"DNG rational field has a zero denominator"}
        }

        if .kind == 10
        {
            return cast(f32, cast #bit(s32, numerator)) / cast(f32, cast #bit(s32, denominator))
        }

        return cast(f32, numerator) / cast(f32, denominator)
    }

    mtd const readWholeNumber(index: u32)->u32 fail
    {
        if .kind != 5
        {
            return try .readInteger(index)
        }

        if index >= .count
        {
            fail InvalidFormatError{"DNG field has too few values"}
        }

        let position    = .data + cast(u64, index) * 8
        let numerator   = .reader.read32(position)
        let denominator = .reader.read32(position + 4)
        if not denominator
        {
            fail InvalidFormatError{"DNG rational field has a zero denominator"}
        }

        if numerator % denominator
        {
            fail UnsupportedFormatError{"DNG sensor preview needs integer crop coordinates"}
        }

        return numerator / denominator
    }
}

internal struct DngSensorIfd
{
    #[Swag.View]
    reader: *const Reader
    first:  u64
    count:  u32
}

internal impl DngSensorIfd
{
    func open(reader: *const Reader, directory: u32)->DngSensorIfd fail
    {
        if directory < reader.headerBytes
        {
            fail InvalidFormatError{"DNG sensor directory overlaps the file header"}
        }

        discard try reader.checkedRange(directory, 2)
        let count = reader.read16(directory)
        let first = cast(u64, directory) + 2
        discard try reader.checkedRange(first, cast(u64, count) * 12 + 4)
        if count > 1024
        {
            fail UnsupportedFormatError{"DNG sensor directory has too many entries"}
        }

        return {reader, first, count}
    }

    // Only the fallback looks up these tags, after stored-preview selection has completed.
    mtd const field(tag: u32)->DngSensorField fail
    {
        for index in .count
        {
            let at = .first + cast(u64, index) * 12
            if .reader.read16(at) != tag
            {
                continue
            }

            let kind = .reader.read16(at + 2)
            var size: u32
            switch kind
            {
            case 1, 7:  size = 1
            case 3, 8:  size = 2
            case 4, 11: size = 4
            case 5, 10: size = 8
            default:    fail InvalidFormatError{"DNG field has an unsupported TIFF value type"}
            }

            let field = try .reader.entryData(at, size)
            return {.reader, field.offset, kind, field.count}
        }

        return {reader: .reader}
    }

    mtd const integer(tag: u32, fallback: u32 = 0)->u32 fail
    {
        let field = try .field(tag)
        if not field.kind
        {
            return fallback
        }

        if field.count != 1
        {
            fail InvalidFormatError{"DNG integer field needs one value"}
        }

        return try field.readInteger(0)
    }

    mtd const number(tag: u32, fallback: f32 = 0)->f32 fail
    {
        let field = try .field(tag)
        if not field.kind
        {
            return fallback
        }

        if field.count != 1
        {
            fail InvalidFormatError{"DNG numeric field needs one value"}
        }

        return try field.readNumber(0)
    }
}
