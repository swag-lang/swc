#global #[Swag.StrictSafety]
#global private
#global #[Swag.LevelOrder("Low", "High")]
using Core

// Memory is asked for under any lock, and nothing tells which allocator is there. So an allocator only takes a lock that has the level of
// the runtime, which is above all the others, and nothing is taken under such a lock.

struct Cache
{
    #[Swag.Level("Low")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    name: String
}

struct Plain
{
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    used: u64
}

impl IAllocator for Plain
{
    mtd impl alloc(request: *AllocatorRequest)
    {
        Swag.scopedLock(ref .lock)     // swc-expected-error {{strict_err_lock_order}}
        .used += request.size
    }

    mtd impl realloc(_: *AllocatorRequest) {}
    mtd impl free(_: *AllocatorRequest) {}
}

struct Named
{
    #[Swag.Level("High")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    used: u64
}

impl IAllocator for Named
{
    mtd impl alloc(request: *AllocatorRequest)
    {
        .note(request.size)     // swc-expected-error {{strict_err_lock_order}}
    }

    mtd impl realloc(_: *AllocatorRequest) {}
    mtd impl free(_: *AllocatorRequest) {}

    private mtd note(size: u64)
    {
        Swag.scopedLock(ref .lock)
        .used += size
    }
}

struct Waiting
{
    task: Swag.Task!{void}
    told: func()
}

impl IAllocator for Waiting
{
    mtd impl alloc(_: *AllocatorRequest) { .task.wait() }     // swc-expected-error {{strict_err_lock_order}}
    mtd impl realloc(_: *AllocatorRequest) { .told() }     // swc-expected-error {{strict_err_lock_order}}
    mtd impl free(_: *AllocatorRequest) {}
}

struct Counter
{
    #[Swag.Level("Swag")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    used: u64
    #[Swag.GuardedBy("lock")]
    name: String
}

// Right: nothing is taken under this lock.
impl IAllocator for Counter
{
    mtd impl alloc(request: *AllocatorRequest)
    {
        Swag.scopedLock(ref .lock)
        .used += request.size
    }

    mtd impl realloc(_: *AllocatorRequest) {}

    // The interface says that this writes nothing, besides the state of the allocator.
    #[Swag.Trusted("The count is the state of this allocator")]
    mtd impl free(request: *AllocatorRequest)
    {
        .forget(request.size)
    }

    private mtd forget(size: u64)
    {
        Swag.scopedLock(ref .lock)
        .used -= Swag.min(size, .used)
    }
}

// Two tasks that would wait for each other, although the allocator is right: the second one has 'cache.lock' and asks 'counter' for memory.
func twoTasks(counter: *Counter, cache: *Cache, text: string) fail
{
    var group: Swag.TaskGroup
    group.spawn(func|counter, cache|()
    {
        Swag.scopedLock(ref counter.lock)
        Swag.scopedLock(ref cache.lock)     // swc-expected-error {{strict_err_lock_order}}
        counter.used += cache.name.length
    })
    group.spawn(func|cache, text|()
    {
        Swag.scopedLock(ref cache.lock)
        cache.name = copyOf(text)
    })
    try group.join()
}

// An allocator over another one.
struct Under
{
    parent: IAllocator
    #[Swag.Level("Swag")]
    lock:   Swag.Mutex
    #[Swag.GuardedBy("lock")]
    used:   u64
}

impl IAllocator for Under
{
    mtd impl alloc(request: *AllocatorRequest)
    {
        // The parent can take a lock of the same level, or be this one.
        Swag.scopedLock(ref .lock)
        .used += request.size
        .parent.alloc(request)     // swc-expected-error {{strict_err_lock_order}}
    }

    // Right: the lock is free when the parent is asked.
    mtd impl realloc(request: *AllocatorRequest)
    {
        scope
        {
            Swag.scopedLock(ref .lock)
            .used += request.size
        }

        .parent.realloc(request)
    }

    mtd impl free(request: *AllocatorRequest)
        where ends request.address
    {
        .parent.free(request)
    }
}

func copyOf(text: string)->String
    where result from nothing
    where never locks => String.from(text)

// The allocator would take its own lock again.
func asksUnderIt(counter: *Counter, text: string)
    where ends counter.name
    where locks Swag
{
    var name = copyOf(text)
    Swag.scopedLock(ref counter.lock)
    counter.name = #move name     // swc-expected-error {{strict_err_lock_order}}
}

func waitsUnderIt(counter: *Counter, task: *Swag.Task!{void})
    where waits
{
    Swag.scopedLock(ref counter.lock)
    counter.used += 1
    task.wait()     // swc-expected-error {{strict_err_lock_order}}
}

func twoOfThem(first, second: *Counter)
{
    Swag.scopedLock(ref first.lock)
    Swag.scopedLock(ref second.lock)     // swc-expected-error {{strict_err_lock_order}}
    first.used += second.used
}

// Right: a lock of the program can be held before.
func countsUnderALock(counter: *Counter, cache: *Cache)
{
    Swag.scopedLock(ref cache.lock)
    Swag.scopedLock(ref counter.lock)
    counter.used += 1
}

// Right: it is one of the locks that 'never locks' leaves out, since it always ends.
func reads(counter: *Counter)->u64
    where never locks
{
    Swag.scopedLock(ref counter.lock)
    return counter.used
}
