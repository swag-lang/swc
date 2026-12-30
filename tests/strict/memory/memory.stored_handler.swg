#global #[Swag.StrictSafety]
#global private
using Core

// Wrong code that is accepted: the type `func||` has no clause, so that it only takes functions that need none, but nothing checks this when the
// closure goes in a field or is returned. The same closure is refused as an argument, and a plain `func` is refused in a field.

struct Window
{
    items: Array!{u64}
}

struct Button
{
    #[Swag.View]
    onClick: maybe func||(*Window)
}

func clearAll(window: *Window)
    where ends any Window
{
    window.items.clear()
}

internal func setHandler(button: *Button)
{
    button.onClick = func||(window)     // swc-expected-error {{strict_err_missing_clause}}
    {
        clearAll(window)
    }
}

internal func setNamed(button: *Button)
{
    button.onClick = ref clearAll     // swc-expected-error {{strict_err_missing_clause}}
}

internal func handler()->(func||(*Window))
{
    return func||(window)     // swc-expected-error {{strict_err_missing_clause}}
    {
        clearAll(window)
    }
}

// Right, as long as each handler above is refused.
internal func click(button: *const Button, window: *Window)->u64
{
    if window.items.isEmpty()
    {
        return 0
    }

    let first   = ref window.items[0]
    let handler = button.onClick
    if handler
    {
        handler(window)
    }

    return deref first
}
