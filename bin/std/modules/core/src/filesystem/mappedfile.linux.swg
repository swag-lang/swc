#global if #os == Swag.TargetOs.Linux
#global namespace File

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
        let copied = Linux.sendfile(output, input, null, Math.min(remaining, transferLimit))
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
        let pageSize      = cast(u64, Linux.getpagesize())
        let alignedOffset = offset / pageSize * pageSize
        let prefix        = offset - alignedOffset
        if length > Swag.U64.Max - prefix or alignedOffset > cast(u64, Swag.S64.Max)
        {
            fail Errors.OverflowError{}
        }

        let mappedLength = length + prefix

        var descriptor = -1_s32
        for
        {
            descriptor = Linux.fcntl(nativeFileDescriptor(sourceHandle), Linux.F_DUPFD_CLOEXEC, 0_s32)
            if descriptor >= 0
            {
                break
            }

            let error = Linux.errno()
            if error != Linux.EINTR
            {
                try Errors.failLinuxError(error)
            }
        }

        defer if not .fileHandle
        {
            discard Linux.close(descriptor)
        }

        var protection = Linux.PROT_READ
        if access != .Read
        {
            protection |= Linux.PROT_WRITE
        }

        let flags = access == .CopyOnWrite ? Linux.MAP_PRIVATE : Linux.MAP_SHARED
        let view  = Linux.mmap(null, mappedLength, protection, flags, descriptor, cast(s64, alignedOffset))
        if cast(s64, view) == -1
        {
            try Errors.failLinuxError(Linux.errno())
        }

        if not view
        {
            discard Linux.munmap(view, mappedLength)
            fail Swag.SystemError{"the mapped file has an unusable null address"}
        }

        .fileHandle = nativeFileHandle(descriptor)
        .nativeView = view
        .view       = cast([*] u8, view) + prefix
    }

    mtd closeNative()
    {
        if .nativeView
        {
            let prefix = cast(u64, .view) - cast(u64, .nativeView)
            discard Linux.munmap(.nativeView, .length + prefix)
            .nativeView = null
            .view       = null
        }

        if .fileHandle
        {
            discard Linux.close(nativeFileDescriptor(.fileHandle))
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
        for
        {
            if Linux.msync(unwrap .nativeView, .length + prefix, Linux.MS_SYNC) == 0
            {
                break
            }

            let error = Linux.errno()
            if error != Linux.EINTR
            {
                try Errors.failLinuxError(error)
            }
        }

        for
        {
            if Linux.fsync(nativeFileDescriptor(.fileHandle)) == 0
            {
                return
            }

            let error = Linux.errno()
            if error != Linux.EINTR
            {
                try Errors.failLinuxError(error)
            }
        }
    }

    func releasePagesNative(bytes: [..] const u8)
    {
        let pageSize = cast(u64, Linux.getpagesize())
        let address  = cast(u64, bytes.buffer)
        let start    = address / pageSize * pageSize
        let prefix   = address - start
        if bytes.count > Swag.U64.Max - prefix
        {
            return
        }

        // Unlike MADV_DONTNEED, PAGEOUT preserves private dirty and anonymous bytes.
        // Unsupported or pinned pages may remain resident: this is only an accounting hint.
        discard Linux.madvise(cast(*void, start), prefix + bytes.count, Linux.MADV_PAGEOUT)
    }
}
