#global if #os == Swag.TargetOs.Linux
#global namespace Posix
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Gives the calls of the system that take a descriptor, a path or some bytes, with types that say what the system reads and writes.
//
// Each function returns the native result: a negative one leaves the cause in `errno`, as [[Core.Errors.callLinux]] expects. A descriptor
// is a number that the system checks, so that a wrong one is an error of the call and touches no storage of the program.

// Opens `path` from the directory `directory`. A file that the call creates has the permissions `permissions`.
func open(directory: s32, path: *const String, flags: s32, permissions = 0_u32)->s32
{
    #[Swag.Trusted("The path of a String ends with a zero")]
    {
        return Linux.openat(directory, path.storage(), flags, permissions)
    }
}

// Closes `descriptor`. Do not call it again after an interrupted call, since the system releases the number in every case.
#[Swag.Discardable]
func close(descriptor: s32)->s32
{
    #[Swag.Trusted("The call only takes a number")]
    {
        return Linux.close(descriptor)
    }
}

// Reads at most the size of `buffer`.
func read(descriptor: s32, buffer: [..] u8)->s64
{
    #[Swag.Trusted("The system writes no more than the count of the slice")]
    {
        return Linux.read(descriptor, buffer.buffer, buffer.count)
    }
}

// Reads at most the size of `buffer` from `offset`, without moving the position.
func readAt(descriptor: s32, buffer: [..] u8, offset: u64)->s64
{
    #[Swag.Trusted("The system writes no more than the count of the slice")]
    {
        return Linux.pread(descriptor, buffer.buffer, buffer.count, cast(s64, offset))
    }
}

// Writes at most the size of `buffer`.
func write(descriptor: s32, buffer: [..] const u8)->s64
{
    #[Swag.Trusted("The system reads no more than the count of the slice")]
    {
        return Linux.write(descriptor, buffer.buffer, buffer.count)
    }
}

// Writes at most the size of `buffer` at `offset`, without moving the position.
func writeAt(descriptor: s32, buffer: [..] const u8, offset: u64)->s64
{
    #[Swag.Trusted("The system reads no more than the count of the slice")]
    {
        return Linux.pwrite(descriptor, buffer.buffer, buffer.count, cast(s64, offset))
    }
}

// Reads the state of the entry `path` from the directory `directory` into `result`.
func pathStatus(directory: s32, path: *const String, result: *Linux.stat, flags = 0_s32)->s32
{
    #[Swag.Trusted("The path of a String ends with a zero, and the system writes one state")]
    {
        return Linux.fstatat(directory, path.storage(), result, flags)
    }
}

// Reads the state of what `descriptor` has open into `result`.
func status(descriptor: s32, result: *Linux.stat)->s32
{
    #[Swag.Trusted("The system writes one state")]
    {
        return Linux.fstat(descriptor, result)
    }
}

// Gives the size `size` to the file that `descriptor` has open.
func setSize(descriptor: s32, size: u64)->s32
{
    #[Swag.Trusted("The call only takes numbers")]
    {
        return Linux.ftruncate(descriptor, cast(s64, size))
    }
}
