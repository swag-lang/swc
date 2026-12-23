#global internal
#global namespace X64

using Core

// Tells how the first function of a process is called, and how the process ends. For a Windows library, it tells
// what runs when a process loads it and unloads it.
struct ProcessStart
{
    entry: u32     // Function that the process runs, or none for a library
    exit:  u32 = NoValue     // Host function that ends the process, or none to ask the system

    initialize: u32 = NoValue     // Functions that the entry of a library runs
    finalize:   u32 = NoValue

    // The file can be loaded at any address, and writes its own addresses when it has no loader.
    isRelocatable: bool
}

// Compiles every function of `module` to code that can be put in a file.
//
// The code follows the C convention of `abi`: a function is called at its first byte, from anywhere.
// It uses no state but the module data, and nothing in it is written. A trap calls function `trap`,
// or runs an invalid instruction when there is none. With `process`, the code also holds the entry
// of a process, or the one that Windows calls in a library.
//
// `systemCalls` gives the number of the Linux system call that each host function is, or
// [[Compiler.NoValue]] for the function of a library. The process calls `fault`, if any, when the processor
// refuses an instruction: see [[Compiler.NativeOptions.fault]].
//
// At most `workers` threads take part, or one per processor when it is zero. The result does not depend
// on their number.
func generateNative(module: *const IrModule, abi: Abi, trap: u32, process: maybe *const ProcessStart, systemCalls: [..] const u32, contractFloats = false, workers = 0_u32, fault = NoValue)->Native.Code fail
{
    var emitter = Emitter{module: module, abi: abi, isNative: true, trap: trap, contractFloats: contractFloats}
    var result: #returntype
    emitter.begin()
    result.trap = Native.Range{0, emitter.asm.size()}
    emitFunctions(ref emitter, workers)
    result.functions.reserve(module.functions.count)
    for i in module.functions.count
    {
        result.functions.add(Native.Range{emitter.functions[i], emitter.sizes[i]})
    }

    if process and abi.kind == .Windows
    {
        result.start = process.entry == NoValue ? emitLibraryStart(ref emitter, process) : emitWindowsStart(ref emitter, process)
    }
    else if process
    {
        // A program that imports something has a loader, which writes the addresses.
        var hasLoader = process.exit != NoValue and systemCalls[process.exit] == NoValue
        for ref fixup in emitter.asm.fixups where fixup.kind == .Host
        {
            hasLoader = hasLoader or systemCalls[fixup.target] == NoValue
        }

        var handler: FaultHandler
        if fault != NoValue
        {
            handler = emitFaultHandler(ref emitter, fault)
        }

        result.start = emitLinuxStart(ref emitter, process, handler, process.isRelocatable and not hasLoader, ref result.relocations)
    }

    emitSystemCalls(ref emitter, systemCalls, ref result.systemCalls)
    emitter.asm.finish()
    if emitter.asm.code.count + emitter.pool.count * 8 > cast(u64, Swag.S32.Max)
    {
        fail Swag.SystemError{"the module does not fit in two gigabytes"}
    }

    resolveFixups(ref emitter, result.systemCalls.toSlice(), ref result.relocations)
    result.map       = #move emitter.map
    result.text      = #move emitter.asm.code
    result.constants = #move emitter.pool
    return result
}

// Writes every function in order.
//
// The code of a function is cut in parts that threads write, then joined.
private func emitFunctions(emitter: *Emitter, workers: u32)
{
    // Instructions of a part: enough to be worth a turn of a thread.
    const PartSize = 2000_u64

    let module = emitter.module
    var bounds: Array!{u32}
    var size   = PartSize
    for ref function, i in module.functions
    {
        if size >= PartSize
        {
            bounds.add(cast(u32, i))
            size = 0
        }

        size += function.code.count
    }

    let threads = workers ? workers : Hardware.processorCount()
    if threads < 2 or bounds.count < 2
    {
        for i in cast(u32, module.functions.count)
        {
            emitter.emit(i)
        }

        return
    }

    bounds.add(cast(u32, module.functions.count))
    var parts: Array!{CodePart}
    parts.resize(bounds.count - 1)
    var next: Swag.AtomicValue!{u64}
    Driver.forEachIndex(threads, threads, func|ref parts, ref bounds, ref next, emitter|(_: u64)
    {
        var writer = Emitter{module: emitter.module, abi: emitter.abi, isNative: true, isPart: true, trap: emitter.trap, contractFloats: emitter.contractFloats}
        writer.functions.resize(emitter.module.functions.count)
        writer.sizes.resize(emitter.module.functions.count)
        for
        {
            let index = next.add(1)
            if index >= parts.count
            {
                break
            }

            parts[index].build(ref writer, bounds[index], bounds[index + 1])
        }
    })

    for ref part in parts
    {
        part.join(emitter)
    }
}

// Tells where the code that the system runs for a signal is, or nothing.
private struct FaultHandler
{
    entry: u32     // Calls the fault function
    leave: u32     // Ends the signal
}

// Writes what the system runs when the processor refuses an instruction, and the table of the positions.
private func emitFaultHandler(emitter: *Emitter, fault: u32)->FaultHandler
{
    const EndSignal = 15_u64

    let asm = ref emitter.asm
    let end = asm.size()
    asm.alignCode()
    asm.need(16 * MaxInstruction)
    var result = FaultHandler{leave: asm.size()}
    asm.movImm(Rax, EndSignal)
    asm.systemCall()

    // The first three arguments are those of the handler.
    let place = emitter.pool.count * 8
    for ref row in emitter.map.lines
    {
        emitter.pool.add(cast(u64, row.position) << 32 | row.at)
    }

    emitter.pool.add(cast(u64, NoValue) << 32 | end)
    if emitter.pool.count & 1
    {
        emitter.pool.add(0)
    }

    result.entry = asm.size()
    asm.lea(true, Rcx, Mem{fix: .Pool, disp: cast(s32, place)})
    asm.movImm(R8, emitter.map.lines.count + 1)
    asm.lea(true, R9, Mem{fix: .Label, target: cast(u8, Routine.Trap)})
    asm.jumpTo(.Function, fault)
    return result
}

// Writes the calls that give the handler to the system.
private func emitFaultSetup(asm: *Assembler, handler: FaultHandler)
{
    const SetAction = 13_u64
    const Flags     = 0x0400_0004_u64     // The handler receives three arguments, and ends with `leave`

    // The address of a place of this code, which is already written.
    func address(asm: *Assembler, reg: Reg, place: u32)
    {
        asm.lea(true, reg, Mem{fix: .Pool})
        let fixup = asm.fixups.back()
        discard asm.fixups.popBack()
        deref cast(*u32, asm.code.storage() + fixup.at) = place - #wrap (fixup.at + 4)
    }

    asm.need(48 * MaxInstruction)
    asm.movImm(Rax, 0)
    asm.push(Rax)
    address(asm, Rax, handler.leave)
    asm.push(Rax)
    asm.movImm(Rax, Flags)
    asm.push(Rax)
    address(asm, Rax, handler.entry)
    asm.push(Rax)
    for signal in [11_u64, 7, 8]
    {
        asm.movImm(Rdi, signal)
        asm.mov(true, Rsi, Rsp)
        asm.movImm(Rdx, 0)
        asm.movImm(R10, 8)
        asm.movImm(Rax, SetAction)
        asm.systemCall()
    }

    asm.aluImm(.Add, true, regOperand(Rsp), 32)
}

// Writes the entry of a process, which gives its arguments to the entry function and exits with what
// it returns.
//
// The stack holds the number of arguments, then their addresses, and is aligned on 16 bytes.
private func emitLinuxStart(emitter: *Emitter, process: *const ProcessStart, handler: FaultHandler, writesAddresses: bool, relocations: *Array!{Native.Relocation})->Native.Range
{
    const ExitGroup = 231_u64

    let asm = ref emitter.asm
    asm.alignCode()
    asm.need(64 * MaxInstruction)
    let start = asm.size()
    if writesAddresses and emitter.module.relocations.count
    {
        emitSelfRelocation(emitter, relocations)
    }

    asm.movImm(Rbp, 0)
    if handler.entry != 0
    {
        emitFaultSetup(asm, handler)
    }

    asm.loadZero(3, Rdi, Mem{base: Rsp})
    asm.lea(true, Rsi, Mem{base: Rsp, disp: 8})
    asm.aluImm(.And, true, regOperand(Rsp), -16)
    asm.callTo(.Function, process.entry)
    switch emitter.module.functions[process.entry].returnType
    {
    case .Void: asm.movImm(Rdi, 0)
    case .I8:   asm.extend(false, 0, false, Rdi, regOperand(Rax))
    case .I16:  asm.extend(false, 1, false, Rdi, regOperand(Rax))
    default:    asm.mov(false, Rdi, Rax)
    }

    if process.exit == NoValue
    {
        asm.movImm(Rax, ExitGroup)
        asm.systemCall()
    }
    else
    {
        asm.callOperand(memOperand(Mem{fix: .Host, target: process.exit}))
    }

    asm.undefined()
    return Native.Range{start, asm.size() - start}
}

// Writes the entry of a Windows process, which exits with what the entry function returns.
//
// The system calls it as any function. The process lasts as long as one of its threads when it returns.
private func emitWindowsStart(emitter: *Emitter, process: *const ProcessStart)->Native.Range
{
    let asm = ref emitter.asm
    asm.alignCode()
    asm.need(16 * MaxInstruction)
    let start = asm.size()
    emitter.openCallFrame()
    asm.callTo(.Function, process.entry)
    let result = process.exit == NoValue ? Rax : Rcx
    switch emitter.module.functions[process.entry].returnType
    {
    case .Void: asm.movImm(result, 0)
    case .I8:   asm.extend(false, 0, false, result, regOperand(Rax))
    case .I16:  asm.extend(false, 1, false, result, regOperand(Rax))
    default:    asm.mov(false, result, Rax)
    }

    if process.exit != NoValue
    {
        asm.callOperand(memOperand(Mem{fix: .Host, target: process.exit}))
        asm.undefined()
        return Native.Range{start, asm.size() - start}
    }

    emitter.closeCallFrame()
    return Native.Range{start, asm.size() - start}
}

// Writes the function that Windows calls when a process loads or unloads a library, and when one of its threads
// starts or ends. The reason is in `edx`, and one is the answer that accepts the library.
private func emitLibraryStart(emitter: *Emitter, process: *const ProcessStart)->Native.Range
{
    const Unloaded = 0_s32
    const Loaded   = 1_s32

    let asm = ref emitter.asm
    asm.alignCode()
    asm.need(32 * MaxInstruction)
    let start = asm.size()
    emitter.openCallFrame()
    for reason in [Loaded, Unloaded]
    {
        let function = reason == Loaded ? process.initialize : process.finalize
        if function == NoValue
        {
            continue
        }

        // The answer of the first call stays far from both reasons, so that only one of them runs.
        asm.compareImm(2, regOperand(Rdx), reason)
        let isOther = asm.skipIf(.NotEqual)
        asm.callTo(.Function, function)
        asm.movImm(Rdx, 2)
        asm.bind(isOther)
    }

    asm.movImm(Rax, 1)
    emitter.closeCallFrame()
    return Native.Range{start, asm.size() - start}
}

// Writes the loop that adds the address of the file to each address in the module data, then protects
// the constants among them.
private func emitSelfRelocation(emitter: *Emitter, relocations: *Array!{Native.Relocation})
{
    const Protect  = 10_u64     // Number of `mprotect`
    const ReadOnly = 1_u64

    // lea reg, [place]
    func address(asm: *Assembler, relocations: *Array!{Native.Relocation}, reg: Reg, kind: Native.RelocationKind, addend = 0_s64)
    {
        asm.lea(true, reg, Mem{fix: .Data})
        let fixup = asm.fixups.back()
        discard asm.fixups.popBack()
        deref cast(*u32, asm.code.storage() + fixup.at) = 0
        relocations.add(Native.Relocation{fixup.at, 0, addend - 4, kind})
    }

    let asm  = ref emitter.asm
    let size = cast(s64, emitter.module.relocations.count * Elf.RelaSize)
    address(asm, relocations, Rdx, .Loaded)
    address(asm, relocations, Rcx, .Loaded, size)
    address(asm, relocations, Rdi, .Image)
    let loop = asm.size()
    asm.loadZero(3, Rax, Mem{base: Rdx, disp: 16})
    asm.alu(.Add, true, Rax, regOperand(Rdi))
    asm.loadZero(3, Rsi, Mem{base: Rdx})
    asm.store(3, Mem{base: Rdi, index: Rsi}, Rax)
    asm.aluImm(.Add, true, regOperand(Rdx), cast(s32, Elf.RelaSize))
    asm.alu(.Cmp, true, Rdx, regOperand(Rcx))
    asm.byte(0x75)
    asm.byte(cast #wrap(u8, loop - #wrap (asm.size() + 1)))

    address(asm, relocations, Rdi, .Protected)
    address(asm, relocations, Rsi, .ProtectedLimit)
    asm.alu(.Sub, true, Rsi, regOperand(Rdi))
    asm.movImm(Rdx, ReadOnly)
    asm.movImm(Rax, Protect)
    asm.systemCall()
}

// Writes a function for each system call that the code uses.
private func emitSystemCalls(emitter: *Emitter, numbers: [..] const u32, systemCalls: *Array!{Native.SystemCall})
{
    let asm = ref emitter.asm
    var isUsed: Array!{bool}
    isUsed.resize(emitter.module.hosts.count)
    for ref fixup in asm.fixups where fixup.kind == .Host
    {
        isUsed[fixup.target] = true
    }

    for number, i in numbers where number != NoValue and isUsed[i]
    {
        asm.alignCode()
        asm.need(4 * MaxInstruction)
        let start = asm.size()

        // The fourth argument is the only one whose register differs from the C convention.
        asm.mov(true, R10, Rcx)
        asm.movImm(Rax, number)
        asm.systemCall()
        asm.ret()
        systemCalls.add(Native.SystemCall{cast(u32, i), Native.Range{start, asm.size() - start}})
    }
}

// Makes an instruction that reads the address of a host function from its slot use a function of the
// code instead. Both forms have the same size. `at` is the displacement, `target` the function.
private func bindDirectly(code: [*] u8, at, target: u32)
{
    const CallSlot: [2] u8 = [0xFF, 0x15]
    const Call:     [2] u8 = [0x67, 0xE8]     // With a prefix that does nothing
    const Load             = 0x8B_u8
    const LoadAddress      = 0x8D_u8

    if code[at - 2] == Load
    {
        code[at - 2] = LoadAddress
    }
    else
    {
        Swag.assert(code[at - 2] == CallSlot[0] and code[at - 1] == CallSlot[1])
        code[at - 2] = Call[0]
        code[at - 1] = Call[1]
    }

    deref cast(*u32, code + at) = target - #wrap (at + 4)
}

// Writes the distances between functions, and lists the others in `relocations`.
private func resolveFixups(emitter: *Emitter, systemCalls: [..] const Native.SystemCall, relocations: *Array!{Native.Relocation})
{
    let code = emitter.asm.code.storage()
    var places: Array!{u32}
    places.resize(emitter.module.hosts.count)
    places.fill(NoValue)
    for ref it in systemCalls
    {
        places[it.host] = it.range.start
    }

    relocations.reserve(relocations.count + emitter.asm.fixups.count)
    for ref fixup in emitter.asm.fixups
    {
        // The field holds the addend, and counts from the end of its instruction.
        let field  = cast(*u32, code + fixup.at)
        let end    = fixup.at + 4 + fixup.trail
        let addend = cast(s64, cast #bit(s32, deref field)) - 4 - fixup.trail
        switch fixup.kind
        {
        case .Function, .Stub:
            deref field = deref field + #wrap emitter.functions[fixup.target] - #wrap end

        case .Label:
            deref field = deref field + #wrap emitter.routines[fixup.target] - #wrap end

        case .Pool:
            deref field = 0
            relocations.add(Native.Relocation{fixup.at, 0, addend, .Constants})

        case .Data:
            deref field = 0
            relocations.add(Native.Relocation{fixup.at, 0, addend, .Data})

        case .Host:
            if places[fixup.target] != NoValue
            {
                bindDirectly(code, fixup.at, places[fixup.target])
                break
            }

            deref field = 0
            relocations.add(Native.Relocation{fixup.at, fixup.target, addend, .Import})

        case .None, .Context, .CodeSize:
            unreachable
        }
    }
}

private impl Emitter
{
    // Room for the registers of a call, and what aligns the stack after the return address.
    const CallFrame = 40_s32

    // Starts a function that makes calls and keeps nothing.
    mtd openCallFrame()
    {
        .asm.aluImm(.Sub, true, regOperand(Rsp), CallFrame)
        .noteFrame(CallFrame + 8)
    }

    // Ends it and returns.
    mtd closeCallFrame()
    {
        .asm.aluImm(.Add, true, regOperand(Rsp), CallFrame)
        .noteFrame(8)
        .asm.ret()
    }
}
