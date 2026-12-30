#global #[Swag.StrictSafety, Swag.NeverLocks]
#global private
using Core

// The end of an 'Own' releases its object through code that only has its address. What the end does is known without this code:
// each owner of an 'Own' adds what the end of its object does. That release is not judged by what was found of its callee, which
// depends on the sources that call the same function: 'threads.own_release_call.swg' makes such a call.

namespace Local.Core
{
    struct Own
    {
        #[Swag.Owns]
        object: maybe *u32
    }

    impl Own
    {
        mtd opDrop()
            where ends .object
        {
            let object = .object
            .object = null
            if object
            {
                Memory.releaseValue(object, null)
            }
        }
    }
}

struct Holder
{
    value: Local.Core.Own
}

// Only the end of an 'Own' is left to its callers.
func neverLocks(value: *u32)
    where ends value
{
    Memory.releaseValue(value, null)     // swc-expected-error {{strict_err_effect}}
}
