#global #[Swag.StrictSafety]
#global private
using Core

// A trusted function counts on its caller for the length of a `[*] T`.

#[Swag.Trusted("The caller gives storage for 'count' numbers")]
func fillMany(target: [*] u64, count: u64)
{
    for i in count
    {
        target[i] = 0
    }
}

func givesOneAsMany()->u64
{
    var value = 5_u64
    fillMany(ref value, 1000)     // swc-expected-error {{strict_err_untrusted_operation}}
    return value
}

// Right: the call says why the length is good.
func givesWhatIsThere()->u64
{
    var values: [4] u64

    #[Swag.Trusted("The array has 4 numbers")]
    {
        fillMany(ref values[0], 4)
    }

    return values[3]
}

// Taking the function's address transfers the same obligation.
func takesAddress()
{
    let fill = ref fillMany     // swc-expected-error {{strict_err_untrusted_operation}}
    discard fill
}

const Address = ref fillMany     // swc-expected-error {{strict_err_untrusted_operation}}
