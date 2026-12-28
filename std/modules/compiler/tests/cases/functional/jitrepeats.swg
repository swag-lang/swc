#global private

using Core

// Writes a loop whose turns go through blocks that compare the same few numbers, mostly as the first thing they do.
func addComparisons(module: *IrModule, dice: *IrDice, count: u32)
{
    const Integers: [6] IrOp = [.Eq, .Ne, .LtS, .LeS, .LtU, .LeU]
    const Floats:   [4] IrOp = [.EqF, .NeF, .LtF, .LeF]

    var b     = IrWriter.start(module, "comparisons", .I64, [.I64, .I64, .I64, .I64])
    let type  = dice.chance(50) ? IrType.I32 : .I64
    let state = b.value(.I64)
    let sum   = b.value(.I64)
    let index = b.value(.I64)
    b.copy(state, 1)
    b.copy(sum, b.integer(.I64, 7))
    b.copy(index, b.integer(.I64, 0))
    var blocks: Array!{u32}
    for _ in count + 1
    {
        blocks.add(b.addBlock())
    }

    let done = b.addBlock()
    b.jump(blocks[0])
    b.begin(blocks[0])
    b.copy(state, b.op(.Add, .I64, b.op(.Mul, .I64, state, b.integer(.I64, 0x5851_F42D_4C95_7F2D)), 2))
    var numbers: [3] u32
    var reals:   [3] u32
    for i in 3
    {
        let bits = b.op(.And, .I64, b.op(.ShrU, .I64, state, b.integer(.I64, 40 + i * 5)), b.integer(.I64, 3))
        let less = b.op(.Sub, .I64, bits, b.integer(.I64, 2))
        numbers[i] = b.value(type)
        reals[i]   = b.value(.F64)
        b.copy(numbers[i], type == .I64 ? less : b.op(.Truncate, type, less))

        // One in four is not a number, and one in four is infinite.
        let real = b.op(.IntToFloatS, .F64, bits)
        let half = b.op(.DivF, .F64, b.op(.SubF, .F64, real, b.float(1)), real)
        b.copy(reals[i], b.op(.MulF, .F64, half, b.op(.SubF, .F64, real, b.float(1))))
    }

    for i in count
    {
        if i
        {
            b.begin(blocks[i])
        }

        if dice.chance(15)
        {
            b.copy(sum, b.op(.Mul, .I64, sum, b.integer(.I64, 31)))
        }

        if dice.chance(10)
        {
            b.copy(numbers[dice.below(3)], numbers[dice.below(3)])
        }

        let isReal = dice.chance(40)
        let x      = dice.below(3)
        let y      = dice.chance(80) ? (x + 1) % 3 : dice.below(3)
        let left   = isReal ? reals[x] : numbers[x]
        let right  = isReal ? reals[y] : dice.chance(20) ? b.integer(type, cast(s64, dice.below(3)) - 1) : numbers[y]
        let truth  = b.op(isReal ? Floats[dice.below(4)] : Integers[dice.below(6)], isReal ? .F64 : type, left, right)
        if dice.chance(50)
        {
            b.copy(sum, b.op(.Select, .I64, b.op(.Add, .I64, sum, b.integer(.I64, i + 3)), sum, truth))
        }

        let near = blocks[Math.min(i + 1 + dice.below(2), count)]
        let far  = blocks[Math.min(i + 1 + dice.below(4), count)]
        let isNo = dice.chance(50)
        b.branch(truth, isNo ? far : near, isNo ? near : far)
    }

    b.begin(blocks[count])
    b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 5)), b.op(.ExtendU, .I64, b.op(.LtF, .F64, reals[0], reals[1]))))
    b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, index, b.integer(.I64, 60)), blocks[0], done)
    b.begin(done)
    b.ret(sum)
}

// A block that follows a comparison can read the flags of this one, as it is written and once optimized.
#test
{
    for seed in seedCount(400)
    {
        var module: IrModule
        var dice = IrDice{seed}
        addComparisons(ref module, ref dice, 3 + dice.below(12))
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        let source = module
        optimizeModule(ref module)
        Swag.require(checkModule(ref source), Format.toString("seed %", seed).toString())
        Swag.require(checkModule(ref module, ref source), Format.toString("optimized seed %", seed).toString())
    }
}

enum RepeatShape
{
    Same         // Two orders of the same numbers
    Equal        // An equality before an order
    Reversed     // The second one turns them
    Entered      // Another block leads to the second one
    Changed      // One of them changes between both
}

// Returns how many times the code of two comparisons in a row compares two registers.
func comparisonsIn(shape: RepeatShape, type: IrType)->u32
{
    var module: IrModule
    let isReal = type == .F64
    var b      = IrWriter.start(ref module, "twice", .I64, [type, type, .I64])
    let second = b.addBlock()
    let less   = b.addBlock()
    let same   = b.addBlock()
    let more   = b.addBlock()
    let first  = b.addBlock()
    let held   = b.value(type)
    b.copy(held, 0)
    if shape == .Entered
    {
        b.branch(b.op(.LtU, .I64, 2, b.integer(.I64, 9)), first, second)
    }
    else
    {
        b.jump(first)
    }

    b.begin(first)
    let isEqual = shape == .Equal
    b.branch(b.op(isReal ? (isEqual ? IrOp.EqF : .LtF) : isEqual ? .Eq : .LtS, type, held, 1), less, second)
    b.begin(second)
    if shape == .Changed
    {
        b.copy(held, b.op(isReal ? .AddF : .Add, type, held, held))
    }

    let isReversed = shape == .Reversed
    b.branch(b.op(isReal ? .LeF : .LeS, type, isReversed ? 1 : held, isReversed ? held : 1), same, more)
    for block, i in [less, same, more]
    {
        b.begin(block)
        b.ret(b.integer(.I64, i + 1))
    }

    Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
    let program = expect JitProgram.compile(ref module)
    let code    = Swag.makeSlice(cast(*const u8, program.address(0)), program.machineCodeSize())
    var count   = 0_u32
    for i in code.count - 2
    {
        let isInteger = code[i] == 0x48 and (code[i + 1] == 0x3B or code[i + 1] == 0x39)
        let isFloat   = code[i] == 0xC5 and code[i + 2] == 0x2E
        count += (isReal ? isFloat : isInteger) ? 1 : 0
    }

    return count
}

// The second comparison goes away when only the first one leads there, and both read the same registers in the same order.
#test
{
    for type in [IrType.I64, .F64]
    {
        Swag.require(comparisonsIn(.Same, type) == 1)
        Swag.require(comparisonsIn(.Equal, type) == 1)
        for shape in [RepeatShape.Reversed, .Entered, .Changed]
        {
            Swag.require(comparisonsIn(shape, type) == 2)
        }
    }
}
