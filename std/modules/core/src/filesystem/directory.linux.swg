#global if #os == Swag.TargetOs.Linux
#global public
#global namespace Directory
#global #[Swag.StrictSafety]

// Creates the directory `path`, and gives the native result.
private func makeDirectory(path: *const String, permissions: u32)->s32
{
    #[Swag.Trusted("The path of a String ends with a zero")]
    {
        return Linux.mkdirat(Linux.AT_FDCWD, path.storage(), permissions)
    }
}

// Makes `path` the current directory of the process, and gives the native result.
private func changeCurrentPath(path: *const String)->s32
{
    #[Swag.Trusted("The path of a String ends with a zero")]
    {
        return Linux.chdir(path.storage())
    }
}

// Reads the space of the file system of `descriptor` in `space`, and gives the native result.
private func readVolumeSpace(descriptor: s32, space: *Linux.statvfs)->s32
{
    #[Swag.Trusted("The system writes one state")]
    {
        return Linux.fstatvfs(descriptor, space)
    }
}

internal func createNative(dirName: string) fail
{
    let native = try Path.nativePath(dirName)

    // The process umask removes permissions from the usual directory creation mode.
    try Errors.callLinux(dirName, makeDirectory(ref native, 0x1FF))
}

internal func deleteEmptyNative(dirName: string) fail
{
    let native = try Path.nativePath(dirName)
    for
    {
        if File.unlinkPath(ref native, Linux.AT_REMOVEDIR) == 0
        {
            return
        }

        let error = Linux.errno()
        if error == Linux.ENOTDIR
        {
            let metadata = try File.nativePathInfo(dirName, Linux.AT_SYMLINK_NOFOLLOW)
            if (metadata.st_mode & Linux.S_IFMT) == Linux.S_IFLNK
            {
                try File.deleteNative(dirName)
                return
            }
        }

        if error != Linux.EINTR
        {
            try Errors.failLinuxError(error, dirName)
        }
    }
}

// Returns whether `dirName` names an existing directory, following symbolic links.
//
// An empty or invalid name, a missing target, or a path the process cannot query returns false.
func exists(dirName: string)->bool
{
    let info = catch File.nativePathInfo(dirName) { return false }
    return (info.st_mode & Linux.S_IFMT) == Linux.S_IFDIR
}

// Returns the absolute current directory of the process.
//
// Fails when the current directory has been removed or cannot be represented by the host.
func currentPath()->String fail
    where never locks
{
    var buffer: Array!{u8}
    buffer.reserve(256)
    for
    {
        #[Swag.Trusted("The system writes no more than the capacity, with a zero at the end when it succeeds")]
        {
            if Linux.getcwd(buffer.storage(), buffer.capacity)
            {
                return String.from(cast(string, cast(cstring, buffer.storage())))
            }
        }

        let error = Linux.errno()
        if error == Linux.EINTR
        {
            continue
        }

        if error != Linux.ERANGE
        {
            try Errors.failLinuxError(error)
        }

        if buffer.capacity > Swag.U64.Max / 2
        {
            fail Errors.OverflowError{}
        }

        buffer.reserve(buffer.capacity * 2)
    }
}

// Changes the process current directory; the change affects every thread in the process.
func setCurrentPath(dirName: string) fail
{
    let native = try Path.nativePath(dirName)
    try Errors.callLinux(dirName, changeCurrentPath(ref native))
}

// Shows the entries of one directory of the system, one after the other, and closes it at its end.
#[Swag.NoCopy]
private struct EntryReader
{
    opened: maybe *void
}

private impl EntryReader
{
    #[Swag.Trusted("Only 'openDir' gives the address, and nothing uses it after this end")]
    mtd opDrop()
    {
        if .opened
        {
            discard Linux.closedir(.opened)
        }
    }

    // Reads one entry, or null at the end and after a failure.
    #[Swag.Trusted("'openDir' gives the address of an open directory. An entry stays in place until the next read, which changes this reader")]
    mtd read()->maybe *const Linux.dirent
        where result from me
        where ends me
    {
        return Linux.readdir(unwrap .opened)
    }

    // Gives the native descriptor, which the end of this reader closes.
    #[Swag.Trusted("'openDir' gives the address of an open directory")]
    mtd const descriptor()->s32
    {
        return Linux.dirfd(unwrap .opened)
    }
}

private func openDir(dirName: string)->EntryReader fail
{
    let native = try Path.nativePath(dirName)
    var result: #returntype
    for
    {
        #[Swag.Trusted("The path of a String ends with a zero")]
        {
            result.opened = Linux.opendir(native.storage())
        }

        if result.opened
        {
            return result
        }

        let error = Linux.errno()
        if error != Linux.EINTR
        {
            try Errors.failLinuxError(error, dirName)
        }
    }
}

private func dirDescriptor(opened: *const EntryReader, dirName: string)->s32 fail
{
    let descriptor = opened.descriptor()
    if descriptor < 0
    {
        try Errors.failLinuxError(Linux.errno(), dirName)
    }

    return descriptor
}

// Returns the next entry, or null at the end of the directory.
#[Swag.Inline]
private func readDirEntry(opened: *EntryReader, dirName: string)->maybe *const Linux.dirent fail
    where result from opened
    where ends opened
{
    for
    {
        // `readdir` reports the end and a failure alike; only a failure sets `errno`.
        Linux.errno(0)
        let entry = opened.read()
        let error = Linux.errno()
        if entry or error == 0
        {
            return entry
        }

        if error != Linux.EINTR
        {
            try Errors.failLinuxError(error, dirName)
        }
    }
}

// Gives the name of an entry.
private func entryName(entry: *const Linux.dirent)->string
{
    #[Swag.Trusted("The system ends each name with a zero")]
    {
        return cast(string, cast(const cstring, ref entry.d_name[0]))
    }
}

internal func enumerateOneNative(dirName: string)->Array!{File.FileInfo} fail
{
    var opened     = try openDir(dirName)
    let descriptor = try dirDescriptor(ref opened, dirName)
    var result: #returntype
    for
    {
        let entry = try readDirEntry(ref opened, dirName)
        if not entry
        {
            return result
        }

        let name     = entryName(entry)
        let fullName = Path.combine(dirName, name)
        var info     = catch File.nativeInfoAt(descriptor, name, fullName) as error
        {
            // Another program can delete an entry between its name and its metadata.
            if error is Errors.FileNotFoundError
            {
                continue
            }

            fail error
        }

        result.add(#move info)
    }
}

internal func enumerateFilePathsNative(dirName: string)->Array!{String} fail
{
    var opened     = try openDir(dirName)
    let descriptor = try dirDescriptor(ref opened, dirName)
    var prefix     = String.from(dirName)
    if not Path.isDirectorySeparator(prefix.back())
    {
        prefix += Path.DirectorySeparator
    }

    var result: #returntype
    for
    {
        let entry = try readDirEntry(ref opened, dirName)
        if not entry
        {
            return result
        }

        if entry.d_type == Linux.DT_DIR
        {
            continue
        }

        let name = entryName(entry)
        if name == "." or name == ".."
        {
            continue
        }

        // Directory-entry types are optional on some filesystems. Links need the original
        // directory classification, including linked directories and unresolved targets.
        if entry.d_type == Linux.DT_UNKNOWN or entry.d_type == Linux.DT_LNK
        {
            let metadata = try File.nativeMetadataAt(descriptor, name)
            if File.nativeAttributes(descriptor, name, metadata).has(File.FileAttributes.Directory)
            {
                continue
            }
        }

        var path: String
        path.reserve(prefix.length + name.count + 1)
        path += prefix
        path += name
        result.add(#move path)
    }
}

// Returns the accessible directory mount points in the process's Linux mount namespace.
//
// Each path is absolute and ends in `/`; the root is `/`. Duplicate mount points and
// mounts on individual files are omitted. This includes virtual filesystems and bind mounts,
// not only physical disks. Fails when `/proc/self/mountinfo` cannot be read or decoded.
func drives()->Array!{String} fail
{
    let mounts = try File.readAllText("/proc/self/mountinfo")
    var result: #returntype
    for line in Tokenize.splitLines(mounts)
    {
        var path = try mountPointNative(line)
        if not exists(path)
        {
            continue
        }

        if path[path.length - 1] != '/'
        {
            path += '/'_u8
        }

        if not result.contains(path)
        {
            result.add(#move path)
        }
    }

    return result
}

internal func mountPointNative(line: string)->String fail
{
    let fields = Tokenize.split(line, ' '_u8)
    if fields.count < 10 or fields[4].count == 0 or fields[4][0] != '/'
    {
        fail Errors.InvalidFormatError{"invalid Linux mount information"}
    }

    let encoded = fields[4]
    var result: #returntype
    var index   = 0_u64
    while index < encoded.count
    {
        if encoded[index] != '\\'
        {
            result += encoded[index]
            index  += 1
            continue
        }

        if encoded.count - index < 4
        {
            fail Errors.InvalidFormatError{"incomplete Linux mount path escape"}
        }

        let escape = encoded[index + 1 until index + 4]
        switch escape
        {
        case "040": result += ' '_u8
        case "011": result += '\t'_u8
        case "012": result += '\n'_u8
        case "134": result += '\\'_u8
        default:    fail Errors.InvalidFormatError{"invalid Linux mount path escape"}
        }

        index += 4
    }

    return result
}

// Returns whether the filesystem holding `path` is a recognized remote filesystem.
//
// Follows symbolic links and uses the closest existing ancestor when the final path does
// not yet exist. Mount IDs distinguish bind mounts and overlapping mount points. Recognized
// types include NFS, SMB/CIFS, AFS, Ceph, 9P and common network FUSE drivers. An invalid path,
// inaccessible ancestor, unreadable procfs, or unrecognized filesystem returns `false`.
// This is a storage classification, not a reachability check or an estimate of I/O latency.
func isRemote(path: string)->bool
{
    var candidate       = catch Path.absolute(path) { return false }
    var descriptor: s32 = -1
    for
    {
        descriptor = Posix.open(Linux.AT_FDCWD, ref candidate, Linux.O_PATH | Linux.O_CLOEXEC)
        if descriptor >= 0
        {
            break
        }

        let error = Linux.errno()
        if error == Linux.EINTR
        {
            continue
        }

        if error != Linux.ENOENT
        {
            return false
        }

        let parent = Path.directoryName(candidate)
        if not parent
        {
            return false
        }

        candidate = String.from(parent)
    }

    defer Posix.close(descriptor)
    let infoPath = Format.toString("/proc/self/fdinfo/%", descriptor)
    let info     = catch File.readAllText(infoPath) { return false }
    var mountId  = 0_u64
    for line in Tokenize.splitLines(info) where Utf8.startsWith(line, "mnt_id:")
    {
        mountId = catch StrConv.toU64(Latin1.trim(line[7 to])) { return false }
        break
    }

    if mountId == 0
    {
        return false
    }

    let mounts = catch File.readAllText("/proc/self/mountinfo") { return false }
    return remoteMountNative(mounts, mountId)
}

internal func remoteMountNative(mounts: string, mountId: u64)->bool
{
    for line in Tokenize.splitLines(mounts)
    {
        let fields = Tokenize.split(line, ' '_u8)
        if fields.count < 10
        {
            continue
        }

        let id = catch StrConv.toU64(fields[0]) { continue }
        if id != mountId
        {
            continue
        }

        switch mountKindNative(fields)
        {
        case "nfs", "nfs4", "cifs", "smb3", "smbfs", "afs", "coda", "ncpfs",
             "ceph", "9p", "fuse.sshfs", "fuse.rclone", "fuse.s3fs", "fuse.gcsfuse",
             "fuse.glusterfs", "fuse.curlftpfs", "fuse.davfs", "fuse.gvfsd-fuse":
            return true

        default: return false
        }
    }

    return false
}

// Returns the filesystem type of one split `mountinfo` line, or an empty string when it has none.
//
// The line must have at least the ten fields of a complete record. The type follows the first lone
// dash, which closes the optional fields.
internal func mountKindNative(fields: Array!{string})->string
{
    for index in 6_u64 until fields.count - 1 where fields[index] == "-"
    {
        return fields[index + 1]
    }

    return ""
}

// Returns the free bytes reported as available to unprivileged users on this filesystem.
//
// `dirName` must name an existing directory; symbolic links are followed. Fails for a file,
// missing or inaccessible path, a failed filesystem query, or a byte count exceeding `u64`.
// The filesystem's available-block count need not account for every per-user quota; allocation
// can still fail because of quotas or concurrent writes after this snapshot.
func freeSpace(dirName: string)->u64 fail
{
    let space = try nativeVolumeSpace(dirName)
    if space.f_bavail > Swag.U64.Max / space.f_frsize
    {
        fail Errors.OverflowError{}
    }

    return space.f_bavail * space.f_frsize
}

// Reports the capacity and available space of the filesystem containing `dirName`.
func volumeSpace(dirName: string)->VolumeSpace fail
{
    let space = try nativeVolumeSpace(dirName)
    let limit = Swag.U64.Max / space.f_frsize
    if space.f_blocks > limit or space.f_bfree > limit or space.f_bavail > limit
    {
        fail Errors.OverflowError{}
    }

    return {space.f_blocks * space.f_frsize, space.f_bfree * space.f_frsize, space.f_bavail * space.f_frsize}
}

// Returns an empty string: Linux has no portable call for the name of a volume, and a desktop
// already names the folder where it mounts a volume after it. Fails when `root` names no directory.
func volumeLabel(root: string)->String fail
{
    if not exists(root)
    {
        fail Errors.FileNotFoundError{fileName: Errors.mkString(root)}
    }

    return {}
}

private func nativeVolumeSpace(dirName: string)->Linux.statvfs fail
{
    let native     = try Path.nativePath(dirName)
    let descriptor = cast(s32, try Errors.callLinux(dirName, Posix.open(Linux.AT_FDCWD, ref native, Linux.O_PATH | Linux.O_DIRECTORY | Linux.O_CLOEXEC)))

    defer Posix.close(descriptor)
    var space: Linux.statvfs
    try Errors.callLinux(dirName, readVolumeSpace(descriptor, ref space))

    if space.f_frsize == 0
    {
        try Errors.failLinuxError(Linux.EIO, dirName)
    }

    return space
}
