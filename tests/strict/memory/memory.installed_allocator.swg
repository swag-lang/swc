#global #[Swag.StrictSafety]
#global private
using Core

// What a call allocates comes from the allocator of the context, and no signature shows it. Strict code counts on each 'IAllocator' to keep
// what it gives as long as somebody owns it: only trusted code makes one from an object.

struct Arena
{
    used: u64
}

impl IAllocator for Arena
{
    mtd impl alloc(_: *AllocatorRequest) {}
    mtd impl realloc(_: *AllocatorRequest) {}
    mtd impl free(_: *AllocatorRequest) {}
}

func withTheTemporaryOne()->u64
{
    var list: Array!{u32}
    Memory.withTemporaryAllocator()     // swc-expected-error {{strict_err_untrusted_operation}}
    {
        list.add(1)
    }

    return list.count
}

func withAnArena()
{
    var arena: Arena
    Memory.withAllocator(arena)     // swc-expected-error {{strict_err_untrusted_operation}}
    {
        var list: Array!{u32}
        list.add(1)
    }
}

func byHand(arena: *Arena)
{
    Swag.getContext().allocator = arena     // swc-expected-error {{strict_err_untrusted_operation}}
}

// Wrong: the list keeps it.
struct Buffer
{
    allocator: maybe IAllocator
    bytes:     Array!{u8}
}

func inAField(buffer: *Buffer, arena: *Arena)
    where buffer keeps arena
{
    buffer.allocator = arena     // swc-expected-error {{strict_err_untrusted_operation}}
}

// Right: the reason says why nothing outlives it.
func trusted()->u64
{
    var arena:  Arena
    var result: u64
    #[Swag.Trusted("Only 'list' is allocated here, and it ends before the block does")]
    {
        Memory.withAllocator(arena)
        {
            var list: Array!{u32}
            list.add(1)
            result = list.count
        }
    }

    return result
}

// Right: the one of the program keeps what it gives.
func withTheOneOfTheProgram()->u64
{
    Memory.useProcessAllocator()
    var list: Array!{u32}
    list.add(1)
    return list.count
}

// Right: who made it answers for it, as for the allocator of a task that starts another one.
func withAnother(allocator: IAllocator)->u64
{
    var result: u64
    Memory.withAllocator(allocator)
    {
        var list: Array!{u32}
        list.add(1)
        result = list.count
    }

    return result
}
