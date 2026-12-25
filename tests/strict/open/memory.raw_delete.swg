#global #[Swag.StrictSafety]
#global private
using Core

// 'ends item' says what an object owns, and a raw delete also releases the object: only a block that somebody read can call it.
struct Item
{
    count: u32
}

func readsAfter()->u32
{
    let item = Memory.new!{Item}()
    Memory.delete(item)     // swc-expected-error {{strict_err_untrusted_operation}}
    return item.count
}

// Right: the owner releases the object, and its views end with it.
func readsAnOwner()->u32
{
    var item = Own!{Item}.create(Item{2})
    return item.get().count
}
