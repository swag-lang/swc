#global #[Swag.StrictSafety]
#global private
using Core

// The question of design.safety.004: whether two parameters are apart for the calls of the body, as they are for its reads.

func copyOver(target: *Array!{u32}, source: *const Array!{u32})
    where ends target.buffer
{
    target.clear()
    for i in source.count
    {
        target.add(source[i])
    }
}

func givesTwoPointers(left, right: *Array!{u32})
    where ends left.buffer
{
    copyOver(left, right)     // swc-expected-error {{strict_err_shared_argument}}
}
