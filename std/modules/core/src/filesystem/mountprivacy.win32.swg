#global if WINDOWS
#global public
#global namespace File
#global #[Swag.StrictSafety]

using Win32

// Reads the path of what `handle` has open without any link, and returns its length, or a size that `buffer` does not have.
private func finalPath(handle: HANDLE, buffer: [..] u16)->u32
{
    #[Swag.Trusted("The system writes no more than the count of the slice")]
    {
        return GetFinalPathNameByHandleW(handle, buffer.buffer, cast(u32, buffer.count), 0)
    }
}

// Opens the entry `name` for its path only.
#[Swag.Trusted("'Utf16.toZeroTerminated' ended the name with a zero, and the system reads nothing else")]
private func openEntry(name: string)->HANDLE fail
    where result from nothing
{
    let name16 = Utf16.toZeroTerminated(name)
    return try CreateFileW(name16.buffer, FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, null, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, null)
}

// Maps the publication of the mapping `handle`.
private func mapPublication(handle: HANDLE, access: DWORD)->*MountPrivacyData fail
    where result from nothing
{
    #[Swag.Trusted("The system gives new pages of the size of the publication, that only 'unmapPublication' releases")]
    {
        return assume cast(*MountPrivacyData, try MapViewOfFile(handle, access, 0, 0, #sizeof(MountPrivacyData)))
    }
}

// Releases the pages that `mapPublication` gave.
private func unmapPublication(data: maybe *MountPrivacyData)
    where never locks
{
    #[Swag.Trusted("'mapPublication' gave these pages, and nobody uses them after this call")]
    {
        discard catch UnmapViewOfFile(data)
    }
}

// Makes the mapping `name` of the size of a publication, or opens it.
private func createPublication(name: string)->HANDLE fail
    where result from nothing
{
    let name16 = Utf16.toZeroTerminated(name)
    #[Swag.Trusted("The mapping has no file, and its name ends with a zero")]
    {
        return try CreateFileMappingW(INVALID_HANDLE_VALUE, null, PAGE_READWRITE, 0, #sizeof(MountPrivacyData), name16.buffer)
    }
}

// Opens the mapping `name` to read it.
#[Swag.Trusted("'Utf16.toZeroTerminated' ended the name with a zero")]
private func openPublication(name: string)->HANDLE fail
    where result from nothing
{
    let name16 = Utf16.toZeroTerminated(name)
    return try OpenFileMappingW(FILE_MAP_READ, FALSE, name16.buffer)
}

// Reads the name of the connection behind the drive `drive`, without asking its server. The result
// is empty when Windows cannot tell it.
#[Swag.Trusted("'Utf16.toZeroTerminated' ended the drive with a zero, and the system writes no more than the count given")]
private func connectionName(drive: string)->String
{
    let drive16 = Utf16.toZeroTerminated(drive)
    var buffer: [1024] u16
    var length: DWORD = cast(u32, buffer.count)
    let status = WNetGetConnectionW(drive16.buffer, buffer[until buffer.count].buffer, ref length)

    // A remembered connection that is down still has its name.
    if status != 0 and status != ERROR_CONNECTION_UNAVAIL
    {
        return {}
    }

    var count: u64
    while count < buffer.count and buffer[count]
    {
        count += 1
    }

    return Utf8.fromUtf16(buffer[until count])
}

// Reports whether `path` is on a share that no Swag Vault serves. Nothing here reaches the server:
// a share that does not answer holds whoever opens it for the whole network time-out, and a
// publication stands on a Vault or a local volume, never on another server. A drive whose server
// cannot be told is not taken for one.
internal func mountPrivacyOrdinaryShareNative(path: string)->bool
{
    var share = String.from(path)
    share.replace('/', "\\")
    if share.count >= 2 and share[1] == ':'
    {
        if not Directory.isRemote(share[until 2])
        {
            return false
        }

        share = connectionName(share[until 2])
    }

    let name = share.toString()
    if Path.startsWith(name, #raw "\\?\UNC\")
    {
        return not Path.startsWith(name, #raw "\\?\UNC\swagvault\")
    }

    if not Path.startsWith(name, #raw "\\") or
       Path.startsWith(name, #raw "\\?\") or
       Path.startsWith(name, #raw "\\.\")
    {
        return false
    }

    return not Path.startsWith(name, #raw "\\swagvault\")
}

internal func mountPrivacyPathNative(path: string)->String
{
    var candidate = catch Path.absolute(path) { return {} }

    // A share keeps the path as it is written: resolving its links would wait for its server.
    if mountPrivacyOrdinaryShareNative(candidate)
    {
        return candidate
    }

    for
    {
        let handle = catch openEntry(candidate)
        {
            let parent = Path.directoryName(candidate)
            if not parent or Path.equals(parent, candidate)
            {
                return {}
            }

            candidate = String.from(parent)
            continue
        }

        defer WinApi.closeHandle(handle)
        var buffer: Array!{u16}
        buffer.resize(32768)
        let length = finalPath(handle, buffer.toSlice())
        if not length or length >= buffer.count
        {
            return {}
        }

        return Utf8.fromUtf16(buffer.toSlice()[until length])
    }
}

internal func mountPrivacyProtectedRootNative(path: string)->String
{
    const Prefix = #raw "\\?\UNC\swagvault\"
    if path.count == Prefix.count or not Path.startsWith(path, Prefix)
    {
        return {}
    }

    var end: u64 = Prefix.count
    while end < path.count and not Path.isDirectorySeparator(path[end])
    {
        end += 1
    }

    return String.from(path[until end])
}

internal impl MountPrivacyPublisher
{
    mtd openNative() fail
    {
        let handle = try createPublication(Format.toString("Local\\%", .channel))
        defer if not .handle
        {
            WinApi.closeHandle(handle)
        }

        let data = try mapPublication(handle, FILE_MAP_WRITE)
        defer if not .data
        {
            unmapPublication(data)
        }

        let flags = Atomic.get(ref data.flags)
        if flags & 2 or Atomic.compareExchange(ref data.flags, flags, 3) != flags
        {
            fail Errors.BadParameterError{}
        }

        Atomic.exchange(ref data.sequence, 0)
        .handle = handle
        .data   = data
    }

    mtd closeNative()
        where never locks
    {
        unmapPublication(.data)
        WinApi.closeHandle(.handle)
        .handle = null
        .data   = null
    }
}

internal func readMountPrivacyNative(channel: string, result: *MountPrivacy)->bool
    where ends result.reader
{
    let handle   = catch openPublication(Format.toString("Local\\%", channel)) { return false }
    var attached = false
    defer if not attached
    {
        WinApi.closeHandle(handle)
    }

    let data = catch mapPublication(handle, FILE_MAP_READ) { return false }
    defer if not attached
    {
        unmapPublication(data)
    }

    if (Atomic.get(ref data.flags) & 2) == 0 or not readMountPrivacyData(data, result)
    {
        return false
    }

    result.reader = Shared!{MountPrivacyReader}.create({handle, data})
    attached      = true
    return true
}

internal func closeMountPrivacyReaderNative(reader: *MountPrivacyReader)
{
    unmapPublication(reader.data)
    WinApi.closeHandle(reader.handle)
}
