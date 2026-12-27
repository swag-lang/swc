#global if #os == Swag.TargetOs.Linux
#global internal
#global namespace Viewers.Picture.Worker

using Core

private const InputDescriptor  = 0_s32
private const OutputDescriptor = 1_s32
private const SeccompDeny      = Linux.SECCOMP_RET_ERRNO | cast(u32, Linux.EPERM)
private const CpuSoftSeconds   = 2_u64
private const CpuHardSeconds   = 3_u64

// The runtime reserves a 1 GiB allocator arena at startup. Bound the total address space above
// that reservation and cap writable data separately.
private const AddressSpaceBytes = 1536 * 1024 * 1024_u64
private const DataSpaceBytes    = 384 * 1024 * 1024_u64

private func limit(resource: s32, current, maximum: u64)->bool
{
    let limits = Linux.rlimit64{rlim_cur: current, rlim_max: maximum}
    return Linux.syscall(Linux.SYS_prlimit64, 0_s32, resource, ref limits, cast(maybe *void, null)) == 0
}

private func loadWord(offset: u32)->Linux.sock_filter => {Linux.BPF_LD | Linux.BPF_W | Linux.BPF_ABS, 0, 0, offset}
private func compare(value: u32, ifTrue, ifFalse: u8)->Linux.sock_filter => {Linux.BPF_JMP | Linux.BPF_JEQ | Linux.BPF_K, ifTrue, ifFalse, value}
private func decision(value: u32)->Linux.sock_filter => {Linux.BPF_RET | Linux.BPF_K, 0, 0, value}

private func verifyPipe(descriptor, access: s32, link: string)->bool
{
    var info: Linux.stat
    if Linux.fstat(descriptor, ref info) != 0 or (info.st_mode & Linux.S_IFMT) != Linux.S_IFIFO
    {
        return false
    }

    let flags = Linux.fcntl(descriptor, Linux.F_GETFL)
    if flags < 0 or (flags & (Linux.O_ACCMODE | Linux.O_NONBLOCK)) != access
    {
        return false
    }

    // The launcher grants one anonymous pipe in each direction. Reject paths, named FIFOs and
    // sockets, including when someone invokes the private mode outside the application.
    var target: [64] u8
    let count = Linux.readlinkat(Linux.AT_FDCWD, link.buffer, target.buffer, target.count)
    return count >= 8 and count < target.count and Memory.compare(target.buffer, "pipe:[".buffer, 6) == 0
}

// Installs kernel enforcement before any frame is read. No parser runs if a kernel feature or
// descriptor check fails. The application opens no document paths in this process.
func enterLinuxSandbox()->bool
{
    // Check the architecture of the worker, not that of the viewer's shaders.
    #assert(#arch == Swag.TargetArch.X86_64)

    if not verifyPipe(InputDescriptor, Linux.O_RDONLY, "/proc/self/fd/0") or
       not verifyPipe(OutputDescriptor, Linux.O_WRONLY, "/proc/self/fd/1") or
       Linux.syscall(Linux.SYS_close_range, 2_u32, Swag.U32.Max, 0_u32) != 0 or
       not limit(Linux.RLIMIT_CPU, CpuSoftSeconds, CpuHardSeconds) or
       not limit(Linux.RLIMIT_AS, AddressSpaceBytes, AddressSpaceBytes) or
       not limit(Linux.RLIMIT_DATA, DataSpaceBytes, DataSpaceBytes) or
       not limit(Linux.RLIMIT_CORE, 0, 0) or
       not limit(Linux.RLIMIT_FSIZE, 0, 0) or
       Linux.syscall(Linux.SYS_prctl, Linux.PR_SET_DUMPABLE, 0_u64, 0_u64, 0_u64, 0_u64) != 0 or
       Linux.syscall(Linux.SYS_prctl, Linux.PR_SET_NO_NEW_PRIVS, 1_u64, 0_u64, 0_u64, 0_u64) != 0
    {
        return false
    }

    // seccomp_data places the syscall number at 0, the architecture at 4 and its first argument
    // at 16. With other descriptors closed, the only I/O authority is stdin read and stdout write.
    var instructions: Array!{Linux.sock_filter}
    instructions.add(loadWord(cast(u32, #offsetof(Linux.seccomp_data.arch))))
    instructions.add(compare(Linux.AUDIT_ARCH_X86_64, 1, 0))
    instructions.add(decision(Linux.SECCOMP_RET_KILL_PROCESS))
    instructions.add(loadWord(cast(u32, #offsetof(Linux.seccomp_data.nr))))
    for number, descriptor in [Linux.SYS_read, Linux.SYS_write]
    {
        instructions.add(compare(cast(u32, number), 0, 4))
        instructions.add(loadWord(cast(u32, #offsetof(Linux.seccomp_data.args))))
        instructions.add(compare(cast(u32, descriptor), 0, 1))
        instructions.add(decision(Linux.SECCOMP_RET_ALLOW))
        instructions.add(decision(SeccompDeny))
    }

    // The allocator uses getpid to reuse its existing process-local page registry.
    for number in [Linux.SYS_brk, Linux.SYS_mmap, Linux.SYS_munmap, Linux.SYS_mprotect,
                   Linux.SYS_mremap, Linux.SYS_madvise, Linux.SYS_futex, Linux.SYS_clock_gettime,
                   Linux.SYS_getpid, Linux.SYS_exit, Linux.SYS_exit_group, Linux.SYS_rt_sigreturn]
    {
        instructions.add(compare(cast(u32, number), 0, 1))
        instructions.add(decision(Linux.SECCOMP_RET_ALLOW))
    }

    instructions.add(decision(SeccompDeny))
    let program = Linux.sock_fprog{len: cast(u16, instructions.count), filter: instructions.storage()}

    // TSYNC can report a positive thread ID on failure. Only zero arms this worker.
    return Linux.syscall(Linux.SYS_seccomp, Linux.SECCOMP_SET_MODE_FILTER, Linux.SECCOMP_FILTER_FLAG_TSYNC, ref program) == 0
}

// No application or library teardown is needed for this disposable process.
func exitLinuxWorker(status: ExitStatus)
{
    discard Linux.syscall(Linux.SYS_exit_group, cast(s32, status))
    Env.exit(cast(s32, status))
}
