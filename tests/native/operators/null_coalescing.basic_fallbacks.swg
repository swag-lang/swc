#global #[Swag.StrictSafety]
#global private

using Swag

func zeroLiteralOrelseReturn(value: u8)->u8
{
    return 0_u8 != 0 ? 0_u8 : value
}

func typeInfoFallback()->bool
{
    let primary:  maybe typeinfo = null
    let fallback: typeinfo       = s32
    let resolved = primary orelse fallback
    return resolved == s32
}

#test
{
    Swag.require(zeroLiteralOrelseReturn(9_u8) == 9_u8)
}

#test
{
    Swag.require(typeInfoFallback())
}
