#global #[Swag.StrictSafety]
#global private
using Core

// Two owners of one object. Each function that has an error is accepted today, and panics when it runs: the object is released twice.
// `core` has three more ways, which the list of the tests does not have: `other.items = list.items`, `other.items.add(list.items.toSlice())`
// and `list.items = [item, item]`.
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
    mtd opDrop()
        where ends .items
        where drops Item
    {
        while not .items.isEmpty()
        {
            Memory.delete(.items.popBack())
        }
    }
}

struct Slot
{
    #[Swag.Owns]
    item: maybe *Item
}

impl Slot
{
    mtd opDrop()
        where ends .item
        where drops Item
    {
        Memory.delete(.item)
        .item = null
    }
}

// Right: the caller has a view of an object that the list keeps.
func make(list: *List)->*Item
    where ends list.items
    where result from list
{
    let item = Memory.new!{Item}()
    list.items.add(item)
    return item
}

func writesAnElement()
{
    var a: List
    a.items.add(Memory.new!{Item}())
    a.items.add(Memory.new!{Item}())
    a.items[0] = a.items[1]     // swc-expected-error {{strict_err_escaping_view}}
}

func writesByAnAddress()
{
    var a: List
    let item = Memory.new!{Item}()
    a.items.add(item)
    a.items.add(Memory.new!{Item}())
    let place = ref a.items[1]
    deref place = item     // swc-expected-error {{strict_err_escaping_view}}
}

func deletesWhatTheListKeeps()
{
    var a: List
    Memory.delete(make(ref a))     // swc-expected-error {{strict_err_escaping_view}}
}

func givesToTwoFields()
{
    var a, b: Slot
    let item = Memory.new!{Item}()
    a.item = item
    b.item = item     // swc-expected-error {{strict_err_escaping_view}}
}

func givesFromAListToAField()
{
    var a: List
    var b: Slot
    a.items.add(Memory.new!{Item}())
    b.item = a.items[0]     // swc-expected-error {{strict_err_escaping_view}}
}

func givesFromAFieldToAList()
{
    var a: List
    var b: Slot
    b.item = Memory.new!{Item}()
    if b.item
    {
        a.items.add(b.item)     // swc-expected-error {{strict_err_escaping_view}}
    }
}

func deletesWhatAFieldKeeps()
{
    var b: Slot
    let item = Memory.new!{Item}()
    b.item = item
    Memory.delete(item)     // swc-expected-error {{strict_err_escaping_view}}
}

func writesEachElement()
{
    var a, b: List
    a.items.add(Memory.new!{Item}())
    b.items.add(Memory.new!{Item}())
    for i in a.items.count
    {
        a.items[i] = b.items[0]     // swc-expected-error {{strict_err_escaping_view}}
    }
}
