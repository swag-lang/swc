#global #[Swag.StrictSafety]
#global if WINDOWS
#global namespace Time

internal alias TimerThread = maybe Win32.HANDLE

#[Swag.CallingConvention(.C)]
private func timerThreadEntry(param: maybe *void)->u32
{
    #[Swag.Trusted("'startTimerThread' gives the worker, and 'releaseTimerWorker' joins this thread before the worker ends")]
    {
        runTimerWorker(cast(*TimerWorker, unwrap param))
    }

    return 0
}

internal func startTimerThread(state: *TimerWorker) fail
{
    #[Swag.Trusted("The entry receives the type that it reads, and the worker lives until 'joinTimerThread' returns")]
    {
        var id: Win32.DWORD
        state.thread = try Win32.CreateThread(null, 0, ref timerThreadEntry, state, 0, ref id)
    }
}

internal func joinTimerThread(state: *TimerWorker)
    where waits
{
    #[Swag.Trusted("'startTimerThread' made the thread, and 'releaseTimerWorker' is the only one that joins it")]
    {
        expect Win32.WaitForSingleObject(state.thread, Win32.INFINITE)
        WinApi.closeHandle(state.thread)
    }
}
