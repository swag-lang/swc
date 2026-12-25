#global #[Swag.StrictSafety]
#global private
using Core

// Question of design.safety.004: a list of raw pointers that owns its objects cannot say it. 'ends .items' is not about the objects, and
// 'ends any Item' ends the list itself, with each view of an 'Item' that the caller has. 'Swag.Owns' on the list would give the first clause.
struct Item
{
    text: String
}

struct List
{
    #[Swag.Owns]
    items: Array!{*Item}
}

impl List
{
    mtd clear()
        where ends .items
    {
        for item in .items
        {
            Memory.delete(item)
        }

        .items.clear()
    }

    mtd add()->*Item
        where ends .items
    {
        let item = Memory.new!{Item}()
        .items.add(item)
        return item
    }
}

func uses()->u64
{
    var list: List
    let item = list.add()
    list.clear()
    let other = list.add()
    return other.text.length + item.text.length     // swc-expected-error {{strict_err_ended_view}}
}
