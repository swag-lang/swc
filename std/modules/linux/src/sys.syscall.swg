#global if #os == Swag.TargetOs.Linux and #arch == Swag.TargetArch.X86_64
#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

const SYS_read              = 0_s64
const SYS_write             = 1_s64
const SYS_mmap              = 9_s64
const SYS_mprotect          = 10_s64
const SYS_munmap            = 11_s64
const SYS_brk               = 12_s64
const SYS_rt_sigreturn      = 15_s64
const SYS_mremap            = 25_s64
const SYS_madvise           = 28_s64
const SYS_getpid            = 39_s64
const SYS_fork              = 57_s64
const SYS_execve            = 59_s64
const SYS_exit              = 60_s64
const SYS_prctl             = 157_s64
const SYS_futex             = 202_s64
const SYS_clock_gettime     = 228_s64
const SYS_exit_group        = 231_s64
const SYS_prlimit64         = 302_s64
const SYS_seccomp           = 317_s64
const SYS_io_uring_setup    = 425_s64
const SYS_io_uring_enter    = 426_s64
const SYS_io_uring_register = 427_s64
const SYS_close_range       = 436_s64

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
func syscall(number: s64, arguments: ...)->s64
