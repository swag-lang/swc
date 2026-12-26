#global #[Swag.StrictSafety]
#global private
#global #[Swag.LevelOrder("Low", "Swag")]     // swc-expected-error {{strict_err_lock_order}}
using Core

// Only a lock can have the level of the runtime: who waits for a channel waits for what another task does.

struct Ends
{
    #[Swag.Level("Swag")]
    receiver: Swag.Receiver!{u32}
}

struct Cache
{
    #[Swag.Level("Low")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    last: u32
}

func receivesUnderALock(ends: *Ends, cache: *Cache)
    where waits
{
    Swag.scopedLock(ref cache.lock)
    cache.last = catch ends.receiver.receive() orelse 0     // swc-expected-error {{strict_err_lock_order}}
}
