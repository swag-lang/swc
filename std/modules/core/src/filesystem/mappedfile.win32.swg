#global if WINDOWS
#global public
#global namespace File

using Win32

internal func beginSnapshotCopyNative(source: *FileStream, _: *FileStream, maxBytes: u64, progress: maybe SnapshotCopyProgress)->SnapshotCopyExtent fail
{
    let total = Math.min(try source.size(), maxBytes)
    try reportSnapshotCopy(progress, 0, total)
    return {remaining: total, total}
}

internal impl MappedRegion
{
    mtd mapNative(sourceHandle: FileHandle, offset, length: u64, access: MapAccess) fail
    {
        var protection:    DWORD
        var desiredAccess: DWORD
        switch access
        {
        case .Read:
            protection    = PAGE_READONLY
            desiredAccess = FILE_MAP_READ

        case .ReadWrite:
            protection    = PAGE_READWRITE
            desiredAccess = FILE_MAP_WRITE

        case .CopyOnWrite:
            protection    = PAGE_WRITECOPY
            desiredAccess = FILE_MAP_COPY
        }

        var systemInfo: SYSTEM_INFO
        GetSystemInfo(ref systemInfo)
        let granularity   = cast(u64, systemInfo.dwAllocationGranularity)
        let alignedOffset = offset / granularity * granularity
        let prefix        = offset - alignedOffset
        if length > Swag.U64.Max - prefix
        {
            fail Errors.OverflowError{}
        }

        let mappedLength = length + prefix

        let mapping = try CreateFileMappingW(cast(HANDLE, sourceHandle), null, protection, 0, 0, null)
        defer if not .mapHandle
        {
            CloseHandle(mapping)
        }

        let currentProcess = GetCurrentProcess()
        var duplicate: HANDLE
        try DuplicateHandle(currentProcess,
                            cast(HANDLE, sourceHandle),
                            currentProcess,
                            ref duplicate,
                            0,
                            FALSE,
                            DUPLICATE_SAME_ACCESS)
        defer if not .fileHandle
        {
            CloseHandle(duplicate)
        }

        let nativeView = try MapViewOfFile(mapping,
                                           desiredAccess,
                                           cast(DWORD, (alignedOffset >> 32)),
                                           cast(DWORD, alignedOffset),
                                           mappedLength)
        defer if not .nativeView
        {
            discard catch UnmapViewOfFile(nativeView)
        }

        .mapHandle  = cast(FileHandle, mapping)
        .fileHandle = cast(FileHandle, duplicate)
        .nativeView = nativeView
        .view       = cast([*] u8, unwrap nativeView) + prefix
    }

    mtd closeNative()
    {
        if .nativeView
        {
            discard catch UnmapViewOfFile(.nativeView)
            .nativeView = null
            .view       = null
        }

        if .mapHandle
        {
            CloseHandle(cast(HANDLE, .mapHandle))
            .mapHandle = null
        }

        if .fileHandle
        {
            CloseHandle(cast(HANDLE, .fileHandle))
            .fileHandle = null
        }

        .length = 0
        .offset = 0
        .valid  = false
    }

    mtd flushNative() fail
    {
        try FlushViewOfFile(.view, .length)
        catch FlushFileBuffers(cast(HANDLE, .fileHandle)) as e { try Errors.transformWinErrors(e) }
    }

    // Unlocking pages that were never locked is the documented way to remove them from the
    // working set; the call reports an error for that case, which is the outcome wanted here.
    func releasePagesNative(bytes: [..] const u8)
    {
        discard VirtualUnlock(cast #unconst (LPVOID, bytes.buffer), bytes.count)
    }
}
