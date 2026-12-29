#global if #os == Swag.TargetOs.Linux
#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

struct iovec
{
    public
    {
        iov_base: maybe [*] void
        iov_len:  u64
    }
}

#assert(#sizeof(iovec) == 16)

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
func writev(fd: s32, iov: [*] const iovec, iovcnt: s32)->s64

// Reads from a byte offset into several buffers while preserving the descriptor position.
// Returns the bytes read, or -1 with errno set on failure.
#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
func preadv(fd: s32, iov: [*] const iovec, iovcnt: s32, offset: s64)->s64
