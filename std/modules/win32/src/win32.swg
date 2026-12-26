#global #[Swag.StrictSafety, Swag.NeverLocks]
#global export

// Raises a [[Swag.SystemError]] for an operation that has already reported failure.
//
// The supplied code is preserved, including zero when Windows provides no extended error.
// Callers must test the native failure condition before calling this function. A zero code
// receives a generic failure message instead of the system's success message.
func failWinError(errorMessageID: u32) fail
{
    var err: Swag.SystemError
    err.errorID = errorMessageID
    if errorMessageID == 0
    {
        err.message = "the Windows operation failed without an error code"
        fail err
    }

    // The error copies its message when it is raised.
    var text: [128] u8
    var count = readSystemMessage(errorMessageID, text)
    while count and (text[count - 1] <= 32 or text[count - 1] == '.')
    {
        count -= 1
    }

    err.message = cast(string, text[until count])
    fail err
}

// Writes the English text of an error code of the system, and returns its length, or zero when there is none.
#[Swag.Trusted("The system writes at most 'text.count' bytes, and nothing after an error")]
private func readSystemMessage(errorCode: u32, text: [..] u8)->u32
{
    let lang  = cast(DWORD, MAKELANGID(LANG_ENGLISH, SUBLANG_DEFAULT))
    let flags = FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS
    return FormatMessageA(flags, null, errorCode, lang, text.buffer, cast(DWORD, text.count), null)
}
