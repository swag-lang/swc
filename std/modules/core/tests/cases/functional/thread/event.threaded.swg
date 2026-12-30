#global private

using Swag

func signalEventAfterDelay(thread: *const Threading.Thread)
{
    Threading.Thread.sleep(Time.Duration.fromMilliseconds(5))
    let event = cast(*Sync.Event, unwrap thread.userParam)
    event.signal()
}

// Timed waits wake when another thread signals before the deadline.
#test
{
    var event: Sync.Event
    event.init(manual: false)
    var worker: Threading.Thread
    discard expect worker.init(ref signalEventAfterDelay, ref event)
    discard expect worker.start()
    defer if worker.isValid()
    {
        worker.wait()
    }

    // The deadline only reports a hang: the signal is what ends the wait.
    let signaled = expect event.waitFor(Time.Duration.fromSeconds(600))
    worker.wait()
    Swag.require(signaled)
    Swag.require(not (expect event.waitFor(Time.Duration.fromMilliseconds(0))))
}

#static if #os == Swag.TargetOs.Linux
{
    func waitForever(thread: *const Threading.Thread)
    {
        let event = cast(*Sync.Event, unwrap thread.userParam)
        event.wait()
    }

    // Releasing an event that a thread waits for panics instead of blocking, until a signal has released that thread.
    #test
    {
        for manual in [false, true]
        {
            var event: Sync.Event
            event.init(manual: manual)
            var worker: Threading.Thread
            expect worker.init(ref waitForever, ref event)
            expect worker.start()
            while not event.isAwaited()
            {
                Threading.Thread.yield()
            }

            let caught = Swag.catchPanic(func|ref event|() { event.release() })
            Swag.require(caught.raised and event.isValid())
            event.signal()
            worker.wait()
            event.release()
            Swag.require(not event.isValid())
        }
    }
}
