#global if WINDOWS
#global namespace Threading
#global #[Swag.StrictSafety]

using Win32, Math, Time

const MaxThreadWaitCount = MAXIMUM_WAIT_OBJECTS

alias NativeThread = HANDLE

func sleepNative(milliseconds: u32)
    where never locks
{
    #[Swag.Trusted("The call only takes a number")]
    {
        Sleep(milliseconds)
    }
}

func yieldNative()
{
    #[Swag.Trusted("The call takes nothing")]
    {
        SwitchToThread()
    }
}

#[Swag.CallingConvention(.C)]
private func threadEntry(param: maybe *void)->u32
{
    #[Swag.Trusted("'createSuspendedNative' gives this value, and its owner releases it once this thread has ended")]
    {
        runThread(cast(*Thread, unwrap param))
    }

    return 0
}

func createSuspendedNative(published: *Thread, id: *u64)->NativeThread fail
    where result from nothing
{
    var nativeId: DWORD
    var handle:   NativeThread
    #[Swag.Trusted("The entry reads the type that it receives, and the system writes the number of the thread")]
    {
        handle = try CreateThread(null, 0, ref threadEntry, published, CREATE_SUSPENDED, ref nativeId)
    }

    deref id = nativeId
    return handle
}

func startNative(handle: *const void) fail
{
    #[Swag.Trusted("The system checks the handle, which its owner closes only after this call")]
    {
        try ResumeThread(handle)
    }
}

func setPriorityNative(handle: *const void, priority: ThreadPriority) fail
{
    var nativePriority = 0
    switch #complete priority
    {
    case .Lowest:      nativePriority = THREAD_PRIORITY_LOWEST
    case .BelowNormal: nativePriority = THREAD_PRIORITY_BELOW_NORMAL
    case .Normal:      nativePriority = THREAD_PRIORITY_NORMAL
    case .AboveNormal: nativePriority = THREAD_PRIORITY_ABOVE_NORMAL
    case .Highest:     nativePriority = THREAD_PRIORITY_HIGHEST
    }

    #[Swag.Trusted("The system checks the handle, which its owner closes only after this call")]
    {
        try SetThreadPriority(handle, nativePriority)
    }
}

func waitOneNative(handle: *const void)
    where waits
{
    #[Swag.Trusted("The system checks the handle, which its owner closes only after this call")]
    {
        expect WaitForSingleObject(handle, INFINITE)
    }
}

private func waitStatusNative(handle: *const void, milliseconds: DWORD)->struct { result: DWORD, errorCode: DWORD }
{
    #[Swag.Trusted("The system checks the handle, which its owner closes only after this call")]
    {
        return waitForSingleObjectStatus(handle, milliseconds)
    }
}

func waitForNative(handle: *const void, milliseconds: u64)->bool fail
    where waits
{
    if not milliseconds
    {
        let status = waitStatusNative(handle, 0)
        if status.result == WAIT_OBJECT_0
        {
            return true
        }

        if status.result == WAIT_TIMEOUT
        {
            return false
        }

        try Win32.failWinError(status.errorCode)
    }

    var stopwatch: Time.Stopwatch
    stopwatch.start()
    for
    {
        let elapsed = stopwatch.elapsedMilliseconds()
        if elapsed >= milliseconds
        {
            return false
        }

        let remaining = milliseconds - elapsed
        let chunk     = Math.min(remaining, cast(u64, Swag.U32.Max - 1))
        let status    = waitStatusNative(handle, cast(DWORD, chunk))
        if status.result == WAIT_OBJECT_0
        {
            return true
        }

        if status.result == WAIT_FAILED
        {
            try Win32.failWinError(status.errorCode)
        }

        if status.result != WAIT_TIMEOUT
        {
            try Win32.failWinError(0)
        }
    }
}

func waitManyNative(handles: [..] const NativeThread)
    where waits
{
    #[Swag.Trusted("The system reads this count of handles, and checks each of them")]
    {
        expect WaitForMultipleObjects(cast(u32, handles.count), cast(*const HANDLE, handles.buffer), TRUE, INFINITE)
    }
}

func isDoneNative(handle: *const void)->bool
{
    #[Swag.Trusted("The system checks the handle, which its owner closes only after this call")]
    {
        return expect WaitForSingleObject(handle, 0) != WAIT_TIMEOUT
    }
}

func closeNative(handle: *const void)
{
    WinApi.closeHandle(handle)
}
