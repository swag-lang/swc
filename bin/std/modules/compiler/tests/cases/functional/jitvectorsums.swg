#global private

using Core

#[Swag.CallingConvention(.C)]
alias Work = func(*void, *void)

// A sum of vectors that computes one of its operands, a product, without rounding it.

// Order of the operands of a sum, whose product is that of the first two vectors.
enum SumShape
{
    ProductFirst
    ProductLast
    MinusOther
    OtherMinus
}

// What a function does around the sum.
enum SumPlace
{
    Plain
    FromMemory       // The product reads its second factor in memory
    AfterStore       // The same, but the memory changes before the sum, which then comes too late to read it
    AfterCopy        // The second factor is a variable that changes before the sum
    AfterTurned      // The same, for the first factor
    UsedTwice        // The product is also the result of another sum
    RoundedSum       // The sum has to round its operands
    RoundedScale     // The product has to be rounded
}

func packedOp(b: *IrWriter, op: IrVector, lane, type: IrType, first, second: u32, selector = 0_u8)->u32
{
    let result = b.value(type)
    b.emit({op: .Packed, type: type, dst: result, a: first, b: second, imm: first, detail: packedDetail(op, lane, type == .V256, selector)})
    return result
}

// Writes `f(target, from)`, which reads the two factors and the other operand one after the other at `from`.
func buildSum(lane, type: IrType, shape: SumShape, place: SumPlace)->IrModule
{
    var module: IrModule
    var b      = IrWriter.start(ref module, "f", .Void, [.I64, .I64])
    let size   = sizeOf(type)
    let first  = b.op(.Load, type, 1)
    let other  = b.op(.Load, type, 1, imm: size * 2)
    let second = b.op(.Load, type, 1, imm: size)
    if place != .FromMemory and place != .AfterStore
    {
        // A second use keeps the load apart.
        b.store(type, 0, second, size)
    }

    let factor   = b.value(type)
    let isCopied = place == .AfterCopy or place == .AfterTurned
    if isCopied
    {
        b.copy(factor, second)
    }

    let product = packedOp(ref b, .Mul, lane, type, place == .AfterTurned ? factor : first, place == .AfterCopy ? factor : place == .AfterTurned ? first : second, place == .RoundedScale ? RoundedLanes : 0)
    if place == .AfterStore
    {
        b.store(type, 1, other, size)
    }
    else if isCopied
    {
        b.copy(factor, other)
    }

    let isSub        = shape == .MinusOther or shape == .OtherMinus
    let isSwapped    = shape == .ProductLast or shape == .OtherMinus
    let selector: u8 = place == .RoundedSum ? RoundedLanes : 0
    let sum          = packedOp(ref b, isSub ? .Sub : .Add, lane, type, isSwapped ? other : product, isSwapped ? product : other, selector)
    b.store(type, 0, sum)
    if isCopied
    {
        b.store(type, 0, factor, size)
    }

    if place == .UsedTwice
    {
        b.store(type, 0, product, size)
    }

    b.retVoid()
    return module
}

// Each shape is rounded once where nothing forbids it, and only when the options and the function allow it.
#test
{
    for lane in [IrType.F32, .F64]
    {
        for type in [IrType.V128, .V256]
        {
            // (1 + e)^2 is 1 + 2e and the square of e, which is lost when the product is rounded.
            let e     = lane == .F32 ? 1.0 / 8192.0 : 1.0_f64 / 134217728.0
            let size  = sizeOf(type)
            let count = size / sizeOf(lane)
            for shape in SumShape
            {
                for place in SumPlace
                {
                    let module = buildSum(lane, type, shape, place)
                    Swag.require(verifyModule(ref module).isValid())
                    for mode in 3_u32
                    {
                        var copied = module
                        copied.functions[0].isStrictFloat = mode == 2
                        let program = expect JitProgram.compile(ref copied, JitOptions{contractFloats: mode != 0})
                        var from, target: [12] f64
                        for i in count * 3
                        {
                            let value = i < count * 2 ? 1.0 + e : shape == .ProductFirst or shape == .ProductLast ? -1.0 - 2.0 * e : 1.0 + 2.0 * e
                            if lane == .F32
                            {
                                cast([*] f32, ref from)[i] = cast(f32, value)
                            }
                            else
                            {
                                from[i] = value
                            }
                        }

                        cast(Work, program.address(0))(ref target, ref from)
                        let isOnce   = mode == 1 and place < .AfterStore
                        let expected = not isOnce ? 0.0 : shape == .OtherMinus ? -e * e : e * e
                        for i in count
                        {
                            let actual = lane == .F32 ? cast(f64, cast([*] f32, ref target)[i]) : target[i]
                            Swag.require(actual == expected)
                        }
                    }
                }
            }
        }
    }
}

// Writes random sums and products of small whole numbers, which nothing rounds: `f(from, target)`, whose loop
// adds to values that it keeps, more of them than there are registers for some seeds.
func buildSums(seed: u64, lane: IrType)->IrModule
{
    var dice  = IrDice{seed}
    let type  = dice.chance(50) ? IrType.V128 : .V256
    let size  = sizeOf(type)
    var module: IrModule
    var b     = IrWriter.start(ref module, "f", .Void, [.I64, .I64])
    let body  = b.addBlock()
    let after = b.addBlock()

    var kept: Array!{u32}
    for 1 + dice.below(dice.chance(30) ? 20 : 5)
    {
        kept.add(b.op(.Load, type, 0, imm: dice.below(8) * size))
    }

    let index = b.value(.I64)
    b.copy(index, b.integer(.I64, 0))
    b.jump(body)

    b.begin(body)
    var small: Array!{u32}
    small.add(b.op(.Load, type, 0, imm: dice.below(8) * size))
    var sums: Array!{u32}
    sums.add(kept.toSlice())
    for 4 + dice.below(24)
    {
        let one = small[dice.below(cast(u32, small.count))]
        let two = small[dice.below(cast(u32, small.count))]
        switch dice.below(8)
        {
        case 0, 1:
            small.add(b.op(.Load, type, 0, imm: dice.below(8) * size))

        case 2:
            b.store(type, 0, one, dice.below(8) * size)

        case 3:
            sums.add(packedOp(ref b, .Mul, lane, type, one, two))

        default:
            let product = packedOp(ref b, .Mul, lane, type, one, two)
            let other   = sums[dice.below(cast(u32, sums.count))]
            let isSub   = dice.chance(50)
            let isLast  = dice.chance(50)
            let sum     = packedOp(ref b, isSub ? .Sub : .Add, lane, type, isLast ? other : product, isLast ? product : other)
            if dice.chance(40)
            {
                b.copy(kept[dice.below(cast(u32, kept.count))], sum)
            }
            else
            {
                sums.add(sum)
            }
        }
    }

    for i in 4_u64
    {
        b.store(type, 1, sums[dice.below(cast(u32, sums.count))], i * size)
    }

    b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, index, b.integer(.I64, 3)), body, after)

    b.begin(after)
    for value, i in kept
    {
        b.store(type, 1, value, (i + 4) * size)
    }

    b.retVoid()
    return module
}

// Random sums give the same numbers in the interpreter and as machine code.
#test
{
    for seed in seedCount(60)
    {
        let lane   = seed % 2 ? IrType.F32 : .F64
        var module = buildSums(seed, lane)
        Swag.require(verifyModule(ref module).isValid())
        var interpreter: Interpreter
        Swag.require(interpreter.load(ref module).isValid())
        var numbers: [64] u32
        if lane == .F32
        {
            for i in 64
            {
                numbers[i] = cast #bit (u32, cast(f32, cast(s32, i * 7 % 17) - 8))
            }
        }
        else
        {
            for i in 32
            {
                cast([*] f64, ref numbers)[i] = cast(f64, cast(s32, i * 7 % 17) - 8)
            }
        }

        for level in [OptimizationLevel.None, .Full]
        {
            optimizeModule(ref module, level)
            let program = expect JitProgram.compile(ref module, JitOptions{contractFloats: true})
            var expected, actual: [24 * 4] u64
            var from    = numbers
            interpreter.forbidMemory()
            interpreter.allowMemory(cast([*] const u32, ref from), #sizeof(from))
            interpreter.allowMemory(cast([*] const u64, ref expected), #sizeof(expected))
            let result = interpreter.call(0, [cast(u64, cast(*const void, ref from)), cast(u64, cast(*const void, ref expected))])
            Swag.require(result.isFinished())
            from = numbers
            cast(Work, program.address(0))(ref from, ref actual)
            Swag.require(expected == actual)
        }
    }
}
