#global internal
#global namespace X64

using Core

// Tells how the first function of a process is called, and how the process ends.
struct ProcessStart
{
    entry: u32     // Function that the process runs
    exit:  u32 = NoValue     // Host function that ends the process, or none to ask the system
}

// Compiles every function of `module` to code that can be put in a file.
//
// The code follows the C convention of `abi`: a function is called at its first byte, from anywhere.
// It uses no state but the module data, and nothing in it is written. A trap calls function `trap`,
// or runs an invalid instruction when there is none. With `process`, the code also holds the entry
// of a Linux process.
func generateNative(module: *const IrModule, abi: Abi, trap: u32, process: maybe *const ProcessStart)->Native.Code fail
{
    var emitter = Emitter{module: module, abi: abi, isNative: true, trap: trap}
    var result: #returntype
    emitter.begin()
    result.functions.reserve(module.functions.count)
    for i in cast(u32, module.functions.count)
    {
        emitter.emit(i)
        let start = emitter.functions[i]
        result.functions.add(Native.Range{start, emitter.asm.size() - start})
    }

    if process
    {
        result.start = emitLinuxStart(ref emitter, process)
    }

    emitter.asm.finish()
    if emitter.asm.code.count + emitter.pool.count * 8 > cast(u64, Swag.S32.Max)
    {
        fail Swag.SystemError{"the module does not fit in two gigabytes"}
    }

    resolveFixups(ref emitter, ref result.relocations)
    result.text      = #move emitter.asm.code
    result.constants = #move emitter.pool
    return result
}

// Writes the entry of a process, which gives its arguments to the entry function and exits with what
// it returns.
//
// The stack holds the number of arguments, then their addresses, and is aligned on 16 bytes.
private func emitLinuxStart(emitter: *Emitter, process: *const ProcessStart)->Native.Range
{
    const ExitGroup = 231_u64

    let asm = ref emitter.asm
    asm.alignCode()
    asm.need(32 * MaxInstruction)
    let start = asm.size()
    asm.movImm(Rbp, 0)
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

// Writes the distances between functions, and lists the others in `relocations`.
private func resolveFixups(emitter: *Emitter, relocations: *Array!{Native.Relocation})
{
    let code = emitter.asm.code.storage()
    relocations.reserve(emitter.asm.fixups.count)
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
            deref field = 0
            relocations.add(Native.Relocation{fixup.at, fixup.target, addend, .Import})

        case .None, .Context, .CodeSize:
            unreachable
        }
    }
}
