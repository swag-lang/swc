#global private

struct Shared
{
    lock:  Swag.Mutex
    count: u32
}

func adds(shared: *Shared)
{
    Swag.scopedLock(ref shared.lock)
    shared.count += 1
}

// The condition is true at once: the wait does not need a change.
#test
{
    var shared = Shared{count: 1}
    Swag.scopedLock(ref shared.lock)
    Swag.require(shared.lock.waitUntil(func|ref shared|()->bool => shared.count == 1, 0))
    Swag.require(not shared.lock.tryLock())
}

// It gives up after its limit, and the caller still has the lock.
#test
{
    var shared: Shared
    Swag.scopedLock(ref shared.lock)
    Swag.require(not shared.lock.waitUntil(func|ref shared|()->bool => shared.count == 1, 20))
    Swag.require(not shared.lock.tryLock())
}

// Another thread takes the lock before the wait, or during it: the task starts first, since it can run where it is spawned.
#test
{
    var shared: Shared
    var group:  Swag.TaskGroup
    group.spawn(func|ref shared|() { adds(ref shared); })
    Swag.scopedLock(ref shared.lock)
    Swag.require(shared.lock.waitUntil(func|ref shared|()->bool => shared.count == 1, 10_000))
    Swag.require(not shared.lock.tryLock())
}
