#global public
#global namespace Time
#global #[Swag.StrictSafety]

// Owns a timer that invokes a callback on a dedicated worker thread.
//
// Each callback starts from the default allocator, whatever allocator is installed where the timer is
// created. It inherits the user context values of the creating thread, with independent temporary
// storage and error state. Each timer owns one worker: its callbacks
// are serialized, use a monotonic deadline, and coalesce missed periods. Different timers can
// invoke their callbacks concurrently.
// The user state that its callbacks reach must stay alive until
// [[Core.Time.Timer.release]] returns. The timer can move while it is armed.
#[Swag.NoCopy]
struct Timer
{
    #[Swag.Owns]
    internal worker: maybe *TimerWorker
}

// Stops the thread of the worker, and releases it.
private func releaseTimerWorker(state: *TimerWorker)
    where waits
{
    stopTimerWorker(state)
    Memory.delete(state, #copy state.allocator)
}

impl Timer
{
    // Releases the timer worker when this value leaves scope.
    mtd opDrop()
        where waits
        where ends .worker
    {
        .release()
    }

    // Creates a timer that first fires after `delay`.
    //
    // A periodic timer subsequently fires at the same interval. Scheduling can delay a callback;
    // Elapsed periods are skipped when a callback takes longer than its interval. The callback receives a timer
    // of its own, which owns no worker.
    func create(delay: Duration, callback: func(*Timer), periodic = false)->Timer fail
    {
        if not Math.isFinite(delay.seconds) or delay.seconds <= 0
        {
            fail Errors.BadParameterError{"timer delay must be positive and finite"}
        }

        // The greatest value is the infinite wait of the platform.
        if delay.seconds * 1000 > cast(f64, Swag.U32.Max - 1)
        {
            fail Errors.OverflowError{"timer delay must be between 1 and 4294967294 milliseconds"}
        }

        return {try createTimerWorker(callback, cast(u32, delay.millisecondsCeiling()), periodic)}
    }

    // Stops the timer and joins its worker, waiting for any active callback before returning.
    //
    // Do not call it from the callback of the same timer: the worker would have to join itself.
    // Calls that release the same timer must be serialized. Repeated calls do nothing.
    mtd release()
        where waits
        where ends .worker
    {
        if not .worker
        {
            return
        }

        releaseTimerWorker(.worker)
        .worker = null
    }
}
