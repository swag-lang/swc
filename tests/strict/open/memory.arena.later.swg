#global #[Swag.StrictSafety]
#global private
using Core

// What a function allocates while an arena is installed shows this arena.

func fill(out: *Array!{u32})
    where ends out.buffer
{
    out.add(1)
}

func outlivesTheArena()
{
    var list: Array!{u32}
    scope
    {
        var arena: Arena
        withAllocator(arena)
        {
            fill(ref list)     // swc-expected-error {{strict_err_escaping_view}}
        }
    }

    discard list.count
}

func readAfterItsRelease()
{
    var arena: Arena
    var list:  Array!{u32}
    withAllocator(arena)
    {
        fill(ref list)
    }
    arena.release()
    discard list[0]     // swc-expected-error {{strict_err_ended_view}}
}

func goesToATask() fail
{
    var arena: Arena
    var list:  Array!{u32}
    withAllocator(arena)
    {
        fill(ref list)
    }
    var group: Swag.TaskGroup
    group.spawn(func|#move list|() { discard list.count; })     // swc-expected-error {{strict_err_not_sendable}}
    try group.join()
}

// Right.
func insideTheArena()
{
    var arena: Arena
    withAllocator(arena)
    {
        var list: Array!{u32}
        fill(ref list)
        discard list[0]
    }

    arena.release()
}
