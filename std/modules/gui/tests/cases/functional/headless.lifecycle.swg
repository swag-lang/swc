#global private

using Swag, Core

// An unused host can be shut down repeatedly and dropped without setup.
#test
{
    var host: Testing.HeadlessHost
    host.shutdown()
    host.shutdown()
}

// Scope exit destroys the tree once, including after an explicit shutdown.
#test
{
    for explicitShutdown in [false, true]
    {
        var destroyed = 0_u32
        scope
        {
            var host: Testing.HeadlessHost
            host.setup(160, 80)
            let child = Wnd.create!{Wnd}(ref host.root)
            child.hookOnEvent = func|count = ref destroyed|(_, evt)->bool
            {
                if evt is DestroyEvent
                {
                    deref count += 1
                }

                return false
            }

            if explicitShutdown
            {
                host.shutdown()
                host.shutdown()
                Swag.require(destroyed == 1)
                Swag.require(host.app.surfaces.isEmpty())
            }
        }

        Swag.require(destroyed == 1)
    }
}

// Returning early still delivers destruction while the callback's borrowed data is alive.
#test
{
    func leaveHost(destroyed: *u32)
    {
        var host: Testing.HeadlessHost
        host.setup(160, 80)
        let child = Wnd.create!{Wnd}(ref host.root)
        child.hookOnEvent = func|destroyed|(_, evt)->bool
        {
            if evt is DestroyEvent
            {
                deref destroyed += 1
            }

            return false
        }

        return
    }

    var destroyed = 0_u32
    leaveHost(ref destroyed)
    Swag.require(destroyed == 1)
}

// Replacing the standalone root does not leave the application's view or its floating siblings alive.
#test
{
    for explicitShutdown in [false, true]
    {
        var destroyed = 0_u32
        scope
        {
            var host: Testing.HeadlessHost
            host.setup(160, 80)
            let view = Wnd.create!{Wnd}(ref host.surfaceWnd)
            host.surface.setView(view)
            let child    = Wnd.create!{Wnd}(view)
            let floating = Wnd.create!{Wnd}(ref host.surfaceWnd)
            let caption  = CaptionButton.createLeading(ref host.surface, .ParentFolder)
            let windows: [4] *Wnd = [view, child, floating, caption]
            for wnd in windows
            {
                wnd.hookOnEvent = func|count = ref destroyed|(_, evt)->bool
                {
                    if evt is DestroyEvent
                    {
                        deref count += 1
                    }

                    return false
                }
            }

            if explicitShutdown
            {
                host.shutdown()
                host.shutdown()
                Swag.require(destroyed == 4 and host.surfaceWnd.isPendingDestroy)
            }
        }

        Swag.require(destroyed == 4)
    }
}

// Unshown dialogs own rendering contexts too; shutdown drains every hosted surface.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 480)
    discard EditDlg.createSingleLine(ref host.surface, {title: "Rename", message: "Name"})
    discard EditDlg.createMultiLine(ref host.surface, {title: "Description"})
    Swag.require(host.openedSurfaceCount() == 2)
    host.shutdown()
    Swag.require(host.app.surfaces.isEmpty())
    host.shutdown()
}

// Hidden windows can keep their activity while they remain alive.
#test
{
    for keep in [false, true]
    {
        var ticks, notifications: u32
        var host: Testing.HeadlessHost
        host.setup(160, 80)
        let child = Wnd.create!{Wnd}(ref host.root)
        child.hookOnEvent = func|ticks = ref ticks, notifications = ref notifications|(_, evt)->bool
        {
            if evt is TimerEvent
            {
                deref ticks += 1
            }
            else if evt is NotifyEvent as notify where notify.kind == .KeyboardLayoutChanged
            {
                deref notifications += 1
            }

            return false
        }

        let timer  = child.addTimer(10_ms)
        let queued = Event.create!{NotifyEvent}()
        queued.kind = .KeyboardLayoutChanged
        child.postEvent(queued)
        child.hide(keepActivities: keep)
        host.fireTimer(timer)
        Swag.require(not child.isLocallyVisible())
        Swag.require(ticks == (keep ? 1 : 0) and notifications == ticks)

        child.destroy()
        host.fireTimer(timer)
        Swag.require(ticks == (keep ? 1 : 0) and notifications == ticks)
    }
}

// A window that is told to go takes no new child: who makes one did not see that the window leaves.
#test
{
    var host: Testing.HeadlessHost
    host.setup(160, 80)
    let parent = Wnd.create!{Wnd}(ref host.root)
    let child  = Wnd.create!{Wnd}(ref host.root)
    parent.destroy()
    let refused = Swag.catchPanic(func|parent, child|() { child.setParent(parent) })
    Swag.require(refused.raised and
                 refused.message() == "a window that is being destroyed takes no new child" and
                 child.parent == ref host.root and
                 parent.children.isEmpty())
    host.shutdown()
}

// A program without assertions takes such a child, which leaves with its parent, as all that it holds does.
#test
{
    for isNow in [false, true]
    {
        var destroyed = 0_u32
        var host: Testing.HeadlessHost
        host.setup(160, 80)
        let parent = Wnd.create!{Wnd}(ref host.root)
        if not isNow
        {
            parent.destroy()
            parent.addWhileLeaving(ref destroyed)
            host.pump()
        }
        else
        {
            // The parent makes them while it is told that it goes.
            parent.hookOnEvent = func|count = ref destroyed|(wnd, evt)->bool
            {
                if evt is DestroyEvent
                {
                    addLateChildren(wnd, count)
                }

                return false
            }

            parent.destroyNow()
        }

        Swag.require(destroyed == 4)
        host.shutdown()
        Swag.require(destroyed == 4)
    }
}

impl Wnd
{
    // Hides that the window leaves, since the assertion stops this in a test.
    private mtd addWhileLeaving(destroyed: *u32)
    {
        .isPendingDestroy = false
        addLateChildren(me, destroyed)
        .isPendingDestroy = true
    }
}

// Makes two children, each with one of its own, which count the destroy events that they receive.
func addLateChildren(parent: *Wnd, destroyed: *u32)
{
    for _ in 2
    {
        let child = Wnd.create!{Wnd}(parent)
        let inner = Wnd.create!{Wnd}(child)
        for wnd in [child, inner]
        {
            wnd.hookOnEvent = func|destroyed|(_, evt)->bool
            {
                if evt is DestroyEvent
                {
                    deref destroyed += 1
                }

                return false
            }
        }
    }
}
