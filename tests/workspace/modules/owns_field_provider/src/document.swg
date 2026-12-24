#global public

using Core

struct Header
{
    public value: s32
}

// The document owns its header and grows its lines. Seen from another module, a method
// that grows the lines is summarized as reallocating something of the document, without
// saying what.
struct Document
{
    #[Swag.Owns]
    public header: maybe *Header
    public lines:  Array!{s32}
}

impl Document
{
    mtd opDrop()
    {
        .dropHeader()
    }

    #[Swag.NoInline]
    mtd setup(value: s32)
    {
        .dropHeader()
        let header = cast(*Header, Memory.alloc(#sizeof(Header)))
        header.value = value
        .header      = header
    }

    #[Swag.NoInline]
    mtd addLine(value: s32)
    {
        .lines.add(value)
    }

    #[Swag.NoInline]
    mtd dropHeader()
    {
        Memory.free(.header, #sizeof(Header))
        .header = null
    }
}
