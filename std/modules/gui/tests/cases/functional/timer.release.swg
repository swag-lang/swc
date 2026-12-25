#global private

using Swag, Core, Core.Directory

// Counts the events of the timers that a window receives.
struct TimerProbe
{
    timer:  maybe *Timer
    count:  u32
    others: u32
}

func watch(wnd: *Wnd, probe: *TimerProbe)
{
    wnd.hookOnEvent = func|probe|(_, evt)
    {
        if evt is TimerEvent as tick
        {
            if tick.timer == probe.timer
            {
                probe.count += 1
            }
            else
            {
                probe.others += 1
            }
        }

        return false
    }
}

// Makes every timer due, whatever time the test takes.
func makeDue(app: *Application)
{
    for timer in app.timers
    {
        timer.periodMilliseconds = 0
    }
}

// A removed timer stays readable until the frame ends, sends nothing more, and is then released.
#test
{
    var probe: TimerProbe
    var host:  Testing.HeadlessHost
    host.setup(200, 120)
    watch(ref host.root, ref probe)

    let timer = host.root.addTimer(10_ms)
    probe.timer = timer
    makeDue(ref host.app)
    host.app.sendTimerEvents()
    Swag.require(probe.count == 1)

    host.app.removeTimer(timer)
    Swag.require(timer.target == ref host.root and timer.isPendingRemoval)
    makeDue(ref host.app)
    host.app.sendTimerEvents()
    Swag.require(probe.count == 1)

    // Removed twice, a timer is released once.
    host.app.removeTimer(timer)
    Swag.require(host.app.timersToDelete.count == 1)
    host.pump()
    Swag.require(host.app.timers.isEmpty() and host.app.timersToDelete.isEmpty())
    host.app.removeTimer(timer)
    Swag.require(host.app.timersToDelete.isEmpty())
}

// A timer removed by another one does not fire, even when both are due in the same pass. One that
// is created there waits for the next pass.
#test
{
    var removed, created: TimerProbe
    var host: Testing.HeadlessHost
    host.setup(200, 120)

    let first  = Wnd.create!{Wnd}(ref host.root)
    let second = Wnd.create!{Wnd}(ref host.root)
    watch(second, ref removed)
    discard first.addTimer(10_ms)
    removed.timer     = second.addTimer(10_ms)
    first.hookOnEvent = func|second, removed = ref removed, created = ref created|(wnd, evt)
    {
        if evt is TimerEvent and not created.timer
        {
            wnd.app().removeTimer(unwrap removed.timer)
            created.timer = second.addTimer(10_ms)
            Swag.require(created.timer != removed.timer)
            makeDue(wnd.app())
        }

        return false
    }

    makeDue(ref host.app)
    host.app.sendTimerEvents()
    Swag.require(created.timer != null)
    Swag.require(removed.count == 0 and removed.others == 0)
    Swag.require(host.app.timers.count == 3)
    host.pump()
    Swag.require(host.app.timers.count == 2)

    makeDue(ref host.app)
    host.app.sendTimerEvents()
    Swag.require(removed.count == 0 and removed.others == 1)
}

// A timer can remove itself, and be created again in the same event.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 120)

    var current: maybe *Timer = host.root.addTimer(10_ms)
    var count:   u32
    host.root.hookOnEvent = func|current = ref current, count = ref count|(wnd, evt)
    {
        if evt is TimerEvent as tick
        {
            Swag.require(tick.timer == deref current)
            wnd.stopTimer(current)
            Swag.require(deref current == null)
            Swag.require(tick.timer.isPendingRemoval)
            deref current = wnd.addTimer(10_ms)
            deref count   += 1
        }

        return false
    }

    for turn in 3
    {
        makeDue(ref host.app)
        host.app.sendTimerEvents()
        Swag.require(count == turn + 1)
        Swag.require(host.app.timers.count == 2)
        host.pump()
        Swag.require(host.app.timers.count == 1)
    }
}

// A modal loop runs inside an event, which can still read the timer that sent it. The loop sends the
// other timers meanwhile.
#test
{
    var probe: TimerProbe
    var host:  Testing.HeadlessHost
    host.setup(200, 120)
    let other = Wnd.create!{Wnd}(ref host.root)
    watch(other, ref probe)
    let outer = host.root.addTimer(10_ms)
    host.root.hookOnEvent = func|other, outer, probe = ref probe|(wnd, evt)
    {
        if evt is TimerEvent and not outer.isPendingRemoval
        {
            let app = wnd.app()
            app.inModalLoop += 1
            app.removeTimer(outer)
            probe.timer = other.addTimer(10_ms)
            makeDue(app)
            app.sendTimerEvents()
            app.deletePointers()
            app.inModalLoop -= 1
            Swag.require(outer.isPendingRemoval and outer.target == wnd)
        }

        return false
    }

    makeDue(ref host.app)
    host.app.sendTimerEvents()
    Swag.require(probe.count == 1)
    Swag.require(host.app.timers.count == 2)
    host.app.deletePointers()
    Swag.require(host.app.timers.count == 1)
}

// The memory of a timer returns at the end of the frame that removed it, although nothing else
// happens in the application, and at the exit for one that nobody removed.
#test
{
    var allocator = LiveAllocator{unwrap Swag.getContext().allocator, 0}
    Memory.withAllocator(ref allocator)
    {
        scope
        {
            var app: Application
            var wnd: Wnd

            // The lists keep their storage, so a first timer makes the two counts comparable.
            app.removeTimer(app.addTimer(10_ms, ref wnd))
            app.deletePointers()
            let before = allocator.live
            let timer  = app.addTimer(10_ms, ref wnd)
            Swag.require(allocator.live == before + 1)
            app.removeTimer(timer)
            Swag.require(allocator.live == before + 1)
            app.deletePointers()
            Swag.require(allocator.live == before)
            discard app.addTimer(10_ms, ref wnd)
        }
    }

    Swag.require(allocator.live == 0, Format.toString("% blocks stay", allocator.live))
}
