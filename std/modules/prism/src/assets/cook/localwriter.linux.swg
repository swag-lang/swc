#global if #os == Swag.TargetOs.Linux
#global internal
#global namespace Cook

using Swag, Core

// The open file description owns the lock, including when a process exits unexpectedly.
func tryLockLocalWriter(path: string)->File.FileStream fail
    => try tryLockLocal(path, Linux.LOCK_EX)

func tryLockLocalReader(path: string)->File.FileStream fail
    => try tryLockLocal(path, Linux.LOCK_SH)

private func tryLockLocal(path: string, operation: s32)->File.FileStream fail
{
    var file = try File.open(path, .OpenOrCreate, .ReadWrite, .ReadWrite)
    let fd = try file.nativeFileDescriptor()
    if Linux.flock(fd, operation | Linux.LOCK_NB) != 0
    {
        let error = Linux.errno()
        if error == Linux.EAGAIN or error == Linux.EINTR
        {
            return {}
        }

        try Errors.failLinuxError(error, path)
    }

    return #move file
}
