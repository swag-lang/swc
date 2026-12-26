FIRST PRIORITY: what blocks every strict container of core (memory/object.swg, alloc.swg, then Array, String...). Six causes, each with a program; a file on its own unless said, 'using Core'.
(1) A generic container cannot say what it locks: 'mtd clear() where drops T where never locks' is refused in the instance whose T takes a lock at its end, and without the clause each caller sees 'any lock'. Wanted: beside 'drops T' (and for a copy of T), 'never locks' says nothing of the end of T, which each caller adds, as 'never writes' does.
#global #[Swag.StrictSafety]
#global public
using Core

// A container that releases values: what their end locks is not known in the generic.
struct Box!{T}
{
    items: Array!{T}
}

impl Box
{
    // As 'drops T' for 'never writes': beside it, 'never locks' should say nothing of the end of 'T'.
    mtd clear()
        where ends .items
        where drops T
        where never locks
    {
        .items.clear()
    }
}

struct Low
{
    #[Swag.Level("Cache")]
    lock: Swag.Mutex
}

struct Locker
{
    #[Swag.View]
    low: *Low
}

impl Locker
{
    mtd opDrop() { Swag.scopedLock(ref .low.lock); }
}

struct Cache
{
    #[Swag.Level("Cache")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    numbers: Box!{u32}
    #[Swag.GuardedBy("lock")]
    lockers: Box!{Locker}
}

func clearsNumbers(cache: *Cache)
{
    Swag.scopedLock(ref cache.lock)
    cache.numbers.clear()
}

func clearsLockers(cache: *Cache)
{
    Swag.scopedLock(ref cache.lock)
    cache.lockers.clear()     // must be refused here
}
(2) Swag.getContext() in a function that 'never writes': call to '__getContext' conflicts. The text in semantic/runtime/context.swg needs the clause.
#global #[Swag.StrictSafety]
#global public
using Core

// The context of the thread is asked by each allocation and each release.
func freeBytes(address: *void)
    where ends address
    where never writes
{
    var request: Swag.AllocatorRequest
    request.address = address
    Swag.getContext().allocator!.free(ref request)
}
(3) A call of a function that never comes back (it ends with Swag.panic) counts as a write of its caller. A direct Swag.panic does not.
#global #[Swag.StrictSafety]
#global public
using Core

func stops(text: string)
{
    var message: String
    message.append(text)
    Swag.panic(message.toString(), #curlocation)
}

// 'stops' does not come back: what it writes is nothing for the caller.
func sizeOrStop(size: u64)->u64
    where never writes
{
    if size == 0
    {
        stops("size")
    }

    return size
}
