#global #[Swag.StrictSafety]

using Core

// Serializes native opens with ordinary unmount admission. Once admitted, an unmount
// rejects new opens until the dispatcher has drained and its callbacks have returned.
#[Swag.NoCopy]
struct MountActivity
{
    mutex:    Swag.Mutex
    released: Swag.Condition
    handles:  u64
    stopping: bool
}

impl MountActivity
{
    // The native open holds mutex until it has either failed or counted its handle.
    mtd beginStop(force: bool, drainMilliseconds = 0_u32) fail
        where waits
    {
        Sync.scopedLock(ref .mutex)
        .stopping = true
        if force
        {
            return
        }

        let deadline = Time.monotonicMilliseconds() + drainMilliseconds
        while .handles
        {
            let now = Time.monotonicMilliseconds()
            if now >= deadline
            {
                .stopping = false
                fail volumeError(.Busy)
            }

            discard .released.waitFor(ref .mutex, cast(u32, deadline - now))
        }
    }

    mtd release()
    {
        Sync.scopedLock(ref .mutex)
        Swag.assert(.handles != 0)
        .handles -= 1
        if .handles == 0
        {
            .released.wakeAll()
        }
    }

    mtd cancelStop()
    {
        Sync.scopedLock(ref .mutex)
        .stopping = false
    }
}
