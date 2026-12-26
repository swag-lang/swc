#global #[Swag.StrictSafety]
#global private
using Core

// What a function that stops the program does before is nothing for the caller of who asks it: `grows` runs no closure.

#[Swag.Foreign("c", "exit", callconv: Swag.CallConv.C)]
func exit(code: s32);

#[Swag.NoReturn]
func stops(place: *const void)
{
    discard place
    exit(1)     // swc-expected-error {{strict_err_untrusted_operation}}
    Swag.panic("stopped", #curlocation)
}

func grows(all: *Array!{func||()}, call: func||())
    where all keeps call
    where ends all
{
    if all.count == 1000
    {
        stops(all)
    }
    all.add(call)
}

func stopsOrGrows()
{
    var name = String.from("a")
    let text = name.toString()
    var all: Array!{func||()}
    grows(ref all, func|ref name|() { name.clear(); })
    discard text.count
}
