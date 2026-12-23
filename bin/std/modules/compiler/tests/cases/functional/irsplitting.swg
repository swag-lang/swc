#global private

using Core

#[Swag.CallingConvention(.C)]
alias Runner = func(u64, u64)->u64

const DataBytes = 64_u64
const SlotSize  = 32_u64

// Writes a random function that often returns early, and one that calls it in a loop.
struct EarlyWriter
{
    b:      IrWriter
    dice:   IrDice
    known:  Array!{u32}     // Values every next instruction can read
    slots:  Array!{u32}
    result: u32
}

impl EarlyWriter
{
    mtd pick()->u32 => .known[.dice.below(.known.count)]

    mtd place()->u32
    {
        if .dice.chance(50)
        {
            return .b.op(.GlobalAddress, .I64, imm: .dice.below(DataBytes / 8) * 8)
        }

        return .b.op(.SlotAddress, .I64, .dice.pick(.slots.toSlice()), imm: .dice.below(SlotSize / 8) * 8)
    }

    // Adds `count` operations. What they compute is known afterwards.
    mtd work(count: u32)
    {
        const Ops: [..] const IrOp = [.Add, .Sub, .Mul, .Xor, .And, .Or]
        for count
        {
            switch .dice.below(8)
            {
            case 0:
                .b.store(.I64, .place(), .pick())

            case 1, 2:
                .known.add(.b.op(.Load, .I64, .place()))

            case 3:
                .known.add(.b.integer(.I64, cast(s64, .dice.below(1000))))

            case 4:
                .b.copy(.known[3], .pick())

            default:
                .known.add(.b.op(.dice.pick(Ops), .I64, .pick(), .pick()))
            }
        }
    }

    // Repeats a few operations from one to four times.
    mtd loop()
    {
        let body  = .b.addBlock()
        let after = .b.addBlock()
        let left  = .b.value(.I64)
        .b.copy(left, .b.op(.And, .I64, .pick(), .b.integer(.I64, 3)))
        .b.jump(body)
        .b.begin(body)
        let outer = .known.count
        .work(1 + .dice.below(4))
        .b.store(.I64, .place(), .pick())
        .b.copy(left, .b.op(.Sub, .I64, left, .b.integer(.I64, 1)))
        .b.branch(.b.op(.LtS, .I64, left, .b.integer(.I64, 0)), after, body)
        .b.begin(after)
        .known.resize(outer)
    }

    mtd leave(done: u32)
    {
        if .dice.chance(50)
        {
            .b.ret(.pick())
            return
        }

        .b.copy(.result, .pick())
        .b.jump(done)
    }

    mtd write()
    {
        for i in 4_u32
        {
            .known.add(i)
        }

        for 1 + .dice.below(3)
        {
            .slots.add(.b.slot(cast(u32, SlotSize)))
        }

        // The stack variables have a value whatever the path.
        for slot in .slots
        {
            for i in SlotSize / 8
            {
                .b.store(.I64, .b.op(.SlotAddress, .I64, slot, imm: i * 8), .known[i])
            }
        }

        .result = .b.value(.I64)
        let done = .b.addBlock()
        .work(.dice.below(3))
        for 1 + .dice.below(3)
        {
            let early = .b.addBlock()
            let next  = .b.addBlock()
            let mask  = .b.integer(.I64, 3)
            .b.branch(.b.op(.Eq, .I64, .b.op(.And, .I64, .pick(), mask), .b.integer(.I64, cast(s64, .dice.below(4)))), early, next)
            let outer = .known.count
            .b.begin(early)
            .work(.dice.below(4))
            .leave(done)
            .known.resize(outer)
            .b.begin(next)
            .work(.dice.below(3))
        }

        .work(4 + .dice.below(16))
        if .dice.chance(50)
        {
            .loop()
        }

        .work(4 + .dice.below(16))
        if .dice.chance(5)
        {
            .b.trap(.Unreachable)
        }
        else
        {
            .leave(done)
        }

        .b.begin(done)
        .b.ret(.result)
    }
}

func buildEarly(seed: u64)->IrModule
{
    var module: IrModule
    module.data.resize(DataBytes)
    var early = EarlyWriter{b: IrWriter.start(ref module, "early", .I64, [.I64, .I64, .I64, .I64]), dice: {seed}}
    early.write()

    var b     = IrWriter.start(ref module, "f", .I64, [.I64, .I64])
    let body  = b.addBlock()
    let after = b.addBlock()
    let left  = b.value(.I64)
    let total = b.value(.I64)
    b.copy(left, b.integer(.I64, 9))
    b.copy(total, 0)
    b.jump(body)
    b.begin(body)
    b.copy(total, b.op(.Add, .I64, b.op(.Mul, .I64, total, b.integer(.I64, 31)), b.call(.Call, .I64, 0, [left, total, 0, 1])))
    b.copy(left, b.op(.Sub, .I64, left, b.integer(.I64, 1)))
    b.branch(b.op(.Eq, .I64, left, b.integer(.I64, 0)), after, body)
    b.begin(after)
    b.copy(total, b.op(.Xor, .I64, total, b.call(.Call, .I64, 0, [0, 1, total, left])))
    for i in DataBytes / 8
    {
        b.copy(total, b.op(.Add, .I64, b.op(.Mul, .I64, total, b.integer(.I64, 31)), b.op(.Load, .I64, b.op(.GlobalAddress, .I64, imm: i * 8))))
    }

    b.ret(total)
    return module
}

// Runs random programs, in the interpreter and as machine code.
#test
{
    var split = 0_u64
    let count = seedCount(1200)
    for seed in count
    {
        let source = buildEarly(seed)
        var module = source
        Swag.require(verifyModule(ref source).isValid())
        optimizeModule(ref module, .Full)
        let check = verifyModule(ref module)
        Swag.require(check.isValid(), Format.toString("seed %: %", seed, check.message).toString())
        split += module.functions.count - 2

        var before, after: Interpreter
        requireLoaded(ref before, ref source)
        requireLoaded(ref after, ref module)
        let arguments = [seed * #wrap 0x9E37_79B9_7F4A_7C15, seed & 7]
        let wanted    = before.call(1, arguments)
        let found     = after.call(1, arguments)
        Swag.require(wanted.status == found.status and wanted.value == found.value, Format.toString("seed %", seed).toString())
        if wanted.isFinished()
        {
            let program = expect JitProgram.compile(ref module)
            Swag.require(cast(Runner, program.address(1))(arguments[0], arguments[1]) == wanted.value, Format.toString("seed %", seed).toString())
        }
    }

    Swag.require(split * 4 > count)
}

#[Swag.EnumFlags]
enum Shape: u8
{
    Zero        = 0x00
    Kept        = 0x01     // The function asks not to be copied
    OneCall     = 0x02
    CallsItself = 0x04
    SharesSlot  = 0x08     // Both parts use the same stack variable, whose address is given
    OwnSlot     = 0x10     // Only the long part uses a stack variable
    ReadsMuch   = 0x20     // The long part needs more values than the registers of a call
    ComesBack   = 0x40     // The long part goes on in the short one
}

// Returns how many functions the optimizer makes of one that returns at once when its parameter is zero.
func partsOf(shape: Shape)->u64
{
    var module: IrModule
    module.data.resize(256)
    var b      = IrWriter.start(ref module, "early", .I64, [.I64])
    let short  = b.addBlock()
    let long   = b.addBlock()
    let common = b.addBlock()
    let slot   = b.op(.SlotAddress, .I64, b.slot(64))
    let use    = b.addBlock()
    let data   = b.op(.GlobalAddress, .I64)
    var needed: Array!{u32}
    for i in shape & .ReadsMuch ? 7_u64 : 1
    {
        needed.add(b.op(.Load, .I64, data, imm: i * 8))
    }

    if shape & .SharesSlot
    {
        b.store(.I64, slot, needed[0])
        b.emit({op: .AtomicStore, type: .I64, dst: NoValue, a: slot, b: needed[0]})
    }

    let result = b.value(.I64)
    b.copy(result, needed[0])
    b.branch(b.op(.Eq, .I64, 0, b.integer(.I64, 0)), short, long)
    b.begin(short)
    b.jump(common)

    b.begin(long)
    var total = 0_u32
    for i in 12_u64
    {
        total = b.op(.Add, .I64, b.op(.Mul, .I64, total, needed[i % needed.count]), needed[(i * 5 + 1) % needed.count])
        b.store(.I64, data, total, 64 + i * 8)
    }

    if shape & (.SharesSlot | .OwnSlot)
    {
        b.emit({op: .AtomicStore, type: .I64, dst: NoValue, a: slot, b: total})
        total = b.op(.AtomicLoad, .I64, slot)
    }

    if shape & .CallsItself
    {
        total = b.call(.Call, .I64, 0, [b.op(.And, .I64, total, b.integer(.I64, 1))])
    }

    if shape & .ComesBack
    {
        b.copy(result, total)
        b.jump(common)
    }
    else
    {
        b.ret(total)
    }

    // More than a return, so that no part holds a copy of it.
    b.begin(common)
    for i in 6_u64
    {
        b.store(.I64, data, result, 160 + i * 8)
    }

    b.jump(use)
    b.begin(use)
    b.ret(result)
    module.functions[0].isKept = shape & .Kept != .Zero

    var f    = IrWriter.start(ref module, "f", .I64, [.I64])
    let once = f.call(.Call, .I64, 0, [0])
    f.ret(shape & .OneCall ? once : f.op(.Add, .I64, once, f.call(.Call, .I64, 0, [once])))
    module.functions[0].isLocal = true
    Swag.require(verifyModule(ref module).isValid())
    let source = module
    optimizeModule(ref module, .Full)
    Swag.require(verifyModule(ref module).isValid())
    for argument in [0_u64, 1, 77]
    {
        if shape & .CallsItself
        {
            break
        }

        var before, after: Interpreter
        requireLoaded(ref before, ref source)
        requireLoaded(ref after, ref module)
        Swag.require(before.call(1, [argument]).value == after.call(1, [argument]).value)
    }

    return module.functions.count - 1
}

#test
{
    Swag.require(partsOf(.Zero) == 2)
    Swag.require(partsOf(.OwnSlot) == 2)
    Swag.require(partsOf(.Kept) == 1)
    Swag.require(partsOf(.OneCall) == 1)
    Swag.require(partsOf(.CallsItself) == 1)
    Swag.require(partsOf(.SharesSlot) == 2)
    Swag.require(partsOf(.ReadsMuch) == 1)
    Swag.require(partsOf(.ComesBack) == 1)
}
