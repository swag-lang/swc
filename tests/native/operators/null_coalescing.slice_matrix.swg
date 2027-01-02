#global private
#global #[Swag.StrictSafety]
using Swag

func nullSliceFallback()->bool
{
    var value:          maybe [..] u32 = null
    var fallbackValues: [2] u32        = [7, 9]
    let fallback:       [..] u32       = fallbackValues
    let resolved = value orelse fallback
    return resolved.count == 2 and resolved[0] == 7 and resolved[1] == 9
}

func nonNullSliceWins()->bool
{
    var primaryValues:  [2] u32  = [1, 2]
    var fallbackValues: [2] u32  = [7, 9]
    let primary:        [..] u32 = primaryValues
    let fallback:       [..] u32 = fallbackValues
    let resolved = primary orelse fallback
    return resolved.count == 2 and resolved[0] == 1 and resolved[1] == 2
}

#test
{
    Swag.require(nullSliceFallback())
    Swag.require(nonNullSliceWins())
}
