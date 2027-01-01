#global private
#global #[Swag.StrictSafety]

using Core

#[Swag.CallingConvention(.C)]
alias Work = func(*void, *void)

func packedOp(b: *IrWriter, op: IrVector, lane, type: IrType, first, second: u32, selector = 0_u8)->u32
{
    let result = b.value(type)
    b.emit({op: .Packed, type: type, dst: result, a: first, b: second, imm: first, detail: packedDetail(op, lane, type == .V256, selector)})
    return result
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
    for _ in 1 + dice.below(dice.chance(30) ? 20 : 5)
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
    for _ in 4 + dice.below(24)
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

    b.nextTurnBelow(index, 3, body, after)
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
                #[Swag.Trusted("numbers holds 64 u32, enough storage for 32 f64 values")]
                {
                    cast([*] f64, ref numbers)[i] = cast(f64, cast(s32, i * 7 % 17) - 8)
                }
            }
        }

        for level in [OptimizationLevel.None, .Full]
        {
            optimizeModule(ref module, level)
            let program = expect JitProgram.compile(ref module)
            var expected, actual: [24 * 4] u64
            var from    = numbers
            interpreter.forbidMemory()
            interpreter.allowMemory(cast([*] const u32, ref from), #sizeof(from))
            interpreter.allowMemory(cast([*] const u64, ref expected), #sizeof(expected))
            let result = interpreter.call(0, [cast(u64, cast(*const void, ref from)), cast(u64, cast(*const void, ref expected))])
            Swag.require(result.isFinished())
            from = numbers
            #[Swag.Trusted("IrWriter emits f with the Work signature and C calling convention")]
            {
                cast(Work, program.address(0))(ref from, ref actual)
            }
            Swag.require(expected == actual)
        }
    }
}
