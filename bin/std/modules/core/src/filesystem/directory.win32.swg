#global if WINDOWS
#global public
#global namespace Directory

using Win32

// Creates one directory on Windows; its parent must already exist.
internal func createNative(dirName: string) fail
{
    let winPath = Utf16.toZeroTerminated(dirName)
    catch CreateDirectoryW(winPath.buffer, null) as e { try Errors.transformWinErrors(e, dirName) }
}

// Removes an empty directory on Windows, failing if it cannot be removed.
internal func deleteEmptyNative(dirName: string) fail
{
    let winPath = Utf16.toZeroTerminated(dirName)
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
        if GetDriveTypeW(winRoot.buffer) == DRIVE_NO_ROOT_DIR
        {
            return false
        }
    }

    let winPath    = Utf16.toZeroTerminated(dirName)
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
    let fileNameBuffer = cast([*] const u16, findData.cFileName.buffer)
    var scanPath       = String.from(dirName)
    if scanPath.back() == Path.VolumeSeparator
    {
        scanPath += Path.DirectorySeparator
    }

    let searchPath = Path.combine(scanPath.toString(), "*")

    let winPath = Utf16.toZeroTerminated(searchPath)
    let handle  = try FindFirstFileExW(winPath.buffer,
                                       .FindExInfoBasic,
                                       ref findData,
                                       .FindExSearchNameMatch,
                                       null,
                                       FIND_FIRST_EX_LARGE_FETCH)
    if handle == INVALID_HANDLE_VALUE
    {
        let error = GetLastError()
        if error == ERROR_FILE_NOT_FOUND
        {
            return result
        }

        try failWinError(error)
    }

    defer expect FindClose(handle)

    for
    {
        let fileName = Utf8.fromUtf16(Swag.makeSlice(fileNameBuffer, Utf16.lengthUntilZero(findData.cFileName)))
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

        let next = try FindNextFileW(handle, ref findData)
        if not next
        {
            break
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
    arr16.count = try GetCurrentDirectoryW(length + 1, arr16.buffer)

    var result = Utf8.fromUtf16(arr16.toSlice())
    Path.normalize(ref result)
    return result
}

// Changes the current directory of the process to `dirName`.
func setCurrentPath(dirName: string) fail
{
    let winPath = Utf16.toZeroTerminated(dirName)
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

    let length = GetLogicalDriveStringsA(MAX_PATH, volumeName)
    if length >= MAX_PATH
    {
        return result
    }

    var ptr = cast([*] u8, ref volumeName[0])
    while ptr[0]
    {
        let len = cast(cstring, ptr).count
        result.add(Swag.makeString(ptr, len))
        ptr += len + 1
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
    return GetDriveTypeW(winRoot.buffer) == DRIVE_REMOTE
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
    let winPath = Utf16.toZeroTerminated(directory)
    catch GetDiskFreeSpaceExW(winPath.buffer, ref available, null, null) as e { try Errors.transformWinErrors(e, dirName) }
    return available
}

// Reports the capacity and available space of the filesystem containing `dirName`.
func volumeSpace(dirName: string)->VolumeSpace fail
{
    let winPath = Utf16.toZeroTerminated(dirName)
    var available, capacity, free: ULARGE_INTEGER
    catch GetDiskFreeSpaceExW(winPath.buffer, ref available, ref capacity, ref free) as error
    {
        try Errors.transformWinErrors(error, dirName)
    }

    return {capacity, free, available}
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
    let quiet = SetThreadErrorMode(SEM_FAILCRITICALERRORS, ref formerMode)
    defer if quiet
    {
        discard SetThreadErrorMode(formerMode, null)
    }

    var label: [MAX_PATH + 1] u16
    let winPath = Utf16.toZeroTerminated(directory)
    if not GetVolumeInformationW(winPath.buffer, label, label.count, null, null, null, null, 0)
    {
        let errorID = GetLastError()
        catch failWinError(errorID) as error { try Errors.transformWinErrors(error, root) }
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

    defer discard catch FindVolumeClose(handle)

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
            let length = cast(cstring, unwrap pathNames.buffer).count
            if length
            {
                var mountPoint = String.from(Swag.makeString(pathNames.buffer, length))
                Path.normalize(ref mountPoint)
                result.add(#move mountPoint)
            }
        }

        if not (try FindNextVolumeA(handle, volumeName, MAX_PATH))
        {
            break
        }
    }

    return result
}
