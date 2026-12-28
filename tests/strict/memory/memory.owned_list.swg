#global #[Swag.StrictSafety]
#global private
using Core

// A list of raw pointers with 'Swag.Owns' owns its objects. 'ends .items' is about the list, and with 'drops Item' about its objects too.
struct Item
{
    public text: String
}

struct List
{
    #[Swag.Owns]
    items: Array!{*Item}
    count: u64
}

impl List
{
    mtd opDrop()
        where ends .items
        where drops Item
    {
        .clear()
    }

    // Right: each pointer leaves the list with its object.
    mtd clear()
        where ends .items
        where drops Item
    {
        while not .items.isEmpty()
        {
            Memory.delete(.items.popBack())
        }
    }

    mtd add()->*Item
        where ends .items
    {
        let item = Memory.new!{Item}()
        .items.add(item)
        return item
    }

    // Wrong: the list still has the pointers of objects that ended.
    mtd clearsInPlace()
        where ends .items
        where drops Item
    {
        for item in .items
        {
            Memory.delete(item)     // swc-expected-error {{strict_err_escaping_view}}
        }

        .items.clear()
    }

    // Wrong: a caller must know that the objects end.
    mtd clearsWithoutAWord()
        where ends .items
    {
        Memory.delete(.items.popBack())     // swc-expected-error {{strict_err_missing_clause}}
    }

    // Wrong: the same, by another function.
    mtd clearsByACall()
        where ends .items
    {
        .clear()     // swc-expected-error {{strict_err_missing_clause}}
    }

    mtd deletesAndLeaves()
        where ends .items
        where drops Item
    {
        Memory.delete(.items[0])     // swc-expected-error {{strict_err_escaping_view}}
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

    mtd addsInALoop(count: u64)
        where ends .items
    {
        let item = Memory.new!{Item}()
        for _ in count
        {
            .items.add(item)     // swc-expected-error {{strict_err_escaping_view}}
        }
    }

    // Right: a new object each time.
    mtd addsEachOne(count: u64)
        where ends .items
    {
        for _ in count
        {
            let item = Memory.new!{Item}()
            .items.add(item)
        }
    }

    mtd addsAgain()
        where ends .items
    {
        .items.add(.items[0])     // swc-expected-error {{strict_err_escaping_view}}
    }

    // Wrong: the list has an object that ended.
    mtd deletesWhatItAdded()
        where ends .items
        where drops Item
    {
        let item = Memory.new!{Item}()
        .items.add(item)
        Memory.delete(item)     // swc-expected-error {{strict_err_escaping_view}}
    }

    // Right: only one of the two happens.
    mtd addsOrDeletes(isKept: bool)
        where ends .items
    {
        let item = Memory.new!{Item}()
        if not isKept
        {
            Memory.delete(item)
            return
        }

        .items.add(item)
    }

    mtd addsAnEndedOne()
        where ends .items
    {
        let item = Memory.new!{Item}()
        Memory.delete(item)
        .items.add(item)     // swc-expected-error {{strict_err_ended_view}}
    }

    // Wrong: a view of the text of an item ends, and '.items' says nothing of the items.
    mtd endsAText()
        where ends .items
    {
        .items[0].text.clear()     // swc-expected-error {{strict_err_missing_clause}}
    }

    // Right: the signature says it.
    mtd endsEachText()
        where ends any Item.text
    {
        for item in .items
        {
            item.text.clear()
        }
    }

    mtd readsAfterItsClear()->u64
        where ends .items
        where drops Item
    {
        let item = .items[0]
        .clear()
        return item.text.length     // swc-expected-error {{strict_err_ended_view}}
    }

    // Wrong: the object that leaves can be the one that is shown.
    mtd readsAfterADelete()->u64
        where ends .items
        where drops Item
    {
        let item = .items[0]
        Memory.delete(.items.popBack())
        return item.text.length     // swc-expected-error {{strict_err_ended_view}}
    }
}

// Right: the list does not end with its objects.
func addsAfterAClear()->u64
{
    var list: List
    discard list.add()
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

// Wrong: the elements move when the list grows.
func growsUnderAnElement()->u64
{
    var list: List
    discard list.add()
    let place = ref list.items[0]
    discard list.add()
    return (deref place).text.length     // swc-expected-error {{strict_err_ended_view}}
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

func addsToTwoLists()
{
    var list:  List
    var other: List
    let item = Memory.new!{Item}()
    list.items.add(item)
    other.items.add(item)     // swc-expected-error {{strict_err_escaping_view}}
}

// Right: the object goes from a list to the other one.
func givesAnObject()
{
    var list:  List
    var other: List
    discard list.add()
    other.items.add(list.items.popBack())
}

// Right: a list of views, which is read before the owner ends.
func keepsViews()->u64
{
    var list: List
    discard list.add()
    var views: Array!{*Item}
    views.add(list.items[0])
    return views[0].text.length
}

func outlivesTheOwner()->u64
{
    var views: Array!{*Item}
    scope
    {
        var list: List
        discard list.add()
        views.add(list.items[0])
    }

    return views[0].text.length     // swc-expected-error {{strict_err_ended_view}}
}

// Right: a pointer that leaves a list of views still shows the object of its owner.
func popsAView()->u64
{
    var list: List
    discard list.add()
    var views: Array!{*Item}
    views.add(list.items[0])
    let item = views.popBack()
    return item.text.length
}

func popsAnEndedView()->u64
{
    var views: Array!{*Item}
    var item:  maybe *Item
    scope
    {
        var list: List
        discard list.add()
        views.add(list.items[0])
        item = views.popBack()
    }

    return item ? item.text.length : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: the list would release what others own.
func ownsViews(views: *Array!{*Item})
    where ends views
{
    var list: List
    list.items = #move deref views     // swc-expected-error {{strict_err_escaping_view}}
}

func ownsAView(views: *Array!{*Item})
    where ends views
{
    var list: List
    list.items.add(views.popBack())     // swc-expected-error {{strict_err_escaping_view}}
}

// Right: the list goes to another owner with its objects.
func movesTheList()->u64
{
    var list, other: List
    discard list.add()
    other.items = #move list.items
    return other.items[0].text.length
}

struct HiddenItem
{
    text: String
}

struct HiddenList
{
    #[Swag.Owns]
    items: Array!{*HiddenItem}
}

impl HiddenList
{
    mtd opDrop()
        where drops HiddenItem
    {
        .clear()
    }

    // Right: nothing shows the list, and its objects can be seen.
    mtd clear()
        where drops HiddenItem
    {
        while not .items.isEmpty()
        {
            Memory.delete(.items.popBack())
        }
    }

    // Right: the same for the text of an object.
    mtd clearsATextOfOne()
    {
        .items[0].text.clear()
    }

    mtd clearsATextWhileHeld()->u64
    {
        let text = .items[0].text.toString()
        .clearsATextOfOne()
        return text.count     // swc-expected-error {{strict_err_ended_view}}
    }
}
