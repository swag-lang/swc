#global private
using Swag

struct AstAfterInvalidCastStringBuilder
{
    buf: [512] u8
    len: s32
}

struct AstAfterInvalidCastString
{
    buffer: maybe [*] u8
    length: u64
}

impl AstAfterInvalidCastString
{
    #[Swag.Implicit, Swag.Inline]
    mtd const opCast()->string
    {
        return Swag.makeString(.buffer, .length)
    }
}

impl AstAfterInvalidCastStringBuilder
{
    mtd append(val: string)
    {
        Swag.memcpy(ref .buf[.len], val.buffer, cast(u64, val.count))
        .len += cast(s32, val.count)
    }

    mtd toString()->AstAfterInvalidCastString
    {
        var result: AstAfterInvalidCastString
        result.buffer = ref .buf[0]
        result.length = cast(u64, .len)
        return result
    }
}

struct AstAfterInvalidCastDialog {}

struct AstAfterInvalidCastSignal!{T}
{
    arr: maybe [..] T
}

impl AstAfterInvalidCastSignal
{
    mtd call(params: ...)
    {
        for fn in .arr
        {
            #ast
            {
                var sb: AstAfterInvalidCastStringBuilder
                let ts = #typeof(T)
                let tsParameters = ts.parameters
                sb.append("fn(")
                for i in tsParameters.count
                {
                    if i
                    {
                        sb.append(",")
                    }
                    sb.append("assume cast(")
                    let paramType = unwrap tsParameters[i].pointedType
                    sb.append(unwrap paramType.fullname)
                    sb.append(", params[")
                    sb.append("0")
                    sb.append("])")
                }
                sb.append(")\n")
                return sb.toString()
            }
        }
    }
}

struct AstAfterInvalidCastOwner
{
    callback: maybe func||(*AstAfterInvalidCastDialog, string)->bool
    signal:   AstAfterInvalidCastSignal!{func||(*AstAfterInvalidCastOwner)}
}

    impl AstAfterInvalidCastOwner
{
    mtd validSignalCall()
    {
        .signal.call(me)
    }

        mtd install()
    {
        let captured: maybe *AstAfterInvalidCastDialog = null
            .callback = mtd|captured|(dlg, id) { discard id; return captured == dlg }     // swc-expected-error {{sema_err_cannot_cast}}
        .signal.call(me)
    }
}

#run
{
    var owner: AstAfterInvalidCastOwner
    owner.validSignalCall()
    owner.install()
}
