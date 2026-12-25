#global #[Swag.StrictSafety]
#global private
using Core

// A list of raw pointers with 'Swag.Owns' owns its objects. 'ends .items' is about the list, and with 'drops Item' about its objects too.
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
        where drops Item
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

    // Wrong: a caller must know that the objects end.
    mtd clearsWithoutAWord()
        where ends .items
    {
        for item in .items
        {
            Memory.delete(item)     // swc-expected-error {{strict_err_missing_clause}}
        }

        .items.clear()
    }

    // Wrong: the list still has the pointer of an object that ended.
    mtd deletesAndLeaves()
        where ends .items
        where drops Item
    {
        Memory.delete(.items[0])     // swc-expected-error {{strict_err_escaping_view}}
    }

    // Right: the pointer leaves the list with its object.
    mtd deletesTheLast()
        where ends .items
        where drops Item
    {
        Memory.delete(.items.popBack())
    }

    // Wrong: who gives the address can have another owner for it.
    mtd takes(item: *Item)
        where ends .items
    {
        .items.add(item)     // swc-expected-error {{strict_err_escaping_view}}
    }

    // Wrong: the list would release the object twice.
    mtd addsTwice()
        where ends .items
    {
        let item = Memory.new!{Item}()
        .items.add(item)
        .items.add(item)     // swc-expected-error {{strict_err_escaping_view}}
    }
}

// Right: the list does not end with its objects.
func addsAfterAClear()->u64
{
    var list: List
    let first = list.add()
    list.clear()
    let second = list.add()
    return second.text.length
}

func readsAfterAClear()->u64
{
    var list: List
    let item = list.add()
    list.clear()
    return item.text.length     // swc-expected-error {{strict_err_ended_view}}
}

// Right: a list that grows moves its pointers, not the objects.
func growsUnderAView()->u64
{
    var list: List
    let first  = list.add()
    let second = list.add()
    return first.text.length + second.text.length
}

func outlivesTheList()->u64
{
    var item: maybe *Item
    scope
    {
        var list: List
        item = list.add()
    }

    return item ? item.text.length : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: two lists would own one object.
func sharesAnObject()
{
    var list:  List
    var other: List
    discard list.add()
    other.items.add(list.items[0])     // swc-expected-error {{strict_err_escaping_view}}
}

// Wrong: the copy of the list has the same objects.
func copiesTheList()
{
    var list: List
    discard list.add()
    let other = list.items     // swc-expected-error {{strict_err_escaping_view}}
    discard other
}
