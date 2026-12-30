#global #[Swag.StrictSafety]
#global public
using Core

// A list owns its elements, and these can be views that borrow. A task that has the list uses what they show.

struct Views!{T}
{
    #[Swag.Owns]
    items: maybe *T
}

impl Views
{
    #[Swag.Trusted("The place is the one of this list, which nobody else has")]
    mtd put(value: T)
        where .items keeps value
    {
        if .items
        {
            deref .items = value
        }
    }

    mtd opDrop() { .items = null }
}

func firstOf(parts: *Views!{#type [..] u32})
{
    if let item = parts.items
    {
        let part = deref item
        if part.count != 0
        {
            part[0] = 1
        }
    }
}

func twoWays() fail
{
    var values: [4] u32
    var part = values[0 until 4]
    var parts: Views!{#type [..] u32}
    parts.put(part)
    var group: Swag.TaskGroup
    group.spawn(func|#move parts|() { firstOf(ref parts) })
    group.spawn(func|#move part|() { part[0] = 2 })     // swc-expected-error {{strict_err_shared_write}}
    try group.join()
}

// Right: each list shows its own values.
func apart() fail
{
    var values, others: [4] u32
    var parts: Views!{#type [..] u32}
    parts.put(values[0 until 4])
    var part = others[0 until 4]
    var group: Swag.TaskGroup
    group.spawn(func|#move parts|() { firstOf(ref parts) })
    group.spawn(func|#move part|() { part[0] = 2 })
    try group.join()
}

// Right: the elements can only be read.
func onlyReads() fail
{
    var values: [4] u32
    let part: [..] const u32 = values[0 until 4]
    var one, two: Views!{#type [..] const u32}
    one.put(part)
    two.put(part)
    var group: Swag.TaskGroup
    group.spawn(func|#move one|() { if let shown = one.items { discard deref shown } })
    group.spawn(func|#move two|() { if let shown = two.items { discard deref shown } })
    try group.join()
}
