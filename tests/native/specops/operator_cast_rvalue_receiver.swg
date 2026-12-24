#global private

// An rvalue struct receiver flowing through an #[Implicit, Inline] opCast into
// an #[Implicit] opSet: the synthesized opCast call must pass the temporary's
// ADDRESS as its pointer receiver, never the temporary's first bytes as the
// pointer value. Mirrors `g_StoreArgs = Utf8.fromUtf16(...)` in core's premain.
struct CastFat
{
    buf: maybe [*] const u8
    len: u64
}

impl CastFat
{
    #[Swag.Implicit, Swag.Inline]
    mtd const opCast()->string
    {
        let buf = unwrap .buf
        return Swag.makeString(buf, .len)
    }
}

struct CastSink
{
    total: u64
    first: u8
}

impl CastSink
{
    #[Swag.Implicit]
    mtd opSet(value: maybe string)
    {
        .total = value.count
        .first = value.count ? value![0] : 0
    }
}

func makeCastFat(text: string)->CastFat
{
    return CastFat{buf: text.buffer, len: text.count}
}

var g_CastSink: CastSink

#test
{
    // The decoy locals give a by-name symbol recovery something wrong to grab.
    let decoyPtr = "0123456789ABCDEF"
    var decoyLen = 999_u64
    decoyLen += 1

    var sink: CastSink
    sink = makeCastFat("hello")
    Swag.require(sink.total == 5)
    Swag.require(sink.first == 'h'_u8)
    Swag.require(decoyPtr.count == 16)

    // Same shape through a GLOBAL assignment target, like g_StoreArgs.
    g_CastSink = makeCastFat("worldly")
    Swag.require(g_CastSink.total == 7)
    Swag.require(g_CastSink.first == 'w'_u8)
}
