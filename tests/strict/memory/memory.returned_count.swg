#global #[Swag.StrictSafety]
#global private
using Core

// Right: the count of a view is a number, which a function returns after the end of what the view shows.

struct Item
{
    name: String
}

func countOfAText()->u64
{
    var name = String.from("ab")
    let text = name.toString()
    return text.count
}

func countOfAField()->u64
{
    var item = Item{String.from("ab")}
    let text = item.name.toString()
    return text.count
}

func countOfASlice()->u64
{
    var list: Array!{u32}
    list.add(1)
    let all = list.toSlice()
    return all.count
}

func countOfAVariable()->u64
{
    var name = String.from("ab")
    var text = name.toString()
    text = name.toString()
    return text.count
}

func leavesTheText()->string
{
    var name = String.from("ab")
    let text = name.toString()
    return text     // swc-expected-error {{strict_err_escaping_view}}
}
