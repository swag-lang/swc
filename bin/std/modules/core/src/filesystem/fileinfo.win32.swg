#global if WINDOWS
#global public
#global namespace File

using Win32

// Returns metadata for a file or directory.
func info(fullName: string)->FileInfo fail
{
    var memory: FileInfo
    if memoryFileInfo(fullName, ref memory)
    {
        return memory
    }

    var attributes: WIN32_FILE_ATTRIBUTE_DATA

    let winPath = Utf16.toZeroTerminated(fullName)
    catch GetFileAttributesExW(winPath.buffer, GET_FILEEX_INFO_LEVELS.GetFileExInfoStandard, ref attributes) as e
    {
        try Errors.transformWinErrors(e, fullName)
        fail e
    }

    with var result: #returntype
    {
        .fullName   = fullName
        .attributes = FileAttributes.fromDWORD(attributes.dwFileAttributes)
        .size       = Math.make64(attributes.nFileSizeHigh, attributes.nFileSizeLow)
    }

    var fileTime: SYSTEMTIME
    catch FileTimeToSystemTime(ref attributes.ftCreationTime, ref fileTime)
    result.creationTime.setWallClock(Time.wallClockFields(fileTime))

    catch FileTimeToSystemTime(ref attributes.ftLastAccessTime, ref fileTime)
    result.lastAccessTime.setWallClock(Time.wallClockFields(fileTime))

    catch FileTimeToSystemTime(ref attributes.ftLastWriteTime, ref fileTime)
    result.lastWriteTime.setWallClock(Time.wallClockFields(fileTime))

    return result
}
