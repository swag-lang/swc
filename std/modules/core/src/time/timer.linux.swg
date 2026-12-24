#global if #os == Swag.TargetOs.Linux
#global namespace Time

#[Swag.CallingConvention(.C)]
private func timerThreadEntryNative(param: maybe *void)->maybe *void
{
    discard timerWorkerEntry(param)
    return null
}

internal func createTimerThreadNative(param: *void)->*const void fail
{
    var thread: Linux.pthread_t
    let error = Linux.pthread_create(ref thread, null, ref timerThreadEntryNative, param)
    if error != 0
    {
        try Errors.failLinuxError(error)
    }

    return cast(*const void, thread)
}

internal func joinTimerThreadNative(handle: maybe *const void)
{
    let error = Linux.pthread_join(cast(u64, unwrap handle), null)
    if error != 0
    {
        Swag.panic("cannot join the timer's worker", #curlocation)
    }
}
