#global #[Swag.StrictSafety]
#global public
using Core

// The objects of a list that owns them, when a function that other modules can call ends a hidden part of them: it says so to nobody.
struct Item
{
    private text: String
}

struct List
{
    #[Swag.Owns]
    private items: Array!{*Item}
}

impl List
{
    mtd opDrop()
        where drops Item
    {
        while not .items.isEmpty()
        {
            Memory.delete(.items.popBack())
        }
    }

    // Right: nothing shows the texts.
    mtd clearTexts()
    {
        for item in .items
        {
            item.text.clear()
        }
    }

    // Wrong, since the two lists can be the same one: nothing tells the caller to keep them apart.
    mtd readsWhileCleared(other: *List)->u64
    {
        let text = .items[0].text.toString()
        other.clearTexts()
        return text.count     // swc-expected-error {{strict_err_ended_view}}
    }

    // Right: a list of the function is another one.
    mtd readsWhileItsOwnIsCleared()->u64
    {
        var list: List
        let text = .items[0].text.toString()
        list.clearTexts()
        return text.count
    }
}
