#global #[Swag.StrictSafety]
#global private
using Core

// A function that writes through an address without a type by a description of one needs trust: nothing ties the two, so that
// any bytes could land anywhere.

enum Color: u8 { Red = 5, Green }

internal func assigns()->Color
{
    var color  = Color.Green
    var number = cast(u8, 9)
    Reflection.assign(ref color, ref number, u8)     // swc-expected-error {{strict_err_untrusted_operation}}
    return color
}

internal func resets()->Color
{
    var color = Color.Green
    Reflection.reset(ref color, u8)     // swc-expected-error {{strict_err_untrusted_operation}}
    return color
}
