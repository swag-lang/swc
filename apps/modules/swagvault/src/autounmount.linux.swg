#global if #os == Swag.TargetOs.Linux
#global #[Swag.StrictSafety]

using Core

private var g_IdleMilliseconds: Swag.AtomicValue!{u64}

struct AutoUnmountMonitor
{
    #[Swag.View]
    window:  maybe *MainWindow
    session: SessionWatch.Monitor
}

impl AutoUnmountMonitor
{
    mtd start(window: *MainWindow)
        where .window keeps window
        where ends .session.sessionPath
        where waits
    {
        .window = window
        .session.start()
        .poll()
    }

    // Runs on the existing security timer, on the window's owning thread. The delay inhibitor
    // stays held until the synchronous suspension handler has finished committing and unmounting.
    mtd poll()
        where waits
    {
        if not .window
        {
            return
        }

        let snapshot = .session.poll()
        g_IdleMilliseconds.store(snapshot.idleMilliseconds)
        if snapshot.locked
        {
            .window.handleAutoUnmount(.SessionLock)
        }

        if snapshot.suspending
        {
            .window.handleAutoUnmount(.Suspend)
            .session.finishSuspend()
        }
    }

    mtd stop()
    {
        .session.stop()
        .window = null
        g_IdleMilliseconds.store(0)
    }
}

// Zero means no desktop idle clock is currently available, never an invented idle interval.
func autoUnmountIdleMilliseconds()->u64 => g_IdleMilliseconds.load()
