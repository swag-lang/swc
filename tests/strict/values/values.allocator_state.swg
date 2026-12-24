#global #[Swag.StrictSafety]
#global public
using Core

// What an allocator holds changes when a value that it holds ends, which `never writes` does not tell.

struct Arena
{
    used:  u64
    limit: u64
}

impl IAllocator for Arena
{
    mtd impl alloc(request: *AllocatorRequest)   { discard request }
    mtd impl realloc(request: *AllocatorRequest) { discard request }
    mtd impl free(request: *AllocatorRequest)    { discard request }
}

struct Holder
{
    arena: Arena
    count: u64
}

func looks(text: *const String)
    where never writes
{
    discard text
}

// A signature cannot ask for it.
func fits(arena: *const Arena, size: u64)
    where size <= arena.limit     // swc-expected-error {{strict_err_unproven_condition}}
{
    discard arena, size
}

func fitsInside(holder: *const Holder)
    where holder.arena.used < 10     // swc-expected-error {{strict_err_unproven_condition}}
{
    discard holder
}

// A call that never writes can change it.
func forgets(arena: *Arena, text: *const String)
{
    if arena.used < 10
    {
        looks(text)
        let used = arena.used
        Swag.prove(used < 10)     // swc-expected-error {{strict_err_unproven_condition}}
    }
}

func forgetsThroughAnAddress(holder: *Holder, text: *const String)
{
    let used = ref holder.arena.used
    if deref used < 10
    {
        looks(text)
        let after = deref used
        Swag.prove(after < 10)     // swc-expected-error {{strict_err_unproven_condition}}
    }
}

// Right: nothing ends between the two.
func keeps(arena: *Arena)
{
    if arena.used < 10
    {
        let used = arena.used
        Swag.prove(used < 10)
    }
}

// Right: the rest of the holder is not the allocator.
func keepsTheRest(holder: *Holder, text: *const String)
{
    let used = holder.arena.used
    if holder.count < 10
    {
        looks(text)
        Swag.prove(holder.count < 10)
    }

    discard used
}
