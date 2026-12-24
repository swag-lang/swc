#global #[Swag.StrictSafety]
#global private
using Core

// The question of design.safety.004: the caller shows that two parameters are apart, so the body does not ask.

struct Window
{
    items: Array!{u32}
    text:  String
}

func twoParameters(a, b: *Window)
    where ends a.text
{
    let text = b.text.toString()
    a.text.clear()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}
