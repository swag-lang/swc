#global if WINDOWS
#global public
#global namespace File
#global #[Swag.StrictSafety]

using Win32

// Converts a file system time to UTC, or to the default date when it is out of range.
internal func nativeDateTime(fileTime: FILETIME)->Time.DateTime
    where never locks
{
    var systemTime: SYSTEMTIME
    catch FileTimeToSystemTime(ref fileTime, ref systemTime) { return {} }
    return Time.dateTimeFromSystem(systemTime)
}

// Returns metadata for a file or directory.
func info(fullName: string)->FileInfo fail
{
    var memory: FileInfo
    if memoryFileInfo(fullName, ref memory)
    {
        return memory
    }

    var attributes: WIN32_FILE_ATTRIBUTE_DATA

    let winPath = try Path.nativePath(fullName)
    #[Swag.Trusted("'Path.nativePath' ended the path with a zero")]
    {
        catch GetFileAttributesExW(winPath.buffer, GET_FILEEX_INFO_LEVELS.GetFileExInfoStandard, ref attributes) as e
        {
            try Errors.transformWinErrors(e, fullName)
            fail e
        }
    }

    with var result: #returntype
    {
        .fullName       = fullName
        .attributes     = FileAttributes.fromDWORD(attributes.dwFileAttributes)
        .size           = Math.make64(attributes.nFileSizeHigh, attributes.nFileSizeLow)
        .creationTime   = nativeDateTime(attributes.ftCreationTime)
        .lastAccessTime = nativeDateTime(attributes.ftLastAccessTime)
        .lastWriteTime  = nativeDateTime(attributes.ftLastWriteTime)
    }

    return result
}
