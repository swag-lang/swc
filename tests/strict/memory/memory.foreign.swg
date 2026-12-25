#global #[Swag.StrictSafety]
#global private
using Core

// A foreign function is called by a trusted block only.

#[Swag.Foreign("c", "abs", callconv: Swag.CallConv.C)]
func absOfC(value: s32)->s32;

func calls(value: s32)->s32
{
    return absOfC(value)     // swc-expected-error {{strict_err_untrusted_operation}}
}

// Right.
#[Swag.Trusted("'abs' reads its parameter only")]
func callsTrusted(value: s32)->s32 => absOfC(value)
