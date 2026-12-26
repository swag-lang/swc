#global #[Swag.StrictSafety]
#global private
using Core

// A container that owns its elements keeps a copy of what it receives. The copy shows what the element shows, and never the element.

struct Number
{
    id, index: u64
}

struct Holder
{
    #[Swag.Owns]
    count: maybe *u64
}

struct Reader
{
    #[Swag.View]
    holder: maybe *const Holder
    #[Swag.View]
    count: maybe *u64
}

impl Holder
{
    mtd opDrop() { .count = null; }

    mtd const shows()->maybe *u64 => .count
}

struct List!{T}
{
    items: Array!{T}
}

impl List
{
    mtd add(item: *const T)
        where .items keeps item
        where ends .items.buffer
    {
        .items.add(deref item)
    }
}

func writesWhatTheHolderHas(holder: *const Holder)
{
    let reader = Reader{holder, holder.shows()}
    var all: List!{Reader}
    all.add(ref reader)
    if let count = all.items[0].count
    {
        deref count = 1     // swc-expected-error {{strict_err_unguarded_storage}}
    }
}

// Right. The numbers of the list are its own.
func writesItsCopies(items: [..] const Number)
{
    var all: List!{Number}
    for ref item in items
    {
        all.add(item)
    }

    for ref item, i in all.items
    {
        item.index = i
    }
}
