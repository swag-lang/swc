#global #[Swag.StrictSafety]
#global public
using Core

// A statement that reads without an instruction, just before a trusted block, is not a part of the block.

struct Item
{
    value: u64
}

func beforeBlock()->u64
{
    var list: Array!{u64}
    list.add(1)
    let current = list.toSlice()
    var total   = 0_u64
    list.clear()
    discard current[0]     // swc-expected-error {{strict_err_ended_view}}
    #[Swag.Trusted("The block reads nothing of the list")]
    {
        total = 1
    }

    return total
}

// A macro that keeps the value of its caller for as long as its statement runs, in the way of `System.pushContext`.
#[Swag.Macro]
func keptFor(item: Item, stmt: #code)
{
    var total = 0_u64
    defer
    {
        #[Swag.Trusted("The block reads nothing of the item")]
        {
            total = 1
        }

        discard total
    }

    defer discard item.value     // swc-expected-error {{strict_err_ended_view}}
    #inject(stmt)
}

func endsKeptThenReturns()
{
    var list: Array!{Item}
    list.add({})
    keptFor(list[0])
    {
        list.clear()
        return
    }
}

// Right: the statement leaves the list alone.
func keeps()->u64
{
    var list: Array!{Item}
    list.add({})
    var other: Array!{Item}
    other.add({})
    keptFor(list[0])
    {
        other.clear()
    }

    return list[0].value
}
