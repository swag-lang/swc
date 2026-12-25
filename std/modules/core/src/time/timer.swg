#global public
#global namespace Time

// Opaque ownership of the common timer worker.
internal alias TimerHandle = maybe *const void

// Owns a timer that invokes a callback on a dedicated worker thread.
//
// Each callback starts from the default allocator, whatever allocator is installed where the timer is
// created. It inherits the user context values of the creating thread, with independent temporary
// storage and error state. Each timer owns one worker: its callbacks
// are serialized, use a monotonic deadline, and coalesce missed periods. Different timers can
// invoke their callbacks concurrently.
// The timer and the user state its callbacks borrow must stay alive until
// [[Core.Time.Timer.release]] returns. The timer must not move while it is armed.
#[Swag.NoCopy]
struct Timer
{
    internal
    {
        callback: maybe func(*Timer)
        handle:   TimerHandle
        context:  Swag.Context
    }
}

internal func timerEntry(param: maybe *void)
    where ends param
{
    let timer = cast(*Timer, unwrap param)

    // Each callback gets fresh mutable runtime state; the stored timer context contains only
    // settings and user values.
    let previous = Swag.getContext()
    defer Swag.setContext(previous)
    var context = timer.context
    Swag.setContext(context)
    defer context.tempAllocator.release()
    defer context.releaseErrorStorage()
    timer.callback!(timer)
}

impl Timer
{
    // Releases the timer worker when this value leaves scope.
    mtd opDrop()
    {
        .release()
    }

    // Creates a timer that first fires after `delay`.
    //
    // A periodic timer subsequently fires at the same interval. Scheduling can delay a callback;
    // Elapsed periods are skipped when a callback takes longer than its interval.
    func create(delay: Duration, callback: func(*Timer), periodic = false)->Timer fail
    {
        var result: #returntype
        try result.initialize(delay, callback, periodic)
        return result
    }

    internal mtd initialize(delay: Duration, callback: func(*Timer), periodic: bool) fail
    {
        Swag.assert(.handle == null)
        if not Math.isFinite(delay.seconds) or delay.seconds <= 0
        {
            fail Errors.BadParameterError{"timer delay must be positive and finite"}
        }

        // The greatest value is the infinite wait of the platform.
        if delay.seconds * 1000 > cast(f64, Swag.U32.Max - 1)
        {
            fail Errors.OverflowError{"timer delay must be between 1 and 4294967294 milliseconds"}
        }

        .callback = callback
        .context  = deref Swag.getContext()

        // Keep the settings, but give callbacks independent mutable storage. The timer can last longer than the block that
        // creates it, and than the allocator of this block.
        with .context
        {
            let tempCapacity  = .tempAllocator.capacity
            let errorCapacity = .errorAllocator.capacity

            .resetThreadState()

            let allocator = unwrap (.defaultAllocator orelse .allocator)
            .allocator = allocator
            .tempAllocator.setCapacity(tempCapacity, allocator)
            .errorAllocator.setCapacity(errorCapacity, allocator)
        }

        .handle = try createTimerWorker(me, cast(u32, delay.millisecondsCeiling()), periodic)
    }

    // Stops the timer and joins its worker, waiting for any active callback before returning.
    //
    // Do not call it from the callback of the same timer: the worker would have to join itself.
    // Calls that release the same timer must be serialized. Repeated calls do nothing.
    mtd release()
        where ends .handle
    {
        if not .handle
        {
            return
        }

        releaseTimerWorker(.handle)
        .handle = null
    }
}
