#global private

// A `Swag.Once` makes its value at its first use, once, and every thread reads it then without a lock.

struct Words
{
    first: maybe [*] u8
    count: u32
}

var g_Calls: Swag.AtomicValue!{u32}

func makeWords(count: u32)->Words
{
    // The longest work gives the other threads the time to come.
    g_Calls.add(1)
    return {null, count}
}

#test
{
    var once: Swag.Once!{Words}
    let start = g_Calls.load()
    Swag.require(once.tryGet() == null)
    let first = once.get(func()->Words => makeWords(3))
    Swag.require(first.count == 3)
    Swag.require(once.get(func()->Words => makeWords(4)) == first and first.count == 3)
    Swag.require(once.tryGet() == first)
    Swag.require(g_Calls.load() == start + 1)
}

// Threads that ask at the same time have the same value.
#test
{
    var once:  Swag.Once!{Words}
    let start = g_Calls.load()
    var wrong: Swag.AtomicValue!{u32}
    parallel for |ref once, ref wrong| _ in 256_u64
    {
        let words = once.get(func()->Words => makeWords(7))
        if words.count != 7
        {
            wrong.add(1)
        }
    }

    Swag.require(wrong.load() == 0 and g_Calls.load() == start + 1)
}

// What the value needs does not come from the allocator of the first caller, which has its own again after.
#test
{
    var once:    Swag.Once!{bool}
    var scratch: Swag.ScratchAllocator
    let context   = Swag.getContext()
    let allocator = context.allocator
    context.allocator = scratch
    defer context.allocator = allocator
    let isDefault = once.get(func()->bool {
        let inner = Swag.getContext()
        return inner.allocator == inner.defaultAllocator
    })
    Swag.require(deref isDefault)
    Swag.require(context.allocator == cast(Swag.IAllocator, scratch))
}
