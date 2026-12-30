#global #[Swag.StrictSafety]
#global private
using Core

// An Array owns its slice elements and keeps what they borrow. Two tasks cannot write the same
// elements through the Array and through a separate slice.

func firstOf(parts: *Array!{#type [..] u32})
{
    if parts.count != 0
    {
        let part = parts[0]
        if part.count != 0
        {
            part[0] = 1
        }
    }
}

func byList() fail
{
    var values: [4] u32
    var part = values[0 until 4]
    var parts: Array!{#type [..] u32}
    parts.add(part)
    var group: Swag.TaskGroup
    group.spawn(func|#move parts|() { firstOf(ref parts) })
    group.spawn(func|#move part|() { part[0] = 2 })     // swc-expected-error {{strict_err_shared_write}}
    try group.join()
}
