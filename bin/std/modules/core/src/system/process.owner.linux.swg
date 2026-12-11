#global if #os == Swag.TargetOs.Linux
#global public
#global namespace Env

private func nativeProcess(handle: ProcessHandle)->*LinuxProcessState => cast #unconst (*LinuxProcessState, unwrap handle)

private func processPipeDescriptor(handle: ProcessHandle)->s32 => cast(s32, cast(u64, handle) - 1)
private func processPipeHandle(fd: s32)->ProcessHandle         => cast(ProcessHandle, cast(u64, fd) + 1)

private func closeProcessPipe(handle: *ProcessHandle)
{
    if not deref handle
    {
        return
    }

    let fd = processPipeDescriptor(deref handle)
    deref handle = null

    // Linux releases the descriptor even when close reports EINTR; never retry a reused number.
    discard Linux.close(fd)
}

private func readProcessPipe(pipe: *ProcessHandle, destination: [..] u8)->u64 fail
{
    if not deref pipe or destination.count == 0
    {
        return 0
    }

    let descriptor = processPipeDescriptor(deref pipe)
    for
    {
        let count = Linux.read(descriptor, destination.buffer, destination.count)
        if count >= 0
        {
            if count == 0
            {
                closeProcessPipe(pipe)
            }

            return cast(u64, count)
        }

        let error = Linux.errno()
        if error == Linux.EAGAIN
        {
            return 0
        }

        if error != Linux.EINTR
        {
            closeProcessPipe(pipe)
            try Errors.failLinuxError(error)
        }
    }
}

private func checkSpawnError(error: s32) fail
{
    if error != 0
    {
        try Errors.failLinuxError(error)
    }
}

private func prepareProcessStream(actions: *Linux.posix_spawn_file_actions_t, redirection: StreamRedirection, target: s32, parentEnd, childEnd: *ProcessHandle) fail
{
    if redirection == .Inherit
    {
        return
    }

    if redirection == .Discard
    {
        try checkSpawnError(Linux.posix_spawn_file_actions_addopen(actions,
                                                                   target,
                                                                   "/dev/null".buffer,
                                                                   target == 0 ? Linux.O_RDONLY : Linux.O_WRONLY,
                                                                   0))
        return
    }

    var pipes: [2] s32
    if Linux.pipe2(pipes.buffer, Linux.O_CLOEXEC) != 0
    {
        try Errors.failLinuxError(Linux.errno())
    }

    deref parentEnd = processPipeHandle(pipes[target == 0 ? 1 : 0])
    deref childEnd  = processPipeHandle(pipes[target == 0 ? 0 : 1])

    // A caller may have closed fd 0/1/2. Keep sources out of the dup2 destination range.
    func normalize(handle: *ProcessHandle) fail
    {
        let fd = processPipeDescriptor(deref handle)
        if fd >= 3
        {
            return
        }

        let replacement = Linux.fcntl(fd, Linux.F_DUPFD_CLOEXEC, 3_s32)
        if replacement < 0
        {
            try Errors.failLinuxError(Linux.errno())
        }

        closeProcessPipe(handle)
        deref handle = processPipeHandle(replacement)
    }

    try normalize(parentEnd)
    try normalize(childEnd)
    let parent = processPipeDescriptor(deref parentEnd)
    let flags  = Linux.fcntl(parent, Linux.F_GETFL)
    if flags < 0
    {
        try Errors.failLinuxError(Linux.errno())
    }

    if Linux.fcntl(parent, Linux.F_SETFL, flags | Linux.O_NONBLOCK) < 0
    {
        try Errors.failLinuxError(Linux.errno())
    }

    try checkSpawnError(Linux.posix_spawn_file_actions_adddup2(actions, processPipeDescriptor(deref childEnd), target))
}

internal func startProcessNative(info: StartInfo)->Process fail
{
    if info.nativeArguments or info.affinityMask != 0 or info.measureResources
    {
        try Errors.failLinuxError(Linux.ENOTSUP)
    }

    var arguments: Array!{String}
    arguments.add(String.from(info.fileName))
    if info.arguments
    {
        for argument in info.arguments
        {
            arguments.add(String.from(argument))
        }
    }

    var argv: Array!{maybe [*] u8}
    for ref argument in arguments
    {
        argv.add(argument.storage())
    }

    argv.add(cast(maybe [*] u8, null))

    var environment:       Array!{String}
    var envp:              Array!{maybe [*] u8}
    var nativeEnvironment: maybe [*] const maybe [*] u8
    if info.environment
    {
        for name, value in info.environment.variables
        {
            environment.add(Format.toString("%=%", name.toString(), value.toString()))
        }

        for ref entry in environment
        {
            envp.add(entry.storage())
        }

        envp.add(cast(maybe [*] u8, null))
        nativeEnvironment = envp.storage()
    }
    else
    {
        let address = try nativeEnvironmentAddress()
        nativeEnvironment = deref address
    }

    var actions: Linux.posix_spawn_file_actions_t
    try checkSpawnError(Linux.posix_spawn_file_actions_init(ref actions))
    defer discard Linux.posix_spawn_file_actions_destroy(ref actions)
    var directory: String
    if info.workingDirectory
    {
        directory = String.from(info.workingDirectory)
        try checkSpawnError(Linux.posix_spawn_file_actions_addchdir_np(ref actions, directory.storage()))
    }

    var result: #returntype
    var childInput, childOutput, childError: ProcessHandle
    defer closeProcessPipe(ref childInput)
    defer closeProcessPipe(ref childOutput)
    defer closeProcessPipe(ref childError)
    try prepareProcessStream(ref actions, info.standardInput, 0, ref result.inputPipe, ref childInput)
    try prepareProcessStream(ref actions, info.standardOutput, 1, ref result.outputPipe, ref childOutput)
    try prepareProcessStream(ref actions, info.standardError, 2, ref result.errorPipe, ref childError)

    let memory = Linux.calloc(1, #sizeof(LinuxProcessState))
    if not memory
    {
        try Errors.failLinuxError(Linux.ENOMEM)
    }

    let state     = cast(*LinuxProcessState, unwrap memory)
    var published = false
    defer
    {
        if not published
        {
            Linux.free(state)
        }
    }

    // Start the reaper before spawning, so no later close needs to allocate or start a thread.
    try ensureProcessReaperNative()
    try checkSpawnError(Linux.posix_spawnp(ref state.pid, arguments[0].storage(), ref actions, null, argv.storage(), nativeEnvironment))
    result.handle    = state
    result.processId = cast(u64, state.pid)
    published        = true
    return result
}

impl Process
{
    internal mtd closeNative()
    {
        closeProcessPipe(ref .inputPipe)
        closeProcessPipe(ref .outputPipe)
        closeProcessPipe(ref .errorPipe)
        if .handle
        {
            let state = nativeProcess(.handle)
            .handle = null
            releaseProcessNative(state)
        }
    }

    internal mtd closeStandardInputNative() => closeProcessPipe(ref .inputPipe)

    // Closes the Linux standard-output pipe and retains bytes already captured by ordinary waits.
    //
    // Repeated calls are safe.
    mtd closeStandardOutput() => closeProcessPipe(ref .outputPipe)

    // Reads currently available Linux standard-output bytes directly into `destination`.
    //
    // Returns zero when there are no bytes to read. `endOfStream` is set once the local pipe
    // has closed, including when output was never redirected. Direct reads do not fill the
    // [[Core.Env.Process.standardOutput]] capture. Drive direct reads before using waits or
    // [[Core.Env.Process.readAvailable]], which read into the captured streams.
    mtd readStandardOutputAvailable(destination: [..] u8, endOfStream: *bool)->u64 fail
    {
        let count = try readProcessPipe(ref .outputPipe, destination)
        deref endOfStream = not .outputPipe
        return count
    }

    internal mtd drainPipeNative(pipe: *ProcessHandle, text: *String, limit: u64)
    {
        if not deref pipe
        {
            return
        }

        let fd = processPipeDescriptor(deref pipe)
        var available: s32
        for
        {
            if Linux.ioctl(fd, Linux.FIONREAD, ref available) == 0
            {
                break
            }

            if Linux.errno() != Linux.EINTR
            {
                closeProcessPipe(pipe)
                return
            }
        }

        // Probe an empty pipe once to distinguish EOF from temporarily unavailable data.
        var remaining = Math.min(Math.max(cast(u64, available), 1_u64), limit)
        var buffer: [4096] u8
        while remaining != 0
        {
            let count = catch readProcessPipe(pipe, buffer[until Math.min(remaining, buffer.count)])
            {
                return
            }

            if count == 0
            {
                return
            }

            text.append(cast(string, buffer[until count]))
            remaining -= count
        }
    }

    internal mtd pollExitNative(milliseconds: u32) fail
    {
        let state    = nativeProcess(.handle)
        let blocking = milliseconds == Swag.U32.Max
        var slept    = false
        for
        {
            var status: s32
            let result = Linux.waitpid(state.pid, ref status, blocking ? 0 : Linux.WNOHANG)
            if result < 0
            {
                let error = Linux.errno()
                if error == Linux.EINTR
                {
                    continue
                }

                try Errors.failLinuxError(error)
            }

            if result > 0 and (Linux.WIFEXITED(status) or Linux.WIFSIGNALED(status))
            {
                state.pid = 0
                .status   = Linux.WIFEXITED(status) ? Linux.WEXITSTATUS(status) : 128 + Linux.WTERMSIG(status)
                .exited   = true
                return
            }

            if not blocking
            {
                if slept or milliseconds == 0
                {
                    return
                }

                Threading.Thread.sleep(Time.Duration.fromMilliseconds(milliseconds))
                slept = true
            }
        }
    }

    internal mtd killNative() fail
    {
        if .exited or not .handle
        {
            return
        }

        // Observe an already exited child first; a zombie still owns its PID until this wait.
        try .pollExitNative(0)
        if .exited
        {
            .captureExitOutput()
            return
        }

        let state = nativeProcess(.handle)
        if Linux.kill(state.pid, Linux.SIGKILL) != 0
        {
            try Errors.failLinuxError(Linux.errno())
        }
    }

    // Returns false: Linux does not yet implement the process-tree accounting contract.
    func supportsResourceMeasurement()->bool => false

    // Returns zero for an unmeasured Linux process; requesting measurement at start fails.
    mtd const resources()->ProcessResources => {}

    // Writes all bytes to the child's input, draining captured output when the pipe is full.
    //
    // Fails for an absent or closed input pipe. A closed reader raises an error without changing
    // process-wide SIGPIPE handling. Call closeStandardInput after the last write to send EOF.
    mtd writeStandardInput(data: string) fail
    {
        discard try .writeStandardInputNative(data, wait: true)
    }

    // Writes currently accepted bytes to the child's Linux standard-input pipe.
    //
    // Returns the number of bytes accepted by the pipe, or zero when an empty slice was supplied
    // or the pipe would block. The caller owns unsent bytes and chooses when to retry. Raises an
    // error for an absent pipe or closed reader without changing process-wide SIGPIPE handling.
    mtd writeStandardInputAvailable(data: string)->u64 fail => try .writeStandardInputNative(data, wait: false)

    private mtd writeStandardInputNative(data: string, wait: bool)->u64 fail
    {
        if not .inputPipe
        {
            fail Errors.BadParameterError{"standard input is not redirected to a pipe"}
        }

        let fd = processPipeDescriptor(.inputPipe)
        var blocked, previous, pending: Linux.sigset_t
        if Linux.sigemptyset(ref blocked) != 0 or Linux.sigaddset(ref blocked, Linux.SIGPIPE) != 0
        {
            try Errors.failLinuxError(Linux.errno())
        }

        try checkSpawnError(Linux.pthread_sigmask(Linux.SIG_BLOCK, ref blocked, ref previous))
        defer discard Linux.pthread_sigmask(Linux.SIG_SETMASK, ref previous, null)
        if Linux.sigpending(ref pending) != 0
        {
            try Errors.failLinuxError(Linux.errno())
        }

        let alreadyPending = Linux.sigismember(ref pending, Linux.SIGPIPE) == 1
        var broken         = false
        defer
        {
            if broken and not alreadyPending
            {
                var noWait: Linux.timespec
                while Linux.sigtimedwait(ref blocked, null, ref noWait) < 0 and Linux.errno() == Linux.EINTR {}
            }
        }

        var offset = 0_u64
        while offset < data.count
        {
            let written = Linux.write(fd, data.buffer + offset, Math.min(data.count - offset, 0x7FFFF000_u64))
            if written < 0
            {
                let error = Linux.errno()
                if error == Linux.EINTR
                {
                    continue
                }

                if error == Linux.EAGAIN
                {
                    if not wait
                    {
                        return 0
                    }

                    .readAvailable()
                    Threading.Thread.sleep(Time.Duration.fromMilliseconds(1))
                    continue
                }

                broken = error == Linux.EPIPE
                try Errors.failLinuxError(error)
            }

            if written == 0
            {
                try Errors.failLinuxError(Linux.EIO)
            }

            offset += cast(u64, written)
            if not wait
            {
                break
            }
        }

        return offset
    }
}
