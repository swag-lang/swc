#global if #os == Swag.TargetOs.Linux
#global namespace File
#global public

using Core.Errors

// Lets every account that can read `fullName` also execute it.
//
// Windows decides from the file extension, so the call only checks that the file exists there.
func makeExecutable(fullName: string) fail
{
    try Env.guardWrite(fullName)
    let name = String.from(fullName)
    var status: Linux.stat
    try Errors.callLinux(fullName, Linux.fstatat(Linux.AT_FDCWD, name.storage(), ref status, 0))

    let mode = status.st_mode & 0xFFF
    try Errors.callLinux(fullName, Linux.chmod(name.storage(), mode | ((mode & 0x124) >> 2)))
}

// Gives `staged` the permissions of `target` when that file exists.
internal func keepPermissions(target, staged: string) fail
{
    var status: Linux.stat
    let previous = String.from(target)
    if Linux.fstatat(Linux.AT_FDCWD, previous.storage(), ref status, 0) != 0
    {
        return
    }

    try Env.guardWrite(staged)
    let name = String.from(staged)
    try Errors.callLinux(staged, Linux.chmod(name.storage(), status.st_mode & 0xFFF))
}
