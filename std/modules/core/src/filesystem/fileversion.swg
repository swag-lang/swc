#global public
#global namespace File
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Identifies a file and its observed revision on the local host.
//
// The host can reuse an identity after deletion or a filesystem remount. A version
// also records the file size and native-resolution timestamps to distinguish revisions
// of one file. It does not read or hash file content. The default value identifies no file.
#[Swag.Opaque]
struct Version
{
    internal
    {
        enum Host
        {
            None
            Linux
            Windows
            Memory
        }

        host:            Host
        volume:          u64
        id:              [2] u64
        sizeBytes:       u64
        allocated:       u64
        allocationKnown: bool
        linkCount:       u32
        modified:        [2] s64
        changed:         [2] s64
    }
}

impl Version
{
    // Returns the observed file size in bytes.
    mtd const size()->u64 => .sizeBytes

    // Writes the filesystem allocation in bytes when the host reported it.
    mtd const allocatedSize(bytes: *u64)->bool
    {
        if .allocationKnown
        {
            deref bytes = .allocated
        }

        return .allocationKnown
    }

    // Returns a key shared by names hard-linked to this object, or an empty string for a single link.
    mtd const hardLinkKey()->String
    {
        if .host == .None or .linkCount < 2
        {
            return {}
        }

        return Format.toString("%/%/%/%", cast(u32, .host), .volume, .id[0], .id[1])
    }

    // Reports whether both observations name the same file object on the same host filesystem.
    mtd const sameFile(other: Version)->bool =>
        .host != .None and
        .host == other.host and
        .volume == other.volume and
        .id[0] == other.id[0] and
        .id[1] == other.id[1]

    // Reports whether identity, size and observed revision timestamps agree.
    mtd const sameVersion(other: Version)->bool =>
        .sameFile(other) and
        .sizeBytes == other.sizeBytes and
        .modified[0] == other.modified[0] and
        .modified[1] == other.modified[1] and
        .changed[0] == other.changed[0] and
        .changed[1] == other.changed[1]

    // Computes a fingerprint of the observed file version on this host. A default version yields zero.
    mtd const fingerprint()->u64
    {
        if .host == .None
        {
            return 0
        }

        let fields = [cast(u64, .host), .volume, .id[0], .id[1], .sizeBytes,
                      cast(u64, .modified[0]), cast(u64, .modified[1]), cast(u64, .changed[0]), cast(u64, .changed[1])]
        return Hash.xxHash64(Slice.asBytes!{u64}(fields[0 to]))
    }

    // Returns a token for equality checks against the same file version on this host.
    //
    // The token may be persisted across application runs. It is empty for the default value.
    // The format is opaque and can change. Compare tokens as whole strings.
    mtd const token()->String
    {
        if .host == .None
        {
            return ""
        }

        return Format.toString("1/%/%/%/%/%/%/%/%/%",
                               cast(u32, .host),
                               .volume,
                               .id[0],
                               .id[1],
                               .sizeBytes,
                               .modified[0],
                               .modified[1],
                               .changed[0],
                               .changed[1])
    }
}

// Gets the observed version of the regular file at `fileName`, following symbolic links.
//
// The query reads metadata only and may succeed even if the file content cannot be read.
// Missing targets report [[Core.Errors.FileNotFoundError]]. Non-regular files report
// [[Core.Errors.BadParameterError]]. Other host or filesystem errors are propagated.
func version(fileName: string)->Version fail
    where locks Core
{
    let memory = memoryFileData(fileName)
    if memory.version.host == .Memory
    {
        return memory.version
    }

    return try versionNative(fileName)
}

impl FileStream
{
    // Gets the identity and current revision of the regular file held by this open stream.
    //
    // It keeps observing that object if the original path is renamed or replaced. Closed
    // streams and live readers do not hold a native handle and report [[Core.Errors.BadParameterError]].
    mtd const version()->Version fail
    {
        if .isMemory()
        {
            return .memoryVersion
        }

        if not .handle
        {
            fail Errors.BadParameterError{}
        }

        return try versionHandleNative(.handle)
    }
}
