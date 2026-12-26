#global if #os == Swag.TargetOs.Linux
#global namespace File
#global public
#global #[Swag.StrictSafety]

using Core.Errors

// Gives the permissions `mode` to the file `name`, and gives the native result.
private func changeMode(name: *const String, mode: u32)->s32
{
    #[Swag.Trusted("the path of a String ends with a zero")]
    {
        return Linux.chmod(name.storage(), mode)
    }
}

// Lets every account that can read `fullName` also execute it.
//
// Windows decides from the file extension, so the call only checks that the file exists there.
func makeExecutable(fullName: string) fail
{
    try Env.guardWrite(fullName)
    let name = try Path.nativePath(fullName)
    var status: Linux.stat
    try Errors.callLinux(fullName, Posix.pathStatus(Linux.AT_FDCWD, ref name, ref status))

    let mode = status.st_mode & 0xFFF
    try Errors.callLinux(fullName, changeMode(ref name, mode | ((mode & 0x124) >> 2)))
}

// Gives `staged` the permissions of `target` when that file exists.
internal func keepPermissions(target, staged: string) fail
{
    var status: Linux.stat
    let previous = try Path.nativePath(target)
    if Posix.pathStatus(Linux.AT_FDCWD, ref previous, ref status) != 0
    {
        return
    }

    try Env.guardWrite(staged)
    let name = try Path.nativePath(staged)
    try Errors.callLinux(staged, changeMode(ref name, status.st_mode & 0xFFF))
}
