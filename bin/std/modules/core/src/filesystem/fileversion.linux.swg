#global if #os == Swag.TargetOs.Linux
#global internal
#global namespace File

func versionNative(fileName: string)->Version fail
{
    let metadata = try nativeMetadataAt(Linux.AT_FDCWD, fileName, flags: 0)
    if (metadata.stx_mode & Linux.S_IFMT) != Linux.S_IFREG
    {
        fail Errors.BadParameterError{}
    }

    const Required = Linux.STATX_TYPE | Linux.STATX_INO | Linux.STATX_SIZE | Linux.STATX_MTIME | Linux.STATX_CTIME
    if (metadata.stx_mask & Required) != Required
    {
        fail Swag.SystemError{"file version metadata is unavailable"}
    }

    return {sizeBytes: metadata.stx_size,
            host: .Linux,
            volume: Math.make64(metadata.stx_dev_minor, metadata.stx_dev_major),
            id: [metadata.stx_ino, 0],
            modified: [metadata.stx_mtime.tv_sec, cast(s64, metadata.stx_mtime.tv_nsec)],
            changed: [metadata.stx_ctime.tv_sec, cast(s64, metadata.stx_ctime.tv_nsec)]}
}
