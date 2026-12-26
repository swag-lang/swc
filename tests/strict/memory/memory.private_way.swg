#global #[Swag.StrictSafety]
#global private
using Core

// What a private function tells its callers when it writes no clause: each parameter that a variable of it can be, and the objects of a list.
struct Item
{
    public text: String
}

struct Slot
{
    #[Swag.Owns]
    item: *Item
}

impl Slot
{
    mtd opDrop()
        where ends .item
        where drops Item
    {
        Memory.delete(.item)
    }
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

    mtd newItem()->*Item
        where result from .items
        where ends .items
    {
        let item = Memory.new!{Item}()
        .items.add(item)
        return item
    }
}

func changeOne(a, b: *String, isFirst: bool)
{
    let text = isFirst ? a : b
    text.append("a")
}

func changeSlot(a, b: *Slot, isFirst: bool)
{
    let slot = isFirst ? a : b
    slot.item.text.append("a")
}

func readsTheFirst(a, b: *String)->u64
    where ends a
    where ends b
{
    let text = a.toString()
    changeOne(a, b, true)
    return text.count     // swc-expected-error {{strict_err_ended_view}}
}

func readsTheSecond(a, b: *String)->u64
    where ends a
    where ends b
{
    let text = b.toString()
    changeOne(a, b, false)
    return text.count     // swc-expected-error {{strict_err_ended_view}}
}

func readsTheFirstSlot()->u64
{
    var a    = Slot{Memory.new!{Item}()}
    var b    = Slot{Memory.new!{Item}()}
    let text = a.item.text.toString()
    changeSlot(ref a, ref b, true)
    return text.count     // swc-expected-error {{strict_err_ended_view}}
}

func readsTheSecondSlot()->u64
{
    var a    = Slot{Memory.new!{Item}()}
    var b    = Slot{Memory.new!{Item}()}
    let text = b.item.text.toString()
    changeSlot(ref a, ref b, false)
    return text.count     // swc-expected-error {{strict_err_ended_view}}
}

func fill(list: *List)
{
    let item = list.newItem()
    item.text.append("a")
}

func readsTheList(list: *List)->u64
    where ends list
    where ends list.items.text
{
    let text = list.items[0].text.toString()
    fill(list)
    return text.count     // swc-expected-error {{strict_err_ended_view}}
}

func saysNothingOfTheObjects(list: *List)
    where ends list
{
    fill(list)     // swc-expected-error {{strict_err_missing_clause}}
}

// Right: the objects are those of a variable.
func fillsAVariable()->u64
{
    var other, list: List
    fill(ref other)
    let text = other.items[0].text.toString()
    fill(ref list)
    return text.count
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
        while not .items.isEmpty()
        {
            Memory.delete(.items.popBack())
        }
    }

    mtd fillFirst()
        where .items.count != 0
    {
        .items[0].text.append("a")
    }
}

// Right: nothing shows the texts.
func fillsTheHidden(list: *HiddenList)
    where list.items.count != 0
{
    list.fillFirst()
}

func readsTheHidden(list: *HiddenList)->u64
    where list.items.count != 0
{
    let text = list.items[0].text.toString()
    fillsTheHidden(list)
    return text.count     // swc-expected-error {{strict_err_ended_view}}
}
