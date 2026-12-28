#global #[Swag.StrictSafety]
#global private
using Core

// 'ends object' with 'drops T' says that the call releases the object, and not only what it owns.
struct Item
{
    count: u32
    text:  String
}

func readsAfter()->u32
{
    let item = Memory.new!{Item}()
    Memory.delete(item)
    return item.count     // swc-expected-error {{strict_err_ended_view}}
}

func readsAPart()->u64
{
    let item = Memory.new!{Item}()
    let text = ref item.text
    Memory.delete(item)
    return text.length     // swc-expected-error {{strict_err_ended_view}}
}

func deletesTwice()
{
    let item = Memory.new!{Item}()
    Memory.delete(item)
    Memory.delete(item)     // swc-expected-error {{strict_err_ended_view}}
}

func deletesInALoop(count: u64)
{
    let item = Memory.new!{Item}()
    for _ in count
    {
        Memory.delete(item)     // swc-expected-error {{strict_err_ended_view}}
    }
}

// Wrong: the callers read 'ends item' as the end of what the object owns.
func deletesWithoutAWord(item: *Item)
    where ends item
{
    Memory.delete(item)     // swc-expected-error {{strict_err_missing_clause}}
}

// Right: the signature says it.
func deletesASaidOne(item: *Item)
    where ends item
    where drops Item
{
    Memory.delete(item)
}

func readsAfterTheCall()->u32
{
    let item = Memory.new!{Item}()
    deletesASaidOne(item)
    return item.count     // swc-expected-error {{strict_err_ended_view}}
}

// Right: a new object each time.
func deletesEachOne(count: u64)->u32
{
    var result: u32
    for _ in count
    {
        let item = Memory.new!{Item}()
        result += item.count
        Memory.delete(item)
    }

    return result
}

// Right: the owner releases the object, and its views end with it.
func readsAnOwner()->u32
{
    var item = Own!{Item}.create(Item{count: 2})
    return item.get().count
}
