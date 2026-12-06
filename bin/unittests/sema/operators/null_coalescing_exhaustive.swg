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

const StrictHandleFallback = cast(OrelseStrictHandle, 0x1234_u64)
const StrictHandleResolved = cast(OrelseStrictHandle, null) orelse StrictHandleFallback
#assert(#typeof(StrictHandleResolved) == OrelseStrictHandle)
#assert(StrictHandleResolved == StrictHandleFallback)

const NullableTypeInfo: maybe typeinfo = null
const TypeInfoFallback: typeinfo  = s32
const TypeInfoResolved = NullableTypeInfo orelse TypeInfoFallback
#assert(#typeof(TypeInfoResolved) == typeinfo)
#assert(TypeInfoResolved == s32)

const AnyNullValue: maybe any = null
#assert(AnyNullValue == null)

const AnyTrueValue: any = true
#assert(AnyTrueValue != null)
#assert(assume cast(bool, AnyTrueValue))

const AnyFalseValue: any = false
#assert(AnyFalseValue != null)
#assert(not assume cast(bool, AnyFalseValue))

func semaTest001()
{
    var raw:     [2] u8         = ['x'_u8, 'y'_u8]
    let primary: maybe [..] const u8 = null
    let resolved                = primary orelse raw
    #assert(#typeof(resolved) == [..] const u8)
    Swag.assert(resolved.count == 2)
}

func semaTest002()
{
    var cstrData: [3] u8 = ['o'_u8, 'k'_u8, 0]
    let resolved         = cast(maybe cstring, null) orelse cast(cstring, ref cstrData[0])
    #assert(#typeof(resolved) == cstring)
    Swag.assert(resolved.count == 2)
}

func semaTest003()
{
    var probe    = OrelseProbe{value: 7}
    var primary: maybe IOrelseProbe = null
    let fallback = Swag.makeInterface(ref probe, #typeof(probe), IOrelseProbe)
    let resolved = primary orelse fallback
    #assert(#typeof(resolved) == IOrelseProbe)
    Swag.assert(resolved.id() == 7)
}

// A zero substitution is not 'orelse' business: the ternary carries it, and the result
// type resolves the same way.
func semaTest005(value: u8)->u8
{
    let resolved = value != 0 ? value : 0_u8
    #assert(#typeof(resolved) == u8)
    return resolved
}
