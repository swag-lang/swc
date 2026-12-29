#global #[Swag.StrictSafety]
#global namespace Maya

using Core, Core.Math, Core.Errors

struct BinaryChunk
{
    tag:     string        = ""
    form:    string        = ""
    content: [..] const u8 = []
}

// A cursor limited to one binary chunk or one attribute value.
struct BinaryCursor
{
    bytes:  [..] const u8 = []
    offset: u64
}

impl BinaryCursor
{
    mtd const remaining()->u64 => .bytes.count - .offset

    mtd take(count: u64)->[..] const u8 fail
    {
        if count > .remaining()
        {
            fail InvalidFormatError{"Maya Binary data ends before the declared field"}
        }

        let start = .offset
        .offset += count
        return .bytes[start until .offset]
    }

    mtd skip(count: u64) fail
    {
        discard try .take(count)
    }

    mtd read!{T}()->T fail => Math.readBigEndian!{T}(try .take(#sizeof(T)), 0)

    mtd cString()->string fail
    {
        let start  = .offset
        let length = Slice.findLinear(.bytes[start until], 0_u8)
        if length == Swag.U64.Max
        {
            fail InvalidFormatError{"Maya Binary string is missing its terminator"}
        }

        .offset += length + 1
        return cast(string, .bytes[start until start + length])
    }

    mtd chunk(wide: bool)->BinaryChunk fail
    {
        let tag    = cast(string, try .take(4))
        let isForm = tag == "FOR4" or
                     tag == "FOR8" or
                     tag == "LIS4" or
                     tag == "LIS8" or
                     tag == "CAT4" or
                     tag == "CAT8"
        if isForm and (tag[3] == '8') != wide
        {
            fail InvalidFormatError{"Maya Binary container width changes within the file"}
        }

        if wide
        {
            // The tag field has four additional bytes. Some Maya releases leave them uninitialized.
            try .skip(4)
        }

        let length    = wide ? try .read!{u64}() : cast(u64, try .read!{u32}())
        let content   = try .take(length)
        let alignment = wide and not isForm ? 8_u64 : 4_u64
        try .skip((alignment - length % alignment) % alignment)
        if isForm
        {
            if length < 4
            {
                fail InvalidFormatError{"Maya Binary container is missing its form type"}
            }

            return {tag, cast(string, content[until 4]), content[4 until]}
        }

        return {tag, "", content}
    }
}
