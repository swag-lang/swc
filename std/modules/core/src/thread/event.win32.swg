#global if WINDOWS
#global public
#global namespace Sync
#global #[Swag.StrictSafety]

using Win32, Core.Errors, Math, Time

// Owns an operating-system event that threads signal and wait on.
//
// An auto-reset event releases one waiter per signal and returns to the unsignaled state; a
// manual-reset event stays signaled, releasing every waiter, until [[Core.Sync.Event.reset]].
#[Swag.NoCopy]
struct Event
{
    public readonly handle: maybe HANDLE     // Native event handle, or null when the event is not initialized.
}

impl Event
{
    // Releases resources owned by this value.
    mtd opDrop()
    {
        .release()
    }

    // Returns whether the event owns a native handle.
    mtd isValid()->bool => .handle != null

    // Creates an unnamed auto-reset event that starts unsignaled.
    func create()->Event
    {
        var result: #returntype
        result.init()
        return result
    }

    // Creates an unnamed event in this value, which must not own one yet.
    //
    // `manual` selects a manual-reset event, and `initState` starts it signaled. A failure of
    // the operating system panics.
    mtd init(manual = false, initState = false)
    {
        Swag.assert(.handle == null)
        #[Swag.Trusted("The event has no name and no attributes")]
        {
            .handle = expect CreateEventA(null, manual ? TRUE : FALSE, initState ? TRUE : FALSE, null)
        }
    }

    // Creates or opens a named event shared by processes in the current login session.
    //
    // The event must be invalid on entry. `name` is borrowed only during this call, is
    // case-sensitive, and must be nonempty without zero bytes or backslashes. On Windows,
    // the name is resolved in the local session namespace. An existing event retains its
    // reset mode and signaled state; `manual` and `initState` apply only when it is created.
    // The default is an initially unsignaled event that releases one waiter per signal.
    // Failure leaves this value invalid. Each opener owns its handle until release or drop;
    // releasing one handle does not invalidate another opener's event.
    mtd initNamed(name: string, manual = false, initState = false) fail
    {
        Swag.assert(.handle == null)
        if name.count == 0
        {
            fail Errors.BadParameterError{"an event name cannot be empty"}
        }

        for byte in name
        {
            if byte == 0 or byte == '\\'
            {
                fail Errors.BadParameterError{"an event name cannot contain zero bytes or backslashes"}
            }
        }

        let nativeName = Utf16.toZeroTerminated(Format.toString("Local\\%", name))
        #[Swag.Trusted("'Utf16.toZeroTerminated' ended the name with a zero, and the event has no attributes")]
        {
            .handle = try CreateEventW(null, manual ? TRUE : FALSE, initState ? TRUE : FALSE, nativeName.toSlice().buffer)
        }
    }

    // Closes the native event handle; repeated calls do nothing.
    mtd release()
    {
        if not .handle
        {
            return
        }

        WinApi.closeHandle(.handle)
        .handle = null
    }

    // Sets the event to the signaled state.
    mtd signal()
    {
        Swag.assert(.isValid())
        expect .signalStatus().raise()
    }

    // Returns the event to the unsignaled state.
    mtd reset()
    {
        Swag.assert(.isValid())
        expect .resetStatus().raise()
    }

    // Blocks the calling thread until the event is signaled.
    mtd wait()
        where waits
    {
        Swag.assert(.isValid())
        expect .waitStatus().raise()
    }

    // Waits for a signal for up to `timeout`, returning false when it expires.
    //
    // The timeout is measured with the monotonic clock and rounded up to whole milliseconds.
    // It must be finite, nonnegative, and representable as a u64 millisecond count. A successful
    // auto-reset wait consumes the signal. The wait is non-alertable and does not dispatch
    // callbacks or messages. Native synchronization failures are raised.
    mtd waitFor(timeout: Time.Duration)->bool fail
        where waits
    {
        if not timeout.isValidTimeout()
        {
            fail Errors.BadParameterError{"event timeout is outside the supported range"}
        }

        let timeoutMilliseconds = timeout.millisecondsCeiling()
        var stopwatch: Time.Stopwatch
        stopwatch.start()
        var remaining = timeoutMilliseconds
        for
        {
            let chunk  = Math.min(remaining, cast(u64, Swag.U32.Max - 1))
            let status = .waitNative(cast(DWORD, chunk))
            if status.result == WAIT_OBJECT_0
            {
                return true
            }

            if status.result == WAIT_FAILED
            {
                try raiseEventFailure(status.errorCode)
            }

            if status.result != WAIT_TIMEOUT
            {
                try raiseEventFailure(0)
            }

            let elapsed = stopwatch.elapsedMilliseconds()
            if elapsed >= timeoutMilliseconds
            {
                return false
            }

            remaining = timeoutMilliseconds - elapsed
        }
    }

    private mtd waitNative(milliseconds: DWORD)->struct { result: DWORD, errorCode: DWORD }
        where waits
    {
        #[Swag.Trusted("The event owns this handle, and the system refuses the one of an invalid event")]
        {
            return waitForSingleObjectStatus(.handle, milliseconds)
        }
    }

    // Signals the event and returns its outcome without allocating or invoking error hooks.
    //
    // An uninitialized or invalid handle returns a failed status. Handle it later with
    // [[Core.Sync.EventStatus.raise]], after any borrowed state has been released.
    mtd signalStatus()->EventStatus
    {
        #[Swag.Trusted("The event owns this handle, and the system refuses the one of an invalid event")]
        {
            let status = setEventStatus(.handle)
            return {succeeded: status.succeeded, errorCode: status.errorCode}
        }
    }

    // Resets the event and returns its outcome for deferred failure handling.
    //
    // Like [[Core.Sync.Event.signalStatus]], this does not assert, allocate error storage or
    // invoke error hooks, including when the handle is invalid.
    mtd resetStatus()->EventStatus
    {
        #[Swag.Trusted("The event owns this handle, and the system refuses the one of an invalid event")]
        {
            let status = resetEventStatus(.handle)
            return {succeeded: status.succeeded, errorCode: status.errorCode}
        }
    }

    // Waits synchronously for a signal and returns its outcome for deferred failure handling.
    //
    // The wait is non-alertable and does not dispatch callbacks or messages. An invalid handle
    // returns a failed status without invoking error hooks. A successful wait observes the
    // work published by the signaling thread, as [[Core.Sync.Event.wait]] does.
    mtd waitStatus()->EventStatus
        where waits
    {
        let status = .waitNative(INFINITE)
        return {succeeded: status.result != WAIT_FAILED, errorCode: status.errorCode}
    }
}

internal func raiseEventFailure(errorCode: u32) fail => try Win32.failWinError(errorCode)
