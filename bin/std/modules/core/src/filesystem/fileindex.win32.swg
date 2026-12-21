#global if WINDOWS
#global internal
#global namespace FileIndex

using Win32

// Volume access can be unavailable to an unelevated process. Never request elevation here.
func journalNative(root: string)->JournalStamp
{
    let absolute = catch Path.absolute(root) { return {} }
    if absolute.count < 3 or absolute[1] != ':' or not Path.isDirectorySeparator(absolute[2])
    {
        return {}
    }

    var volume = String.from("\\\\.\\")
    volume += absolute[until 2]
    let name = Utf16.toZeroTerminated(volume)
    let handle = catch CreateFileW(name.buffer, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                                    null, OPEN_EXISTING, 0, null) { return {} }
    defer CloseHandle(handle)

    var data: USN_JOURNAL_DATA_V0
    var returned: DWORD
    if not DeviceIoControl(handle, FSCTL_QUERY_USN_JOURNAL, null, 0, cast(LPVOID, ref data), #sizeof(data), ref returned, null) or
       returned < #sizeof(data) or not data.UsnJournalID
    {
        return {}
    }

    return {id: data.UsnJournalID, next: data.NextUsn}
}

// Reads a scalar from an already bounds-checked Windows USN record.
#[Swag.Inline]
private func usnValue!{T}(bytes: [..] const u8, offset: u64)->T
{
    var value: T
    Memory.copy(ref value, bytes.buffer + offset, #sizeof(T))
    return value
}

func volumeNamesNative(root: string, records: *Array!{VolumeName}, stamp: *JournalStamp)->bool
{
    let journal = journalNative(root)
    if not journal.id
    {
        return false
    }

    let absolute = catch Path.absolute(root) { return false }
    if absolute.count < 3 or absolute[1] != ':'
    {
        return false
    }
    var volume = String.from("\\\\.\\")
    volume += absolute[until 2]
    let name = Utf16.toZeroTerminated(volume)
    let handle = catch CreateFileW(name.buffer, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                                    null, OPEN_EXISTING, 0, null) { return false }
    defer CloseHandle(handle)

    var input = MFT_ENUM_DATA_V0{LowUsn: 0, HighUsn: Swag.S64.Max}
    var buffer: Array!{u8}
    buffer.resize(1024 * 1024)
    while not Swag.isCancelled()
    {
        var returned: DWORD
        if not DeviceIoControl(handle, FSCTL_ENUM_USN_DATA, cast(LPVOID, ref input), #sizeof(input),
                               buffer.buffer, cast(DWORD, buffer.count), ref returned, null)
        {
            if GetLastError() == ERROR_HANDLE_EOF
            {
                deref stamp = journal
                return true
            }
            return false
        }
        if returned < 8 or returned > buffer.count
        {
            return false
        }

        let next = usnValue!{u64}(buffer.toSlice(), 0)
        if next <= input.StartFileReferenceNumber
        {
            return false
        }
        input.StartFileReferenceNumber = next
        var offset = 8_u64
        while offset < returned
        {
            if returned - offset < 60
            {
                return false
            }
            let bytes = buffer.toSlice()
            let length = usnValue!{u32}(bytes, offset)
            let major = usnValue!{u16}(bytes, offset + 4)
            if length < 60 or length > returned - offset or major != 2
            {
                return false
            }
            let id = usnValue!{u64}(bytes, offset + 8)
            if not id or (id & 0x0000FFFFFFFFFFFF_u64) == 5
            {
                offset += length
                continue
            }
            let nameLength = usnValue!{u16}(bytes, offset + 56)
            let nameOffset = usnValue!{u16}(bytes, offset + 58)
            if nameOffset < 60 or nameOffset % 2 or nameLength % 2 or
               nameOffset > length or nameLength > length - nameOffset
            {
                return false
            }

            let text = Swag.makeSlice(cast([*] const u16, bytes.buffer + offset + nameOffset), nameLength / 2)
            let fileName = Utf8.fromUtf16(text)
            if not fileName.count or fileName == "." or fileName == ".." or
               Utf8.contains(fileName.toString(), "/") or Utf8.contains(fileName.toString(), "\\")
            {
                return false
            }
            records.add({id: id,
                         parent: usnValue!{u64}(bytes, offset + 16),
                         attributes: File.FileAttributes.fromDWORD(usnValue!{u32}(bytes, offset + 52)),
                         name: fileName})
            offset += length
        }
    }
    return false
}

// Enumerates volume-relative names of a hard-linked file.
func volumeLinksNative(path: string, names: *Array!{String})->bool
{
    let name = Utf16.toZeroTerminated(path)
    var buffer: Array!{u16}
    buffer.resize(32768)
    var length = cast(DWORD, buffer.count)
    let handle = catch FindFirstFileNameW(name.buffer, 0, ref length, buffer.buffer) { return false }
    defer discard catch FindClose(handle)
    names.clear()
    while true
    {
        var count: u64
        while count < buffer.count and buffer[count]
        {
            count += 1
        }
        if not count or count == buffer.count
        {
            return false
        }
        names.add(Utf8.fromUtf16(buffer.toSlice()[until count]))
        length = cast(DWORD, buffer.count)
        let more = catch FindNextFileNameW(handle, ref length, buffer.buffer) { return false }
        if not more
        {
            return true
        }
    }
}

func volumeModifiedNative(version: File.Version)->Time.DateTime
{
    let ticks = cast(u64, version.modified[0])
    let fileTime = FILETIME{dwLowDateTime: cast(u32, ticks), dwHighDateTime: cast(u32, ticks >> 32)}
    var systemTime: SYSTEMTIME
    var result: Time.DateTime
    catch FileTimeToSystemTime(ref fileTime, ref systemTime)
    {
        return result
    }
    result.setWallClock(Time.wallClockFields(systemTime))
    return result
}
