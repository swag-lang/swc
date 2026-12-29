#global if WINDOWS
#global public
#global namespace Path
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Win32

// Returns the text of `path` that the system reads: UTF-16 with a zero at its end.
//
// Fails when the path has a zero itself, because the system would then use the shorter path before it.
internal func nativePath(path: string)->Array!{u16} fail
{
    if Slice.findLinear(path, 0) != Swag.U64.Max
    {
        fail Errors.InvalidFileNameError{fileName: Errors.mkString(path)}
    }

    return Utf16.toZeroTerminated(path)
}

// Returns `path` as an absolute path, resolved against the current directory when it is relative.
func absolute(path: string)->String fail
{
    let winPath = try nativePath(path)

    var buffer: Array!{u16}
    buffer.resize(100)
    var length: u64
    for
    {
        #[Swag.Trusted("'Path.nativePath' ended the path with a zero, and the array has this count of units")]
        {
            length = cast(u64, try GetFullPathNameW(winPath.buffer, cast(DWORD, buffer.count), buffer.buffer, null))
        }

        if length < buffer.count
        {
            break
        }

        // When the buffer is too small, the API returns the required size including its
        // terminator. Retry because the path or current directory may change between calls.
        buffer.resize(length)
    }

    buffer.truncate(length)
    var result = Utf8.fromUtf16(buffer.toSlice())
    normalize(ref result)
    return result
}
