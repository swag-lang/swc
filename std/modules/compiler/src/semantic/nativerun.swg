#global internal
#global namespace Semantic

using Core

// Runs an evaluation at compile time as machine code, once the interpreter found that it calls the system.
//
// The system can call the functions of the evaluation back, also from another thread, which an interpreter cannot
// offer. Nothing counts the instructions: what the system does has no limit either.
#[Swag.NoCopy]
struct NativeRun
{
    memory:   *CompilerMemory
    dataSize: u64        // Bytes of the data, with the result
    ownHosts: u32        // Number of host functions that the runtime calls, before those of the others, or zero when nobody asks which are called
    why:      String     // Why it could not start

    private
    {
        libraries: Array!{LoadedLibrary}     // They must stay longer than the code
        code:      JitProgram
        gates:     ExecutableMemory     // Notes the calls of the functions that can change the result, or that the next build must ask again
        gateCount: u64
        functions: HashTable!{u64, u32}     // Functions by address
        stackTop:  u64
    }
}

// The functions of the host do not receive the evaluation that calls them: the process runs one at a time.
private var g_Turn:    Swag.Mutex
private var g_Running: u64     // Address of the one that runs, or zero

// Bytes of stack that an evaluation can take, in a thread that has 8 MB.
private const StackLimit = 6 * 1024 * 1024_u64

// Bytes of stack for who reads the result, above the variables of the evaluation.
private const StackGap = 512 * 1024_u64

// Bytes that all the blocks of an evaluation can take.
private const BlockLimit = 1024_u64 * 1024 * 1024

private const NoCodeMemory = "the system does not give the memory of its code"

// What the gate of a function reads and writes.
private struct GateSlot
{
    isUsed:       u64
    target:       u64      // Address of the function
    asksSystem:   bool     // The next build can find something else
    isRepeatable: bool     // It cannot change the result of the evaluation
}

impl NativeRun
{
    // Waits until no other evaluation runs.
    mtd begin()
    {
        g_Turn.lock()
        g_Running = cast(u64, me)
    }

    // Frees the code, and lets another evaluation run.
    mtd end()
    {
        g_Running = 0
        .code     = {}
        g_Turn.unlock()
    }

    // Runs the first function of `module`, which has neither parameter nor result, and returns why it stopped.
    // [[why]] tells that it did not start.
    mtd run(module: *IrModule)->JitTrap
    {
        if not .findHosts(module)
        {
            return {}
        }

        var program = catch JitProgram.compile(module, {stackSize: StackLimit})
        {
            .why = NoCodeMemory
            return {}
        }

        // The program has its own data.
        .code       = #move program
        module.data = {}
        for i in cast(u32, module.functions.count)
        {
            .functions.add(cast(u64, .code.address(i)), i)
        }

        .runApart(cast(func(), .code.address(0)))
        return .code.trap()
    }

    // Runs a function far from the frame of the caller, which can then call others without losing the variables that
    // the function had.
    #[Swag.NoInline]
    private mtd runApart(entry: func())
    {
        var gap: [StackGap] u8
        .stackTop = cast(u64, ref gap)
        entry()
    }

    // Returns whether the evaluation asked the system for what the next build can find changed, such as a file.
    mtd const askedSystem()->bool
    {
        if .gateCount == 0
        {
            return false
        }

        let slots = cast([*] const GateSlot, unwrap .gates.pages)
        for i in .gateCount where slots[i].isUsed != 0 and slots[i].asksSystem
        {
            return true
        }

        return false
    }

    // Returns whether another run gives the same result. Only what the allocator of the runtime needs is known to change
    // nothing: which pages the system gives, and who has them. It is not known without [[ownHosts]].
    mtd const isRepeatable()->bool
    {
        if .ownHosts == 0 or .gateCount == 0
        {
            return .ownHosts != 0
        }

        let slots = cast([*] const GateSlot, unwrap .gates.pages)
        for i in .gateCount where slots[i].isUsed != 0 and not slots[i].isRepeatable
        {
            return false
        }

        return true
    }

    // Returns the address of a byte of the data.
    mtd const dataAddress(offset: u64)->*void => .code.dataAddress(offset)

    // Returns the function that starts at an address, or `NoValue`.
    mtd const functionAt(address: u64)->u32
    {
        let known = .functions.tryFind(address)
        return known != null ? known.value : NoValue
    }

    // Returns whether what an address leads to goes away with the evaluation.
    mtd const owns(address: u64)->bool
    {
        return .isAllowed(address, 0) or
               address - #wrap cast(u64, .dataAddress(0)) <= .dataSize or
               .isInStack(address, 0)
    }

    // Returns whether a range is in the stack of the evaluation, whose variables stay until [[end]].
    mtd const isInStack(address, size: u64)->bool
    {
        return address <= .stackTop and size <= .stackTop - address and .stackTop - address <= StackLimit
    }

    // Returns whether a range is in the memory of the allocator.
    mtd const isAllowed(address, size: u64)->bool
    {
        for block in .memory.blocks
        {
            let offset = address - #wrap cast(u64, block.buffer)
            if offset <= block.count and size <= block.count - offset
            {
                return true
            }
        }

        return false
    }

    // Gives an address to every function that has no code. Returns false when a library does not have one of those
    // that the evaluation names.
    private mtd findHosts(module: *IrModule)->bool
    {
        var isUsed: Array!{bool}
        isUsed.resize(module.hosts.count)
        for ref function in module.functions
        {
            for ref inst in function.code where inst.op == .CallHost or inst.op == .HostAddress
            {
                isUsed[inst.a] = true
            }
        }

        for ref host, i in module.hosts where not host.isIndirect and not host.isWindows
        {
            host.address = cast(*const void, ref missing)
            if host.library.length == 0
            {
                host.address = hostFunction(host.name) orelse host.address
            }
            else if isUsed[i] and not .findForeign(host)
            {
                return false
            }
        }

        var asked: Array!{u32}
        for ref host, i in module.hosts where isUsed[i] and
                                              host.library.length != 0 and
                                              not host.isIndirect and
                                              not host.isWindows and
                                              (.ownHosts != 0 or not staysInside(host.library, host.name))
        {
            asked.add(cast(u32, i))
        }

        return asked.isEmpty() or .addGates(module, asked.toSlice())
    }

    // Gives another address to functions of the system: a jump that first notes the call, and changes no register.
    private mtd addGates(module: *IrModule, hosts: [..] const u32)->bool
    {
        const GateSize = 32_u64
        let room = ExecutableMemory.toPages(hosts.count * #sizeof(GateSlot))
        let size = ExecutableMemory.toPages(hosts.count * GateSize)
        .gates = catch ExecutableMemory.reserve(room + size)
        {
            .why = NoCodeMemory
            return false
        }

        let pages = unwrap .gates.pages
        let slots = cast([*] GateSlot, pages)
        for index, i in hosts
        {
            let host = ref module.hosts[index]
            slots[i] = {target: cast(u64, host.address),
                        asksSystem: not staysInside(host.library, host.name),
                        isRepeatable: index < .ownHosts and isMemoryCall(host.name)}

            // mov byte [rip + isUsed], 1
            // jmp [rip + target]
            //
            // `syscall` with the number of the futexes, which the locks use, starts with:
            // cmp rdi, 202
            // je jmp
            let isAny    = host.name == "syscall"
            let start    = isAny ? 9_u64 : 0
            let code     = pages + room + i * GateSize
            let distance = cast(s32, room + i * GateSize + start - i * #sizeof(GateSlot))
            if isAny
            {
                let test: [9] u8 = [0x48, 0x81, 0xFF, 202, 0, 0, 0, 0x74, 7]
                Memory.copy(code, ref test, #sizeof(test))
            }

            let body = code + start
            body[0]                    = 0xC6
            body[1]                    = 0x05
            deref cast(*s32, body + 2) = -distance - 7
            body[6]                    = 1
            body[7]                    = 0xFF
            body[8]                    = 0x25
            deref cast(*s32, body + 9) = -distance + #offsetof(GateSlot.target) - 13
            host.address               = cast(*const void, code)
        }

        catch .gates.protect(size, room)
        {
            .why = NoCodeMemory
            return false
        }

        .gateCount = hosts.count
        return true
    }

    private mtd findForeign(host: *IrHostFunction)->bool
    {
        var place = 0_u64
        while place < .libraries.count and .libraries[place].name != host.library
        {
            place += 1
        }

        if place == .libraries.count
        {
            var handle = catch NativeLibrary.load(host.library)
            {
                .why = host.isShared ? Format.toString("only the library '%' holds the code of '%', which cannot run while the program is compiled", host.library, host.name) : Format.toString("the library '%' of the function '%' cannot be loaded", host.library, host.name)
                return false
            }

            .libraries.add(LoadedLibrary{host.library, #move handle})
        }

        host.address = .libraries[place].handle.symbol(host.name)
        if host.address == null
        {
            .why = Format.toString("the library '%' has no function '%'", host.library, host.name)
            return false
        }

        return true
    }
}

private func running()->maybe *NativeRun => cast(maybe *NativeRun, g_Running)

private func printValue(call: RuntimeCall, bits: u64)
{
    if let run = running()
    {
        appendPrinted(ref run.memory.printed, call, bits)
    }
}

// Returns whether the runtime calls a function of the system for its memory and for nothing else.
private func isMemoryCall(name: string)->bool
{
    switch name
    {
    case "mmap", "munmap", "mprotect", "madvise",
         "getpid",      // The allocator looks for a process that was copied
         "pthread_key_create", "pthread_key_delete", "pthread_getspecific", "pthread_setspecific",
         "pthread_self", "GetCurrentThreadId", "GetCurrentProcessId",
         "VirtualAlloc", "VirtualFree", "VirtualProtect",
         "TlsAlloc", "TlsFree", "TlsGetValue", "TlsSetValue",
         "FlsAlloc", "FlsFree", "FlsGetValue", "FlsSetValue",
         "AcquireSRWLockExclusive", "ReleaseSRWLockExclusive", "TryAcquireSRWLockExclusive",
         "AcquireSRWLockShared", "ReleaseSRWLockShared", "TryAcquireSRWLockShared":
        return true

    default: return false
    }
}

// Returns the function that stands for one that the compiler provides at compile time.
private func hostFunction(name: string)->maybe *const void
{
    switch name
    {
    case "Swag.__ReserveMemory": return cast(*const void, ref reserveMemory)
    case "Swag.__ReleaseMemory": return cast(*const void, ref releaseMemory)
    case "Swag.__ReadArguments": return cast(*const void, ref readArguments)
    case "Swag.__StopWithPanic": return cast(*const void, ref stopWithPanic)
    case "Swag.__ReportCheck":   return cast(*const void, ref reportCheck)
    case "Swag.__EndChecks":     return cast(*const void, ref endChecks)
    case "Swag.PrintText":       return cast(*const void, ref printText)
    case "Swag.PrintSigned":     return cast(*const void, ref printSigned)
    case "Swag.PrintUnsigned", "Swag.PrintAddress": return cast(*const void, ref printUnsigned)
    case "Swag.PrintFloat":      return cast(*const void, ref printFloat)
    case "Swag.PrintBool":       return cast(*const void, ref printBool)
    default: return null
    }
}

#[Swag.CallingConvention(.C)]
{
    private func missing()
    {
        if let run = running()
        {
            run.code.stop(.Unreachable)
        }
    }

    private func reserveMemory(_: u64, size: u64)->u64
    {
        let run = running()
        if run == null or size > BlockLimit - Math.min(run.memory.size, BlockLimit)
        {
            return 0
        }

        let block = cast([*] u8, Memory.alloc(size, alignment: 16))
        run.memory.size += size
        run.memory.blocks.add(Swag.makeSlice(block, size))
        return cast(u64, block)
    }

    private func releaseMemory(_: u64, address, size: u64)
    {
        let run = running()
        if run == null
        {
            return
        }

        for i in run.memory.blocks.count where cast(u64, run.memory.blocks[i].buffer) == address
        {
            run.memory.blocks.removeAt(i)
            run.memory.size -= size
            Memory.free(cast([*] u8, address), size)
            return
        }
    }

    private func printText(_: u64, text: [*] const u8, count: u64, _: u8)
    {
        if let run = running()
        {
            run.memory.printed.append(Swag.makeString(text, count))
        }
    }

    private func printSigned(_: u64, value: s64)   => printValue(.PrintSigned, cast #bit (u64, value))
    private func printUnsigned(_: u64, value: u64) => printValue(.PrintUnsigned, value)
    private func printFloat(_: u64, value: f64)    => printValue(.PrintFloat, cast #bit (u64, value))
    private func printBool(_: u64, value: bool)    => printValue(.PrintBool, value ? 1 : 0)

    // The compiler has no arguments to give.
    private func readArguments(_, _, _: u64)->u64 => 0

    private func reportCheck(_, text, count, file, fileCount: u64, line, column: u32)->u64
    {
        if let run = running()
        {
            run.memory.messages.add(messageOf(text, count, file, fileCount, line, column, .Check))
        }

        return 1
    }

    // Every check that does not hold is an error here.
    private func endChecks(_, _: u64) {}

    private func stopWithPanic(_, text, count, file, fileCount: u64, line, column, kind: u32)
    {
        let run = running()
        if run == null
        {
            return
        }

        var message = messageOf(text, count, file, fileCount, line, column, messageKindOf(kind))
        if message.kind == .Warning
        {
            run.memory.messages.add(#move message)
            return
        }

        run.memory.stop     = #move message
        run.memory.hasPanic = true
        run.code.stop(.Unreachable)
    }
}

private func messageOf(text, count, file, fileCount: u64, line, column: u32, kind: MessageKind)->CompilerMessage
{
    return {text: String.from(Swag.makeString(cast([*] const u8, text), count)),
            file: String.from(Swag.makeString(cast([*] const u8, file), fileCount)),
            line: line,
            column: column,
            kind: kind}
}

// Returns whether a function of the system gives nothing that the next build can find changed: it works on the memory, the
// threads and the errors of the process, or asks the clock, whose former answer a program keeps.
private func staysInside(library, name: string)->bool
{
    var isSystem: bool
    for known in ["libc.", "libpthread.", "kernel32", "ucrtbase", "msvcrt", "api-ms-win-core-synch"]
    {
        isSystem = isSystem or Utf8.startsWith(cast([..] const u8, library), known, .Latin1NoCase)
    }

    if not isSystem
    {
        return false
    }

    switch name
    {
    // Memory
    case "malloc", "calloc", "realloc", "free", "posix_memalign", "aligned_alloc", "mmap",
         "munmap", "mprotect", "madvise", "memcpy", "memmove", "memset", "memcmp", "strlen",
         "getpagesize", "VirtualAlloc", "VirtualFree", "VirtualProtect", "HeapAlloc",
         "HeapReAlloc", "HeapFree", "HeapSize", "GetProcessHeap", "LocalFree", "RtlCaptureContext":
        return true

    // Threads
    case "pthread_self", "pthread_create", "pthread_join", "pthread_detach", "pthread_key_create",
         "pthread_key_delete", "pthread_getspecific", "pthread_setspecific", "pthread_setname_np",
         "pthread_getschedparam", "pthread_setschedparam", "sched_yield", "nanosleep",
         "TlsAlloc", "TlsFree", "TlsGetValue", "TlsSetValue", "FlsAlloc", "FlsFree",
         "FlsGetValue", "FlsSetValue", "CreateThread", "CloseHandle", "GetCurrentThread",
         "GetCurrentThreadId", "SetThreadPriority", "SetThreadDescription", "SwitchToThread",
         "Sleep", "WaitForSingleObject", "AcquireSRWLockExclusive", "AcquireSRWLockShared",
         "ReleaseSRWLockExclusive", "ReleaseSRWLockShared", "TryAcquireSRWLockExclusive",
         "TryAcquireSRWLockShared", "SleepConditionVariableSRW", "WakeConditionVariable",
         "WakeAllConditionVariable", "WaitOnAddress", "WakeByAddressSingle", "WakeByAddressAll":
        return true

    // The process itself, which is another one at each build
    case "getpid", "GetCurrentProcess", "GetCurrentProcessId": return true

    // Errors
    case "__errno_location", "strerror", "GetLastError", "SetLastError": return true

    // The clock
    case "clock_gettime", "gettimeofday", "time", "gmtime_r", "localtime_r", "GetLocalTime",
         "GetSystemTime", "GetSystemTimeAsFileTime", "GetSystemTimePreciseAsFileTime",
         "QueryPerformanceCounter", "QueryPerformanceFrequency":
        return true

    default: return false
    }
}
