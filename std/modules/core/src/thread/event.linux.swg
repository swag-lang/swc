#global if #os == Swag.TargetOs.Linux
#global namespace Sync
#global #[Swag.StrictSafety]

using Core.Errors, Math, Time

private struct EventState
{
    mutex:      Linux.pthread_mutex_t
    changed:    Linux.pthread_cond_t
    manual:     bool
    signaled:   bool
    waiters:    u32     // Threads that wait, those that a signal released and that have not returned included.
    permits:    u32     // Waiters that a signal released and that have not returned.
    generation: u64
}

internal func raiseEventFailure(errorCode: u32) fail
{
    fail Swag.SystemError{"event operation failed", errorID: errorCode}
}

private func eventStatus(error: s32)->EventStatus => {succeeded: error == 0, errorCode: cast #bit (u32, error)}

// The functions of the system get the lock and the condition of a state, which 'createEventState' prepared and which only
// the release of the event ends.
private func openLocks(state: *EventState)->s32
{
    #[Swag.Trusted("The state is new, so that nobody uses its lock nor its condition yet")]
    {
        let error = Linux.pthread_mutex_init(ref state.mutex, null)
        if error != 0
        {
            return error
        }

        let conditionError = openCondition(state)
        if conditionError != 0
        {
            discard Linux.pthread_mutex_destroy(ref state.mutex)
        }

        return conditionError
    }
}

// Prepares a condition whose deadlines are read on the monotonic clock.
private func openCondition(state: *EventState)->s32
{
    #[Swag.Trusted("The attributes are local, and the state is new, so that nobody uses its condition yet")]
    {
        var attributes: Linux.pthread_condattr_t
        let error = Linux.pthread_condattr_init(ref attributes)
        if error != 0
        {
            return error
        }

        defer discard Linux.pthread_condattr_destroy(ref attributes)
        let clockError = Linux.pthread_condattr_setclock(ref attributes, Linux.CLOCK_MONOTONIC)
        return clockError != 0 ? clockError : Linux.pthread_cond_init(ref state.changed, cast(*const void, ref attributes))
    }
}

private func closeLocks(state: *EventState) fail
{
    #[Swag.Trusted("'createEventState' prepared both, and nobody uses the event during its release")]
    {
        try eventStatus(Linux.pthread_cond_destroy(ref state.changed)).raise()
        try eventStatus(Linux.pthread_mutex_destroy(ref state.mutex)).raise()
    }
}

private func lockState(state: *EventState)->s32
{
    #[Swag.Trusted("'createEventState' prepared the lock")]
    {
        return Linux.pthread_mutex_lock(ref state.mutex)
    }
}

private func unlockState(state: *EventState)->s32
{
    #[Swag.Trusted("'createEventState' prepared the lock, and the system reports a task that does not have it")]
    {
        return Linux.pthread_mutex_unlock(ref state.mutex)
    }
}

// Wakes one waiter, or all those of a manual-reset event.
private func notifyWaiters(state: *EventState)->s32
{
    #[Swag.Trusted("'createEventState' prepared the condition")]
    {
        return state.manual ? Linux.pthread_cond_broadcast(ref state.changed) : Linux.pthread_cond_signal(ref state.changed)
    }
}

// Waits for a change until `deadline`, or without limit when it is null. The mutex is held before and after.
private func waitForChange(state: *EventState, deadline: maybe *const Linux.timespec)->s32
    where waits
{
    #[Swag.Trusted("'createEventState' prepared the lock and the condition, and the caller has the lock")]
    {
        return deadline ?
               Linux.pthread_cond_timedwait(ref state.changed, ref state.mutex, deadline) :
               Linux.pthread_cond_wait(ref state.changed, ref state.mutex)
    }
}

private func allocateState()->maybe *EventState
    where result from nothing
{
    #[Swag.Trusted("The block has the size of a state, and zeros are a valid value of each field")]
    {
        return cast(maybe *EventState, Linux.calloc(1, #sizeof(EventState)))
    }
}

private func freeState(state: *EventState)
    where ends state
{
    #[Swag.Trusted("'allocateState' made the block, and the event is the only one that has it")]
    {
        Linux.free(state)
    }
}

private func createEventState(manual, initState: bool)->*EventState fail
    where result from nothing
{
    let allocation = allocateState()
    if not allocation
    {
        fail Swag.SystemError{"cannot allocate event state", errorID: Linux.ENOMEM}
    }

    let state: *EventState = allocation
    defer #fail freeState(state)
    try eventStatus(openLocks(state)).raise()
    state.manual   = manual
    state.signaled = initState
    return state
}

// Owns an unnamed event that threads in this process signal and wait on.
//
// An auto-reset event releases one waiter and consumes its signaled state. Repeated signals
// coalesce while it is signaled. A manual-reset event releases all waiters and stays signaled
// until reset. The owner must outlive all operations; join waiters before release or drop.
// Linux named interprocess events are not provided by this type yet.
#[Swag.NoCopy, Swag.Opaque]
public struct Event
{
    #[Swag.Owns]
    private state: maybe *EventState
}

public impl Event
{
    // Releases the event when its owner leaves scope; no thread may still use it.
    mtd opDrop()->void
        where ends .state => .release()

    // Reports whether the event owns initialized synchronization state.
    mtd isValid()->bool => .state != null

    // Creates an unnamed auto-reset event that starts unsignaled.
    func create()->Event
    {
        var result: #returntype
        result.init()
        return result
    }

    // Creates an unnamed event in this value, which must not own one yet.
    //
    // `manual` selects a manual-reset event; `initState` starts it signaled. Allocation or
    // native initialization failure panics. Initialization must finish before sharing the event.
    mtd init(manual = false, initState = false)
    {
        Swag.assert(not .isValid())
        .state = expect createEventState(manual, initState)
    }

    // Releases the native state; repeated calls do nothing.
    //
    // All waiters must have returned and no thread may access the event during this operation.
    // Releasing it while a thread still waits for a signal panics: nothing could wake that thread.
    mtd release()
        where ends .state
    {
        if not .state
        {
            return
        }

        let state: *EventState = .state
        if .isAwaited()
        {
            // The system would wait here for that thread, without end.
            Swag.panic("an event is released while a thread waits for it", #curlocation)
        }

        expect closeLocks(state)
        freeState(state)
        .state = null
    }

    // Returns whether a thread waits for a signal that has not come.
    internal mtd isAwaited()->bool
    {
        if not .state
        {
            return false
        }

        let state: *EventState = .state
        expect eventStatus(lockState(state)).raise()
        let result = state.waiters > state.permits
        expect eventStatus(unlockState(state)).raise()
        return result
    }

    // Sets the event to the signaled state, releasing one waiter or all manual-reset waiters.
    mtd signal() { expect .signalStatus().raise() }

    // Returns the event to the unsignaled state.
    mtd reset() { expect .resetStatus().raise() }

    // Blocks until a signal is available; an auto-reset wait consumes that signal.
    mtd wait()
        where waits
    {
        expect .waitStatus().raise()
    }

    // Waits for a signal for up to `timeout`, returning false when it expires.
    //
    // The timeout is measured with the monotonic clock and rounded up to whole milliseconds.
    // It must be finite, nonnegative, and representable as a u64 millisecond count. A successful
    // auto-reset wait consumes the signal. Native synchronization failures are raised.
    mtd waitFor(timeout: Time.Duration)->bool fail
        where waits
    {
        if not timeout.isValidTimeout()
        {
            fail Errors.BadParameterError{"event timeout is outside the supported range"}
        }

        let timeoutMilliseconds = timeout.millisecondsCeiling()
        let deadline = Time.monotonicDeadline(timeoutMilliseconds)
        let result   = .waitSignal(ref deadline)
        try eventStatus(result.error).raise()
        return result.signaled
    }

    // Signals without allocating error storage or invoking error hooks.
    //
    // An uninitialized event returns a failed status with EINVAL. Report it later through
    // [[Core.Sync.EventStatus.raise]], after releasing any borrowed state.
    mtd signalStatus()->EventStatus
    {
        if not .state
        {
            return eventStatus(Linux.EINVAL)
        }

        let state: *EventState = .state
        let locked = lockState(state)
        if locked != 0
        {
            return eventStatus(locked)
        }

        // Reserve signals for waiters already blocked, so a later reset cannot revoke them.
        if state.manual
        {
            state.signaled   = true
            state.permits    = state.waiters
            state.generation += #wrap 1
        }
        else if state.waiters > state.permits
        {
            state.permits += #wrap 1
        }
        else
        {
            state.signaled = true
        }

        let notified = notifyWaiters(state)
        let unlocked = unlockState(state)
        return eventStatus(notified != 0 ? notified : unlocked)
    }

    // Resets without allocating error storage or invoking error hooks, even for an invalid event.
    mtd resetStatus()->EventStatus
    {
        if not .state
        {
            return eventStatus(Linux.EINVAL)
        }

        let state: *EventState = .state
        let locked = lockState(state)
        if locked != 0
        {
            return eventStatus(locked)
        }

        state.signaled = false
        return eventStatus(unlockState(state))
    }

    // Waits for a signal and returns an outcome for deferred failure handling.
    //
    // A successful wait observes work published before signaling. This does not dispatch
    // messages or callbacks. Invalid events fail without allocating or invoking error hooks.
    mtd waitStatus()->EventStatus
        where waits => eventStatus(.waitSignal(null).error)

    // Waits for a signal until `deadline`, or without limit when it is null, and consumes the
    // signal of an auto-reset event. Reaching the deadline is not an error.
    private mtd waitSignal(deadline: maybe *const Linux.timespec)->struct { error: s32, signaled: bool }
        where waits
    {
        if not .state
        {
            return {Linux.EINVAL, false}
        }

        let state: *EventState = .state
        let locked = lockState(state)
        if locked != 0
        {
            return {locked, false}
        }

        // A newcomer takes the shared signal, and leaves the permits to the waiters they were
        // reserved for.
        if state.signaled
        {
            state.signaled = state.manual
            return {unlockState(state), true}
        }

        let generation = state.generation
        var waited: s32
        state.waiters += #wrap 1
        while waited == 0 and not isAvailable(state, generation)
        {
            waited = waitForChange(state, deadline)
        }

        // A signal that arrives while the wait expires still counts.
        let failure  = waited == Linux.ETIMEDOUT ? 0 : waited
        let signaled = failure == 0 and isAvailable(state, generation)
        if signaled
        {
            if state.permits != 0
            {
                state.permits -= #wrap 1
            }
            else if not state.manual
            {
                state.signaled = false
            }
        }

        state.waiters -= #wrap 1
        let unlocked = unlockState(state)
        return {failure != 0 ? failure : unlocked, signaled}
    }

    // Returns whether a waiter that arrived at `generation` can go on. The mutex is held.
    private func isAvailable(state: *const EventState, generation: u64)->bool
    {
        return state.signaled or (state.manual ? state.generation != generation : state.permits != 0)
    }
}
