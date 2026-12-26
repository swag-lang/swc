#global if #os == Swag.TargetOs.Linux
#global export
#global #[Swag.StrictSafety, Swag.NeverLocks]

// The glibc x86-64 pthread identity; it remains valid until a successful join.
alias pthread_t = u64

// C entry point passed to pthread_create; its result can be retrieved by pthread_join.
#[Swag.CallingConvention(.C)]
alias PthreadEntry = func(maybe *void)->maybe *void

#[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
{
    func pthread_create(thread: *pthread_t, attributes: maybe *const void, entry: PthreadEntry, argument: maybe *void)->s32
    func pthread_join(thread: pthread_t, result: maybe *maybe *void)->s32
    func pthread_tryjoin_np(thread: pthread_t, result: maybe *maybe *void)->s32
    func pthread_sigmask(how: s32, set: maybe *const sigset_t, oldset: maybe *sigset_t)->s32
    func pthread_self()->pthread_t
    func pthread_getschedparam(thread: pthread_t, policy: *s32, parameter: *sched_param)->s32
    func pthread_setschedparam(thread: pthread_t, policy: s32, parameter: *const sched_param)->s32
}
