#global #[Swag.StrictSafety]
#global public
using Core

// The context of a thread stays as long as the function that runs, and no longer for sure: 'System.pushContext' installs one that
// ends. A pointer to it does not leave the function, and after a statement that installs another one, it shows that one.

tls var g_Context: maybe *const Swag.Context = null
tls var g_Allocator: maybe IAllocator = null
tls var g_Number: u64 = 0

// A macro that installs a context for its statement, in the way of 'System.pushContext'.
#[Swag.Macro]
func installed(cxt: Swag.Context, stmt: #code)
{
    let previous = Swag.getContext()
    defer
    {
        #[Swag.Trusted("It is the context that this thread had, which the statement cannot end")]
        {
            Swag.setContext(previous)
        }
    }

    #[Swag.Trusted("The read where the statement ends keeps this context")]
    {
        Swag.setContext(cxt)
    }

    defer discard cxt.user0
    #inject(stmt)
}

func storesInGlobal()
{
    g_Context = Swag.getContext()     // swc-expected-error {{strict_err_escaping_view}}
}

func returnsContext()->*const Swag.Context => Swag.getContext()     // swc-expected-error {{strict_err_escaping_view}}

func returnsField()->*const u64 => ref Swag.getContext().user0     // swc-expected-error {{strict_err_escaping_view}}

func keptAfterItsStatement()
{
    var kept: maybe *const Swag.Context
    if g_Number == 0
    {
        var cxt = deref Swag.getContext()
        installed(cxt)
        {
            kept = Swag.getContext()
        }
    }

    g_Number = (unwrap kept).user0     // swc-expected-error {{strict_err_ended_view}}
}

func keptFieldAfterItsStatement()
{
    var kept: maybe *const u64
    if g_Number == 0
    {
        var cxt = deref Swag.getContext()
        installed(cxt)
        {
            kept = ref Swag.getContext().user0
        }
    }

    g_Number = deref (unwrap kept)     // swc-expected-error {{strict_err_ended_view}}
}

func keptAfterEarlyExit()
{
    var kept: maybe *const Swag.Context
    if g_Number == 0
    {
        var cxt = deref Swag.getContext()
        for i in 2
        {
            installed(cxt)
            {
                if i == 1
                {
                    break
                }

                kept = Swag.getContext()
            }
        }
    }

    g_Number = (unwrap kept).user0     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the context that the function had is back after the statement, and values that are read in one stay.
func keepsThePrevious()
{
    let base = Swag.getContext()
    if g_Number == 0
    {
        var cxt = deref Swag.getContext()
        installed(cxt)
        {
            g_Allocator = Swag.getContext().allocator
            g_Number    = Swag.getContext().user0
        }

        g_Number = base.user0 + Swag.getContext().user0
    }

    g_Number  = base.user0 + Swag.getContext().user0
    g_Number += Swag.getContext().user1
}

// Right: the context that is installed stays as long as the pointer to it.
func keepsWhileItLives()->u64
{
    var cxt = deref Swag.getContext()
    var kept: maybe *const Swag.Context
    installed(cxt)
    {
        var inner = deref Swag.getContext()
        installed(inner)
        {
            discard Swag.getContext().user0
        }

        kept = Swag.getContext()
    }

    return kept.user0
}

func userOf(context: *const Swag.Context)->u64 => context.user0

// Right: a function reads the context that it receives.
func givesToCall()->u64 => userOf(Swag.getContext())
