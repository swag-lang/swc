#global public
#global namespace System
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Runs `stmt` with `cxt` as the current execution context, then restores the previous one.
//
// `cxt` also holds the errors raised in `stmt`, so handle them there: one that leaves the
// statement does not reach the caller.
#[Swag.Macro]
func pushContext(cxt: Swag.Context, stmt: #code)
{
    let prev = Swag.getContext()
    defer
    {
        #[Swag.Trusted("It is the context that this thread had, which the statement cannot end")]
        {
            Swag.setContext(prev)
        }
    }

    #[Swag.Trusted("The read where the statement ends keeps this context, and the previous one is back before this macro ends")]
    {
        Swag.setContext(cxt)
    }

    // `cxt` is the value of the caller, which stays current for the whole statement. This read, which runs where the statement
    // ends on every way out, makes the checker refuse a statement that ends or moves it.
    defer discard cxt.user0
    #inject(stmt)
}
