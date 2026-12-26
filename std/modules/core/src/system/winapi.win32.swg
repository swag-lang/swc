#global if WINDOWS
#global namespace WinApi
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Win32

// Closes `handle`, which nobody uses after this call, and returns whether the system did it.
#[Swag.Discardable]
func closeHandle(handle: maybe *const void)->bool
    where never locks
{
    #[Swag.Trusted("A handle is a number that the system checks")]
    {
        return CloseHandle(handle) != 0
    }
}

// Returns the error that the last call of the system left for this thread.
func lastError()->u32
    where never locks
{
    #[Swag.Trusted("The call gives a number of this thread")]
    {
        return GetLastError()
    }
}

// Fails with the error that the last call of the system left for this thread.
func failLastError() fail
{
    try failWinError(lastError())
}
