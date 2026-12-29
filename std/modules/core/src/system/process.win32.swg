#global if WINDOWS
#global public
#global namespace Env
#global #[Swag.StrictSafety]

using Win32, Core.Errors, StrConv

// Windows environment names compare without regard to case.
internal func processEnvironmentStoredName(name: string)->String
    where never locks => String.toUpper(name)

// Exits the current process, reporting `exitCode` to whoever waits on it.
//
// The code is signed like everywhere else exit codes travel — [[Core.Env.Process.waitForExit]],
// [[Core.Env.Process.exitCode]], [[Core.Env.Process.kill]] — and is reinterpreted at the
// system boundary.
func exit(exitCode: s32)
{
    #[Swag.Trusted("The call takes one number")]
    {
        ExitProcess(cast #bit (u32, exitCode))
    }
}

// Returns the environment variables of the current process.
//
// This is a snapshot: changing the returned value does not change the environment of the
// current process, only what a child started with it inherits.
func currentEnvironment()->ProcessEnvironment
{
    var result: #returntype

    // The block is a run of zero-terminated 'name=value' strings closed by an empty one. An
    // entry whose name is empty records a per-drive current directory instead of a variable,
    // and the system rebuilds those for a child on its own.
    let block  = copyEnvironmentBlock()
    var offset = 0_u64
    while offset < block.count
    {
        let start = offset
        while block[offset] != 0
        {
            offset += 1
        }

        let entry = Utf8.fromUtf16(block[start until offset])
        offset += 1

        let text      = entry.toString()
        let separator = Utf8.indexOf(entry.toSlice(), "=")
        if separator != Swag.U64.Max and separator != 0
        {
            result.set(text[until separator], text[separator + 1 to])
        }
    }

    return result
}

// Returns the entries of the environment, each one with its zero, or nothing when the system gives none.
private func copyEnvironmentBlock()->Array!{u16}
{
    var result: #returntype
    #[Swag.Trusted("The block is entries that end with a zero, then an empty one, and stays whole until this function gives it back")]
    {
        let block = GetEnvironmentStringsW()
        if not block
        {
            return result
        }

        defer discard FreeEnvironmentStringsW(block)
        var count = 0_u64
        while block[count] != 0
        {
            count += Utf16.lengthZeroTerminated(block + count) + 1
        }

        result.add(Swag.makeSlice(cast([*] const u16, block), count))
    }

    return result
}

// Returns the value of the environment variable `name` in the current process.
//
// Answers an empty string when the variable is unset or its name is invalid; a variable holding
// nothing is indistinguishable from either case. Read [[Core.Env.currentEnvironment]] instead
// when that difference matters, or when more than a couple of variables are wanted.
func variable(name: string)->String
{
    if not validEnvironmentVariableName(name)
    {
        return ""
    }

    let name16 = Utf16.toZeroTerminated(name)
    let needed = readVariable(name16.toSlice(), [])
    if not needed
    {
        return ""
    }

    var buffer: Array!{u16}
    buffer.resize(needed)

    let written = readVariable(name16.toSlice(), buffer.toSlice())
    if not written or written >= needed
    {
        return ""
    }

    return Utf8.fromUtf16(buffer.toSlice()[until written])
}

// Reads the variable whose name ends `name` with a zero, and gives the native result: the count of units written, or the count needed.
private func readVariable(name: [..] const u16, destination: [..] u16)->u32
{
    Swag.assert(name.count and name[name.count - 1] == 0)
    #[Swag.Trusted("A zero ends the name, and the system writes no more than the units of the slice")]
    {
        return GetEnvironmentVariableW(name.buffer, destination.count ? destination.buffer : null, cast(u32, destination.count))
    }
}

internal func setVariableNative(name: string, value: string) fail
{
    let name16  = Utf16.toZeroTerminated(name)
    let value16 = Utf16.toZeroTerminated(value)
    #[Swag.Trusted("'Utf16.toZeroTerminated' ended both texts with a zero")]
    {
        if not SetEnvironmentVariableW(name16.buffer, value16.buffer)
        {
            try failWinError(GetLastError())
        }
    }
}

internal func removeVariableNative(name: string) fail
{
    let name16 = Utf16.toZeroTerminated(name)
    #[Swag.Trusted("'Utf16.toZeroTerminated' ended the name with a zero")]
    {
        if not SetEnvironmentVariableW(name16.buffer, null)
        {
            try failWinError(GetLastError())
        }
    }
}

// Serializes one argument using the Windows C-runtime command-line grammar.
//
// A value holding a space, a tab or a quote is wrapped, and the backslashes in front of a
// wrapping quote are doubled, which is what the command-line grammar needs to give the child the
// string that was passed here. Use it for any argument that comes from a path or from input
// rather than from a literal; [[Core.Env.joinArguments]] does it for a whole list.
func quoteArgument(value: string)->String
    where never locks
{
    var result: #returntype
    appendQuoted(ref result, value)
    return result
}

// Serializes an argument vector using the Windows C-runtime command-line grammar.
//
// Normal process calls pass the vector directly in [[Core.Env.StartInfo.arguments]]. This helper
// is for native interoperability with that grammar; it does not escape cmd.exe shell syntax.
func joinArguments(arguments: [..] const string)->String
{
    var result: #returntype
    for argument, index in arguments
    {
        if index != 0
        {
            result.append(" ")
        }

        appendQuoted(ref result, argument)
    }

    return result
}

private func appendQuoted(commandLine: *String, argument: string)
    where never locks
{
    var mustQuote = argument.count == 0
    for c in argument where c == ' ' or c == '\t' or c == '"'
    {
        mustQuote = true
        break
    }

    if not mustQuote
    {
        commandLine.append(argument)
        return
    }

    commandLine.append("\"")

    var slashes = 0_u64
    for c in argument
    {
        if c == '\\'
        {
            slashes += 1
            continue
        }

        // A run of backslashes is literal unless a quote follows it, where the grammar reads
        // each pair as one backslash; doubling the run is what keeps the pairs balanced.
        if c == '"'
        {
            for _ in slashes * 2 + 1
            {
                commandLine.append("\\")
            }

            commandLine.append("\"")
        }
        else
        {
            for _ in slashes
            {
                commandLine.append("\\")
            }

            commandLine.append(c)
        }

        slashes = 0
    }

    for _ in slashes * 2
    {
        commandLine.append("\\")
    }

    commandLine.append("\"")
}

// Returns `path` written with the separator Windows programs expect.
//
// The path helpers of the library produce the portable separator, and the system itself takes
// either one, but a started program reads its own path back from the command line and some
// refuse it there. Translating at the boundary keeps that from being every caller's problem.
internal func nativePath(path: string)->String
{
    var result = String.from(path)
    result.replace("/", "\\")
    return result
}

// Closes `handle` and clears it, so a repeated release is a no-op.
private func releaseHandle(handle: *ProcessHandle)
{
    let native = cast(HANDLE, deref handle)
    if not native
    {
        return
    }

    WinApi.closeHandle(native)
    deref handle = null
}

// Prepares one standard stream of the child and returns the handle it is given.
//
// `parentEnd` receives the end the current process keeps, and stays null unless the stream is
// piped. `ownedChildEnd` receives the end the caller has to release once the child owns its own
// copy, which an inherited handle is deliberately not part of. `anyRedirection` is what forces
// an inherited stream to be named explicitly: the system takes the three handles as a set, so a
// stream left out of it would reach the child as no stream at all.
private func prepareChildStream(redirection: StreamRedirection, parentEnd, ownedChildEnd: *ProcessHandle, standardHandle: DWORD, anyRedirection: bool, childWrites: bool)->ProcessHandle fail
{
    func inheritableAttributes()->SECURITY_ATTRIBUTES
    {
        var result: #returntype
        #[Swag.Trusted("The size is the one of the struct, and it shows no descriptor")]
        {
            result.nLength        = #sizeof(SECURITY_ATTRIBUTES)
            result.bInheritHandle = TRUE
        }

        return result
    }

    // Creates one redirection pipe and hands each end to its side. Both ends are stored before
    // anything else can fail, so the caller releases them even when this reports an error.
    func createRedirectionPipe(parentEnd, childEnd: *ProcessHandle, childWrites: bool) fail
    {
        var attributes = inheritableAttributes()
        var readEnd, writeEnd: HANDLE
        #[Swag.Trusted("The system reads one description and writes two handles")]
        {
            try CreatePipe(ref readEnd, ref writeEnd, ref attributes, 0)
        }

        deref parentEnd = childWrites ? readEnd : writeEnd
        deref childEnd  = childWrites ? writeEnd : readEnd

        // Only the child's end may be inherited. A duplicate of this side living in the child
        // would hold the pipe open after the child exits, and the reader would never see the end.
        #[Swag.Trusted("The pipe above gave this handle")]
        {
            try SetHandleInformation(cast(HANDLE, deref parentEnd), HANDLE_FLAG_INHERIT, 0)
        }
    }

    // Normalizes a missing standard handle to null for a process detached from any console.
    func inheritableStandardHandle(which: DWORD)->HANDLE
    {
        #[Swag.Trusted("The call takes a number, and the handle belongs to the process until it ends")]
        {
            let handle = GetStdHandle(which)
            return handle == INVALID_HANDLE_VALUE ? null : handle
        }
    }

    // Opens the null device, which throws writes away and reads as an empty stream.
    func openNullDevice()->HANDLE fail
    {
        var attributes = inheritableAttributes()
        let name       = Utf16.toZeroTerminated("NUL")
        #[Swag.Trusted("'Utf16.toZeroTerminated' ended the name with a zero, and the system reads one description")]
        {
            return try CreateFileW(name.buffer,
                                   GENERIC_READ | GENERIC_WRITE,
                                   FILE_SHARE_READ | FILE_SHARE_WRITE,
                                   ref attributes,
                                   OPEN_EXISTING,
                                   0,
                                   null)
        }
    }

    switch #complete redirection
    {
    case .Pipe:
        try createRedirectionPipe(parentEnd, ownedChildEnd, childWrites)

    case .Discard:
        deref ownedChildEnd = try openNullDevice()

    case .Inherit:

        // A standard handle belongs to the current process. Naming it for the child must not
        // make this side responsible for closing it, or the stream would be taken away from
        // everyone still using it here.
        if anyRedirection
        {
            return inheritableStandardHandle(standardHandle)
        }
    }

    return deref ownedChildEnd
}

internal func startProcessNative(info: StartInfo)->Process fail
{
    // Builds the zero-terminated block of 'name=value' entries expected by CreateProcessW.
    // Windows reads the entries without regard to case, so sort them that way.
    func buildEnvironmentBlock(environment: *const ProcessEnvironment)->Array!{u16}
    {
        var entries: Array!{String}
        for name, value in environment.variables
        {
            entries.add(Format.toString("%=%", name.toString(), value.toString()))
        }

        entries.sort(func||(a, b) => Utf8.compare(a.toSlice(), b.toSlice(), .Latin1NoCase))

        var result: #returntype
        for entry in entries
        {
            result.add(Utf16.toZeroTerminated(entry.toString()).toSlice())
        }

        // One more zero closes the block. An empty environment still needs the two-zero
        // terminator, so add the first one explicitly when there are no entries.
        if entries.isEmpty()
        {
            result.add(0)
        }

        result.add(0)
        return result
    }

    var result: #returntype

    // The ends this side created for the child. Each is released as soon as the child has its
    // own copy: one left open here would hold a pipe open and its reader would never see the
    // end of the stream.
    var ownedInput, ownedOutput, ownedError: ProcessHandle
    defer releaseHandle(ref ownedInput)
    defer releaseHandle(ref ownedOutput)
    defer releaseHandle(ref ownedError)

    let anyRedirection = info.standardInput != .Inherit or
                         info.standardOutput != .Inherit or
                         info.standardError != .Inherit
    let childInput = try prepareChildStream(info.standardInput,
                                            ref result.inputPipe,
                                            ref ownedInput,
                                            STD_INPUT_HANDLE,
                                            anyRedirection,
                                            childWrites: false)
    let childOutput = try prepareChildStream(info.standardOutput,
                                             ref result.outputPipe,
                                             ref ownedOutput,
                                             STD_OUTPUT_HANDLE,
                                             anyRedirection,
                                             childWrites: true)
    let childError = try prepareChildStream(info.standardError,
                                            ref result.errorPipe,
                                            ref ownedError,
                                            STD_ERROR_HANDLE,
                                            anyRedirection,
                                            childWrites: true)

    // The executable is the first token of the command line, quoted so a path holding a space
    // stays one argument. Naming it there rather than through the application-name parameter
    // is what makes the system search the executable path for a bare name.
    let executable = nativePath(info.fileName)

    var commandLine: String
    commandLine.append("\"")
    commandLine.append(executable.toString())
    commandLine.append("\"")
    if info.nativeArguments
    {
        commandLine.append(" ")
        commandLine.append(info.nativeArguments)
    }
    else if info.arguments
    {
        for argument in info.arguments
        {
            commandLine.append(" ")
            appendQuoted(ref commandLine, argument)
        }
    }

    var directory16:  Array!{u16}
    var directoryPtr: LPCWSTR
    if info.workingDirectory
    {
        directory16  = Utf16.toZeroTerminated(nativePath(info.workingDirectory).toString())
        directoryPtr = directory16.toSlice().buffer
    }

    var environmentBlock: Array!{u16}
    var environmentPtr:   LPVOID
    var creationFlags = 0_u32
    if info.environment
    {
        environmentBlock = buildEnvironmentBlock(info.environment)
        environmentPtr   = cast(LPVOID, environmentBlock.toSlice().buffer)
        creationFlags    |= CREATE_UNICODE_ENVIRONMENT
    }

    var startup: STARTUPINFOW
    #[Swag.Trusted("The size is the one of the struct, whose addresses stay null, and the flags name the fields that are set")]
    {
        startup.cb = #sizeof(startup)
        if anyRedirection
        {
            startup.dwFlags    = STARTF_USESTDHANDLES
            startup.hStdInput  = cast(HANDLE, childInput)
            startup.hStdOutput = cast(HANDLE, childOutput)
            startup.hStdError  = cast(HANDLE, childError)
        }
    }

    // Nothing here decides whether a window appears for a program that draws its own; the flag
    // only stops the system from building a console, and the host process that draws it, for a
    // console child that has none to inherit.
    if not info.consoleWindow
    {
        creationFlags |= CREATE_NO_WINDOW
    }

    // Accounting and affinity both have to be in place before the first instruction runs: a job
    // only counts what a process does after it joins, and a pinned run that starts anywhere else
    // has already been measured on the wrong core. So the process is created suspended and
    // resumed below, once it has been placed.
    let placeBeforeStart = info.measureResources or info.affinityMask != 0
    if placeBeforeStart
    {
        creationFlags |= CREATE_SUSPENDED
    }

    let commandLine16 = Utf16.toZeroTerminated(commandLine.toString())
    var information: PROCESS_INFORMATION
    #[Swag.Trusted("A zero ends the command line and the directory, two end the block, and the system only writes in the command line, which nothing reads after")]
    {
        try CreateProcessW(null,
                           commandLine16.buffer,
                           null,
                           null,
                           anyRedirection ? TRUE : FALSE,
                           creationFlags,
                           environmentPtr,
                           directoryPtr,
                           ref startup,
                           ref information)
    }

    result.adoptStarted(information.hProcess, information.dwProcessId)

    defer WinApi.closeHandle(information.hThread)
    if placeBeforeStart
    {
        // A failed placement has no Process owner to return, so terminate the still-suspended
        // child instead of resuming it into an unobserved run.
        defer #fail
        {
            #[Swag.Trusted("The child is suspended, and its handle is open")]
            {
                discard catch TerminateProcess(cast(HANDLE, result.handle), 1)
                discard catch WaitForSingleObject(cast(HANDLE, result.handle), INFINITE)
            }
        }

        try result.placeStartedProcess(info)
        #[Swag.Trusted("The handle of the thread is open")]
        {
            if (try ResumeThread(information.hThread)) == Swag.U32.Max
            {
                try failWinError(GetLastError())
            }
        }
    }

    return result
}

// Gives the count of bytes that a pipe has ready, and returns whether the call succeeds.
private func countAvailable(handle: HANDLE, count: *DWORD)->bool
{
    #[Swag.Trusted("The system checks the handle and writes one number")]
    {
        return cast(bool, PeekNamedPipe(handle, null, 0, null, count, null))
    }
}

// Reads at most the bytes of `destination` from a pipe, and returns whether the call succeeds.
private func readPipe(handle: HANDLE, destination: [..] u8, count: *DWORD)->bool
{
    #[Swag.Trusted("The system checks the handle, and writes no more than the bytes of the slice")]
    {
        return cast(bool, ReadFile(handle, destination.buffer, cast(u32, destination.count), count, null))
    }
}

// Writes the start of `bytes` to a pipe, and gives the count of bytes written.
private func writePipe(handle: HANDLE, bytes: [..] const u8)->u32 fail
{
    var written: DWORD
    #[Swag.Trusted("The system checks the handle, and reads no more than the bytes of the slice")]
    {
        try WriteFile(handle, bytes.buffer, cast(u32, bytes.count), ref written, null)
    }

    return written
}

// Reads one record of the accounting of a job, and returns whether the call succeeds.
private func queryJob!{T}(job: HANDLE, kind: u32, result: *T)->bool
{
    #[Swag.Trusted("The system checks the handle, and writes no more than the size of the record")]
    {
        return cast(bool, QueryInformationJobObject(job, kind, cast(LPVOID, result), #sizeof(T), null))
    }
}

// Returns what `pipe` can give at once, at most `limit` bytes, and closes a pipe that ends.
internal func drainProcessPipe(pipe: *ProcessHandle, limit: u64)->String
{
    var result: #returntype
    let handle = cast(HANDLE, deref pipe)
    if not handle
    {
        return result
    }

    var available: DWORD
    if not countAvailable(handle, ref available)
    {
        releaseHandle(pipe)
        return result
    }

    // Snapshot the available byte count: a descendant writing forever cannot trap this call.
    var remaining = Math.min(cast(u64, available), limit)
    var buffer: [4096] u8
    while remaining != 0
    {
        var read: DWORD
        if not readPipe(handle, buffer[until Math.min(remaining, buffer.count)], ref read) or not read
        {
            releaseHandle(pipe)
            return result
        }

        result.append(cast(string, buffer[until read]))
        remaining -= read
    }

    return result
}

impl Process
{
    // Records the process the system has just created.
    internal mtd adoptStarted(handle: ProcessHandle, processId: u64)
        where .handle keeps handle
    {
        .handle    = handle
        .processId = processId
    }

    // Puts a still-suspended process where `info` asks it to run, before it executes anything.
    internal mtd placeStartedProcess(info: StartInfo) fail
    {
        if info.measureResources
        {
            #[Swag.Trusted("The call takes a handle, which the system checks, and numbers")]
            {
                let job = CreateJobObjectW(null, null)
                if not job
                {
                    try failWinError(GetLastError())
                }

                .jobHandle = cast(ProcessHandle, job)
                try AssignProcessToJobObject(job, cast(HANDLE, .handle))
            }
        }

        if info.affinityMask != 0
        {
            #[Swag.Trusted("The call takes a handle, which the system checks, and numbers")]
            {
                try SetProcessAffinityMask(cast(HANDLE, .handle), info.affinityMask)
            }
        }
    }

    internal mtd closeNative()
    {
        releaseHandle(ref .handle)
        releaseHandle(ref .jobHandle)
        releaseHandle(ref .inputPipe)
        releaseHandle(ref .outputPipe)
        releaseHandle(ref .errorPipe)
    }

    // Returns what the process and everything it started consumed.
    //
    // Answers zero unless the process was started with `StartInfo.measureResources`. The figures
    // stay readable while this value holds the accounting group, which is until
    // [[Core.Env.Process.close]], so a caller reads them after waiting for the exit.
    mtd const resources()->ProcessResources
    {
        var result: #returntype
        if not .jobHandle
        {
            return result
        }

        var accounting: JOBOBJECT_BASIC_ACCOUNTING_INFORMATION
        if queryJob(cast(HANDLE, .jobHandle), JobObjectBasicAccountingInformation, ref accounting)
        {
            // A job reports its times in 100-nanosecond units.
            result.userTime     = Time.Duration.fromSeconds(cast(f64, accounting.TotalUserTime) / 10_000_000.0)
            result.kernelTime   = Time.Duration.fromSeconds(cast(f64, accounting.TotalKernelTime) / 10_000_000.0)
            result.processCount = accounting.TotalProcesses
        }

        var limits: JOBOBJECT_EXTENDED_LIMIT_INFORMATION
        if queryJob(cast(HANDLE, .jobHandle), JobObjectExtendedLimitInformation, ref limits)
        {
            result.peakMemory        = limits.PeakJobMemoryUsed
            result.peakProcessMemory = limits.PeakProcessMemoryUsed
        }

        return result
    }

    // Records the exit code the system reports for a process that has stopped.
    internal mtd collectExitCode() fail
    {
        var code: DWORD
        #[Swag.Trusted("The system checks the handle and writes one number")]
        {
            try GetExitCodeProcess(cast(HANDLE, .handle), ref code)
        }

        .status = cast #bit (s32, code)
        .exited = true
    }

    internal mtd pollExitNative(milliseconds: u32) fail
    {
        var status: DWORD
        #[Swag.Trusted("The call takes a handle, which the system checks, and numbers")]
        {
            status = try WaitForSingleObject(cast(HANDLE, .handle), milliseconds)
        }

        if status == WAIT_OBJECT_0
        {
            try .collectExitCode()
        }
    }

    internal mtd killNative() fail
    {
        try .kill(1)
    }

    // Returns whether this host implements process-tree resource accounting.
    func supportsResourceMeasurement()->bool => true

    // Requests the immediate termination of the process, which is then given `exitCode`.
    //
    // The request is asynchronous: the process is still there when this returns, so follow it
    // with [[Core.Env.Process.waitForExit]] to observe the exit and collect what the child left
    // in the captured streams. Killing a process that already exited does nothing.
    mtd kill(exitCode: s32) fail
    {
        if .exited or not .handle
        {
            return
        }

        #[Swag.Trusted("The call takes a handle, which the system checks, and numbers")]
        {
            try TerminateProcess(cast(HANDLE, .handle), cast #bit (u32, exitCode))
        }
    }

    // Writes `data` to the standard input of the process.
    //
    // Fails when standard input was not redirected to [[Core.Env.StreamRedirection.Pipe]], and
    // when the child has closed its end. Call [[Core.Env.Process.closeStandardInput]] after the
    // last write: a child reading to the end of its input waits forever otherwise.
    mtd writeStandardInput(data: string) fail
    {
        let handle = cast(HANDLE, .inputPipe)
        if not handle
        {
            fail BadParameterError{"standard input is not redirected to a pipe"}
        }

        var offset = 0_u64
        while offset < data.count
        {
            let size    = Math.min(data.count - offset, cast(u64, Swag.U32.Max))
            let written = try writePipe(handle, data[offset until offset + size])
            if not written
            {
                try failWinError(ERROR_NO_DATA)
            }

            offset += written
        }
    }

    internal mtd closeStandardInputNative()
    {
        releaseHandle(ref .inputPipe)
    }

    // Returns the current operating-system process identifier.
    func currentProcessId()->u64
        where never locks
    {
        #[Swag.Trusted("The call takes nothing and gives a number")]
        {
            return GetCurrentProcessId()
        }
    }

    // Returns the absolute path of the executable image for the current process.
    //
    // Fails when Windows cannot resolve the image path or the path exceeds the platform limit.
    func currentExecutablePath()->String fail
        where never locks
    {
        var buffer: [32768] u16
        var count:  u32
        #[Swag.Trusted("The system writes no more than the units of the buffer")]
        {
            count = GetModuleFileNameW(null, buffer.buffer, cast(u32, buffer.count))
            if not count
            {
                try failWinError(GetLastError())
            }
        }

        if count >= buffer.count
        {
            try failWinError(ERROR_INSUFFICIENT_BUFFER)
        }

        return Utf8.fromUtf16(buffer[until count])
    }

    // Returns the current operating-system thread identifier.
    func currentThreadId()->u64
        where never locks
    {
        #[Swag.Trusted("The call takes nothing and gives a number")]
        {
            return GetCurrentThreadId()
        }
    }

    // Copies the diagnostic name of a thread in the current process, or returns an empty string
    // if the thread is gone, unnamed, or the host does not expose a name.
    func threadName(threadId: u64)->String
    {
        if not threadId or threadId > Swag.U32.Max
        {
            return {}
        }

        #[Swag.Trusted("The names end with a zero, the type is the one of this function, and its text ends with a zero and stays whole until this gives it back")]
        {
            let module         = GetModuleHandleA(("kernelbase.dll").buffer)
            let getDescription = module ? NativeLibrary.loadFrom!{func(HANDLE, *LPWSTR)->s32}(module, "GetThreadDescription") : null
            if not getDescription
            {
                return {}
            }

            let thread = OpenThread(THREAD_QUERY_LIMITED_INFORMATION, FALSE, cast(u32, threadId))
            if not thread
            {
                return {}
            }

            defer discard CloseHandle(thread)
            if GetProcessIdOfThread(thread) != GetCurrentProcessId()
            {
                return {}
            }

            var buffer: LPWSTR
            if getDescription(thread, ref buffer) < 0 or not buffer
            {
                return {}
            }

            defer discard LocalFree(cast(HLOCAL, buffer))
            return Utf8.fromUtf16(Swag.makeSlice(buffer, Utf16.lengthZeroTerminated(buffer)))
        }
    }
}

// Windows handles need no background child-reaping service.
internal func shutdownProcessesNative() {}
