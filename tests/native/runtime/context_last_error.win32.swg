#global private
#global if #os == Swag.TargetOs.Windows

#[Swag.Foreign("kernel32", callconv: Swag.CallConv.C)]
{
    func SetLastError(dwErrCode: u32)
    func GetLastError()->u32
}

// The error that a system call leaves is still there when a fallible function reads it: preparing a
// failure looks up the context of the thread, which must not disturb that error.
func readLastError(expected: u32) fail
{
    SetLastError(expected)
    let code = GetLastError()
    if code != expected
    {
        fail Swag.SystemError{"last error lost", errorID: code}
    }
}

#test
{
    expect readLastError(57)
}
