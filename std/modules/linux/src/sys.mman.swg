#global if #os == Swag.TargetOs.Linux
#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

const PROT_NONE  = 0_s32
const PROT_READ  = 1_s32
const PROT_WRITE = 2_s32
const PROT_EXEC  = 4_s32

const MAP_SHARED    = 0x01_s32
const MAP_PRIVATE   = 0x02_s32
const MAP_ANONYMOUS = 0x20_s32
const MAP_POPULATE  = 0x8000_s32

const MFD_CLOEXEC = 1_u32

const MADV_PAGEOUT = 21_s32
const MS_SYNC      = 4_s32

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
{
    // Opens a POSIX shared-memory object, returning a descriptor or -1 with errno set.
    func shm_open(name: [*] const u8, flags: s32, mode: u32)->s32

    // Removes a POSIX shared-memory name; existing mappings remain valid until released.
    func shm_unlink(name: [*] const u8)->s32
    func memfd_create(name: [*] const u8, flags: u32)->s32
    func mmap(addr: maybe *void, length: u64, prot: s32, flags: s32, fd: s32, offset: s64)->maybe *void
    func munmap(addr: maybe *void, length: u64)->s32
    func msync(addr: *void, length: u64, flags: s32)->s32
    func madvise(addr: maybe *void, length: u64, advice: s32)->s32
}
