#global if #os == Swag.TargetOs.Windows
#global private
#global #[Swag.StrictSafety]

using Swag

// Both legacy file APIs can return 0xffffffff on success. A sparse temporary file proves
// the size case without allocating four gigabytes of disk space or writing a large payload.
#[Swag.Trusted("The arrays end each name with a zero and have the counts that the calls get, and the file is closed once")]
#test
{
    var directory: [1024] u8
    var fileName:  [1024] u8
    let length = expect GetTempPathA(cast(u32, directory.count), directory.buffer)
    Swag.require(length > 0 and length < directory.count)
    Swag.require(GetTempFileNameA(directory.buffer, "swc".buffer, 0, fileName.buffer) != 0)
    defer catch DeleteFileA(fileName.buffer)

    let file = expect CreateFileA(fileName.buffer, GENERIC_READ | GENERIC_WRITE, 0, null, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, null)
    defer CloseHandle(file)
    var returned: DWORD
    Swag.require(DeviceIoControl(file, FSCTL_SET_SPARSE, null, 0, null, 0, ref returned, null) != 0)

    var high = 0_s32
    let low  = expect SetFilePointer(file, -1, ref high, FILE_BEGIN)
    Swag.require(low == INVALID_SET_FILE_POINTER and high == 0)
    expect SetEndOfFile(file)
    var sizeHigh: DWORD
    let sizeLow = expect GetFileSize(file, ref sizeHigh)
    Swag.require(sizeLow == INVALID_FILE_SIZE and sizeHigh == 0)

    var seekErrorOutcome: Swag.Error
    discard catch SetFilePointer(INVALID_HANDLE_VALUE, 0, ref high, FILE_BEGIN) into seekErrorOutcome
    let seekError = seekErrorOutcome.value()
    Swag.require((seekError is SystemError))
    var sizeErrorOutcome: Swag.Error
    discard catch GetFileSize(INVALID_HANDLE_VALUE, ref sizeHigh) into sizeErrorOutcome
    let sizeError = sizeErrorOutcome.value()
    Swag.require((sizeError is SystemError))
}
