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

func zeroLiteralOrelseReturn(value: u8)->u8
{
    return 0_u8 != 0 ? 0_u8 : value
}

func strictHandleFallback()->bool
{
    var storage: s32 = 1
    let fallback     = cast(OrelseStrictHandle, ref storage)
    let resolved     = cast(OrelseStrictHandle, null) orelse fallback
    #assert(#typeof(resolved) == OrelseStrictHandle)
    return resolved == fallback and resolved != null
}

func typeInfoFallback()->bool
{
    let primary:  maybe typeinfo = null
    let fallback: typeinfo       = s32
    let resolved = primary orelse fallback
    return resolved == s32
}

func cstringFallback()->bool
{
    var data: [3] u8 = ['o'_u8, 'k'_u8, 0]
    let resolved     = cast(maybe cstring, null) orelse cast(cstring, ref data[0])
    #assert(#typeof(resolved) == cstring)
    return resolved != null and resolved.count == 2
}

func interfaceFallback()->bool
{
    var probe    = OrelseProbe{value: 55}
    var primary: maybe IOrelseProbe = null
    let fallback = Swag.makeInterface(ref probe, #typeof(probe), IOrelseProbe)
    let resolved = primary orelse fallback
    return resolved.id() == 55
}

#test
{
    Swag.require(zeroLiteralOrelseReturn(9_u8) == 9_u8)
}

#test
{
    Swag.require(strictHandleFallback())
}

#test
{
    Swag.require(typeInfoFallback())
}

#test
{
    Swag.require(cstringFallback())
    Swag.require(interfaceFallback())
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

    Swag.require(explicitAnyChecks())
}
