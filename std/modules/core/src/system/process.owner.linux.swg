#global if #os == Swag.TargetOs.Linux
#global public
#global namespace Env
#global #[Swag.StrictSafety]

private func nativeProcess(handle: ProcessHandle)->*LinuxProcessState
    where result from handle
{
    #[Swag.Trusted("The handle of a process is the state that 'startProcessNative' made")]
    {
        return cast #unconst (*LinuxProcessState, unwrap handle)
    }
}

private func closeProcessPipe(handle: *ProcessHandle)
{
    if not deref handle
    {
        return
    }

    let fd = File.nativeFileDescriptor(deref handle)
    deref handle = null

    // Linux releases the descriptor even when close reports EINTR; never retry a reused number.
    Posix.close(fd)
}

// Reads at most the bytes of `destination`, and gives the native result.
private func readBytes(descriptor: s32, destination: [..] u8)->s64
{
    #[Swag.Trusted("The system writes no more than the bytes of the slice")]
    {
        return Linux.read(descriptor, destination.buffer, destination.count)
    }
}

// Writes the start of `bytes`, and gives the native result.
private func writeBytes(descriptor: s32, bytes: [..] const u8)->s64
{
    #[Swag.Trusted("The system reads no more than the bytes of the slice")]
    {
        return Linux.write(descriptor, bytes.buffer, bytes.count)
    }
}

// Runs one command of `fcntl` whose argument is a number, or none, and gives the native result.
private func control(descriptor, command: s32, argument = 0_s32)->s32
{
    #[Swag.Trusted("The commands of this file take a number and give one")]
    {
        return Linux.fcntl(descriptor, command, argument)
    }
}

private func readProcessPipe(pipe: *ProcessHandle, destination: [..] u8)->u64 fail
{
    if not deref pipe or destination.count == 0
    {
        return 0
    }

    let descriptor = File.nativeFileDescriptor(deref pipe)
    for
    {
        let count = readBytes(descriptor, destination)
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
        #[Swag.Trusted("The actions are initialized, and a literal ends with a zero")]
        {
            try checkSpawnError(Linux.posix_spawn_file_actions_addopen(actions,
                                                                       target,
                                                                       "/dev/null".buffer,
                                                                       target == 0 ? Linux.O_RDONLY : Linux.O_WRONLY,
                                                                       0))
        }

        return
    }

    var pipes: [2] s32
    #[Swag.Trusted("The system writes two numbers")]
    {
        try Errors.callLinux(null, Linux.pipe2(pipes.buffer, Linux.O_CLOEXEC))
    }

    deref parentEnd = File.nativeFileHandle(pipes[target == 0 ? 1 : 0])
    deref childEnd  = File.nativeFileHandle(pipes[target == 0 ? 0 : 1])

    // A caller may have closed fd 0/1/2. Keep sources out of the dup2 destination range.
    func normalize(handle: *ProcessHandle) fail
    {
        let fd = File.nativeFileDescriptor(deref handle)
        if fd >= 3
        {
            return
        }

        let replacement = try Errors.callLinux(null, control(fd, Linux.F_DUPFD_CLOEXEC, 3))
        closeProcessPipe(handle)
        deref handle = File.nativeFileHandle(cast(s32, replacement))
    }

    try normalize(parentEnd)
    try normalize(childEnd)
    let parent = File.nativeFileDescriptor(deref parentEnd)
    let flags  = cast(s32, try Errors.callLinux(null, control(parent, Linux.F_GETFL)))
    try Errors.callLinux(null, control(parent, Linux.F_SETFL, flags | Linux.O_NONBLOCK))

    #[Swag.Trusted("The actions are initialized, and the call only keeps two numbers")]
    {
        try checkSpawnError(Linux.posix_spawn_file_actions_adddup2(actions, File.nativeFileDescriptor(deref childEnd), target))
    }
}

// Starts the program that the first text of `arguments` names, and gives its number to `pid`.
//
// The child gets the texts of `environment`, or the environment of this process.
private func spawnProgram(pid: *s32, arguments: [..] String, environment: [..] String, inheritEnvironment: bool, actions: *Linux.posix_spawn_file_actions_t) fail
{
    // The system reads a list of texts as addresses that a null one ends.
    func addAddresses(table: *Array!{maybe [*] u8}, texts: [..] String)
        where table keeps texts
        where ends table
    {
        table.reserve(texts.count + 1)
        for ref text in texts
        {
            #[Swag.Trusted("The system reads each text up to its zero")]
            {
                table.add(text.storage())
            }
        }

        table.add(cast(maybe [*] u8, null))
    }

    Swag.assert(arguments.count)
    #[Swag.Trusted("A zero ends each text, a null address each table, and nothing changes them before the call returns")]
    {
        var argv, envp: Array!{maybe [*] u8}
        addAddresses(ref argv, arguments)
        var nativeEnvironment: maybe [*] const maybe [*] u8
        if inheritEnvironment
        {
            let address = try nativeEnvironmentAddress()
            nativeEnvironment = deref address
        }
        else
        {
            addAddresses(ref envp, environment)
            nativeEnvironment = envp.storage()
        }

        try checkSpawnError(Linux.posix_spawnp(pid, arguments[0].storage(), actions, null, argv.storage(), nativeEnvironment))
    }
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

    var environment: Array!{String}
    if info.environment
    {
        for name, value in info.environment.variables
        {
            environment.add(Format.toString("%=%", name.toString(), value.toString()))
        }
    }

    var actions: Linux.posix_spawn_file_actions_t
    #[Swag.Trusted("The system starts the actions")]
    {
        try checkSpawnError(Linux.posix_spawn_file_actions_init(ref actions))
    }

    defer
    {
        #[Swag.Trusted("The actions are started, and end here")]
        {
            discard Linux.posix_spawn_file_actions_destroy(ref actions)
        }
    }

    var directory: String
    if info.workingDirectory
    {
        directory = String.from(info.workingDirectory)
        #[Swag.Trusted("A zero ends the text of a 'String', and the actions keep a copy")]
        {
            try checkSpawnError(Linux.posix_spawn_file_actions_addchdir_np(ref actions, directory.storage()))
        }
    }

    var result: #returntype
    var childInput, childOutput, childError: ProcessHandle
    defer closeProcessPipe(ref childInput)
    defer closeProcessPipe(ref childOutput)
    defer closeProcessPipe(ref childError)
    try prepareProcessStream(ref actions, info.standardInput, 0, ref result.inputPipe, ref childInput)
    try prepareProcessStream(ref actions, info.standardOutput, 1, ref result.outputPipe, ref childOutput)
    try prepareProcessStream(ref actions, info.standardError, 2, ref result.errorPipe, ref childError)

    let state = try createProcessState()
    defer #fail freeProcessState(state)

    // Start the reaper before spawning, so no later close needs to allocate or start a thread.
    try ensureProcessReaperNative()
    try spawnProgram(ref state.pid, arguments.toSlice(), environment.toSlice(), not info.environment, ref actions)
    result.handle    = state
    result.processId = cast(u64, state.pid)
    return result
}

// Gives the count of bytes that a pipe has ready, and returns the native result.
private func countAvailable(descriptor: s32, count: *s32)->s32
{
    #[Swag.Trusted("This request writes one number")]
    {
        return Linux.ioctl(descriptor, Linux.FIONREAD, count)
    }
}

// Returns what `pipe` can give at once, at most `limit` bytes, and closes a pipe that ends.
internal func drainProcessPipe(pipe: *ProcessHandle, limit: u64)->String
{
    var result: #returntype
    if not deref pipe
    {
        return result
    }

    let fd = File.nativeFileDescriptor(deref pipe)
    var available: s32
    catch Errors.callLinux(null, countAvailable(fd, ref available))
    {
        closeProcessPipe(pipe)
        return result
    }

    // Probe an empty pipe once to distinguish EOF from temporarily unavailable data.
    var remaining = Math.min(Math.max(cast(u64, available), 1_u64), limit)
    var buffer: [4096] u8
    while remaining != 0
    {
        let count = catch readProcessPipe(pipe, buffer[until Math.min(remaining, buffer.count)]) { return result }
        if count == 0
        {
            return result
        }

        result.append(cast(string, buffer[until count]))
        remaining -= count
    }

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
    mtd closeStandardOutput()->void => closeProcessPipe(ref .outputPipe)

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

    internal mtd pollExitNative(milliseconds: u32) fail
    {
        let state    = nativeProcess(.handle)
        let blocking = milliseconds == Swag.U32.Max
        var slept    = false
        for
        {
            var status: s32
            let result = try Errors.callLinux(null, waitChild(state.pid, ref status, blocking ? 0 : Linux.WNOHANG))
            if result > 0 and hasProcessEnded(status)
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
        where ends .error
        where ends .output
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

        #[Swag.Trusted("The call takes two numbers")]
        {
            try Errors.callLinux(null, Linux.kill(nativeProcess(.handle).pid, Linux.SIGKILL))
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
        where ends .error
        where ends .output
    {
        discard try .writeStandardInputNative(data, wait: true)
    }

    // Writes currently accepted bytes to the child's Linux standard-input pipe.
    //
    // Returns the number of bytes accepted by the pipe, or zero when an empty slice was supplied
    // or the pipe would block. The caller owns unsent bytes and chooses when to retry. Raises an
    // error for an absent pipe or closed reader without changing process-wide SIGPIPE handling.
    mtd writeStandardInputAvailable(data: string)->u64 fail
        where ends .error
        where ends .output => try .writeStandardInputNative(data, wait: false)

    private mtd writeStandardInputNative(data: string, wait: bool)->u64 fail
    {
        if not .inputPipe
        {
            fail Errors.BadParameterError{"standard input is not redirected to a pipe"}
        }

        let fd = File.nativeFileDescriptor(.inputPipe)
        var signals: BrokenPipeGuard
        try checkSpawnError(signals.begin())
        var offset = 0_u64
        while offset < data.count
        {
            let written = writeBytes(fd, data[offset until offset + Math.min(data.count - offset, 0x7FFFF000_u64)])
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

                signals.discardBrokenPipe(error)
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
