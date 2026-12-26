#global #[Swag.StrictSafety]
#global private
using Core

// Two parameters can be the same object: a closure that goes in one of them runs when the other one is called.

struct Bell
{
    #[Swag.View]
    onRing: maybe func||()
}

func byTheOther(first, second: *Bell, name: *String)
    where first keeps name
    where ends name
{
    let text = name.toString()
    first.onRing = func|name|() { name.clear(); }     // swc-expected-error {{strict_err_stored_capture}}
    second.onRing!()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}
