#global #[Swag.StrictSafety]
#global export

#foreignlib("avrt")

namespace Win32Priv
{
    #[Swag.Foreign("avrt", callconv: Swag.CallConv.C)]
    {
        func AvSetMmThreadCharacteristicsW(TaskName: LPCWSTR, TaskIndex: *DWORD)->HANDLE
            where result from nothing
        func AvRevertMmThreadCharacteristics(AvrtHandle: HANDLE)->BOOL
    }
}

// Reports a native scheduling-registration failure as a Swag error. `TaskName` ends with a zero.
#[Swag.Trusted("The system reads a text that ends with a zero, writes one number, and keeps no address"),
  Swag.NeedsTrust("The text must end with a zero")]
func AvSetMmThreadCharacteristicsW(TaskName: LPCWSTR, TaskIndex: *DWORD)->HANDLE fail
    where result from nothing
{
    let result = Win32Priv.AvSetMmThreadCharacteristicsW(TaskName, TaskIndex)
    if not result
    {
        try failWinError(GetLastError())
    }

    return result
}

// Reports a native scheduling-restoration failure as a Swag error.
#[Swag.Trusted("The system only reads the number of the handle, and tells one that is wrong")]
func AvRevertMmThreadCharacteristics(AvrtHandle: HANDLE) fail
{
    if not Win32Priv.AvRevertMmThreadCharacteristics(AvrtHandle)
    {
        try failWinError(GetLastError())
    }
}
