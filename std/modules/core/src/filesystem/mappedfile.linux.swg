#global if #os == Swag.TargetOs.Linux
#global namespace File
#global #[Swag.StrictSafety]

// Copies at most `count` bytes from the position of `input` to the one of `output`, and gives the native result.
private func sendBytes(output, input: s32, count: u64)->s64
{
    #[Swag.Trusted("The call only takes numbers, without an address for the offset")]
    {
        return Linux.sendfile(output, input, null, count)
    }
}

// Returns the size of a page of memory.
private func pageBytes()->u64
{
    #[Swag.Trusted("The call takes nothing")]
    {
        return cast(u64, Linux.getpagesize())
    }
}

// Gives another descriptor for what `descriptor` has open, or a negative number.
private func duplicateDescriptor(descriptor: s32)->s32
{
    #[Swag.Trusted("The call only takes numbers")]
    {
        return Linux.fcntl(descriptor, Linux.F_DUPFD_CLOEXEC, 0_s32)
    }
}

internal func beginSnapshotCopyNative(source, destination: *FileStream, maxBytes: u64, progress: maybe SnapshotCopyProgress)->SnapshotCopyExtent fail
{
    let input = nativeFileDescriptor(source.handle)
    let info  = try nativeDescriptorInfo(input, source.name)
    let size  = cast(u64, info.st_size)

    // Some procfs and sysfs regular files report no byte length despite having readable content.
    if not size and (info.st_mode & Linux.S_IFMT) == Linux.S_IFREG
    {
        try reportSnapshotCopy(progress, 0, 0)
        return {remaining: maxBytes, readToEof: true}
    }

    let output    = nativeFileDescriptor(destination.handle)
    let total     = Math.min(size, maxBytes)
    var remaining = total
    try reportSnapshotCopy(progress, 0, total)

    // Keep cancellation responsive during an observed copy. Other copies keep the kernel's
    // maximum transfer size.
    let transferLimit = progress ? 1_048_576_u64 : 0x7FFFF000_u64
    while remaining
    {
        let copied = sendBytes(output, input, Math.min(remaining, transferLimit))
        if copied > 0
        {
            remaining -= cast(u64, copied)
            try reportSnapshotCopy(progress, total - remaining, total)
            continue
        }

        if not copied
        {
            break
        }

        let error = Linux.errno()
        if error == Linux.EINTR
        {
            continue
        }

        if error == Linux.EINVAL or
           error == Linux.ENOSYS or
           error == Linux.ENOTSUP or
           error == Linux.EXDEV
        {
            break
        }

        try Errors.failLinuxError(error, source.name)
    }

    // Both descriptors now point to the first byte the buffered loop still needs to copy.
    return {remaining, total}
}

internal impl MappedRegion
{
    mtd mapNative(sourceHandle: FileHandle, offset, length: u64, access: MapAccess) fail
    {
        let pageSize      = pageBytes()
        let alignedOffset = offset / pageSize * pageSize
        let prefix        = offset - alignedOffset
        if length > Swag.U64.Max - prefix or alignedOffset > cast(u64, Swag.S64.Max)
        {
            fail Errors.OverflowError{}
        }

        let mappedLength = length + prefix

        let descriptor = cast(s32, try Errors.callLinux(null, duplicateDescriptor(nativeFileDescriptor(sourceHandle))))

        defer if not .fileHandle
        {
            Posix.close(descriptor)
        }

        var protection = Linux.PROT_READ
        if access != .Read
        {
            protection |= Linux.PROT_WRITE
        }

        let flags = access == .CopyOnWrite ? Linux.MAP_PRIVATE : Linux.MAP_SHARED
        #[Swag.Trusted("The system gives new pages for the prefix and the range, that only the end of this region releases")]
        {
            let view = Linux.mmap(null, mappedLength, protection, flags, descriptor, cast(s64, alignedOffset))
            if cast(s64, view) == -1
            {
                try Errors.failLinuxError(Linux.errno())
            }

            if not view
            {
                discard Linux.munmap(view, mappedLength)
                fail Swag.SystemError{"the mapped file has an unusable null address"}
            }

            .nativeView = view
            .view       = cast([*] u8, view) + prefix
        }

        .fileHandle = nativeFileHandle(descriptor)
    }

    mtd closeNative()
        where ends .view
    {
        if .nativeView
        {
            let prefix = cast(u64, .view) - cast(u64, .nativeView)
            #[Swag.Trusted("'mapNative' mapped these pages, and the region forgets them here")]
            {
                discard Linux.munmap(.nativeView, .length + prefix)
            }

            .nativeView = null
            .view       = null
        }

        if .fileHandle
        {
            Posix.close(nativeFileDescriptor(.fileHandle))
            .fileHandle = null
        }

        .mapHandle = null
        .length    = 0
        .offset    = 0
        .valid     = false
    }

    mtd flushNative() fail
    {
        let prefix = cast(u64, .view) - cast(u64, .nativeView)
        #[Swag.Trusted("'mapNative' mapped these pages, and the region is open")]
        {
            try Errors.callLinux(null, Linux.msync(unwrap .nativeView, .length + prefix, Linux.MS_SYNC))
        }

        try Errors.callLinux(null, flushDescriptor(nativeFileDescriptor(.fileHandle)))
    }

    func releasePagesNative(bytes: [..] const u8)
    {
        let pageSize = pageBytes()
        let address  = cast(u64, bytes.buffer)
        let start    = address / pageSize * pageSize
        let prefix   = address - start
        if bytes.count > Swag.U64.Max - prefix
        {
            return
        }

        // Unlike MADV_DONTNEED, PAGEOUT preserves private dirty and anonymous bytes.
        // Unsupported or pinned pages may remain resident: this is only an accounting hint.
        #[Swag.Trusted("The pages keep their bytes, also those that share a page with the slice")]
        {
            discard Linux.madvise(cast(*void, start), prefix + bytes.count, Linux.MADV_PAGEOUT)
        }
    }
}
