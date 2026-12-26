#global if #os == Swag.TargetOs.Linux
#global public
#global namespace File
#global #[Swag.StrictSafety]

internal func mountPrivacyPathNative(path: string)->String => Env.absolutePath(path)

internal func mountPrivacyProtectedRootNative(path: string)->String
{
    let mounts = catch File.readAllText("/proc/self/mountinfo") { return {} }
    var result: String
    for line in Tokenize.splitLines(mounts)
    {
        let fields = Tokenize.split(line, ' '_u8)
        if fields.count < 10 or Directory.mountKindNative(fields) != "fuse.swagvault"
        {
            continue
        }

        let root = catch Directory.mountPointNative(line) { continue }
        if (path == root or Utf8.startsWith(path, Format.toString("%/", root))) and root.count > result.count
        {
            result = root
        }
    }

    return result
}

// Returns the number of the account that runs this process.
private func processAccount()->u32
{
    #[Swag.Trusted("The call gives a number")]
    {
        return Linux.getuid()
    }
}

// Opens the object of shared memory `name`, and gives its descriptor or a negative number.
private func openShared(name: *const String, flags: s32, permissions: u32)->s32
{
    #[Swag.Trusted("The name of a String ends with a zero")]
    {
        return Linux.shm_open(name.storage(), flags | Linux.O_CLOEXEC, permissions)
    }
}

// Asks for a lock of what `descriptor` has open without waiting, and gives the native result.
private func tryLockFile(descriptor, kind: s32)->s32
{
    #[Swag.Trusted("The call only takes numbers")]
    {
        return Linux.flock(descriptor, kind | Linux.LOCK_NB)
    }
}

// Maps the publication that `descriptor` has open, or gives null with the cause in `errno`.
private func mapPublication(descriptor, protection: s32)->maybe *MountPrivacyData
{
    #[Swag.Trusted("The system gives new pages of the size of the publication, that only 'unmapPublication' releases")]
    {
        let view = Linux.mmap(null, #sizeof(MountPrivacyData), protection, Linux.MAP_SHARED, descriptor, 0)
        return not view or cast(s64, view) == -1 ? null : assume cast(*MountPrivacyData, view)
    }
}

// Releases the pages that `mapPublication` gave.
private func unmapPublication(data: maybe *MountPrivacyData)
    where never locks
{
    #[Swag.Trusted("'mapPublication' gave these pages, and nobody uses them after this call")]
    {
        discard Linux.munmap(data, #sizeof(MountPrivacyData))
    }
}

internal func privacySharedName(channel: string)->String
    where never locks => Format.toString("/%.%", channel, processAccount())

internal impl MountPrivacyPublisher
{
    mtd openNative() fail
    {
        let name       = privacySharedName(.channel)
        let descriptor = openShared(ref name, Linux.O_RDWR | Linux.O_CREAT, 0x180)
        if descriptor < 0
        {
            try Errors.failLinuxError(Linux.errno())
        }

        defer if not .handle
        {
            Posix.close(descriptor)
        }

        var info: Linux.stat
        if Posix.status(descriptor, ref info) != 0
        {
            try Errors.failLinuxError(Linux.errno())
        }

        if info.st_uid != processAccount() or (info.st_mode & 0x3F) != 0
        {
            fail Errors.BadParameterError{}
        }

        // The kernel releases ownership after a crash. A new owner can safely reinitialize
        // an abandoned object, including a crash before its first snapshot was committed.
        if tryLockFile(descriptor, Linux.LOCK_EX) != 0
        {
            try Errors.failLinuxError(Linux.errno())
        }

        if Posix.setSize(descriptor, #sizeof(MountPrivacyData)) != 0
        {
            try Errors.failLinuxError(Linux.errno())
        }

        let data = mapPublication(descriptor, Linux.PROT_READ | Linux.PROT_WRITE)
        if not data
        {
            try Errors.failLinuxError(Linux.errno())
            return
        }

        .data   = data
        .handle = nativeFileHandle(descriptor)
        Atomic.exchange(ref data.sequence, 0)
    }

    mtd closeNative()
        where never locks
    {
        let name = privacySharedName(.channel)
        #[Swag.Trusted("The name of a String ends with a zero")]
        {
            discard Linux.shm_unlink(name.storage())
        }

        unmapPublication(.data)
        .data = null
        Posix.close(nativeFileDescriptor(.handle))
        .handle = null
    }
}

internal func readMountPrivacyNative(channel: string, result: *MountPrivacy)->bool
    where ends result.reader
{
    let name       = privacySharedName(channel)
    let descriptor = openShared(ref name, Linux.O_RDONLY, 0)
    if descriptor < 0
    {
        return false
    }

    var attached = false
    defer if not attached
    {
        Posix.close(descriptor)
    }

    var info: Linux.stat
    if Posix.status(descriptor, ref info) != 0 or
       info.st_size != #sizeof(MountPrivacyData) or
       info.st_uid != processAccount() or
       (info.st_mode & 0x3F) != 0
    {
        return false
    }

    let data = mapPublication(descriptor, Linux.PROT_READ)
    if not data
    {
        return false
    }

    defer if not attached
    {
        unmapPublication(data)
    }

    // An unlocked object has no live publisher, even if its last committed flags were public.
    if tryLockFile(descriptor, Linux.LOCK_SH) == 0
    {
        return false
    }

    if Linux.errno() != Linux.EAGAIN
    {
        return false
    }

    if (Atomic.get(ref data.flags) & 2) == 0 or not readMountPrivacyData(data, result)
    {
        return false
    }

    result.reader = Shared!{MountPrivacyReader}.create({nativeFileHandle(descriptor), data})
    attached      = true
    return true
}

internal func closeMountPrivacyReaderNative(reader: *MountPrivacyReader)
{
    unmapPublication(reader.data)
    Posix.close(nativeFileDescriptor(reader.handle))
}
