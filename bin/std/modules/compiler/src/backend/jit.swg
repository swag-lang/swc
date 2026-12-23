#global public

using Core

// States why a compiled program stopped before its function returned.
enum JitStop: u8
{
    None     // It did not: the function returned
    Trap     // It ran a [[Compiler.IrOp.Trap]], or divided an integer by zero
    StackOverflow     // It used more stack than [[Compiler.JitOptions.stackSize]]
    Host     // The host asked for it with [[Compiler.JitProgram.stop]]
}

// Reports where a compiled program stopped, and why.
struct JitTrap
{
    public reason:   JitStop     // Why it stopped
    public code:     IrTrap      // What went wrong; only meaningful for a `Trap` and a `Host` stop
    public function: u32         // Index of the function in the module, zero for a `Host` stop
    public position: u32         // Byte offset in the source, zero except for a `Trap`
}

// Selects how a module is compiled.
struct JitOptions
{
    // Stack in bytes that one call from the host may use, or zero for no limit.
    //
    // Keep it below what the calling thread has left: past it, the system stops the process.
    public stackSize: u64 = 512 * 1024

    // Lets a multiplication and the addition that follows round once instead of twice.
    //
    // It is faster, and more precise, but the result differs from the one of the same program run
    // elsewhere. A function with [[Compiler.IrFunction.isStrictFloat]] is not concerned.
    public contractFloats: bool
}

// Holds a module compiled to machine code, in memory it owns.
//
// Every function can be called through [[Compiler.JitProgram.address]] with the C convention of
// the platform. A program that traps does not stop the process: the call returns zero at once, and
// [[Compiler.JitProgram.trap]] tells what happened.
//
// ```swag
// #[Swag.CallingConvention(.C)]
// alias Square = func(s64)->s64
//
// let program = try JitProgram.compile(ref module)
// let square  = cast(Square, program.address(0))
// let result  = square(12)
// let trap    = program.trap()
// if trap.reason != .None
// {
//     Console.println("stopped at ", trap.position)
// }
// ```
//
// A program has one copy of its global variables, and one thread of the host at a time can call it. The
// program can give the address of a function to the system, which calls it on other threads meanwhile:
// their stack has no limit but its own, and a trap there ends the call and is reported like any other.
// The addresses it gave are no longer valid once it is dropped.
#[Swag.NoCopy]
struct JitProgram
{
    private
    {
        memory:   ExecutableMemory
        context:  maybe *X64.Context
        entries:  Array!{u32}     // Offset of the entry of each function
        sites:    Array!{X64.TrapSite}
        faults:   Array!{Faults.FaultMap}     // One, at an address that does not change
        dataSize: u64
        codeSize: u64
        isOpen:   bool     // It calls foreign functions, which can start other threads
    }
}

// Every trap, by number.
private const TrapCodes: [12] IrTrap = [
    .Unreachable, .Assert, .Bounds, .DivideByZero, .Overflow, .NullAddress, .InvalidCast, .Domain, .WrongCase,
    .Breakpoint, .Uncaught, .BadAddress]

// Marks a stop asked by the host, above the numbers of the trap sites.
private const HostStop = 0x8000_0000_u32

impl JitProgram
{
    // Compiles every function of `module`, which is not needed afterwards.
    //
    // Fails when a host function has no address, when the program does not fit in two gigabytes, or
    // when the system refuses the memory. The module must be well formed: nothing checks it.
    func compile(module: *const IrModule, options: JitOptions = {})->JitProgram fail
    {
        return try compileFor(module, options, X64.abiOf(#os == Swag.TargetOs.Windows ? .Windows : .SystemV))
    }

    // Keeps the memory when other threads can still run the program: one that stopped did not wait for them.
    mtd opDrop()
    {
        for ref map in .faults
        {
            Faults.forget(map)
        }

        let context = .context
        if not .isOpen or context == null
        {
            return
        }

        if context.pending != 0 or Swag.atomicLoad(ref context.running) != 0
        {
            .memory.forget()
        }
    }

    // Returns the address of function `index`, to be called with the C convention.
    mtd const address(index: u32)->*const void => unwrap .memory.pages + .entries[index]

    // Returns the address of byte `offset` of the module data, where the global variables live.
    mtd const dataAddress(offset: u64)->*void
    {
        Swag.assert(offset <= .dataSize)
        return cast([*] u8, unwrap .context) + #sizeof(X64.Context) + offset
    }

    // Returns the size in bytes of the machine code, constants included.
    mtd const machineCodeSize()->u64 => .codeSize

    // Returns what stopped the last call from the host, if anything did.
    //
    // The next call forgets it, except for a call made while another one is running.
    mtd const trap()->JitTrap
    {
        let pending = .context!.pending
        if not pending
        {
            return {}
        }

        if pending & HostStop
        {
            return JitTrap{.Host, TrapCodes[pending & 0xFF], 0, 0}
        }

        let site = .sites[pending - 1]
        return JitTrap{site.reason == .StackOverflow ? .StackOverflow : .Trap, TrapCodes[site.code], site.function, site.position}
    }

    // Stops the program as soon as the running host function returns to it.
    //
    // This is how a function that the program calls reports an error. It has no effect outside of
    // such a call.
    mtd stop(code: IrTrap)
    {
        let context = unwrap .context
        if context.entry and not context.pending
        {
            context.pending = HostStop | cast(u32, code)
        }
    }

    // Compiles for the calling convention `abi`, which the host must then use for every call.
    internal func compileFor(module: *const IrModule, options: JitOptions, abi: X64.Abi)->JitProgram fail
    {
        for host in module.hosts
        {
            if not host.address and not host.isIndirect and not host.isWindows
            {
                fail Swag.SystemError{"a host function of the module has no address"}
            }
        }

        var emitter = X64.Emitter{module: module, abi: abi, checkStack: options.stackSize != 0, hasLines: true, contractFloats: options.contractFloats}
        for ref host in module.hosts
        {
            emitter.isOpen = emitter.isOpen or host.library.length != 0 or host.isIndirect or host.isWindows
        }

        emitter.begin()
        for i in module.functions.count
        {
            emitter.emit(cast(u32, i))
        }

        // The last site is for the faults of the processor.
        let codeEnd = emitter.asm.size()
        let site    = cast(u32, emitter.sites.count + 1)
        emitter.sites.add(X64.TrapSite{.Trap, 0, 0, 0})
        emitter.asm.finish()
        let layout = try X64.layOut(ref emitter, ExecutableMemory.pageSize())
        var result: #returntype
        result.memory = try ExecutableMemory.reserve(layout.size)
        let pages = unwrap result.memory.pages
        X64.link(ref emitter, layout, pages)
        try result.memory.protect(layout.data)

        result.context  = cast(*X64.Context, pages + layout.data)
        result.dataSize = module.data.count
        result.codeSize = layout.pool + emitter.pool.count * 8
        result.context.stackSize = options.stackSize
        result.isOpen   = emitter.isOpen
        result.entries.reserve(module.functions.count)
        for i in module.functions.count
        {
            result.entries.add(emitter.stubOf(cast(u32, i)))
        }

        result.sites = #move emitter.sites

        var map: Faults.FaultMap
        map.lines   = #move emitter.map.lines
        map.code    = cast(u64, pages)
        map.first   = module.functions.count ? emitter.functions[0] : codeEnd
        map.end     = codeEnd
        map.routine = emitter.routines[cast(u8, module.trapped != NoValue ? X64.Routine.Raise : X64.Routine.Trap)]
        map.site    = site
        map.known   = ref result.sites[site - 1]
        result.faults.add(#move map)
        Faults.remember(ref result.faults[0])
        return result
    }
}
