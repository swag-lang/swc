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

internal func mountPrivacyPathNative(path: string)->String
{
    var candidate = catch Path.absolute(path) { return {} }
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
