#global if WINDOWS
#global public
#global namespace File

using Win32

// Deletes a file on Windows, reporting an OS failure through a filesystem error.
internal func deleteNative(fullName: string) fail
{
    let winPath = Utf16.toZeroTerminated(fullName)
    catch DeleteFileW(winPath.buffer) as e { try Errors.transformWinErrors(e, fullName) }
}

// Moves `oldName` to `newName`, replacing an existing file and permitting a cross-volume copy.
internal func moveNative(newName, oldName: string) fail
{
    let winOld = Utf16.toZeroTerminated(oldName)
    let winNew = Utf16.toZeroTerminated(newName)
    catch MoveFileExW(winOld.buffer, winNew.buffer, MOVEFILE_REPLACE_EXISTING | MOVEFILE_COPY_ALLOWED) as e { try Errors.transformWinErrors(e, oldName) }
}

// Opens an existing file exclusively and sets its modification time to the current UTC time.
internal func touchNative(fullName: string) fail
{
    let winPath = Utf16.toZeroTerminated(fullName)

    let handle = catch CreateFileW(winPath.buffer,
                                   FILE_WRITE_ATTRIBUTES,
                                   0,
                                   null,
                                   OPEN_EXISTING,
                                   FILE_ATTRIBUTE_NORMAL,
                                   null) as e
    {
        try Errors.transformWinErrors(e, fullName)
        fail e
    }

    defer CloseHandle(handle)

    var fileTime:   FILETIME
    var systemTime: SYSTEMTIME
    GetSystemTime(ref systemTime)
    try SystemTimeToFileTime(ref systemTime, ref fileTime)
    try SetFileTime(handle, null, null, ref fileTime)
}

// Returns whether `fullName` names an existing file.
//
// A directory, an empty name, or a path the process cannot query reports false.
func exists(fullName: string)->bool
{
    if fullName.count == 0
    {
        return false
    }

    let winPath    = Utf16.toZeroTerminated(fullName)
    let attributes = catch GetFileAttributesW(winPath.buffer) { return false }
    if attributes == 0xFFFFFFFF
    {
        return false
    }

    return (attributes & FILE_ATTRIBUTE_DIRECTORY) == 0
}

// Opens a Windows file handle with the requested mode, access, and sharing policy.
internal func openNative(fullName: string, mode: FileMode, access: FileAccess, share: FileShare)->FileHandle fail
{
    var creationMode: DWORD
    switch mode
    {
    case .Append:       creationMode = OPEN_ALWAYS
    case .Create:       creationMode = CREATE_ALWAYS
    case .CreateNew:    creationMode = CREATE_NEW
    case .Open:         creationMode = OPEN_EXISTING
    case .OpenOrCreate: creationMode = OPEN_ALWAYS
    case .Truncate:     creationMode = TRUNCATE_EXISTING
    }

    var desiredAccess: DWORD
    if access.has(.Read)
    {
        desiredAccess |= GENERIC_READ
    }

    if access.has(.Write)
    {
        desiredAccess |= GENERIC_WRITE
    }

    var shareMode: DWORD
    if share.has(.Read)
    {
        shareMode |= FILE_SHARE_READ
    }

    if share.has(.Write)
    {
        shareMode |= FILE_SHARE_WRITE
    }

    if share.has(.Delete)
    {
        shareMode |= FILE_SHARE_DELETE
    }

    var security:    SECURITY_ATTRIBUTES
    var securityPtr: maybe *SECURITY_ATTRIBUTES
    if share.has(.Inheritable)
    {
        security.nLength        = #sizeof(SECURITY_ATTRIBUTES)
        security.bInheritHandle = TRUE
        securityPtr             = ref security
    }

    let winPath = Utf16.toZeroTerminated(fullName)
    let handle  = catch CreateFileW(winPath.buffer,
                                    desiredAccess,
                                    shareMode,
                                    securityPtr,
                                    creationMode,
                                    FILE_ATTRIBUTE_NORMAL,
                                    null) as e
    {
        try Errors.transformWinErrors(e, fullName)
        fail e
    }

    return cast(FileHandle, handle)
}

internal func openReadRegularNative(fullName: string)->FileHandle fail
{
    scope
    {
        let metadata = try openMetadataHandleNative(fullName)
        defer discard CloseHandle(metadata)
        discard try regularFileBasicNative(metadata)
    }

    let handle = try openNative(fullName, .Open, .Read, .ReadWrite | .Delete)
    catch { discard try regularFileBasicNative(handle) } as error
    {
        discard CloseHandle(handle)
        fail error
    }

    return handle
}
