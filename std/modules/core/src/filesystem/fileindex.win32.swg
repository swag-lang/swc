#global if WINDOWS
#global internal
#global namespace FileIndex
#global #[Swag.StrictSafety]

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

// Reads the mount point that `path` is on into `buffer`, with a zero after it. Returns false for one that the system does not know, or that is remote.
private func readMountPoint(path: *const Array!{u16}, buffer: [..] u16)->bool
{
    #[Swag.Trusted("The path ends with a zero, and the system writes no more than the count of the slice, with a zero after the text")]
    {
        return GetVolumePathNameW(path.buffer, buffer.buffer, cast(DWORD, buffer.count)) != 0 and
               GetDriveTypeW(buffer.buffer) != DRIVE_REMOTE
    }
}

private func volumeMountPath(path: string)->String
{
    let absolute = catch Path.absolute(path) { return {} }
    let name     = Utf16.toZeroTerminated(absolute)
    var buffer: Array!{u16}
    buffer.resize(32768)
    if not readMountPoint(ref name, buffer.toSlice())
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
    #[Swag.Trusted("The path ends with a zero, and the system writes no more than the count of the array")]
    {
        if not GetVolumeNameForVolumeMountPointW(name.buffer, device, MAX_PATH)
        {
            return {}
        }
    }

    return readVolumePath(device)
}

func volumeLocationNative(path: string)->VolumeLocation
{
    let mount  = volumeMountPath(path)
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
        #[Swag.Trusted("'Utf16.toZeroTerminated' ended the name with a zero, and the array has this count of units")]
        {
            try GetVolumePathNamesForVolumeNameW(name.buffer, mounts.buffer, cast(DWORD, mounts.count), ref required)
        }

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
private func openVolume(mount: string, access: DWORD = cast(DWORD, GENERIC_READ), denied: maybe *bool = null)->HANDLE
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
    catch
    {
        #[Swag.Trusted("'Utf16.toZeroTerminated' ended the name with a zero")]
        {
            return try CreateFileW(name.buffer,
                                   access,
                                   FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                                   null,
                                   OPEN_EXISTING,
                                   0,
                                   null)
        }
    } as err
    {
        if denied
        {
            if err is Swag.SystemError as native
            {
                deref denied = native.errorID == ERROR_ACCESS_DENIED and isNtfs(mount)
            }
        }
    }

    return null
}

private func isNtfs(mount: string)->bool
{
    let name = Utf16.toZeroTerminated(mount)
    var fs: [32] u16
    #[Swag.Trusted("The path ends with a zero, and the system writes no more than the count of the array")]
    {
        if not GetVolumeInformationW(name.buffer, null, 0, null, null, null, fs, 32)
        {
            return false
        }
    }

    return readVolumePath(fs) == "NTFS"
}

private func openJournalVolume(mount: string, unnamed: *bool)->HANDLE
{
    if not deref unnamed
    {
        let handle = openVolume(mount)
        if handle
        {
            return handle
        }

        deref unnamed = true
    }

    return openVolume(mount, access: FILE_TRAVERSE)
}

// Sends `operation` with `input` to the volume `handle`, and gets the count of bytes that the system wrote in `output`.
private func controlVolume!{T}(handle: HANDLE, operation: DWORD, input: *T, output: [..] u8, returned: *DWORD)->bool
{
    #[Swag.Trusted("The system reads one structure, and writes no more than the count of the slice")]
    {
        return DeviceIoControl(handle, operation, cast(LPVOID, input), #sizeof(T), output.buffer, cast(DWORD, output.count), returned, null) != 0
    }
}

// Reads one kind of information about what `handle` has open into `result`.
private func readEntryInformation!{T}(handle: HANDLE, kind: FILE_INFO_BY_HANDLE_CLASS, result: *T) fail
{
    #[Swag.Trusted("The system writes no more than the structure, whose type each caller gives with its kind")]
    {
        try GetFileInformationByHandleEx(handle, kind, cast(LPVOID, result), #sizeof(T))
    }
}

private func readJournal(handle: HANDLE)->USN_JOURNAL_DATA_V0
{
    var data:     USN_JOURNAL_DATA_V0
    var returned: DWORD
    var isRead:   bool
    #[Swag.Trusted("The system writes no more than the structure")]
    {
        isRead = DeviceIoControl(handle, FSCTL_QUERY_USN_JOURNAL, null, 0, cast(LPVOID, ref data), #sizeof(data), ref returned, null) != 0
    }

    if not isRead or
       returned < #sizeof(data) or
       not data.UsnJournalID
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

    var unnamed: bool
    let handle = openJournalVolume(volumeMountPath(root), ref unnamed)
    if not handle
    {
        return {}
    }

    defer WinApi.closeHandle(handle)
    let data = readJournal(handle)
    return {id: data.UsnJournalID, next: data.NextUsn, unnamed: unnamed}
}

private func journalContains(data: USN_JOURNAL_DATA_V0, stamp: JournalStamp)->bool
    => data.UsnJournalID == stamp.id and
       stamp.next >= Math.max(data.FirstUsn, data.LowestValidUsn) and
       stamp.next <= data.NextUsn

// Reads a scalar from an already bounds-checked Windows USN record.
#[Swag.Inline]
private func usnValue!{T}(bytes: [..] const u8, offset: u64)->T => Slice.loadAt!{T}(bytes, offset)

func volumeNamesNative(root: string, records: *Array!{VolumeName}, stamp: *JournalStamp, checkpoint: maybe Checkpoint, progressPath: string, denied: maybe *bool)->bool
    where ends records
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

    let handle = openVolume(mount, denied: denied)
    if not handle
    {
        return false
    }

    defer WinApi.closeHandle(handle)
    let data    = readJournal(handle)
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
        if not controlVolume(handle, FSCTL_ENUM_USN_DATA, ref input, buffer.toSlice(), ref returned)
        {
            let error = WinApi.lastError()
            if error != ERROR_HANDLE_EOF
            {
                if denied and error == ERROR_ACCESS_DENIED
                {
                    deref denied = isNtfs(mount)
                }

                return false
            }

            var changes: VolumeChanges
            if not readNameChanges(handle, stamp, ref changes, buffer.toSlice(), checkpoint)
            {
                return false
            }

            return changes.apply(records, checkpoint)
        }

        if returned < 8 or
           returned > buffer.count or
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

private const UsnFileCreate       = 0x00000100_u32
private const UsnFileDelete       = 0x00000200_u32
private const UsnRenameOld        = 0x00001000_u32
private const UsnRenameNew        = 0x00002000_u32
private const UsnHardLinkChange   = 0x00010000_u32
private const UsnReparseChange    = 0x00100000_u32
private const UsnNameReasons      = UsnFileCreate | UsnFileDelete | UsnRenameNew | UsnReparseChange
private const UsnNamespaceReasons = UsnNameReasons | UsnRenameOld | UsnHardLinkChange

func directoryReferenceNative(path: string)->u64
{
    let handle = catch File.openMetadataHandleNative(path) { return 0 }
    defer WinApi.closeHandle(handle)
    var identity: FILE_ID_INFO
    catch readEntryInformation(handle, .FileIdInfo, ref identity)
    {
        return 0
    }

    return Slice.loadAt!{u64}(identity.FileId.Identifier)
}

// Opens the entry `id` of `volume` for its state only.
private func openEntryById(volume: HANDLE, id: *FILE_ID_DESCRIPTOR)->HANDLE fail
    where result from nothing
{
    #[Swag.Trusted("The system reads one descriptor")]
    {
        return try OpenFileById(volume,
                                id,
                                FILE_READ_ATTRIBUTES,
                                FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                                null,
                                FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT)
    }
}

// Reads the path of `file` without its volume into `buffer`, and returns its length, or a size that `buffer` does not have.
private func readEntryPath(file: HANDLE, buffer: [..] u16)->u32
{
    #[Swag.Trusted("The system writes no more than the count of the slice")]
    {
        return GetFinalPathNameByHandleW(file, buffer.buffer, cast(u32, buffer.count), VOLUME_NAME_NONE)
    }
}

func journalPathNative(root: string, reference: u64)->String
{
    if not reference or Env.isSandboxed()
    {
        return {}
    }

    let mount  = volumeMountPath(root)
    let volume = openVolume(mount, access: FILE_TRAVERSE)
    if not volume
    {
        return {}
    }

    defer WinApi.closeHandle(volume)
    var id = FILE_ID_DESCRIPTOR{dwSize: cast(DWORD, #sizeof(FILE_ID_DESCRIPTOR)), Type: .FileIdType}
    id.FileId = cast #bit (s64, reference)
    let file = catch openEntryById(volume, ref id) { return {} }

    defer WinApi.closeHandle(file)
    var status: FILE_STANDARD_INFO
    catch readEntryInformation(file, .FileStandardInfo, ref status)
    {
        return {}
    }

    if status.DeletePending or not status.NumberOfLinks
    {
        return {}
    }

    var buffer: Array!{u16}
    buffer.resize(512)
    var count = readEntryPath(file, buffer.toSlice())
    if count >= buffer.count and count <= 32768
    {
        buffer.resize(count + 1)
        count = readEntryPath(file, buffer.toSlice())
    }

    if not count or count >= buffer.count or (buffer[0] != 92 and buffer[0] != 47)
    {
        return {}
    }

    let path = catch Path.absolute(Path.combine(mount, Utf8.fromUtf16(buffer.toSlice()[1 until count]))) orelse String{}
    if path.isEmpty()
    {
        return {}
    }

    let nativePath = Utf16.toZeroTerminated(path)
    #[Swag.Trusted("'Utf16.toZeroTerminated' ended the name with a zero")]
    {
        discard catch GetFileAttributesW(nativePath.buffer) { return {} }
    }

    return path
}

func journalChangesNative(root: string, stamp: *JournalStamp, changes: *Array!{JournalChange})->JournalRead
    where ends changes
{
    if not stamp.id
    {
        return .Unavailable
    }

    var unnamed = stamp.unnamed
    let handle  = openJournalVolume(volumeMountPath(root), ref unnamed)
    if not handle
    {
        return .Unavailable
    }

    defer WinApi.closeHandle(handle)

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
        stamp.unnamed = unnamed
        return .CaughtUp
    }

    var input = READ_USN_JOURNAL_DATA_V0{StartUsn: stamp.next, ReasonMask: Swag.U32.Max, UsnJournalID: stamp.id}
    var buffer: Array!{u8}
    buffer.resize(128 * 1024)
    let operation = unnamed ? FSCTL_READ_UNPRIVILEGED_USN_JOURNAL : FSCTL_READ_USN_JOURNAL
    let bytes     = readJournalPacket(handle, ref input, buffer.toSlice(), operation)
    var pending: Array!{JournalChange}
    if not bytes.count or not appendJournalChanges(bytes, ref pending, unnamed)
    {
        return .Gap
    }

    deref changes = #move pending
    stamp.next    = input.StartUsn
    stamp.unnamed = unnamed
    return stamp.next < fence.NextUsn ? .More : .CaughtUp
}

func volumeChangesNative(root: string, stamp: *JournalStamp, changes: *VolumeChanges, checkpoint: maybe Checkpoint)->bool
    where ends changes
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

    defer WinApi.closeHandle(handle)
    var buffer: Array!{u8}
    buffer.resize(128 * 1024)
    return readNameChanges(handle, stamp, changes, buffer.toSlice(), checkpoint)
}

private func readNameChanges(handle: HANDLE, stamp: *JournalStamp, changes: *VolumeChanges, buffer: [..] u8, checkpoint: maybe Checkpoint)->bool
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

private func readJournalPacket(handle: HANDLE, input: *READ_USN_JOURNAL_DATA_V0, buffer: [..] u8, operation = FSCTL_READ_USN_JOURNAL)->[..] const u8
{
    var returned: DWORD
    if not controlVolume(handle, operation, input, buffer, ref returned) or
       returned < 8 or
       returned > buffer.count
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

func appendJournalChanges(bytes: [..] const u8, changes: *Array!{JournalChange}, allowUnnamed = false)->bool
    where ends changes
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
            let record = bytes[offset until offset + length]
            var name: String
            if not allowUnnamed or usnValue!{u16}(record, 56)
            {
                var named: VolumeName
                if not readVolumeName(record, ref named)
                {
                    return false
                }

                name = #move named.name
            }

            let reason = usnValue!{u32}(record, 40)
            changes.add({identity: id, parentIdentity: usnValue!{u64}(record, 16), name: #move name,
                         attributes: File.FileAttributes.fromDWORD(usnValue!{u32}(record, 52)),
                         namespaceChanged: (reason & UsnNamespaceReasons) != 0, linksChanged: (reason & UsnHardLinkChange) != 0,
                         previousName: (reason & (UsnFileDelete | UsnRenameOld)) != 0})
        }

        offset += length
    }

    return true
}

func appendNameChanges(bytes: [..] const u8, changes: *VolumeChanges)->bool
    where ends changes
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

        let id     = usnValue!{u64}(bytes, offset + 8)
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

private func restoreVolumeProgress(progress: *VolumeProgress, buffer: [..] u8, records: *Array!{VolumeName}, cursor: *MFT_ENUM_DATA_V0, checkpoint: maybe Checkpoint)->bool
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
    let major  = usnValue!{u16}(bytes, offset + 4)
    return length >= 60 and length <= bytes.count - offset and major == 2 ? length : 0
}

// Returns the units of a UTF-16 text that `bytes` has.
private func utf16Units(bytes: [..] const u8)->[..] const u16
{
    #[Swag.Trusted("The slice has all the bytes, and the system aligns the names of its records")]
    {
        return Swag.makeSlice(cast([*] const u16, bytes.buffer), bytes.count / 2)
    }
}

private func readVolumeName(bytes: [..] const u8, name: *VolumeName)->bool
{
    let nameLength = usnValue!{u16}(bytes, 56)
    let nameOffset = usnValue!{u16}(bytes, 58)
    if nameOffset < 60 or
       nameOffset % 2 or
       nameLength % 2 or
       nameOffset > bytes.count or
       nameLength > bytes.count - nameOffset
    {
        return false
    }

    let fileName = Utf8.fromUtf16(utf16Units(bytes[nameOffset until nameOffset + nameLength]))
    if not fileName.count or
       fileName == "." or
       fileName == ".." or
       Utf8.contains(fileName.toString(), "/") or
       Utf8.contains(fileName.toString(), "\\") or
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

// Closes the list of names `handle`.
private func closeNames(handle: HANDLE)
{
    #[Swag.Trusted("The only caller gives the search that 'FindFirstFileNameW' opened, and closes it once")]
    {
        discard catch FindClose(handle)
    }
}

// Reads the next name of the list `handle` into `buffer`. Returns false after the last one.
private func readNextName(handle: HANDLE, buffer: [..] u16)->bool fail
{
    var length = cast(DWORD, buffer.count)
    #[Swag.Trusted("The only caller gives its open search, and the system writes no more than the count of the slice")]
    {
        return try FindNextFileNameW(handle, ref length, buffer.buffer) != 0
    }
}

// Enumerates volume-relative names of a hard-linked file.
func volumeLinksNative(path: string, names: *Array!{String})->bool
    where ends names
{
    let name = Utf16.toZeroTerminated(path)
    var buffer: Array!{u16}
    buffer.resize(32768)
    var length = cast(DWORD, buffer.count)
    var handle: HANDLE
    #[Swag.Trusted("'Utf16.toZeroTerminated' ended the name with a zero, and the array has this count of units")]
    {
        handle = catch FindFirstFileNameW(name.buffer, 0, ref length, buffer.buffer) { return false }
    }

    defer closeNames(handle)
    names.clear()
    for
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
        let more = catch readNextName(handle, buffer.toSlice()) { return false }
        if not more
        {
            return true
        }
    }
}

func volumeModifiedNative(version: File.Version)->Time.DateTime
{
    let ticks    = cast(u64, version.modified[0])
    let fileTime = FILETIME{dwLowDateTime: cast #wrap (u32, ticks), dwHighDateTime: cast(u32, ticks >> 32)}
    return File.nativeDateTime(fileTime)
}
