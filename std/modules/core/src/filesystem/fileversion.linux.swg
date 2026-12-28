#global if #os == Swag.TargetOs.Linux
#global internal
#global namespace File
#global #[Swag.StrictSafety, Swag.NeverLocks]

func versionNative(fileName: string)->Version fail
{
    let metadata = try nativeMetadataAt(Linux.AT_FDCWD, fileName, flags: 0)
    return try versionFromMetadata(ref metadata)
}

func versionHandleNative(handle: FileHandle)->Version fail
{
    let metadata = try nativeMetadataForDescriptor(nativeFileDescriptor(handle))
    return try versionFromMetadata(ref metadata)
}

private func versionFromMetadata(metadata: *const Linux.Structs.statx)->Version fail
{
    if (metadata.stx_mode & Linux.S_IFMT) != Linux.S_IFREG
    {
        fail Errors.BadParameterError{}
    }

    const Required = Linux.STATX_TYPE | Linux.STATX_INO | Linux.STATX_SIZE | Linux.STATX_MTIME | Linux.STATX_CTIME
    if (metadata.stx_mask & Required) != Required
    {
        fail Swag.SystemError{"file version metadata is unavailable"}
    }

    let allocationKnown = (metadata.stx_mask & Linux.STATX_BLOCKS) != 0 and metadata.stx_blocks <= Swag.U64.Max / 512
    return {sizeBytes: metadata.stx_size,
            allocated: allocationKnown ? metadata.stx_blocks * 512 : 0,
            allocationKnown: allocationKnown,
            linkCount: (metadata.stx_mask & Linux.STATX_NLINK) != 0 ? metadata.stx_nlink : 0,
            host: .Linux,
            volume: Math.make64(metadata.stx_dev_minor, metadata.stx_dev_major),
            id: [metadata.stx_ino, 0],
            modified: [metadata.stx_mtime.tv_sec, cast(s64, metadata.stx_mtime.tv_nsec)],
            changed: [metadata.stx_ctime.tv_sec, cast(s64, metadata.stx_ctime.tv_nsec)]}
}

public impl Version
{
    // Returns the observed last write time in UTC, or the default date when unavailable.
    mtd const lastWriteTime()->Time.DateTime
    {
        if .host != .Linux
        {
            return {}
        }

        return Time.dateTimeFromUnix(.modified[0], cast(u32, .modified[1]))
    }
}
