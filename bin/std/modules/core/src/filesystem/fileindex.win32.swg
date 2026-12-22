#global if WINDOWS
#global internal
#global namespace FileIndex

using Win32

private func readVolumePath(buffer: [..] const u16)->String
{
    var length: u64
    while length < buffer.count and buffer[length]
    {
        length += 1
    }

    return length < buffer.count ? Utf8.fromUtf16(buffer[until length]) : String{}
}

private func volumeMountPath(path: string)->String
{
    let absolute = catch Path.absolute(path) { return {} }
    let name     = Utf16.toZeroTerminated(absolute)
    var buffer: Array!{u16}
    buffer.resize(32768)
    if not GetVolumePathNameW(name.buffer, buffer.buffer, cast(DWORD, buffer.count)) or
       GetDriveTypeW(buffer.buffer) == DRIVE_REMOTE
    {
        return {}
    }

    return readVolumePath(buffer.toSlice())
}

private func volumeDevice(mount: string)->String
{
    if not mount.count
    {
        return {}
    }

    var device: [MAX_PATH] u16
    let name = Utf16.toZeroTerminated(mount)
    if not GetVolumeNameForVolumeMountPointW(name.buffer, device, MAX_PATH)
    {
        return {}
    }

    return readVolumePath(device)
}

func volumeLocationNative(path: string)->VolumeLocation
{
    let mount = volumeMountPath(path)
    let device = volumeDevice(mount)
    if device.isEmpty()
    {
        return {}
    }

    // Alternate mount points of the same volume share the preferred path and its cache.
    let name = Utf16.toZeroTerminated(device)
    var mounts: Array!{u16}
    mounts.resize(32768)
    var required: DWORD
    var preferred = mount
    catch
    {
        try GetVolumePathNamesForVolumeNameW(name.buffer, mounts.buffer, cast(DWORD, mounts.count), ref required)
        let first = readVolumePath(mounts.toSlice())
        if not first.isEmpty()
        {
            preferred = first
        }
    }
    let root = catch Path.absolute(preferred) { return {} }
    return {root: root, identity: device}
}

// Volume reads use existing access. Sandboxed runs never open a raw host volume.
private func openVolume(mount: string)->HANDLE
{
    if Env.isSandboxed()
    {
        return null
    }

    let device = volumeDevice(mount)
    if device.isEmpty()
    {
        return null
    }

    let name = Utf16.toZeroTerminated(device.toString()[until device.count - 1])
    return catch CreateFileW(name.buffer, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                            null, OPEN_EXISTING, 0, null) orelse null
}

private func readJournal(handle: HANDLE)->USN_JOURNAL_DATA_V0
{
    var data: USN_JOURNAL_DATA_V0
    var returned: DWORD
    if not DeviceIoControl(handle, FSCTL_QUERY_USN_JOURNAL, null, 0, cast(LPVOID, ref data), #sizeof(data), ref returned, null) or
       returned < #sizeof(data) or not data.UsnJournalID
    {
        return {}
    }

    return data
}

func journalNative(root: string)->JournalStamp
{
    if Env.isSandboxed()
    {
        return {}
    }

    let handle = openVolume(volumeMountPath(root))
    if not handle
    {
        return {}
    }

    defer CloseHandle(handle)
    let data = readJournal(handle)
    return {id: data.UsnJournalID, next: data.NextUsn}
}

private func journalContains(data: USN_JOURNAL_DATA_V0, stamp: JournalStamp)->bool
    => data.UsnJournalID == stamp.id and stamp.next >= Math.max(data.FirstUsn, data.LowestValidUsn) and stamp.next <= data.NextUsn

// Reads a scalar from an already bounds-checked Windows USN record.
#[Swag.Inline]
private func usnValue!{T}(bytes: [..] const u8, offset: u64)->T
{
    var value: T
    Memory.copy(ref value, bytes.buffer + offset, #sizeof(T))
    return value
}

func volumeNamesNative(root: string, records: *Array!{VolumeName}, stamp: *JournalStamp, checkpoint: maybe Checkpoint, progressPath: string)->bool
{
    if Env.isSandboxed() or not checkIndexWork(checkpoint)
    {
        return false
    }

    let mount = volumeMountPath(root)
    if mount.isEmpty()
    {
        return false
    }

    let absolute = catch Path.absolute(mount) { return false }
    if not Path.equals(root, absolute)
    {
        return false
    }

    let handle = openVolume(mount)
    if not handle
    {
        return false
    }

    defer CloseHandle(handle)
    let data = readJournal(handle)
    let journal = JournalStamp{data.UsnJournalID, data.NextUsn}
    if not journal.id
    {
        return false
    }

    var input = MFT_ENUM_DATA_V0{LowUsn: 0, HighUsn: Swag.S64.Max}
    var buffer: Array!{u8}
    buffer.resize(checkpoint or progressPath.count ? 128 * 1024 : 1024 * 1024)
    deref stamp = journal
    var progress: VolumeProgress
    if progressPath.count
    {
        catch progress.open(progressPath, journal, Math.max(data.FirstUsn, data.LowestValidUsn))
        {
            progress.stream.close()
        }
        if progress.stream.isOpen() and not restoreVolumeProgress(ref progress, buffer.toSlice(), records, ref input, checkpoint)
        {
            if not checkIndexWork(checkpoint)
            {
                return false
            }
            records.clear()
            input.StartFileReferenceNumber = 0
            catch progress.reset(journal) { progress.stream.close() }
        }
        if progress.stream.isOpen()
        {
            deref stamp = progress.stamp
        }
    }

    while checkIndexWork(checkpoint)
    {
        var returned: DWORD
        if not DeviceIoControl(handle, FSCTL_ENUM_USN_DATA, cast(LPVOID, ref input), #sizeof(input),
                               buffer.buffer, cast(DWORD, buffer.count), ref returned, null)
        {
            if GetLastError() != ERROR_HANDLE_EOF
            {
                return false
            }

            var changes: VolumeChanges
            if not readNameChanges(handle, stamp, ref changes, buffer.toSlice(), checkpoint)
            {
                return false
            }
            return changes.apply(records, checkpoint)
        }
        if returned < 8 or returned > buffer.count or
           not appendVolumeBatch(buffer.toSlice()[until returned], records, ref input)
        {
            return false
        }
        if progress.stream.isOpen()
        {
            catch progress.append(buffer.toSlice()[until returned]) { progress.stream.close() }
        }
    }
    return false
}

private const UsnFileCreate = 0x00000100_u32
private const UsnFileDelete = 0x00000200_u32
private const UsnRenameOld = 0x00001000_u32
private const UsnRenameNew = 0x00002000_u32
private const UsnHardLinkChange = 0x00010000_u32
private const UsnReparseChange = 0x00100000_u32
private const UsnNameReasons = UsnFileCreate | UsnFileDelete | UsnRenameNew | UsnReparseChange
private const UsnNamespaceReasons = UsnNameReasons | UsnRenameOld | UsnHardLinkChange

func directoryReferenceNative(path: string)->u64
{
    if Env.isSandboxed()
    {
        return 0
    }

    let handle = catch File.openMetadataHandleNative(path) { return 0 }
    defer CloseHandle(handle)
    var identity: FILE_ID_INFO
    catch GetFileInformationByHandleEx(handle, .FileIdInfo, cast(LPVOID, ref identity), #sizeof(identity))
    {
        return 0
    }
    var reference: u64
    Memory.copy(ref reference, identity.FileId.Identifier.buffer, #sizeof(reference))
    return reference
}

func journalChangesNative(root: string, stamp: *JournalStamp, changes: *Array!{JournalChange})->JournalRead
{
    if not stamp.id
    {
        return .Unavailable
    }
    let handle = openVolume(volumeMountPath(root))
    if not handle
    {
        return .Unavailable
    }
    defer CloseHandle(handle)

    let fence = readJournal(handle)
    if not fence.UsnJournalID
    {
        return .Unavailable
    }
    if not journalContains(fence, deref stamp)
    {
        return .Gap
    }
    if stamp.next == fence.NextUsn
    {
        changes.clear()
        return .CaughtUp
    }

    var input = READ_USN_JOURNAL_DATA_V0{StartUsn: stamp.next, ReasonMask: Swag.U32.Max, UsnJournalID: stamp.id}
    var buffer: Array!{u8}
    buffer.resize(128 * 1024)
    let bytes = readJournalPacket(handle, ref input, buffer.toSlice())
    var pending: Array!{JournalChange}
    if not bytes.count or not appendJournalChanges(bytes, ref pending)
    {
        return .Gap
    }

    deref changes = #move pending
    stamp.next = input.StartUsn
    return stamp.next < fence.NextUsn ? .More : .CaughtUp
}

func volumeChangesNative(root: string, stamp: *JournalStamp, changes: *VolumeChanges, checkpoint: maybe Checkpoint)->bool
{
    if not stamp.id or not checkIndexWork(checkpoint)
    {
        return false
    }

    let handle = openVolume(volumeMountPath(root))
    if not handle
    {
        return false
    }

    defer CloseHandle(handle)
    var buffer: Array!{u8}
    buffer.resize(128 * 1024)
    return readNameChanges(handle, stamp, changes, buffer.toSlice(), checkpoint)
}

private func readNameChanges(handle: HANDLE, stamp: *JournalStamp, changes: *VolumeChanges, buffer: [..] u8,
                             checkpoint: maybe Checkpoint)->bool
{
    let fence = readJournal(handle)
    if not journalContains(fence, deref stamp)
    {
        return false
    }

    var input = READ_USN_JOURNAL_DATA_V0{StartUsn: stamp.next, ReasonMask: UsnNameReasons, UsnJournalID: stamp.id}
    while input.StartUsn < fence.NextUsn
    {
        if not checkIndexWork(checkpoint)
        {
            return false
        }
        let bytes = readJournalPacket(handle, ref input, buffer)
        if not bytes.count or not appendNameChanges(bytes, changes)
        {
            return false
        }
    }
    stamp.next = input.StartUsn
    return true
}

private func readJournalPacket(handle: HANDLE, input: *READ_USN_JOURNAL_DATA_V0, buffer: [..] u8)->[..] const u8
{
    var returned: DWORD
    if not DeviceIoControl(handle, FSCTL_READ_USN_JOURNAL, cast(LPVOID, input), #sizeof(READ_USN_JOURNAL_DATA_V0),
                           buffer.buffer, cast(DWORD, buffer.count), ref returned, null) or
       returned < 8 or returned > buffer.count
    {
        return buffer[until 0]
    }

    let bytes = buffer[until returned]
    let next  = usnValue!{s64}(bytes, 0)
    if next <= input.StartUsn
    {
        return buffer[until 0]
    }
    input.StartUsn = next
    return bytes
}

func appendJournalChanges(bytes: [..] const u8, changes: *Array!{JournalChange})->bool
{
    if bytes.count < 8
    {
        return false
    }

    var offset = 8_u64
    while offset < bytes.count
    {
        let length = volumeRecordLength(bytes, offset)
        if not length
        {
            return false
        }

        let id = usnValue!{u64}(bytes, offset + 8)
        if (id & 0x0000FFFFFFFFFFFF_u64) >= 16
        {
            var name: VolumeName
            if not readVolumeName(bytes[offset until offset + length], ref name)
            {
                return false
            }
            let reason = usnValue!{u32}(bytes, offset + 40)
            changes.add({identity: id, parentIdentity: name.parent, name: #move name.name, attributes: name.attributes,
                         namespaceChanged: (reason & UsnNamespaceReasons) != 0, linksChanged: (reason & UsnHardLinkChange) != 0})
        }
        offset += length
    }
    return true
}

func appendNameChanges(bytes: [..] const u8, changes: *VolumeChanges)->bool
{
    if bytes.count < 8
    {
        return false
    }

    var offset = 8_u64
    while offset < bytes.count
    {
        let length = volumeRecordLength(bytes, offset)
        if not length
        {
            return false
        }

        let id = usnValue!{u64}(bytes, offset + 8)
        let reason = usnValue!{u32}(bytes, offset + 40)
        if id and (id & 0x0000FFFFFFFFFFFF_u64) >= 16
        {
            if reason & UsnFileDelete
            {
                changes.remove(id)
            }
            else if reason & UsnNameReasons
            {
                var name: VolumeName
                if not readVolumeName(bytes[offset until offset + length], ref name)
                {
                    return false
                }
                changes.set(#move name)
            }
        }
        offset += length
    }
    return true
}

private func restoreVolumeProgress(progress: *VolumeProgress, buffer: [..] u8, records: *Array!{VolumeName},
                                   cursor: *MFT_ENUM_DATA_V0, checkpoint: maybe Checkpoint)->bool
{
    while checkIndexWork(checkpoint)
    {
        let count = catch progress.read(buffer) { return false }
        if not count
        {
            return true
        }
        if not appendVolumeBatch(buffer[until count], records, cursor)
        {
            return false
        }
    }
    return false
}

private func appendVolumeBatch(bytes: [..] const u8, records: *Array!{VolumeName}, cursor: *MFT_ENUM_DATA_V0)->bool
{
    let next = usnValue!{u64}(bytes, 0)
    if next <= cursor.StartFileReferenceNumber
    {
        return false
    }
    cursor.StartFileReferenceNumber = next
    var offset = 8_u64
    while offset < bytes.count
    {
        let length = volumeRecordLength(bytes, offset)
        if not length
        {
            return false
        }
        let id = usnValue!{u64}(bytes, offset + 8)
        if not id or (id & 0x0000FFFFFFFFFFFF_u64) == 5
        {
            offset += length
            continue
        }
        var name: VolumeName
        if not readVolumeName(bytes[offset until offset + length], ref name)
        {
            return false
        }
        records.add(#move name)
        offset += length
    }
    return true
}

private func volumeRecordLength(bytes: [..] const u8, offset: u64)->u32
{
    if bytes.count - offset < 60
    {
        return 0
    }
    let length = usnValue!{u32}(bytes, offset)
    let major = usnValue!{u16}(bytes, offset + 4)
    return length >= 60 and length <= bytes.count - offset and major == 2 ? length : 0
}

private func readVolumeName(bytes: [..] const u8, name: *VolumeName)->bool
{
    let nameLength = usnValue!{u16}(bytes, 56)
    let nameOffset = usnValue!{u16}(bytes, 58)
    if nameOffset < 60 or nameOffset % 2 or nameLength % 2 or
       nameOffset > bytes.count or nameLength > bytes.count - nameOffset
    {
        return false
    }

    let text = Swag.makeSlice(cast([*] const u16, bytes.buffer + nameOffset), nameLength / 2)
    let fileName = Utf8.fromUtf16(text)
    if not fileName.count or fileName == "." or fileName == ".." or
       Utf8.contains(fileName.toString(), "/") or Utf8.contains(fileName.toString(), "\\") or
       Utf8.contains(fileName.toString(), "\0")
    {
        return false
    }

    deref name = {id: usnValue!{u64}(bytes, 8),
                  parent: usnValue!{u64}(bytes, 16),
                  attributes: File.FileAttributes.fromDWORD(usnValue!{u32}(bytes, 52)),
                  name: fileName}
    return true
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
