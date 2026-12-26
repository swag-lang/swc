#global if #os == Swag.TargetOs.Linux
#global namespace Env

// Native allocation survives a caller's allocator/context after its Process owner closes.
internal struct LinuxProcessState
{
    pid:  s32
    next: maybe *LinuxProcessState
}

// Returns a state that has no process, which 'freeProcessState' or 'releaseProcessNative' ends.
internal func createProcessState()->*LinuxProcessState fail
    where result from nothing
{
    let memory = Linux.calloc(1, #sizeof(LinuxProcessState))
    if not memory
    {
        try Errors.failLinuxError(Linux.ENOMEM)
    }

    return cast(*LinuxProcessState, unwrap memory)
}

// Gives back the memory of a state.
internal func freeProcessState(state: *LinuxProcessState) => Linux.free(state)

// Asks for the end of a child, and gives the native result.
internal func waitChild(pid: s32, status: *s32, options: s32)->s32
{
    #[Swag.Trusted("The system writes one number")]
    {
        return Linux.waitpid(pid, status, options)
    }
}

// Returns whether a status that `waitpid` reported ends the process rather than stopping it.
internal func hasProcessEnded(status: s32)->bool => Linux.WIFEXITED(status) or Linux.WIFSIGNALED(status)

private var g_ProcessReaperMutex:    Swag.Mutex
private var g_ProcessReaperChanged:  Swag.Condition
private var g_ProcessReaperThread:   Linux.pthread_t
private var g_ProcessReaperStarted:  bool
private var g_ProcessReaperStopping: bool
private var g_ClosedProcesses:       maybe *LinuxProcessState

#init
{
    g_ProcessReaperMutex.lock()
    if not g_ProcessReaperStarted
    {
        g_ProcessReaperStopping = false
    }

    g_ProcessReaperMutex.unlock()
}

#[Swag.CallingConvention(.C)]
private func processReaperEntry(_: maybe *void)->maybe *void
{
    Threading.enterFaultStack()
    defer Threading.leaveFaultStack()
    g_ProcessReaperMutex.lock()
    defer g_ProcessReaperMutex.unlock()
    for
    {
        var link = ref g_ClosedProcesses
        for
        {
            let state = deref link
            if not state
            {
                break
            }

            var status: s32
            let reaped = waitChild(state.pid, ref status, Linux.WNOHANG)
            if (reaped > 0 and hasProcessEnded(status)) or
               (reaped < 0 and Linux.errno() == Linux.ECHILD)
            {
                deref link = state.next
                Linux.free(state)
            }
            else
            {
                if reaped < 0 and Linux.errno() != Linux.EINTR
                {
                    Swag.panic("cannot reap a closed child process", #curlocation)
                }

                link = ref state.next
            }
        }

        if g_ProcessReaperStopping and not g_ClosedProcesses
        {
            return null
        }

        if g_ClosedProcesses
        {
            discard g_ProcessReaperChanged.waitFor(ref g_ProcessReaperMutex, 25)
        }
        else
        {
            g_ProcessReaperChanged.wait(ref g_ProcessReaperMutex)
        }
    }
}

internal func ensureProcessReaperNative() fail
{
    g_ProcessReaperMutex.lock()
    defer g_ProcessReaperMutex.unlock()
    if g_ProcessReaperStopping
    {
        fail Errors.BadParameterError{"process services have shut down"}
    }

    if g_ProcessReaperStarted
    {
        return
    }

    let error = Linux.pthread_create(ref g_ProcessReaperThread, null, ref processReaperEntry, null)
    if error != 0
    {
        try Errors.failLinuxError(error)
    }

    g_ProcessReaperStarted = true
}

// Only closed owners enter the queue. No background thread can steal an active owner's status.
internal func releaseProcessNative(state: *LinuxProcessState)
{
    if state.pid == 0
    {
        Linux.free(state)
        return
    }

    g_ProcessReaperMutex.lock()
    if g_ProcessReaperStopping
    {
        // A late global destructor still owns reaping even after the worker has stopped.
        g_ProcessReaperMutex.unlock()
        for
        {
            var status: s32
            let result = waitChild(state.pid, ref status, 0)
            if result > 0 and hasProcessEnded(status)
            {
                break
            }

            if result < 0
            {
                let error = Linux.errno()
                if error == Linux.ECHILD
                {
                    break
                }

                if error != Linux.EINTR
                {
                    Swag.panic("cannot reap a closed child process", #curlocation)
                }
            }
        }

        Linux.free(state)
        return
    }

    Swag.assert(g_ProcessReaperStarted)
    state.next        = g_ClosedProcesses
    g_ClosedProcesses = state
    g_ProcessReaperChanged.wake()
    g_ProcessReaperMutex.unlock()
}

internal func shutdownProcessesNative()
{
    g_ProcessReaperMutex.lock()
    g_ProcessReaperStopping = true
    let started = g_ProcessReaperStarted
    g_ProcessReaperChanged.wakeAll()
    g_ProcessReaperMutex.unlock()
    if not started
    {
        return
    }

    let error = Linux.pthread_join(g_ProcessReaperThread, null)
    if error != 0
    {
        Swag.panic("cannot join the process reaper", #curlocation)
    }

    g_ProcessReaperMutex.lock()
    g_ProcessReaperStarted = false
    g_ProcessReaperMutex.unlock()
}
