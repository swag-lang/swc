#global private

using Core

#[Swag.CallingConvention(.C)]
alias Reader = func(*const void)->u64

const SlotBytes = 96_u64
const Inputs    = 12_u64

// Writes a function that clears a part of a variable, writes to it and reads it at random, then returns a
// hash of its first bytes, all of them written. `read` receives the address of the variable in some programs.
func buildClearing(seed: u64)->IrModule
{
    var module: IrModule
    var dice = IrDice{seed}
    var read = IrWriter.start(ref module, "read", .I64, [.I64])
    read.ret(read.op(.Load, .I64, 0, imm: 40))
    module.functions[0].isKept = true

    var b       = IrWriter.start(ref module, "f", .I64, [.I64])
    let slot    = b.slot(cast(u32, SlotBytes))
    let other   = b.slot(cast(u32, SlotBytes))
    let isGiven = dice.chance(30)
    var total   = b.integer(.I64, 7)

    #[Swag.Macro]
    func mix(value: u32)
    {
        total = b.op(.Add, .I64, b.op(.Mul, .I64, total, b.integer(.I64, 31)), value)
    }

    b.emit({op: .MemCopy, dst: NoValue, a: b.op(.SlotAddress, .I64, slot), b: 0, imm: SlotBytes})
    b.emit({op: .MemCopy, dst: NoValue, a: b.op(.SlotAddress, .I64, other), b: 0, imm: SlotBytes})
    for _ in 2 + dice.below(12)
    {
        const Sizes: [..] const u64 = [4, 8, 12, 16, 24, 32, 40, 48, 64, 96]
        let isApart = dice.chance(15)
        let size    = dice.pick(Sizes)
        let start   = dice.below((SlotBytes - size) / 4 + 1) * 4
        let split   = dice.below(start + 1)
        let place   = b.op(.SlotAddress, .I64, isApart ? other : slot, imm: split)
        let address = b.op(.Add, .I64, place, b.integer(.I64, start - split))
        switch dice.below(8)
        {
        case 0, 1:
            b.emit({op: .MemZero, dst: NoValue, a: address, imm: size})

        case 2, 3:
            let type   = size == 4 ? IrType.I32 : .I64
            let offset = dice.below((SlotBytes - 8 - Swag.min(start, SlotBytes - 8)) / 4 + 1) * 4
            let from   = Swag.min(start, cast(u32, SlotBytes - 8))
            let base   = b.op(.SlotAddress, .I64, isApart ? other : slot, imm: from)
            b.store(type, base, b.integer(type, cast(s64, dice.below(1000) + 1)), offset)

        case 4:
            b.emit({op: .MemCopy, dst: NoValue, a: address, b: 0, imm: size})

        case 5:
            let from = b.op(.SlotAddress, .I64, isApart ? slot : other, imm: start)
            b.emit({op: .MemCopy, dst: NoValue, a: address, b: from, imm: size})

        case 6:
            if dice.chance(40)
            {
                mix(b.op(.Load, .I64, b.op(.SlotAddress, .I64, slot, imm: dice.below(8) * 4), imm: dice.below(8) * 8))
            }

        default:
            if isGiven and dice.chance(40)
            {
                mix(b.call(.Call, .I64, 0, [b.op(.SlotAddress, .I64, slot)]))
            }
        }
    }

    for i in SlotBytes / 8
    {
        mix(b.op(.Load, .I64, b.op(.SlotAddress, .I64, slot), imm: i * 8))
        mix(b.op(.Load, .I64, b.op(.SlotAddress, .I64, other), imm: i * 8))
    }

    b.ret(total)
    return module
}

func clearedBytes(module: *const IrModule)->u64
{
    var bytes = 0_u64
    for ref function in module.functions
    {
        for ref inst in function.code where inst.op == .MemZero
        {
            bytes += inst.imm
        }
    }

    return bytes
}

// Runs random programs, in the interpreter and as machine code.
#test
{
    var shortened = 0_u64
    let count     = seedCount(1500)
    for seed in count
    {
        let source = buildClearing(seed)
        var module = source
        Swag.require(verifyModule(ref source).isValid())
        optimizeModule(ref module, .Full)
        Swag.require(verifyModule(ref module).isValid())
        if clearedBytes(ref module) < clearedBytes(ref source)
        {
            shortened += 1
        }

        var given: [Inputs] u64
        for i in Inputs
        {
            given[i] = (i + 1) * 0x0101_0203_0507_0B0D
        }

        func runOn(module: *const IrModule, place: *[Inputs] u64)->u64
        {
            var interpreter: Interpreter
            requireLoaded(ref interpreter, module)
            interpreter.allowMemory(cast([*] const void, place), #sizeof(#type [Inputs] u64))
            let result = interpreter.call(1, [cast(u64, place)])
            Swag.require(result.isFinished())
            return result.value
        }

        let wanted = runOn(ref source, ref given)
        Swag.require(runOn(ref module, ref given) == wanted, Format.toString("seed %", seed).toString())
        let program = expect JitProgram.compile(ref module)
        let call    = cast(Reader, program.address(1))
        Swag.require(call(ref given) == wanted, Format.toString("seed %", seed).toString())
    }

    Swag.require(shortened * 10 > count)
}

// Writes a function that clears 96 bytes, writes `writes` of 8 bytes at their offsets, and gives the variable
// to a function.
func clearedAfter(offsets: [..] const u64, step: u64)->u64
{
    var module: IrModule
    var use = IrWriter.start(ref module, "use", .I64, [.I64])
    use.ret(use.op(.Load, .I64, 0, imm: 40))
    module.functions[0].isKept = true
    var b    = IrWriter.start(ref module, "f", .I64, [.I64])
    let slot = b.op(.SlotAddress, .I64, b.slot(cast(u32, SlotBytes)))
    b.emit({op: .MemZero, dst: NoValue, a: slot, imm: SlotBytes})
    for offset in offsets
    {
        b.store(.I64, b.op(.Add, .I64, slot, b.integer(.I64, cast(s64, step))), 0, offset - step)
    }

    b.ret(b.call(.Call, .I64, 0, [slot]))
    optimizeModule(ref module, .Full)
    return clearedBytes(ref module)
}

#test
{
    Swag.require(clearedAfter([], 0) == 96)
    Swag.require(clearedAfter([0], 0) == 88)
    Swag.require(clearedAfter([8, 0], 0) == 80)
    Swag.require(clearedAfter([8, 88], 8) == 88)
    Swag.require(clearedAfter([40, 48], 8) == 96)
    Swag.require(clearedAfter([0, 8, 16, 24, 32, 40, 48, 56, 64, 72, 80, 88], 0) == 0)

    // A write that starts inside a group of 8 bytes covers none of the two it touches.
    Swag.require(clearedAfter([4], 0) == 96)
}

// The passes that come after one which removed a useless clear must look at the code again: the step of the
// counter below would otherwise go before its last read.
#test
{
    var module: IrModule
    var use = IrWriter.start(ref module, "use", .I64, [.I64])
    use.ret(use.op(.Load, .I64, 0, imm: 8))
    module.functions[0].isKept = true
    var b     = IrWriter.start(ref module, "f", .I64, [.I64])
    let slot  = b.op(.SlotAddress, .I64, b.slot(64))
    let row   = b.op(.SlotAddress, .I64, b.slot(64))
    let index = b.value(.I64)
    let total = b.value(.I64)
    let loop  = b.addBlock()
    let done  = b.addBlock()
    b.emit({op: .MemZero, dst: NoValue, a: slot, imm: 64})
    for i in 8_u64
    {
        b.store(.I64, slot, 0, i * 8)
    }

    b.emit({op: .MemZero, dst: NoValue, a: row, imm: 64})
    b.copy(index, b.integer(.I64, 0))
    b.copy(total, b.integer(.I64, 1))
    b.jump(loop)
    b.begin(loop)
    let next = b.op(.Add, .I64, index, b.integer(.I64, 1))
    b.store(.I64, b.op(.Add, .I64, row, b.op(.Shl, .I64, index, b.integer(.I64, 3))), 0)
    b.copy(total, b.op(.Add, .I64, b.op(.Mul, .I64, total, b.integer(.I64, 31)), 0))
    b.copy(index, next)
    b.branch(b.op(.LtU, .I64, next, b.op(.And, .I64, 0, b.integer(.I64, 7))), loop, done)
    b.begin(done)
    let first = b.call(.Call, .I64, 0, [slot])
    b.ret(b.op(.Add, .I64, b.op(.Mul, .I64, b.op(.Sub, .I64, first, b.op(.Load, .I64, row)), b.integer(.I64, 1000)), total))
    let source = module
    optimizeModule(ref module, .Full)
    var plain   = IrInterpreter{module: ref source}
    var changed = IrInterpreter{module: ref module}
    Swag.require(changed.run(1, [5_u64, 0, 0, 0]) == plain.run(1, [5_u64, 0, 0, 0]))
}
