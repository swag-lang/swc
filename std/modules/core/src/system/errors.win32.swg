#global if WINDOWS
#global namespace Errors
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Win32

// Fails with the domain error matching a captured Win32 [[Swag.SystemError]], or returns when `err` is null.
//
// Call this inside `catch Win32Call(...) as err else { ... }` to translate its error. A missing file or an invalid name becomes a
// [[Core.Errors.FileNotFoundError]] or a [[Core.Errors.InvalidFileNameError]] naming `val0`;
// any other error is propagated unchanged.
func transformWinErrors(err: maybe any, val0: maybe string = null) fail
{
    if err == null
    {
        return
    }

    let sysErr = assume cast (*const Swag.SystemError, err)
    switch sysErr.errorID
    {
    case ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND: fail Errors.FileNotFoundError{fileName: Errors.mkString(val0), nativeErrorID: sysErr.errorID}
    case ERROR_INVALID_NAME: fail Errors.InvalidFileNameError{fileName: Errors.mkString(val0), nativeErrorID: sysErr.errorID}
    default: fail deref sysErr
    }
}
