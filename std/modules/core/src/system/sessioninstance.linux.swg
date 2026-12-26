#global if #os == Swag.TargetOs.Linux
#global namespace Env
#global #[Swag.StrictSafety]

// Opens the file that stands for one instance, or creates it.
private func openLockFile(path: *const String)->s32 fail
{
    const Flags = Linux.O_RDWR | Linux.O_CREAT | Linux.O_CLOEXEC | Linux.O_NOFOLLOW
    var result: s32
    #[Swag.Trusted("A String ends with a zero")]
    {
        result = cast(s32, try Errors.callLinux(path.toString(), Linux.openat(Linux.AT_FDCWD, path.storage(), Flags, 0x180)))
    }

    return result
}

// Returns whether what `descriptor` has open is a regular file of the user.
private func isOwnFile(descriptor: s32, path: string)->bool fail
{
    var info: Linux.stat
    var user: u32
    #[Swag.Trusted("The system writes one description and gives one number")]
    {
        try Errors.callLinux(path, Linux.fstat(descriptor, ref info))
        user = Linux.getuid()
    }

    return info.st_uid == user and (info.st_mode & Linux.S_IFMT) == Linux.S_IFREG
}

// Takes the lock of an open file without waiting, and gives the native result.
private func lockFile(descriptor: s32)->s32
{
    #[Swag.Trusted("The call takes two numbers")]
    {
        return Linux.flock(descriptor, Linux.LOCK_EX | Linux.LOCK_NB)
    }
}

internal impl SessionInstance
{
    mtd acquireNative(id: string)->bool fail
    {
        let userDirectory = getSpecialDirectory(.UserAppData)
        if not Path.isRooted(userDirectory)
        {
            fail Errors.BadParameterError{}
        }

        let root = Path.combine(userDirectory, "swag", "instances")
        try Directory.create(root, recurse: true)
        let session    = Format.toString("%:%", variable("XDG_SESSION_ID"), variable("DISPLAY"))
        let path       = Path.combine(root, Format.toString("%.%.lock", id, Hash.hash64(session)))
        let descriptor = try openLockFile(ref path)
        defer if not .handle
        {
            Posix.close(descriptor)
        }

        if not try isOwnFile(descriptor, path)
        {
            fail Errors.BadParameterError{}
        }

        if lockFile(descriptor) != 0
        {
            if Linux.errno() == Linux.EAGAIN
            {
                return false
            }

            try Errors.failLinuxError(Linux.errno())
        }

        .handle = File.nativeFileHandle(descriptor)
        return true
    }

    mtd closeNative()
    {
        Posix.close(File.nativeFileDescriptor(.handle))
        .handle = null
    }
}
