#global if #os == Swag.TargetOs.Linux
#global namespace Errors
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Fails with the domain error matching the Linux `errno` value `error`.
//
// A missing file or directory becomes a [[Core.Errors.FileNotFoundError]] and a name that is too
// long an [[Core.Errors.InvalidFileNameError]], both naming `path`; any other value becomes a
// [[Swag.SystemError]] carrying it. The message is the system's description of the value.
public func failLinuxError(error: s32, path: maybe string = null) fail
    where never locks
{
    var message: maybe string
    #[Swag.Trusted("The system gives a text that ends with a zero, and that lasts until the next call of this thread")]
    {
        message = mkString(cast(string, cast(cstring, Linux.strerror(error))))
    }

    switch error
    {
    case Linux.ENOENT, Linux.ENOTDIR: fail FileNotFoundError{message, fileName: mkString(path), nativeErrorID: cast(u64, error)}
    case Linux.ENAMETOOLONG: fail InvalidFileNameError{message, fileName: mkString(path), nativeErrorID: cast(u64, error)}
    default: fail Swag.SystemError{message, errorID: cast(u64, error)}
    }
}

// Repeats `call` while a signal interrupts it and returns its result.
//
// `call` follows the C library convention: a negative result leaves the cause in `errno`, which is
// reported through [[Core.Errors.failLinuxError]] with `path`. Do not use it to close a descriptor,
// which Linux releases even when the call is interrupted.
#[Swag.Macro, Swag.Discardable]
public func callLinux(path: maybe string, call: #code->s64)->s64 fail
{
    for
    {
        let result = #inject(call)
        if result >= 0
        {
            return result
        }

        let error = Linux.errno()
        if error != Linux.EINTR
        {
            try failLinuxError(error, path)
        }
    }
}
