#global #[Swag.StrictSafety]
#global private
using Core

// 'ends .items.text' says what ends in the objects of a list that owns them, and in no other object of this type.
struct Item
{
    public text: String
}

struct List
{
    #[Swag.Owns]
    public items: Array!{*Item}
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

    mtd const at(index: u64)->*const Item => .items[index]

    // Right
    mtd clearTexts()
        where ends .items.text
    {
        for item in .items
        {
            item.text.clear()
        }
    }

    // Right
    mtd clearOne(index: u64)
        where ends .items.text
    {
        .items[index].text.clear()
    }

    // Wrong: the clause says the storage of the list, and not the objects.
    mtd clearMore(index: u64)
        where ends .items.buffer
    {
        .items[index].text.clear()     // swc-expected-error {{strict_err_missing_clause}}
    }

    // Wrong: another list.
    mtd clearOther(other: *List)
        where ends .items.text
    {
        other.items[0].text.clear()     // swc-expected-error {{strict_err_missing_clause}}
    }

    // Right: the object is new until the list has it.
    mtd addNew(text: string)
        where ends .items.buffer
    {
        let item = Memory.new!{Item}()
        item.text.append(text)
        .items.add(item)
    }
}

func readsAfter(list: *List)->u64
    where ends list.items.text
{
    let text = list.at(0).text.toString()
    list.clearTexts()
    return text.count     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the object stays, and only its text ends.
func readsTheObject(list: *List)->u64
    where ends list.items.text
{
    let item = list.at(0)
    list.clearTexts()
    return item.text.length
}

// Right: the text of another list.
func readsAnother()->u64
{
    var a, b: List
    a.addNew("a")
    b.addNew("b")
    let text = a.at(0).text.toString()
    b.clearTexts()
    return text.count
}

// Right: the text of a variable is in no list.
func readsAVariable(list: *List)->u64
    where ends list.items.text
{
    var item: Item
    item.text.append("a")
    let text = item.text.toString()
    list.clearTexts()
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

    // Right: nothing shows the texts.
    mtd clearTexts()
    {
        for item in .items
        {
            item.text.clear()
        }
    }

    // Right: the source reads what 'clearTexts' ends, and the caller keeps the two lists apart.
    mtd readsWhileCleared(other: *HiddenList)->u64
    {
        let text = .items[0].text.toString()
        other.clearTexts()
        return text.count
    }

    // Wrong
    mtd readsAfterItsOwn()->u64
    {
        let text = .items[0].text.toString()
        .clearTexts()
        return text.count     // swc-expected-error {{strict_err_ended_view}}
    }
}

// Wrong: the two lists are the same.
func readsTheSameList(list: *HiddenList)->u64 => list.readsWhileCleared(list)     // swc-expected-error {{strict_err_shared_argument}}
