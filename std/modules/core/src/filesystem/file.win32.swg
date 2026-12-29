#global if WINDOWS
#global public
#global namespace File
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Win32

// Deletes a file on Windows, reporting an OS failure through a filesystem error.
internal func deleteNative(fullName: string) fail
{
    let winPath = try Path.nativePath(fullName)
    #[Swag.Trusted("'Path.nativePath' ended the path with a zero")]
    {
        catch DeleteFileW(winPath.buffer) as e { try Errors.transformWinErrors(e, fullName) }
    }
}

internal func moveNative(newName, oldName: string, replace = true) fail
    where locks Core
{
    let winOld = try Path.nativePath(oldName)
    let winNew = try Path.nativePath(newName)
    let flags  = MOVEFILE_COPY_ALLOWED | (replace ? MOVEFILE_REPLACE_EXISTING : 0)
    #[Swag.Trusted("'Path.nativePath' ended both paths with a zero")]
    {
        catch MoveFileExW(winOld.buffer, winNew.buffer, flags) as e
        {
            // The legacy move cannot replace an open destination, even when its readers share deletion.
            // Try the same-volume rename that leaves those readers attached to the previous file.
            if not replace or not exists(newName) or not replaceSharedFile(newName, winOld.toSlice())
            {
                try Errors.transformWinErrors(e, oldName)
            }
        }
    }
}

private func replaceSharedFile(destination: string, oldName: [..] const u16)->bool
{
    catch
    {
        let target = Utf16.toZeroTerminated(try Path.absolute(destination))

        var handle: HANDLE
        #[Swag.Trusted("The only caller gives the path of 'Path.nativePath', which ends with a zero")]
        {
            handle = try CreateFileW(oldName.buffer,
                                     DELETE,
                                     FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                                     null,
                                     OPEN_EXISTING,
                                     FILE_FLAG_BACKUP_SEMANTICS,
                                     null)
        }

        defer WinApi.closeHandle(handle)
        try renameHandle(handle, target.toSlice())
        return true
    }

    return false
}

// Renames what `handle` has open to `target`, which ends with a zero, even when readers have the file of this name open.
private func renameHandle(handle: HANDLE, target: [..] const u16) fail
{
    let bytes = (target.count - 1) * #sizeof(WCHAR)
    let size  = #sizeof(FILE_RENAME_INFO) + bytes

    #[Swag.Trusted("The block has room for the structure, whose name has one character, and for the others")]
    {
        let buffer = Memory.alloc(size)
        defer Memory.free(buffer, size)
        let info = cast(*FILE_RENAME_INFO, buffer)
        info.Flags          = FILE_RENAME_FLAG_REPLACE_IF_EXISTS | FILE_RENAME_FLAG_POSIX_SEMANTICS
        info.RootDirectory  = null
        info.FileNameLength = cast(u32, bytes)
        Memory.copy(ref info.FileName[0], target.buffer, bytes + #sizeof(WCHAR))
        try SetFileInformationByHandle(handle, .FileRenameInfoEx, buffer, cast(u32, size))
    }
}

// Opens an existing file exclusively and sets its modification time to the current UTC time.
internal func touchNative(fullName: string) fail
{
    let winPath = try Path.nativePath(fullName)

    var handle: HANDLE
    #[Swag.Trusted("'Path.nativePath' ended the path with a zero")]
    {
        handle = catch CreateFileW(winPath.buffer,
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
    }

    defer WinApi.closeHandle(handle)

    var fileTime:   FILETIME
    var systemTime: SYSTEMTIME
    #[Swag.Trusted("The system writes one time, then reads one with the handle open")]
    {
        GetSystemTime(ref systemTime)
        try SystemTimeToFileTime(ref systemTime, ref fileTime)
        try SetFileTime(handle, null, null, ref fileTime)
    }
}

// Returns whether `fullName` names an existing file.
//
// A directory, an empty name, or a path the process cannot query reports false.
func exists(fullName: string)->bool
    where locks Core
{
    if memoryFileData(fullName).version.host == .Memory
    {
        return true
    }

    if fullName.count == 0
    {
        return false
    }

    let winPath    = catch Path.nativePath(fullName) { return false }
    var attributes: DWORD
    #[Swag.Trusted("'Path.nativePath' ended the path with a zero")]
    {
        attributes = catch GetFileAttributesW(winPath.buffer) { return false }
    }

    if attributes == 0xFFFFFFFF
    {
        return false
    }

    return (attributes & FILE_ATTRIBUTE_DIRECTORY) == 0
}

// Opens a Windows file handle with the requested mode, access, and sharing policy.
internal func openNative(fullName: string, mode: FileMode, access: FileAccess, share: FileShare)->FileHandle fail
    where result from nothing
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
        #[Swag.Trusted("The size is the one of the struct, and it shows no descriptor")]
        {
            security.nLength        = #sizeof(SECURITY_ATTRIBUTES)
            security.bInheritHandle = TRUE
        }

        securityPtr = ref security
    }

    let winPath = try Path.nativePath(fullName)
    var handle: HANDLE
    #[Swag.Trusted("'Path.nativePath' ended the path with a zero, and the attributes show no descriptor")]
    {
        handle = catch CreateFileW(winPath.buffer,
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
    }

    return cast(FileHandle, handle)
}

internal func openReadRegularNative(fullName: string)->FileHandle fail
    where result from nothing
{
    scope
    {
        let metadata = try openMetadataHandleNative(fullName)
        defer WinApi.closeHandle(metadata)
        discard try regularFileBasicNative(metadata)
    }

    let handle = try openNative(fullName, .Open, .Read, .ReadWrite | .Delete)
    catch { discard try regularFileBasicNative(handle) } as error
    {
        WinApi.closeHandle(handle)
        fail error
    }

    return handle
}
