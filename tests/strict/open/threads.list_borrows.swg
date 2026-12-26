#global #[Swag.StrictSafety]
#global private
using Core

// Wrong code that is accepted: a list owns its elements, and these are slices that borrow. Two tasks can write one slice, one through the list
// and one through the slice. The list of `tests/strict/support` does not say that `add` keeps its value: `threads.list_views.swg` has one that does.

func firstOf(parts: *Array!{[..] u32})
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
    var parts:  Array!{[..] u32}
    parts.add(part)
    var group: Swag.TaskGroup
    group.spawn(func|#move parts|() { firstOf(ref parts); })
    group.spawn(func|#move part|() { part[0] = 2; })     // swc-expected-error {{strict_err_shared_write}}
    try group.join()
}
