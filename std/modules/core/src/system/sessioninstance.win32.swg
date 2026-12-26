#global if WINDOWS
#global namespace Env
#global #[Swag.StrictSafety]

using Win32

internal impl SessionInstance
{
    mtd acquireNative(id: string)->bool fail
    {
        let user = getSpecialDirectory(.UserAppData)
        if not Path.isRooted(user)
        {
            fail Errors.BadParameterError{}
        }

        let name = Utf16.toZeroTerminated(Format.toString("Local\\Swag.%.%", id, Hash.hash64(user)))
        var handle: HANDLE
        #[Swag.Trusted("'Utf16.toZeroTerminated' ended the name with a zero")]
        {
            handle = try CreateMutexW(null, FALSE, name.buffer)
        }

        if WinApi.lastError() == ERROR_ALREADY_EXISTS
        {
            WinApi.closeHandle(handle)
            return false
        }

        .handle = handle
        return true
    }

    mtd closeNative()
    {
        WinApi.closeHandle(.handle)
        .handle = null
    }
}
