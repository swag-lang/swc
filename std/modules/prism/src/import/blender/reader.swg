#global #[Swag.StrictSafety]
#global namespace Blender

using Core, Core.Math, Core.Errors

func invalidError(message: string)->InvalidFormatError => {Errors.mkString(message)}

func limitError(message: string)->OverflowError => {Errors.mkString(message)}

struct ByteReader
{
    bytes:     [..] const u8 = []
    bigEndian: bool
    offset:    u64
}

impl ByteReader
{
    mtd const has(start, count: u64)->bool
        => start <= .bytes.count and count <= .bytes.count - start

    mtd skip(count: u64) fail
    {
        if not .has(.offset, count)
        {
            fail invalidError("Blender file ends inside a data block")
        }

        .offset += count
    }

    mtd const matches(offset: u64, text: string)->bool
    {
        if not .has(offset, text.count)
        {
            return false
        }

        for byte, index in text where .bytes[offset + index] != byte
        {
            return false
        }

        return true
    }

    mtd read(count: u64)->u64 fail
    {
        let start = .offset
        try .skip(count)
        return .number(start, count)
    }

    mtd consumeMagic(text: string) fail
    {
        if not .matches(.offset, text)
        {
            fail invalidError("Blender SDNA section is missing or out of order")
        }

        .offset += text.count
    }

    mtd text()->String fail
    {
        let start = .offset
        while .offset < .bytes.count and .bytes[.offset]
        {
            .offset += 1
        }

        try .skip(1)
        return .name(start, .offset - start - 1)
    }

    mtd const name(offset, count: u64)->String
    {
        var length = 0_u64
        while length < count and .bytes[offset + length]
        {
            length += 1
        }

        let bytes = .bytes[offset until offset + length]
        return Utf8.isValid(bytes) ? String.from(cast(string, bytes)) : Text.decode(bytes, .Windows1252)
    }

    // The caller has checked that the requested field fits inside its block.
    #[Swag.Inline]
    mtd const number(offset, count: u64)->u64
    {
        var result: u64
        if .bigEndian
        {
            for index in count
            {
                result = result << 8 | .bytes[offset + index]
            }
        }
        else
        {
            for index in count
            {
                result |= cast(u64, .bytes[offset + index]) << (index * 8)
            }
        }

        return result
    }

    #[Swag.Inline]
    mtd const floatAt(offset: u64)->f32 => cast #bit(f32, cast(u32, .number(offset, 4)))

    mtd const vectorAt(offset: u64)->Vector3
        =>
    {.floatAt(offset), .floatAt(offset + 4), .floatAt(offset + 8)}
}
