#global if WINDOWS
#global internal
#global namespace File

using Win32

func versionNative(fileName: string)->Version fail
{
    let name   = Utf16.toZeroTerminated(fileName)
    let handle = catch CreateFileW(name.buffer, FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, null, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, null) as error
    {
        try Errors.transformWinErrors(error, fileName)
        fail error
    }

    defer CloseHandle(handle)

    var basic: FILE_BASIC_INFO
    try GetFileInformationByHandleEx(handle, .FileBasicInfo, cast(LPVOID, ref basic), #sizeof(basic))
    if basic.FileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_DEVICE)
    {
        fail Errors.BadParameterError{}
    }

    var standard: FILE_STANDARD_INFO
    var identity: FILE_ID_INFO
    try GetFileInformationByHandleEx(handle, .FileStandardInfo, cast(LPVOID, ref standard), #sizeof(standard))
    try GetFileInformationByHandleEx(handle, .FileIdInfo, cast(LPVOID, ref identity), #sizeof(identity))

    with var result: #returntype
    {
        .sizeBytes = cast(u64, standard.EndOfFile)
        .host      = .Windows
        .volume    = identity.VolumeSerialNumber
        .modified  = [basic.LastWriteTime, 0]
        .changed   = [basic.ChangeTime, 0]
        Memory.copy(.id.buffer, identity.FileId.Identifier.buffer, #sizeof(FILE_ID_128))
    }

    return result
}
