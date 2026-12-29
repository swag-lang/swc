#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global namespace Time

internal alias TimerThread = Linux.pthread_t

#[Swag.CallingConvention(.C)]
private func timerThreadEntry(param: maybe *void)->maybe *void
{
    #[Swag.Trusted("'startTimerThread' gives the worker, and 'releaseTimerWorker' joins this thread before the worker ends")]
    {
        runTimerWorker(cast(*TimerWorker, unwrap param))
    }

    return null
}

internal func startTimerThread(state: *TimerWorker) fail
{
    #[Swag.Trusted("The entry receives the type that it reads, and the worker lives until 'joinTimerThread' returns")]
    {
        let error = Linux.pthread_create(ref state.thread, null, ref timerThreadEntry, state)
        if error != 0
        {
            try Errors.failLinuxError(error)
        }
    }
}

internal func joinTimerThread(state: *TimerWorker)
    where waits
{
    #[Swag.Trusted("'startTimerThread' made the thread, and 'releaseTimerWorker' is the only one that joins it")]
    {
        let error = Linux.pthread_join(state.thread, null)
        if error != 0
        {
            Swag.panic("cannot join the timer's worker", #curlocation)
        }
    }
}
