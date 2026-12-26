#global public
#global namespace Threading
#global #[Swag.StrictSafety, Swag.NeverLocks]

// How long [[waitUntil]] lets a condition stay false before it reports a hang.
//
// It never decides whether something was fast enough: it is far longer than any honest wait on a
// loaded machine, and only ends a program that would otherwise never end.
const WaitHangSeconds = 60_u64

// Returns once `ready` answers true, which another thread, a process or the system brings about.
//
// Prefer joining the work itself: wait on its [[Swag.Task]], thread, process, event or semaphore
// when you hold it. Use this function when only a state can be asked. `ready` runs on the calling
// thread, at once and then about every millisecond, and may advance what it waits for, such as by
// pumping events. It is never called again once it has answered true.
//
// There is no time limit that a slow machine could miss. A condition that stays false for
// [[WaitHangSeconds]] seconds panics at the caller with `what`, which names the awaited fact.
func waitUntil(what: string, ready: func||()->bool, location = #callerlocation)
{
    var watch: Time.Stopwatch
    watch.start()
    while not ready()
    {
        if watch.elapsedMilliseconds() >= WaitHangSeconds * 1_000
        {
            Swag.panic(Format.toString("hang: '%' did not happen within % seconds", what, WaitHangSeconds).toString(), location)
        }

        Thread.sleep(1_ms)
    }
}
