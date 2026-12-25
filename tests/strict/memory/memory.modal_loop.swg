#global #[Swag.StrictSafety]
#global private
using Core

// A dialog runs a loop inside an event. The loop sends the events of the other windows and releases nothing, so that no signature here says that
// a window ends. What a function reads after the dialog is still there, and nobody can give the loop something that ends what it holds.

struct Item
{
    text: String
}

struct List
{
    items: Array!{Item}
}

struct Window
{
    list:   List
    number: u64
}

interface IWindow
{
    mtd onCommand()
}

func doModal(hook: func||())
{
    hook()
}

func sendsCommands(target: IWindow)
{
    target.onCommand()
}

impl List
{
    mtd clear()
        where ends .items
    {
        .items.clear()
    }
}

impl Window
{
    // Right: the window reads itself after the dialog, whatever the loop sent meanwhile.
    mtd readsItself()->u64
    {
        doModal(func|window = me|() { window.number += 1 })
        return .number
    }

    // Right: an item too.
    mtd readsItem()->u64
    {
        if .list.items.isEmpty()
        {
            return 0
        }

        let text = .list.items[0].text.toString()
        doModal(func|window = me|() { window.number += 1 })
        doModal(func|window = me|() { sendsCommands(deref window) })
        return text.count
    }

    // Wrong: what the loop is given clears the list. The call says it, since the closure is written there.
    mtd clearsInside()->u64
    {
        if .list.items.isEmpty()
        {
            return 0
        }

        let text = .list.items[0].text.toString()
        doModal(func|window = me|() { window.list.clear() })
        return text.count     // swc-expected-error {{strict_err_ended_view}}
    }
}

impl IWindow for Window
{
    mtd impl onCommand()
    {
        .number += 1
    }
}

struct Other
{
    #[Swag.View]
    list: maybe *List
}

// Wrong: an event of another window clears the list. The method of the interface does not say it.
impl IWindow for Other
{
    mtd impl onCommand()
    {
        .list?.clear()     // swc-expected-error {{strict_err_missing_clause}}
    }
}

#test
{
    var window: Window
    window.list.items.add(Item{String.from("abc")})
    Swag.require(window.readsItself() == 1)
    Swag.require(window.readsItem() == 3)
}
