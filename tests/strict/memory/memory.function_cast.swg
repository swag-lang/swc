#global #[Swag.StrictSafety]
#global private

using Core

// An address without a type can be taken for a function by trusted code only: what is there runs with the arguments of the type.
#[Swag.CallingConvention(.C)]
alias Native = func(x: s32)->s32
alias Plain  = func(x: *s32)->s32

func ofMaybe(p: maybe *const void)->maybe Native => cast(maybe Native, p)     // swc-expected-error {{strict_err_untrusted_operation}}
func ofBare(p: *const void)->Native    => cast(Native, p)     // swc-expected-error {{strict_err_untrusted_operation}}
func ofBlock(p: [*] const void)->Plain => cast(Plain, p)      // swc-expected-error {{strict_err_untrusted_operation}}

#[Swag.Inline]
func ofInline(p: *const void)->Native => cast(Native, p)     // swc-expected-error {{strict_err_untrusted_operation}}
func callsInline(p: *const void)->s32 => ofInline(p)(4)

func ofAny!{T}(p: *const void)->T     => cast(T, p)     // swc-expected-error {{strict_err_untrusted_operation}}
func callsAny(p: *const void)->Native => ofAny!{Native}(p)

func callsLocal(p: maybe *const void)->s32
{
    let code = cast(maybe Native, p)     // swc-expected-error {{strict_err_untrusted_operation}}
    return code ? code(4) : 0
}

func inSlice(p: [..] const u64)->[..] const Native => cast([..] const Native, p)     // swc-expected-error {{strict_err_untrusted_operation}}
func inBlock(p: [*] const u64)->Native { return cast([*] const Native, p)[0] }       // swc-expected-error {{strict_err_untrusted_operation}}

// Right: a function stays one, and a dynamic value knows its type.
func same(code: Native)->Native            => cast(Native, code)
func canBeNone(code: Native)->maybe Native => cast(maybe Native, code)
func none()->maybe Native                  => null
func ofDynamic(value: any)->Native         => expect cast(Native, value)

func ofLibrary(p: *const void)->Native
{
    #[Swag.Trusted("The library has this function under this name")]
    { return cast(Native, p) }
}
