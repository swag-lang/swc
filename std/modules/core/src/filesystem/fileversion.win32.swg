#global if WINDOWS
#global internal
#global namespace File

using Win32

func openMetadataHandleNative(fileName: string)->FileHandle fail
{
    let name   = Utf16.toZeroTerminated(fileName)
    let handle = catch CreateFileW(name.buffer, FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, null, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, null) as error
    {
        try Errors.transformWinErrors(error, fileName)
        fail error
    }

    return handle
}

func versionNative(fileName: string)->Version fail
{
    let handle = try openMetadataHandleNative(fileName)
    defer CloseHandle(handle)
    return try versionHandleNative(handle)
}

func regularFileBasicNative(handle: FileHandle)->FILE_BASIC_INFO fail
{
    var basic: #returntype
    try GetFileInformationByHandleEx(handle, .FileBasicInfo, cast(LPVOID, ref basic), #sizeof(basic))
    if basic.FileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_DEVICE)
    {
        fail Errors.BadParameterError{}
    }

    return basic
}

func versionHandleNative(handle: FileHandle)->Version fail
{
    let basic = try regularFileBasicNative(handle)
    var standard: FILE_STANDARD_INFO
    var identity: FILE_ID_INFO
    try GetFileInformationByHandleEx(handle, .FileStandardInfo, cast(LPVOID, ref standard), #sizeof(standard))
    try GetFileInformationByHandleEx(handle, .FileIdInfo, cast(LPVOID, ref identity), #sizeof(identity))

    with var result: #returntype
    {
        .sizeBytes       = cast(u64, standard.EndOfFile)
        .allocationKnown = standard.AllocationSize >= 0
        .allocated       = .allocationKnown ? cast(u64, standard.AllocationSize) : 0
        .linkCount       = standard.NumberOfLinks
        .host            = .Windows
        .volume          = identity.VolumeSerialNumber
        .modified        = [basic.LastWriteTime, 0]
        .changed         = [basic.ChangeTime, 0]
        Memory.copy(.id.buffer, identity.FileId.Identifier.buffer, #sizeof(FILE_ID_128))
    }

    return result
}
