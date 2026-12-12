#global if #os == Swag.TargetOs.Linux
#global namespace Errors

// Fails with the domain error matching the Linux `errno` value `error`.
//
// A missing file or directory becomes a [[Core.Errors.FileNotFoundError]] and a name that is too
// long an [[Core.Errors.InvalidFileNameError]], both naming `path`; any other value becomes a
// [[Swag.SystemError]] carrying it. The message is the system's description of the value.
public func failLinuxError(error: s32, path: maybe string = null) fail
{
    let message = mkString(cast(string, cast(cstring, Linux.strerror(error))))
    switch error
    {
    case Linux.ENOENT, Linux.ENOTDIR: fail FileNotFoundError{message, fileName: mkString(path), nativeErrorID: cast(u64, error)}
    case Linux.ENAMETOOLONG: fail InvalidFileNameError{message, fileName: mkString(path), nativeErrorID: cast(u64, error)}
    default: fail Swag.SystemError{message, errorID: cast(u64, error)}
    }
}
