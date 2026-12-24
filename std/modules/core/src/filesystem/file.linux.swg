#global if #os == Swag.TargetOs.Linux
#global public
#global namespace File

internal func nativePathInfo(path: string, flags: s32 = 0)->Linux.stat fail
{
    let native = try Path.nativePath(path)
    var result: #returntype
    try Errors.callLinux(path, Linux.fstatat(Linux.AT_FDCWD, native.storage(), ref result, flags))
    return result
}

internal func nativeDescriptorInfo(descriptor: s32, path: string)->Linux.stat fail
{
    var result: #returntype
    try Errors.callLinux(path, Linux.fstat(descriptor, ref result))
    return result
}

// Returns whether `fullName` names an existing entry other than a directory.
//
// Symbolic links are followed. An empty or invalid name, a missing target, or a path the
// process cannot query returns false.
func exists(fullName: string)->bool
{
    if memoryFileData(fullName).version.host == .Memory
    {
        return true
    }

    let info = catch nativePathInfo(fullName) { return false }
    return (info.st_mode & Linux.S_IFMT) != Linux.S_IFDIR
}

internal func deleteNative(fullName: string) fail
{
    let native = try Path.nativePath(fullName)
    try Errors.callLinux(fullName, Linux.unlinkat(Linux.AT_FDCWD, native.storage(), 0))
}

internal func moveNative(newName, oldName: string, replace = true) fail
{
    let source      = try Path.nativePath(oldName)
    let destination = try Path.nativePath(newName)
    if replace
    {
        try Errors.callLinux(oldName, Linux.renameat(Linux.AT_FDCWD, source.storage(), Linux.AT_FDCWD, destination.storage()))
    }
    else
    {
        try Errors.callLinux(oldName, Linux.renameat2(Linux.AT_FDCWD, source.storage(), Linux.AT_FDCWD, destination.storage(), Linux.RENAME_NOREPLACE))
    }
}

internal func touchNative(fullName: string) fail
{
    let native = try Path.nativePath(fullName)
    let times: [2] Linux.timespec = [{tv_nsec: Linux.UTIME_OMIT}, {tv_nsec: Linux.UTIME_NOW}]
    try Errors.callLinux(fullName, Linux.utimensat(Linux.AT_FDCWD, native.storage(), times.buffer, 0))
}

internal func openNative(fullName: string, mode: FileMode, access: FileAccess, share: FileShare)->FileHandle fail
{
    let native = try Path.nativePath(fullName)
    var flags  = Linux.O_NOCTTY
    switch access
    {
    case .Read:      flags |= Linux.O_RDONLY
    case .Write:     flags |= Linux.O_WRONLY
    case .ReadWrite: flags |= Linux.O_RDWR
    default:         fail Errors.BadParameterError{"file access must request reading, writing, or both"}
    }

    if not share.has(.Inheritable)
    {
        flags |= Linux.O_CLOEXEC
    }

    switch #complete mode
    {
    case .Append, .OpenOrCreate: flags |= Linux.O_CREAT
    case .Create:    flags |= Linux.O_CREAT | Linux.O_TRUNC
    case .CreateNew: flags |= Linux.O_CREAT | Linux.O_EXCL
    case .Open:      break
    case .Truncate:  flags |= Linux.O_TRUNC
    }

    // Append is an initial seek in the common API. O_APPEND would also force later writes
    // to the end, contradicting the caller's subsequent explicit seeks.
    let descriptor = cast(s32, try Errors.callLinux(fullName, Linux.openat(Linux.AT_FDCWD, native.storage(), flags, 0x1B6_u32)))

    var owned = false
    defer if not owned
    {
        discard Linux.close(descriptor)
    }

    let info = try nativeDescriptorInfo(descriptor, fullName)
    if (info.st_mode & Linux.S_IFMT) == Linux.S_IFDIR
    {
        try Errors.failLinuxError(Linux.EISDIR, fullName)
    }

    owned = true
    return nativeFileHandle(descriptor)
}

internal func openReadRegularNative(fullName: string)->FileHandle fail
{
    let native    = try Path.nativePath(fullName)
    let reference = cast(s32, try Errors.callLinux(fullName, Linux.openat(Linux.AT_FDCWD, native.storage(), Linux.O_PATH | Linux.O_CLOEXEC)))

    defer discard Linux.close(reference)
    let info = try nativeDescriptorInfo(reference, fullName)
    if (info.st_mode & Linux.S_IFMT) != Linux.S_IFREG
    {
        fail Errors.BadParameterError{}
    }

    let descriptorPath = Format.toString("/proc/self/fd/%", reference)
    for
    {
        let descriptor = Linux.openat(Linux.AT_FDCWD, descriptorPath.storage(), Linux.O_RDONLY | Linux.O_CLOEXEC | Linux.O_NONBLOCK)
        if descriptor >= 0
        {
            return nativeFileHandle(descriptor)
        }

        let error = Linux.errno()
        if error == Linux.ENOENT or error == Linux.ENOTDIR
        {
            fail RegularFileAccessUnavailableError{"opening a stable regular file requires procfs"}
        }

        if error != Linux.EINTR
        {
            try Errors.failLinuxError(error, fullName)
        }
    }
}
