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
    defer Swag.setContext(prev)

    Swag.setContext(cxt)
    #inject(stmt)
}
