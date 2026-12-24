#global #[Swag.StrictSafety]
#global private
using Core

// A task does not take a lock that it has, nor waits for others while it has one that they can take.

struct Cache
{
    lock: Swag.Mutex
}

func takenTwice(cache: *Cache)
{
    Swag.scopedLock(ref cache.lock)
    Swag.scopedLock(ref cache.lock)     // swc-expected-error {{strict_err_lock_order}}
}

func takesIt(cache: *Cache)
{
    Swag.scopedLock(ref cache.lock)
}

func takenByTheCallee(cache: *Cache)
{
    Swag.scopedLock(ref cache.lock)
    takesIt(cache)     // swc-expected-error {{strict_err_lock_order}}
}

func takenTogether(left, right: *Cache)
{
    Swag.scopedLock(ref left.lock)
    Swag.scopedLock(ref right.lock)     // swc-expected-error {{strict_err_lock_order}}
}

func joinedUnderALock(cache: *Cache) fail
{
    var group: Swag.TaskGroup
    group.spawn(func|cache|() { Swag.scopedLock(ref cache.lock); })
    Swag.scopedLock(ref cache.lock)
    try group.join()     // swc-expected-error {{strict_err_lock_order}}
}

func unknownCallback(cache: *Cache, body: func||())
{
    Swag.scopedLock(ref cache.lock)
    body()     // swc-expected-error {{strict_err_lock_order}}
}

// Right: the first lock is released.
func oneAfterAnother(left, right: *Cache)
{
    scope
    {
        Swag.scopedLock(ref left.lock)
    }

    Swag.scopedLock(ref right.lock)
}

// Right: nothing is held at the call.
func callsBack(cache: *Cache, body: func||())
{
    scope
    {
        Swag.scopedLock(ref cache.lock)
    }

    body()
}
