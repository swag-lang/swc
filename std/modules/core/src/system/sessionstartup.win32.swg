#global if WINDOWS
#global namespace Env
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Win32

internal func setSessionStartupNative(id, _: string, enabled: bool, arguments: [..] const string)->bool fail
{
    let key  = Utf16.toZeroTerminated("Software\\Microsoft\\Windows\\CurrentVersion\\Run")
    let name = Utf16.toZeroTerminated(id)
    var handle: HKEY
    #[Swag.Trusted("'Utf16.toZeroTerminated' ended each text with a zero, and the system writes one number")]
    {
        if RegCreateKeyExW(HKEY_CURRENT_USER, key.buffer, 0, null, 0, KEY_SET_VALUE, null, ref handle, null) != ERROR_SUCCESS
        {
            return false
        }
    }

    defer
    {
        #[Swag.Trusted("The key is open, and nothing uses it after this")]
        {
            RegCloseKey(handle)
        }
    }

    if not enabled
    {
        #[Swag.Trusted("'Utf16.toZeroTerminated' ended the name with a zero, and the key is open")]
        {
            let status = RegDeleteValueW(handle, name.buffer)
            return status == ERROR_SUCCESS or status == ERROR_FILE_NOT_FOUND
        }
    }

    var command = quoteArgument(try Process.currentExecutablePath())
    for argument in arguments
    {
        command += ' '_u8
        command += quoteArgument(argument)
    }

    let native = Utf16.toZeroTerminated(command)
    #[Swag.Trusted("The key is open, a zero ends the name, and the array has this count of bytes")]
    {
        return RegSetValueExW(handle, name.buffer, 0, REG_SZ, cast(maybe *const u8, native.buffer), cast(u32, native.count * #sizeof(u16))) == ERROR_SUCCESS
    }
}
