#global #[Swag.StrictSafety]
#global private
using Core

// A field that owns one object by a pointer. A function that deletes this object gives the field another value.
struct Item
{
    text: String
}

struct Slot
{
    #[Swag.Owns]
    item: maybe *Item
}

impl Slot
{
    // Right: nothing reads the field after the end of its struct.
    mtd opDrop()
        where ends .item
        where drops Item
    {
        Memory.delete(.item)
    }

    // Right
    mtd clear()
        where ends .item
        where drops Item
    {
        Memory.delete(.item)
        .item = null
    }

    // Right: the field gives its object away before.
    mtd clearBefore()
        where ends .item
        where drops Item
    {
        let old = .item
        .item = null
        Memory.delete(old)
    }

    // Right
    mtd renew()
        where ends .item
        where drops Item
    {
        let next = Memory.new!{Item}()
        Memory.delete(.item)
        .item = next
    }

    mtd leaves()
        where ends .item
        where drops Item
    {
        Memory.delete(.item)     // swc-expected-error {{strict_err_escaping_view}}
    }

    mtd leavesOnOneWay(isDone: bool)
        where ends .item
        where drops Item
    {
        Memory.delete(.item)     // swc-expected-error {{strict_err_escaping_view}}
        if isDone
        {
            .item = null
        }
    }

    mtd readsAfter()->u64
        where ends .item
        where drops Item
    {
        Memory.delete(.item)     // swc-expected-error {{strict_err_escaping_view}}
        let result = .item ? .item.text.length : 0
        .item = null
        return result
    }
}

func deletesOfAVariable()
{
    var slot: Slot
    slot.item = Memory.new!{Item}()
    Memory.delete(slot.item)     // swc-expected-error {{strict_err_escaping_view}}
}

// Right
func clearsAVariable()
{
    var slot: Slot
    slot.item = Memory.new!{Item}()
    Memory.delete(slot.item)
    slot.item = null
}

func deletesOfAParameter(slot: *Slot)
    where ends slot.item
    where drops Item
{
    Memory.delete(slot.item)     // swc-expected-error {{strict_err_escaping_view}}
}

func deletesByAnAddress()
{
    var slot: Slot
    slot.item = Memory.new!{Item}()
    let place = ref slot
    Memory.delete(place.item)     // swc-expected-error {{strict_err_escaping_view}}
}

func givesToAnother()
{
    var a, b: Slot
    a.item = Memory.new!{Item}()
    b.item = a.item     // swc-expected-error {{strict_err_escaping_view}}
}

// Right: only one of them has the object when something can read them.
func handsOver()
{
    var a, b: Slot
    a.item = Memory.new!{Item}()
    b.item = a.item
    a.item = null
}
