#global #[Swag.StrictSafety]
#global if WINDOWS
#global public
#global namespace Directory

using Win32

// Returns the kind of the drive that `root` names, which ends with a zero.
private func driveType(root: *const Array!{u16})->u32
{
    #[Swag.Trusted("'Utf16.toZeroTerminated' made the text of each caller")]
    {
        return GetDriveTypeW(root.buffer)
    }
}

// Creates one directory on Windows; its parent must already exist.
internal func createNative(dirName: string) fail
{
    let winPath = try Path.nativePath(dirName)
    catch CreateDirectoryW(winPath.buffer, null) as e { try Errors.transformWinErrors(e, dirName) }
}

// Removes an empty directory on Windows, failing if it cannot be removed.
internal func deleteEmptyNative(dirName: string) fail
{
    let winPath = try Path.nativePath(dirName)
    catch RemoveDirectoryW(winPath.buffer) as e { try Errors.transformWinErrors(e, dirName) }
}

// Returns whether `dirName` names an existing directory.
//
// A file, an empty name, or a path the process cannot query reports false.
func exists(dirName: string)->bool
{
    if dirName.count == 0
    {
        return false
    }

    // Reject an absent drive before querying a path that may stall in a native filesystem call.
    if dirName.count >= 2 and dirName[1] == ':'
    {
        var root = String.from(dirName[until 2])
        root += "\\"
        let winRoot = Utf16.toZeroTerminated(root)
        if driveType(ref winRoot) == DRIVE_NO_ROOT_DIR
        {
            return false
        }
    }

    let winPath    = catch Path.nativePath(dirName) { return false }
    let attributes = catch GetFileAttributesW(winPath.buffer) { return false }
    if attributes == 0xFFFFFFFF
    {
        return false
    }

    return (attributes & FILE_ATTRIBUTE_DIRECTORY) != 0
}

// Enumerates exactly one directory and returns normalized metadata for every native entry.
internal func enumerateOneNative(dirName: string)->Array!{File.FileInfo} fail
{
    using File
    var result:   #returntype
    var findData: WIN32_FIND_DATAW

    var scanPath = String.from(dirName)
    if scanPath.back() == Path.VolumeSeparator
    {
        scanPath += Path.DirectorySeparator
    }

    let searchPath = Path.combine(scanPath.toString(), "*")

    let winPath = try Path.nativePath(searchPath)
    let handle  = try FindFirstFileExW(winPath.buffer,
                                       .FindExInfoBasic,
                                       ref findData,
                                       .FindExSearchNameMatch,
                                       null,
                                       FIND_FIRST_EX_LARGE_FETCH)
    if handle == INVALID_HANDLE_VALUE
    {
        let error = WinApi.lastError()
        if error == ERROR_FILE_NOT_FOUND
        {
            return result
        }

        try failWinError(error)
    }

    defer
    {
        #[Swag.Trusted("The search is open, and nothing uses it after this")]
        {
            expect FindClose(handle)
        }
    }

    for
    {
        let fileName = Utf8.fromUtf16(findData.cFileName[until Utf16.lengthUntilZero(findData.cFileName)])
        with var info: FileInfo
        {
            .fullName       = Path.combine(scanPath.toString(), fileName.toString())
            .attributes     = FileAttributes.fromDWORD(findData.dwFileAttributes)
            .size           = Math.make64(findData.nFileSizeHigh, findData.nFileSizeLow)
            .creationTime   = nativeDateTime(findData.ftCreationTime)
            .lastAccessTime = nativeDateTime(findData.ftLastAccessTime)
            .lastWriteTime  = nativeDateTime(findData.ftLastWriteTime)
        }

        result.add(#move info)

        #[Swag.Trusted("The search is open, and the system writes one entry")]
        {
            if not (try FindNextFileW(handle, ref findData))
            {
                break
            }
        }
    }

    return result
}

// Returns the current directory of the process, with normalized separators.
func currentPath()->String fail
{
    let length = try GetCurrentDirectoryW(0, null)

    var arr16: Array!{u16}
    arr16.reserve(cast(u64, length) + 1)
    arr16.resizeUninitialized(try GetCurrentDirectoryW(length + 1, arr16.buffer))

    var result = Utf8.fromUtf16(arr16.toSlice())
    Path.normalize(ref result)
    return result
}

// Changes the current directory of the process to `dirName`.
func setCurrentPath(dirName: string) fail
{
    let winPath = try Path.nativePath(dirName)
    catch SetCurrentDirectoryW(winPath.buffer) as e { try Errors.transformWinErrors(e, dirName) }
}

// Returns the root of every logical drive, such as `C:\`.
//
// The roots keep the native separator. Returns an empty array when the list does not fit the
// platform path limit.
func drives()->Array!{String} fail
{
    var result:     #returntype
    var volumeName: [MAX_PATH] u8
    var length:     u64
    #[Swag.Trusted("The system writes no more than this count of characters")]
    {
        length = GetLogicalDriveStringsA(MAX_PATH, volumeName)
    }

    if length >= MAX_PATH
    {
        return result
    }

    // Each root ends with a zero, and an empty one ends the list.
    var start = 0_u64
    while volumeName[start]
    {
        let end = start + Slice.findLinear(volumeName[start until], 0)
        result.add(cast(string, volumeName[start until end]))
        start = end + 1
    }

    return result
}

// Returns whether `path` lives on a network share rather than on a local volume.
//
// Reading many files at once from a share is bounded by the round trips of the remote storage, not
// by the processors: a caller that fans work out over the files of a folder sizes it by this.
func isRemote(path: string)->bool
{
    const ExtendedUncPrefix = #raw "\\?\UNC\"
    const ExtendedPrefix = #raw "\\?\"
    const DevicePrefix = #raw "\\.\"

    if Path.startsWith(path, ExtendedUncPrefix)
    {
        return true
    }

    var normalized = path
    if Path.startsWith(path, ExtendedPrefix)
    {
        normalized = path[ExtendedPrefix.count to]
    }
    else if Path.startsWith(path, DevicePrefix)
    {
        normalized = path[DevicePrefix.count to]
    }

    if normalized.count >= 2 and
       Path.isDirectorySeparator(normalized[0]) and
       Path.isDirectorySeparator(normalized[1])
    {
        return true
    }

    if normalized.count < 2 or normalized[1] != ':'
    {
        return false
    }

    var root = String.from(normalized[until 2])
    root += "\\"
    let winRoot = Utf16.toZeroTerminated(root)
    return driveType(ref winRoot) == DRIVE_REMOTE
}

// Returns how many bytes the caller may still write on the volume holding the directory `dirName`.
//
// The answer honours the quota of the account, so it can be less than what the volume has free.
// `dirName` must name an existing directory; a file, a missing path or a volume that does not
// answer reports an error.
func freeSpace(dirName: string)->u64 fail
{
    if not dirName.count
    {
        fail Errors.BadParameterError{}
    }

    // A share or a volume is queried through its root, which the system names with a separator.
    var directory = String.from(dirName)
    if not Path.isDirectorySeparator(directory.back())
    {
        directory += Path.DirectorySeparator
    }

    var available: ULARGE_INTEGER
    let winPath = try Path.nativePath(directory)
    catch GetDiskFreeSpaceExW(winPath.buffer, ref available, null, null) as e { try Errors.transformWinErrors(e, dirName) }
    return available
}

// Reports the capacity and available space of the filesystem containing `dirName`.
func volumeSpace(dirName: string)->VolumeSpace fail
{
    let winPath = try Path.nativePath(dirName)
    var available, capacity, free: ULARGE_INTEGER
    catch GetDiskFreeSpaceExW(winPath.buffer, ref available, ref capacity, ref free) as error
    {
        try Errors.transformWinErrors(error, dirName)
    }

    return {capacity, free, available}
}

// Changes how this thread reports the errors of a device, and returns whether the system did it.
private func changeErrorMode(mode: DWORD, former: maybe *DWORD)->bool
{
    #[Swag.Trusted("The system writes one number at most")]
    {
        return SetThreadErrorMode(mode, former) != 0
    }
}

// Returns the name the user gave to the volume whose root is `root`, or an empty string when it has
// none.
//
// `root` must be the root of a drive or of a share, with or without its final separator. Fails when
// the volume can't be read, such as a card reader without a card, and never asks for a disk. A
// share that no longer answers can hold the caller for seconds.
func volumeLabel(root: string)->String fail
{
    if not root.count
    {
        fail Errors.BadParameterError{}
    }

    var directory = String.from(root)
    if not Path.isDirectorySeparator(directory.back())
    {
        directory += Path.DirectorySeparator
    }

    // Without this mode an empty drive opens a system message box.
    var formerMode: DWORD
    let quiet = changeErrorMode(SEM_FAILCRITICALERRORS, ref formerMode)
    defer if quiet
    {
        discard changeErrorMode(formerMode, null)
    }

    var label: [MAX_PATH + 1] u16
    let winPath = try Path.nativePath(directory)
    var known: bool
    #[Swag.Trusted("The path ends with a zero, and the system writes no more than the count of the label")]
    {
        known = GetVolumeInformationW(winPath.buffer, label, label.count, null, null, null, null, 0) != 0
    }

    if not known
    {
        catch WinApi.failLastError() as error { try Errors.transformWinErrors(error, root) }
    }

    var length: u64
    while length < label.count and label[length]
    {
        length += 1
    }

    return Utf8.fromUtf16(label[until length])
}

// Returns the first mount point of every mounted volume, with normalized separators.
//
// A volume without a mount point is skipped.
func volumes()->Array!{String} fail
{
    var result: #returntype

    var volumeName: [MAX_PATH] u8

    let handle = try FindFirstVolumeA(volumeName, MAX_PATH)
    if handle == INVALID_HANDLE_VALUE
    {
        return result
    }

    defer
    {
        #[Swag.Trusted("The search is open, and nothing uses it after this")]
        {
            discard catch FindVolumeClose(handle)
        }
    }

    var pathNames: Array!{u8}
    for
    {
        pathNames.resize(MAX_PATH)
        var requiredLength: DWORD
        var errOutcome:     Swag.Error
        catch GetVolumePathNamesForVolumeNameA(volumeName, unwrap pathNames.buffer, MAX_PATH, ref requiredLength) into errOutcome
        let err = errOutcome.value()
        var hasPathNames = true
        if err != null
        {
            let systemError = assume cast(*const Swag.SystemError, err)
            if systemError.errorID == ERROR_MORE_DATA and requiredLength > MAX_PATH
            {
                pathNames.resize(requiredLength)
                let pathCapacity = requiredLength
                var retryOutcome: Swag.Error
                catch GetVolumePathNamesForVolumeNameA(volumeName, unwrap pathNames.buffer, pathCapacity, ref requiredLength) into retryOutcome
                hasPathNames = retryOutcome.value() == null
            }
            else
            {
                hasPathNames = false
            }
        }

        if hasPathNames
        {
            let length = Slice.findLinear(pathNames.toSlice(), 0)
            if length
            {
                var mountPoint = String.from(cast(string, pathNames.toSlice()[until length]))
                Path.normalize(ref mountPoint)
                result.add(#move mountPoint)
            }
        }

        #[Swag.Trusted("The search is open, and the system writes no more than this count of characters")]
        {
            if not (try FindNextVolumeA(handle, volumeName, MAX_PATH))
            {
                break
            }
        }
    }

    return result
}
