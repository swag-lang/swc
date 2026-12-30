#global #[Swag.StrictSafety]
#global private
using Core

// The call that makes the compiler find what 'releaseValue' does, which takes any lock. It changes nothing in the end of the 'Own' of
// 'threads.own_release.swg'.

func releases(value: *u32)
    where ends value
{
    Memory.releaseValue(value, null)
}
