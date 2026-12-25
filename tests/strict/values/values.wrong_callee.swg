#global #[Swag.StrictSafety]
#global private
using Core

// The body of a function with an error has no code to read, or only a part of it.

func doubles(value: u64)->u64
    where never panics
{
    return wrong(value)     // swc-expected-error {{strict_err_effect}}
}

func wrong(value: u64)->u64
{
    return value.missing     // swc-expected-error {{sema_err_unknown_symbol}}
}

func doublesAfterAStart(value: u64)->u64
    where never panics
{
    return wrongAtTheEnd(value)     // swc-expected-error {{strict_err_effect}}
}

func wrongAtTheEnd(value: u64)->u64
{
    var pair = [value, value]
    return pair[0] + value.missing     // swc-expected-error {{sema_err_unknown_symbol}}
}
