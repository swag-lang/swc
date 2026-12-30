#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global private

// Procfs reports zero size even when a file can be read to EOF.
#[Swag.TestTag("integration.filesystem")]
#test
{
    const StatusPath = "/proc/self/status"
    const Prefix     = "Name:\t"
    let info = expect File.info(StatusPath)
    Swag.require(info.size == 0)

    let status = expect File.readAllBytes(StatusPath, maxBytes: 64 * 1024)
    Swag.require(status.count > Prefix.count)
    Swag.require(Slice.equals(status.toSlice()[until Prefix.count], Prefix))

    let strict     = expect File.readAllText(StatusPath)
    let permissive = expect File.readAllText(StatusPath, encoding: .Utf8)
    for text in [strict, permissive]
    {
        Swag.require(text.count > Prefix.count)
        Swag.require(Slice.equals(text.toSlice()[until Prefix.count], Prefix))
        Swag.require(text.endsWith("\n"))
        #[Swag.Trusted("The capacity is above the length in this expression, so the byte that follows the text is allocated")]
        {
            Swag.require(text.capacity > text.length and text.storage()[text.length] == 0)
        }
    }

    for limit in [0_u64, Prefix.count]
    {
        requireError(try File.readAllBytes(StatusPath, maxBytes: limit), Errors.OverflowError)
    }
}

// Some zero-size pseudo-files provide their response only when the first read buffer is large.
#[Swag.TestTag("integration.filesystem")]
#test
{
    const QueuePath = "/proc/sys/fs/inotify/max_queued_events"
    Swag.require((expect File.info(QueuePath)).size == 0)

    var text = expect File.readAllText(QueuePath)
    text.trim()
    let limit = expect StrConv.toU32(text.toString())
    Swag.require(limit > 1 and limit <= 65536)

    let bytes    = expect File.readAllBytes(QueuePath)
    var byteText = String.from(cast(string, bytes.toSlice()))
    byteText.trim()
    Swag.require(byteText == text)
}

#[Swag.TestTag("integration.filesystem")]
#test
{
    let path = CoreTests.makeFilesystemTestPath("linux-open-modes")
    defer if File.exists(path)
    {
        expect File.delete(path)
    }

    scope
    {
        var stream = expect File.open(path, .CreateNew, .ReadWrite, .Zero)
        expect stream.writeAll([11_u8, 22, 33])
        var flags: s32
        #[Swag.Trusted("The call takes only numbers")]
        {
            flags = Linux.fcntl(File.nativeFileDescriptor(stream.handle), Linux.F_GETFD)
        }

        Swag.require(flags >= 0 and (flags & Linux.FD_CLOEXEC) != 0)
        var collision: Swag.Error
        discard catch File.open(path, .CreateNew, .Write, .Zero) into collision
        let collisionError = assume cast(*const Swag.SystemError, collision.value())
        Swag.require(collisionError.errorID == cast(u64, Linux.EEXIST))
        var nested: Swag.Error
        discard catch File.openRead(Path.combine(path, "child")) into nested
        Swag.require(nested.value() is Errors.FileNotFoundError)
        Swag.require((assume cast(*const Errors.FileNotFoundError, nested.value())).nativeErrorID == cast(u64, Linux.ENOTDIR))
        let size = expect stream.size()
        Swag.require(size == 3)
    }

    scope
    {
        var stream   = expect File.open(path, .Append, .ReadWrite, .Zero)
        let position = expect stream.position()
        Swag.require(position == 3)
        expect stream.seek(.Begin, 1)
        expect stream.writeAll([44_u8])
    }

    let bytes = expect File.readAllBytes(path)
    Swag.require(bytes.count == 3 and bytes[0] == 11 and bytes[1] == 44 and bytes[2] == 33)
    for mode in [File.FileMode.Create, .Truncate]
    {
        requireError(try File.open(path, mode, .Read, .Read), Errors.BadParameterError)
    }

    let preserved = expect File.readAllBytes(path)
    Swag.require(Slice.equals(bytes.toSlice(), preserved.toSlice()))
    scope
    {
        var stream = expect File.open(path, .Truncate, .Write, .Inheritable)
        var flags: s32
        #[Swag.Trusted("The call takes only numbers")]
        {
            flags = Linux.fcntl(File.nativeFileDescriptor(stream.handle), Linux.F_GETFD)
        }

        Swag.require(flags >= 0 and (flags & Linux.FD_CLOEXEC) == 0)
        let size = expect stream.size()
        Swag.require(size == 0)
    }
}

#[Swag.TestTag("integration.filesystem")]
#test
{
    let path  = CoreTests.makeFilesystemTestPath("linux-posix-sharing")
    var first = expect File.open(path, .CreateNew, .ReadWrite, .Zero)
    defer if File.exists(path)
    {
        expect File.delete(path)
    }

    var second = expect File.open(path, .Open, .ReadWrite, .Zero)
    expect first.writeAll([71_u8, 73])
    expect File.delete(path)
    Swag.require(not File.exists(path))
    var bytes: [2] u8
    let read = expect second.readExact(bytes)
    Swag.require(read and bytes[0] == 71 and bytes[1] == 73)
}

#[Swag.TestTag("integration.filesystem")]
#test
{
    let path = CoreTests.makeFilesystemTestPath("linux-open-directory")
    expect Directory.create(path)
    defer expect Directory.delete(path)
    var failure: Swag.Error
    discard catch File.openRead(path) into failure
    let nativeError = assume cast(*const Swag.SystemError, failure.value())
    Swag.require(nativeError.errorID == cast(u64, Linux.EISDIR))
}

#[Swag.TestTag("integration.filesystem")]
#test
{
    let path = CoreTests.makeFilesystemTestPath("linux-create-modes")
    defer if File.exists(path)
    {
        expect File.delete(path)
    }

    for mode in [File.FileMode.Open, .Truncate]
    {
        var missing: Swag.Error
        discard catch File.open(path, mode, .ReadWrite, .Zero) into missing
        Swag.require(missing.value() is Errors.FileNotFoundError)
        let missingError = assume cast(*const Errors.FileNotFoundError, missing.value())
        Swag.require(missingError.nativeErrorID == cast(u64, Linux.ENOENT) and missingError.fileName == path.toString())
        Swag.require(not File.exists(path))
    }

    for mode in [File.FileMode.Append, .Create, .CreateNew, .OpenOrCreate]
    {
        var stream   = expect File.open(path, mode, .ReadWrite, .Zero)
        let position = expect stream.position()
        Swag.require(position == 0)
        expect stream.writeAll([19_u8, 23])
        stream.close()
        var replacement = expect File.open(path, .Create, .ReadWrite, .Zero)
        let size        = expect replacement.size()
        Swag.require(size == 0)
        replacement.close()
        expect File.delete(path)
    }
}

// Permission checks apply to new opens; a descriptor obtained earlier keeps its access.
#[Swag.TestTag("integration.filesystem")]
#test
{
    var owner: u32
    #[Swag.Trusted("The call takes nothing")]
    {
        owner = Linux.geteuid()
    }

    if owner == 0
    {
        return
    }

    var root = Path.combine(Env.getSpecialDirectory(.Temp), "swag-file-permissions-XXXXXX")
    #[Swag.Trusted("The template is a String, which ends with a zero byte and has the room that mkdtemp writes")]
    {
        Swag.require(Linux.mkdtemp(root.storage()) == root.buffer)
    }

    let folder = Path.combine(root, "restricted")
    let file   = Path.combine(root, "saved.txt")
    let child  = Path.combine(folder, "child.txt")
    defer
    {
        #[Swag.Trusted("The path is a String, which ends with a zero byte and lives through the call")]
        {
            discard Linux.chmod(folder.storage(), 0x1C0)
        }

        #[Swag.Trusted("The path is a String, which ends with a zero byte and lives through the call")]
        {
            discard Linux.chmod(file.storage(), 0x180)
        }

        expect Directory.delete(root, recurse: true)
    }

    expect Directory.create(folder)
    discard expect File.writeAllText(file.toString(), "saved")
    discard expect File.writeAllText(child.toString(), "child")

    var held = expect File.openRead(file.toString())
    #[Swag.Trusted("The path is a String, which ends with a zero byte and lives through the call")]
    {
        Swag.require(Linux.chmod(file.storage(), 0) == 0)
    }

    var bytes: [5]u8
    Swag.require(expect held.readExact(bytes) and cast(string, bytes) == "saved")
    held.close()
    var deniedRead: Swag.Error
    discard catch File.openRead(file.toString()) into deniedRead
    let readError = assume cast(*const Swag.SystemError, deniedRead.value())
    Swag.require(readError.errorID == cast(u64, Linux.EACCES) and File.exists(file.toString()))

    // Owner read only.
    #[Swag.Trusted("The path is a String, which ends with a zero byte and lives through the call")]
    {
        Swag.require(Linux.chmod(file.storage(), 0x100) == 0)
    }

    var deniedWrite: Swag.Error
    discard catch File.open(file.toString(), .Create, .Write, .Zero) into deniedWrite
    let writeError = assume cast(*const Swag.SystemError, deniedWrite.value())
    Swag.require(writeError.errorID == cast(u64, Linux.EACCES))
    Swag.require(expect File.readAllText(file.toString()) == "saved")

    // Owner read/search only.
    #[Swag.Trusted("The path is a String, which ends with a zero byte and lives through the call")]
    {
        Swag.require(Linux.chmod(folder.storage(), 0x140) == 0)
    }

    var deniedCreate: Swag.Error
    discard catch File.open(Path.combine(folder, "new.txt").toString(), .CreateNew, .Write, .Zero) into deniedCreate
    let createError = assume cast(*const Swag.SystemError, deniedCreate.value())
    Swag.require(createError.errorID == cast(u64, Linux.EACCES))
    Swag.require(not File.exists(Path.combine(folder, "new.txt").toString()))

    #[Swag.Trusted("The path is a String, which ends with a zero byte and lives through the call")]
    {
        Swag.require(Linux.chmod(folder.storage(), 0) == 0)
    }

    var deniedTraverse: Swag.Error
    discard catch File.openRead(child.toString()) into deniedTraverse
    let traverseError = assume cast(*const Swag.SystemError, deniedTraverse.value())
    Swag.require(traverseError.errorID == cast(u64, Linux.EACCES))
}
