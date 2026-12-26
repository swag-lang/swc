#global #[Swag.StrictSafety]
#global private
using Core

// A list that owns its objects does not share them with a copy.
struct Item
{
    text: String
}

// Has what a collection does with several elements at once.
struct Pile!{T}
{
    #[Swag.Owns]
    buffer: maybe [*] T
    count:  u64
}

impl Pile
{
    mtd opDrop()
        where ends .buffer
        where drops T
    {
        #[Swag.Trusted("the storage was made by 'reserve'")]
        {
            if .buffer
            {
                Swag.drop(.buffer, .count)
                freeBytes(cast(*void, .buffer), 8 * #sizeof(T))
            }
        }
    }

    mtd opPostCopy()
    {
        #[Swag.Trusted("the copy gets its own storage")]
        {
            let old = .buffer
            .buffer = null
            .reserve()
            for i in .count
            {
                .buffer![i] = #nodrop old![i]
            }
        }
    }

    mtd reserve()
        where ends .buffer
    {
        #[Swag.Trusted("eight elements are enough here")]
        {
            if not .buffer
            {
                .buffer = cast([*] T, allocateBytes(8 * #sizeof(T)))
            }
        }
    }

    mtd add(value: #fwd T)
        where .buffer keeps value
        where ends .buffer
    {
        .reserve()
        #[Swag.Trusted("eight elements are enough here")]
        {
            var staged: T = #fwd value
            .buffer![.count] = #relocate staged
            .count += 1
        }
    }

    mtd addAll(values: [..] const T)
        where me keeps values
        where ends .buffer
    {
        for value in values
        {
            .add(value)
        }
    }

    mtd popBack()->T
        where result from nothing
        where ends .buffer
    {
        #[Swag.Trusted("the element leaves the list")]
        {
            .count -= 1
            var result: #returntype
            result = #relocate .buffer![.count]
            return result
        }
    }

    mtd const toSlice()->[..] const T
        where result from .buffer
    {
        #[Swag.Trusted("the count is the one of the storage")]
        {
            return Swag.makeSlice(.buffer, .count)
        }
    }
}

struct List
{
    #[Swag.Owns]
    items: Pile!{*Item}
}

impl List
{
    mtd opDrop()
        where ends .items
        where drops Item
    {
        while .items.count
        {
            Memory.delete(.items.popBack())
        }
    }

    // Right: the copy has its own objects.
    mtd opPostCopy()
        where ends .items.buffer
    {
        #[Swag.Trusted("each pointer becomes an object of the copy")]
        {
            for i in .items.count
            {
                .items.buffer![i] = Memory.new!{Item}()
            }
        }
    }
}

func copiesTheList()
{
    var a, b: List
    a.items.add(Memory.new!{Item}())
    b.items = a.items     // swc-expected-error {{strict_err_escaping_view}}
}

func startsWithTheList()
{
    var a: List
    a.items.add(Memory.new!{Item}())
    let b = List{items: a.items}     // swc-expected-error {{strict_err_escaping_view}}
    discard b
}

func addsTheElements()
{
    var a, b: List
    a.items.add(Memory.new!{Item}())
    b.items.addAll(a.items.toSlice())     // swc-expected-error {{strict_err_escaping_view}}
}

func addsItsOwnElements()
{
    var a: List
    a.items.add(Memory.new!{Item}())
    let same = a.items
    a.items.addAll(same.toSlice())     // swc-expected-error {{strict_err_escaping_view}}
}

// Right: the owner makes its own objects.
func copiesTheOwner()->u64
{
    var a: List
    a.items.add(Memory.new!{Item}())
    let b = a
    return b.items.count
}

// Right: a list of views owns nothing.
func copiesViews()->u64
{
    var a: List
    a.items.add(Memory.new!{Item}())
    let views = a.items
    return views.count
}

// Right: each owner goes in the list with its objects.
func makesAListOfOwners()->u64
{
    var lists: Pile!{List}
    var list:  List
    list.items.add(Memory.new!{Item}())
    lists.add(#move list)
    lists.add(List{})
    return lists.count
}
