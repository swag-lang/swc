#global #[Swag.StrictSafety]
#global public
#global #[Swag.LevelOrder("Document", "Cache", "Pool")]
using Core

// A task waits only for what is above all that it owes.

struct Document
{
    #[Swag.Level("Document")]
    lock: Swag.Mutex
}

struct Cache
{
    #[Swag.Level("Cache")]
    lock: Swag.Mutex
}

struct Unordered
{
    lock: Swag.Mutex
}

// Right: a lock without a level is taken alone.
func alone(object: *Unordered)
{
    Swag.scopedLock(ref object.lock)
}

func aboveNothing(object: *Unordered, cache: *Cache)
{
    Swag.scopedLock(ref cache.lock)
    Swag.scopedLock(ref object.lock)     // swc-expected-error {{strict_err_lock_order}}
}

func rising(document: *Document, cache: *Cache)
{
    Swag.scopedLock(ref document.lock)
    Swag.scopedLock(ref cache.lock)
}

func falling(document: *Document, cache: *Cache)
{
    Swag.scopedLock(ref cache.lock)
    Swag.scopedLock(ref document.lock)     // swc-expected-error {{strict_err_lock_order}}
}

func locksCache(cache: *Cache)
    where locks Cache
{
    Swag.scopedLock(ref cache.lock)
}

func locksDocument(document: *Document)
    where locks Document
{
    Swag.scopedLock(ref document.lock)
}

func saysNothing(cache: *Cache)
{
    Swag.scopedLock(ref cache.lock)
}

func saysTooHigh(document: *Document)
    where locks Cache
{
    Swag.scopedLock(ref document.lock)     // swc-expected-error {{strict_err_missing_clause}}
}

func saysNever(cache: *Cache)
    where never locks
{
    Swag.scopedLock(ref cache.lock)     // swc-expected-error {{strict_err_effect}}
}

func callsUnderALock(document: *Document, cache: *Cache)
{
    Swag.scopedLock(ref cache.lock)
    locksDocument(document)     // swc-expected-error {{strict_err_lock_order}}
    saysNothing(cache)          // swc-expected-error {{strict_err_lock_order}}
}

// Right.
func callsAbove(document: *Document, cache: *Cache)
{
    Swag.scopedLock(ref document.lock)
    locksCache(cache)
}

// Right: the lock is not held yet.
func callsBefore(document: *Document, cache: *Cache)
{
    saysNothing(cache)
    locksDocument(document)
}

func triedThenLocked(document: *Document, cache: *Cache)
{
    #[Swag.Trusted("Released by the 'defer'")]
    if cache.lock.tryLock()
    {
        defer cache.lock.unlock()
        locksDocument(document)     // swc-expected-error {{strict_err_lock_order}}
    }
}

func triedInALoop(document: *Document, cache: *Cache)
{
    Swag.scopedLock(ref cache.lock)
    #[Swag.Trusted("Released just after")]
    {
        while not document.lock.tryLock() {}     // swc-expected-error {{strict_err_lock_order}}
        document.lock.unlock()
    }
}

// Right: trying once waits for nothing.
func triedOnce(document: *Document, cache: *Cache)
{
    Swag.scopedLock(ref cache.lock)
    #[Swag.Trusted("Released just after")]
    {
        if document.lock.tryLock()
        {
            document.lock.unlock()
        }
    }
}

// Right: both locks of one level are taken at once.
func together(left, right: *Cache)
{
    Swag.lockAll(ref left.lock, ref right.lock)
}

struct Jobs
{
    #[Swag.Level("Cache")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    jobs: Array!{Own!{Swag.Task!{void}}}
}

// The executor of the task is not known, so that no level covers it.
func waitsByADrop(cache: *Jobs)
    where ends cache.jobs where waits Anything
{
    Swag.scopedLock(ref cache.lock)
    cache.jobs.removeAt(0)     // swc-expected-error {{strict_err_lock_order}}
}
