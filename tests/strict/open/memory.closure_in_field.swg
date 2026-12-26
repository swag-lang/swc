#global #[Swag.StrictSafety]
#global public

// A closure in a field without a mark shows what it captured, as in any other place. The checker says nothing of it when the whole object goes
// somewhere: it only follows the closure when the code names its field. With `#[Swag.View]` on the field, each of these is refused.

struct Item
{
    value: s32
}

struct Menu
{
    count: s32
    on:    maybe func||()
}

struct Window
{
    menu: Menu
}

func keepsAll(window: *Window, action: func||())
    where window keeps action
{
    window.menu.on = action
}

func givesLocal(window: *Window)
{
    var item = Item{5}
    keepsAll(window, func|ref item|() { discard item.value; })     // swc-expected-error {{strict_err_escaping_view}}
}

func copiesObject(window: *Window)
{
    var item = Item{5}
    var menu: Menu
    menu.on     = func|ref item|() { discard item.value; }
    window.menu = menu     // swc-expected-error {{strict_err_escaping_view}}
}

func copiesNewObject(window: *Window)
{
    var item = Item{5}
    window.menu = Menu{1, func|ref item|() { discard item.value; }}     // swc-expected-error {{strict_err_escaping_view}}
}

func copiesGiven(window: *Window, menu: *Menu)
{
    window.menu = deref menu     // swc-expected-error {{strict_err_missing_clause}}
}

// Right: it captured values.
func copiesValues(window: *Window)
{
    let count   = 5
    window.menu = Menu{1, func|count|() { discard count; }}
}
