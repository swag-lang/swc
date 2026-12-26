#global if WINDOWS
#global public
#global namespace File
#global #[Swag.StrictSafety]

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
        #[Swag.Trusted("The system writes one structure")]
        {
            GetSystemInfo(ref systemInfo)
        }

        let granularity   = cast(u64, systemInfo.dwAllocationGranularity)
        let alignedOffset = offset / granularity * granularity
        let prefix        = offset - alignedOffset
        if length > Swag.U64.Max - prefix
        {
            fail Errors.OverflowError{}
        }

        let mappedLength = length + prefix

        let mapping = try createMapping(sourceHandle, protection)
        defer if not .mapHandle
        {
            WinApi.closeHandle(mapping)
        }

        let duplicate = try duplicateHandle(sourceHandle)
        defer if not .fileHandle
        {
            WinApi.closeHandle(duplicate)
        }

        #[Swag.Trusted("The system gives new pages for the prefix and the range, that only the end of this region releases")]
        {
            let nativeView = try MapViewOfFile(mapping,
                                               desiredAccess,
                                               cast(DWORD, (alignedOffset >> 32)),
                                               cast(DWORD, alignedOffset),
                                               mappedLength)
            .nativeView = nativeView
            .view       = cast([*] u8, unwrap nativeView) + prefix
        }

        .mapHandle  = cast(FileHandle, mapping)
        .fileHandle = cast(FileHandle, duplicate)
    }

    // Makes the object of the system that maps what `sourceHandle` has open.
    private func createMapping(sourceHandle: FileHandle, protection: DWORD)->HANDLE fail
        where result from nothing
    {
        #[Swag.Trusted("The stream of the caller has its handle open")]
        {
            return try CreateFileMappingW(cast(HANDLE, sourceHandle), null, protection, 0, 0, null)
        }
    }

    // Gives another handle for what `sourceHandle` has open.
    private func duplicateHandle(sourceHandle: FileHandle)->HANDLE fail
        where result from nothing
    {
        var duplicate: HANDLE
        #[Swag.Trusted("The stream of the caller has its handle open, and the system writes one handle")]
        {
            let currentProcess = GetCurrentProcess()
            try DuplicateHandle(currentProcess,
                                cast(HANDLE, sourceHandle),
                                currentProcess,
                                ref duplicate,
                                0,
                                FALSE,
                                DUPLICATE_SAME_ACCESS)
        }

        return duplicate
    }

    mtd closeNative()
        where ends .view
    {
        if .nativeView
        {
            #[Swag.Trusted("'mapNative' mapped these pages, and the region forgets them here")]
            {
                discard catch UnmapViewOfFile(.nativeView)
            }

            .nativeView = null
            .view       = null
        }

        if .mapHandle
        {
            WinApi.closeHandle(.mapHandle)
            .mapHandle = null
        }

        if .fileHandle
        {
            WinApi.closeHandle(.fileHandle)
            .fileHandle = null
        }

        .length = 0
        .offset = 0
        .valid  = false
    }

    mtd flushNative() fail
    {
        #[Swag.Trusted("'mapNative' mapped this range and gave this handle, and the region is open")]
        {
            try FlushViewOfFile(.view, .length)
            catch FlushFileBuffers(cast(HANDLE, .fileHandle)) as e { try Errors.transformWinErrors(e) }
        }
    }

    // Unlocking pages that were never locked is the documented way to remove them from the
    // working set; the call reports an error for that case, which is the outcome wanted here.
    func releasePagesNative(bytes: [..] const u8)
    {
        #[Swag.Trusted("The call writes nothing: the pages keep their bytes")]
        {
            discard VirtualUnlock(cast #unconst (LPVOID, bytes.buffer), bytes.count)
        }
    }
}
