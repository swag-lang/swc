#global if #os == Swag.TargetOs.Linux
#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

const SEEK_SET = 0_s32
const SEEK_CUR = 1_s32
const SEEK_END = 2_s32

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
{
    func getentropy(buffer: *void, length: u64)->s32
    func getpagesize()->s32
    func isatty(fd: s32)->s32
    func getuid()->u32
    func geteuid()->u32
    func getgid()->u32
    func getegid()->u32
    func gettid()->s32
    func getpid()->s32
    func getcwd(buf: maybe [*] u8, size: u64)->maybe [*] u8
    func readlinkat(dirfd: s32, pathname: [*] const u8, buf: [*] u8, bufsiz: u64)->s64
    func chdir(path: [*] const u8)->s32
    func unlinkat(dirfd: s32, pathname: [*] const u8, flags: s32)->s32
    func symlinkat(target: [*] const u8, newdirfd: s32, linkpath: [*] const u8)->s32
    func ftruncate(fd: s32, length: s64)->s32
    func dup2(oldfd, newfd: s32)->s32
    func pipe2(pipefd: [*] s32, flags: s32)->s32
    func read(fd: s32, buf: *void, count: u64)->s64

    // Reads from a byte offset without advancing the descriptor's file position.
    func pread(fd: s32, buf: *void, count: u64, offset: s64)->s64
    func lseek(fd: s32, offset: s64, whence: s32)->s64
    func fsync(fd: s32)->s32
    func write(fd: s32, buf: *const void, count: u64)->s64
    func pwrite(fd: s32, buf: *const void, count: u64, offset: s64)->s64
    func close(fd: s32)->s32
}
