#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux

using Core

impl VolumeStorage
{
    // POSIX FileShare flags cannot exclude another writer. Keep an advisory inode lock on
    // the stream itself, before reading metadata; moving a hidden view keeps the same lock.
    // Multiple readers may coexist, but writable opens exclude every other Vault handle.
    mtd acquireLock(readOnly: bool) fail
    {
        let operation  = (readOnly ? Linux.LOCK_SH : Linux.LOCK_EX) | Linux.LOCK_NB
        let descriptor = try .stream.nativeFileDescriptor()
        #[Swag.Trusted("'flock' receives two numbers, and touches no memory of the program")]
        {
            if Linux.flock(descriptor, operation) != 0
            {
                fail volumeError(.AccessDenied, cast(u64, Linux.errno()))
            }
        }
    }
}
