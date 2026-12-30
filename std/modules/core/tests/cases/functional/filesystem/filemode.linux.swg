#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global namespace File

using CoreTests

private func modeOf(path: string)->u32
{
    let name = String.from(path)
    var status: Linux.stat
    #[Swag.Trusted("The path is a String, which ends with a zero byte and lives through the call, and status is a stat of the size that the kernel writes")]
    {
        Swag.require(Linux.fstatat(Linux.AT_FDCWD, name.storage(), ref status, 0) == 0)
    }

    return status.st_mode & 0xFFF
}

// A name with a zero in it stops there for the system, which would change another file.
#test
{
    let root = CoreTests.makeFilesystemTestPath("filemode_zero")
    expect Directory.create(root)
    defer discard catch Directory.delete(root)
    let target = Path.combine(root, "victim")
    expect writeAllText(target, "text")

    let before = modeOf(target)
    var name   = String.from(target)
    name.append("\0suffix")
    requireError(try makeExecutable(name), Errors.InvalidFileNameError)
    Swag.require(modeOf(target) == before)

    expect makeExecutable(target)
    Swag.require(modeOf(target) == before | ((before & 0x124) >> 2))
}
