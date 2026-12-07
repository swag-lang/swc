#global private
using Swag

#[Swag.Strict]
alias OrelseStrictHandle = maybe *const void

interface IOrelseProbe
{
    mtd id()->u32
}

struct OrelseProbe
{
    value: u32
}

impl IOrelseProbe for OrelseProbe
{
    mtd impl id()->u32 => .value
}

#test
{
    func zeroLiteralOrelseReturn(value: u8)->u8
    {
        return 0_u8 != 0 ? 0_u8 : value
    }

    const V = #run zeroLiteralOrelseReturn(9_u8)
    #assert(#typeof(V) == u8)
    #assert(V == 9_u8)
}

#test
{
    func strictHandleFallback()->bool
    {
        var storage: s32 = 1
        let fallback     = cast(OrelseStrictHandle, ref storage)
        let resolved     = cast(OrelseStrictHandle, null) orelse fallback
        #assert(#typeof(resolved) == OrelseStrictHandle)
        return resolved == fallback and resolved != null
    }

    const V = #run strictHandleFallback()
    #assert(V)
}

#test
{
    func typeInfoFallback()->bool
    {
        let primary:  maybe typeinfo = null
        let fallback: typeinfo       = s32
        let resolved = primary orelse fallback
        return resolved == s32
    }

    const V = #run typeInfoFallback()
    #assert(V)
}

#test
{
    func cstringFallback()->bool
    {
        var data: [3] u8 = ['o'_u8, 'k'_u8, 0]
        let resolved     = cast(maybe cstring, null) orelse cast(cstring, ref data[0])
        return resolved != null and resolved.count == 2
    }

    const V = #run cstringFallback()
    #assert(V)
}

#test
{
    func interfaceFallback()->bool
    {
        var probe    = OrelseProbe{value: 55}
        var primary: maybe IOrelseProbe = null
        let fallback = Swag.makeInterface(ref probe, #typeof(probe), IOrelseProbe)
        let resolved = primary orelse fallback
        return resolved.id() == 55
    }

    const V = #run interfaceFallback()
    #assert(V)
}

#test
{
    func explicitAnyChecks()->bool
    {
        let missing:   maybe any = null
        let boolTrue:  any       = true
        let boolFalse: any       = false
        return missing == null and
               boolTrue != null and
               boolFalse != null and
               assume cast(bool, boolTrue) and
               not assume cast(bool, boolFalse)
    }

    const V = #run explicitAnyChecks()
    #assert(V)
}
