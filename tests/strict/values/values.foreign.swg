#global #[Swag.StrictSafety]
#global public
using Core

// Nothing reads the code of a foreign function: its declaration says what it never does, and the rest is possible.

#[Swag.Foreign("c")]
func getpid()->s32
    where never allocates
    where never panics

#[Swag.Foreign("c")]
func getppid()->s32

func parent()->s32
    where never allocates
{
    #[Swag.Trusted("It only gives a number")]
    {
        return getppid()     // swc-expected-error {{strict_err_effect}}
    }
}

func waits()->s32
    where never waits
{
    #[Swag.Trusted("It only gives a number")]
    {
        return getpid()     // swc-expected-error {{strict_err_effect}}
    }
}

// Right.
func own()->s32
    where never allocates
    where never panics
{
    #[Swag.Trusted("It only gives a number")]
    {
        return getpid()
    }
}
