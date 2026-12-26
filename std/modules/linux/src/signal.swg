#global if #os == Swag.TargetOs.Linux
#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

const SIGKILL     = 9_s32
const SIGUSR1     = 10_s32
const SIGPIPE     = 13_s32
const SIGTERM     = 15_s32
const SIGCHLD     = 17_s32
const SIG_BLOCK   = 0_s32
const SIG_UNBLOCK = 1_s32
const SIG_SETMASK = 2_s32

// Opaque glibc x86-64 signal set; manipulate it through the native sigset functions.
struct sigset_t
{
    private storage: [16] u64
}

// Opaque glibc x86-64 signal information; optional when only the signal number is needed.
struct siginfo_t
{
    private storage: [16] u64
}

// glibc x86-64 sigaction layout, with the handler pointer in the first union slot.
struct sigaction_t
{
    public
    {
        handler:  maybe *void
        mask:     sigset_t
        flags:    s32
        padding:  u32
        restorer: maybe *void
    }
}

#assert(#sizeof(sigset_t) == 128)
#assert(#sizeof(siginfo_t) == 128)
#assert(#sizeof(sigaction_t) == 152)

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
{
    func sigemptyset(set: *sigset_t)->s32
    func sigaddset(set: *sigset_t, signal: s32)->s32
    func sigismember(set: *const sigset_t, signal: s32)->s32
    func sigpending(set: *sigset_t)->s32
    func sigtimedwait(set: *const sigset_t, info: maybe *siginfo_t, timeout: maybe *const timespec)->s32
    func kill(pid: s32, signal: s32)->s32
    func tgkill(pid: s32, tid: s32, signal: s32)->s32
    func sigaction(signal: s32, action: maybe *const sigaction_t, previous: maybe *sigaction_t)->s32
}
