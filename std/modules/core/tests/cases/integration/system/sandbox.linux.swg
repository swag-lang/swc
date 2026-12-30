#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global private

#[Swag.TestTag("integration.sandbox")]
#test
{
    if not Env.isSandboxed()
    {
        return
    }

    let root = CoreTests.makeFilesystemTestPath("linux-sandbox-links")
    expect Directory.create(root)
    defer expect Directory.delete(root, recurse: true)
    Swag.require(Env.isInsideDirectory("/", root))
    Swag.require(Env.isInsideDirectory(root, Path.combine(root, "missing/../child")))
    Swag.require(not Env.isInsideDirectory(root, Path.combine(root, "../other")))

    // A task-owned native fixture outside the sandbox lets the test detect an escaped write
    // without risking unrelated files. Only the public operations below exercise the guard.
    const Template = "/tmp/swag-sandbox-outside-XXXXXX"
    var temporary: [128] u8
    for byte, index in Template
    {
        temporary[index] = byte
    }

    var created: maybe [*] u8
    #[Swag.Trusted("The template ends with a zero byte and has the room that mkdtemp writes")]
    {
        created = Linux.mkdtemp(temporary.buffer)
    }

    Swag.require(created == temporary.buffer)
    defer
    {
        #[Swag.Trusted("The template ends with a zero byte and has the room that mkdtemp writes")]
        {
            discard Linux.unlinkat(Linux.AT_FDCWD, temporary.buffer, Linux.AT_REMOVEDIR)
        }
    }

    var outside: string
    #[Swag.Trusted("The text that mkdtemp left in the buffer ends with a zero byte, and the buffer outlives the string")]
    {
        outside = cast(string, cast(cstring, temporary.buffer))
    }

    let marker = Path.combine(outside, "marker")
    var descriptor: s32
    #[Swag.Trusted("The path is a String, which ends with a zero byte and lives through the call")]
    {
        descriptor = Linux.openat(Linux.AT_FDCWD, marker.storage(), Linux.O_RDWR | Linux.O_CREAT | Linux.O_EXCL | Linux.O_CLOEXEC, 0x180_u32)
    }

    Swag.require(descriptor >= 0)
    defer
    {
        #[Swag.Trusted("The call takes only numbers")]
        {
            discard Linux.close(descriptor)
        }
    }

    defer
    {
        #[Swag.Trusted("The path is a String, which ends with a zero byte and lives through the call")]
        {
            discard Linux.unlinkat(Linux.AT_FDCWD, marker.storage(), 0)
        }
    }

    var written: s64
    #[Swag.Trusted("A literal ends with a zero byte and lasts as long as the program, and it has the four bytes that are written")]
    {
        written = Linux.write(descriptor, "keep".buffer, 4)
    }

    Swag.require(written == 4)

    let directoryLink = Path.combine(root, "directory-link")
    let fileLink      = Path.combine(root, "file-link")
    var linkedDirectory: s32
    #[Swag.Trusted("The path is a String, which ends with a zero byte and lives through the call")]
    {
        linkedDirectory = Linux.symlinkat(temporary.buffer, Linux.AT_FDCWD, directoryLink.storage())
    }

    var linkedFile: s32
    #[Swag.Trusted("The path is a String, which ends with a zero byte and lives through the call")]
    {
        linkedFile = Linux.symlinkat(marker.storage(), Linux.AT_FDCWD, fileLink.storage())
    }

    Swag.require(linkedDirectory == 0 and linkedFile == 0)
    Swag.require(not Env.isInsideDirectory(root, Path.combine(directoryLink, "marker")))
    Swag.require(Env.absolutePath(Path.combine(directoryLink, "..")) == Env.absolutePath("/tmp"))
    requireError(try File.writeAllText(Path.combine(directoryLink, "marker"), "escaped"), Errors.SandboxError)
    requireError(try File.delete(Path.combine(directoryLink, "marker")), Errors.SandboxError)
    expect File.delete(fileLink)
    expect Directory.delete(directoryLink, recurse: true)
    let retained = expect File.readAllText(marker)
    Swag.require(retained == "keep" and Directory.exists(outside))
}
