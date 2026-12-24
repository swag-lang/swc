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
        functions: HashTable!{u64, u32}     // Functions by address
        stackTop:  u64
        watch:     CallWatch
        watched:   Array!{u32}     // Host functions of the watch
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
            .why = "the system does not give the memory of its code"
            return {}
        }

        .code = #move program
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

    // Returns whether the run called nothing that can change its result. Only what the allocator of the runtime needs
    // is known not to: which pages the system gives, and who has them.
    mtd const isRepeatable(module: *const IrModule)->bool
    {
        for host, i in .watched where .watch.wasCalled(i)
        {
            if host >= .ownHosts or not isMemoryCall(module.hosts[host].name)
            {
                return false
            }
        }

        return .ownHosts != 0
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

        if .ownHosts != 0 and not .watch.open(module.hosts.count)
        {
            .ownHosts = 0
        }

        for ref host, i in module.hosts where not host.isIndirect and not host.isWindows
        {
            host.address = cast(*const void, ref missing)
            if host.library.length == 0
            {
                host.address = hostFunction(host.name) orelse host.address
            }
            else if isUsed[i]
            {
                if not .findForeign(host)
                {
                    return false
                }

                if .ownHosts != 0
                {
                    host.address = .watch.add(host.address)
                    .watched.add(cast(u32, i))
                }
            }
        }

        if .ownHosts != 0 and not .watch.close()
        {
            .why = "the system does not give the memory of its code"
            return false
        }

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
         "syscall",     // Only to wait for a lock, and to wake who waits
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
