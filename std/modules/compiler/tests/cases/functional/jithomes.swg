#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Loops of floats on vectors, with more numbers kept from before the loop than there are registers.

#[Swag.CallingConvention(.C)]
private alias Work = func(*void, *void, u64)->u64

private const Elements = 40_u64     // Of the memory that a loop reads and of the one that it writes

// Writes random work on the elements of the first parameter, the counter and numbers that never change:
//
// ```text
// for i in count { x = work(from[i], float(i), kept...); if x < limit { into[i] = x } }
// ```
private func buildKept(seed: u64, lane: IrType)->IrModule
{
    var dice    = IrDice{seed}
    let size    = sizeOf(lane)
    var module: IrModule
    var b       = IrWriter.start(ref module, "f", .I64, [.I64, .I64, .I64])
    let loop    = b.addBlock()
    let write   = b.addBlock()
    let latch   = b.addBlock()
    let done    = b.addBlock()

    var values: Array!{u32}
    let kept = 1 + dice.below(24)
    for i in kept
    {
        values.add(b.op(.Load, lane, 0, imm: i * size))
    }

    let index = b.value(.I64)
    b.copy(index, b.integer(.I64, 0))
    b.jump(loop)

    b.begin(loop)
    let offset = b.op(.Mul, .I64, index, b.integer(.I64, size))
    values.add(b.op(.Load, lane, b.op(.Add, .I64, 0, offset)))

    // Four lanes of 64 bits have no conversion.
    if lane == .F32
    {
        values.add(b.op(.IntToFloatS, .F32, b.op(.Truncate, .I32, index)))
    }

    var last = values.back()
    for i in kept + dice.below(6)
    {
        const Ops: [4] IrOp = [.AddF, .SubF, .MulF, .MulAddF]
        let one = i < kept ? values[i] : values[dice.below(values.count)]
        let two = values[dice.below(values.count)]
        let op  = dice.pick(Ops)
        switch dice.below(3)
        {
        case 0:  last = b.op(op, lane, one, last, op == .MulAddF ? two : 0)
        case 1:  last = b.op(op, lane, last, one, op == .MulAddF ? two : 0)
        default: last = b.op(op, lane, last, two, op == .MulAddF ? one : 0)
        }

        if dice.chance(30)
        {
            values.add(last)
        }
    }

    b.branch(dice.chance(50) ? b.op(.LtF, lane, last, values[0]) : b.op(.LeF, lane, values[0], last), write, latch)
    b.begin(write)
    b.store(lane, b.op(.Add, .I64, 1, offset), last)
    b.jump(latch)

    b.begin(latch)
    b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, index, 2), loop, done)
    b.begin(done)
    b.ret(index)
    return module
}

private func fillNumbers!{T}(memory: [..] T, seed: u64)
{
    for i in Elements
    {
        memory[i] = cast(T, cast(s32, (i * 7 + seed) % 5) - 2) / 2
    }
}

private func checkKept!{T}(module: *IrModule, seed: u64)
{
    var interpreter: Interpreter
    Swag.require(interpreter.load(module).isValid())
    var wanted: [6][Elements] T
    const Counts: [6] u64 = [1, 4, 7, 8, 19, Elements]
    var from: [Elements] T
    fillNumbers!{T}(from, seed)
    for count, i in Counts
    {
        interpreter.forbidMemory()
        interpreter.allowMemory(ref from[0], #sizeof(from))
        interpreter.allowMemory(ref wanted[i][0], #sizeof(from))
        Swag.require(interpreter.call(0, [cast(u64, cast(*const void, ref from)), cast(u64, cast(*const void, ref wanted[i])), count]).isFinished())
    }

    optimizeModule(module, .Full)
    let program = expect JitProgram.compile(module)
    for count, i in Counts
    {
        var into: [Elements] T
        Swag.require(cast(Work, program.address(0))(ref from, ref into, count) == count)
        for k in Elements
        {
            let isSame = into[k] == wanted[i][k] or (into[k] != into[k] and wanted[i][k] != wanted[i][k])
            Swag.require(isSame, Format.toString("seed % count % element %", seed, count, k).toString())
        }
    }
}

#test
{
    let seeds = seedCount(200)
    var wide, crowded: u64
    for seed in seeds
    {
        let lane   = seed % 3 ? IrType.F32 : .F64
        var module = buildKept(seed, lane)
        let check  = verifyModule(ref module)
        Swag.require(check.isValid(), check.message.toString())
        var optimized = module
        optimizeModule(ref optimized, .Full)
        var body: X64.Body
        body.build(ref optimized, 0)
        for ref loop in body.vectorLoops
        {
            wide    += 1
            crowded += loop.homes != 0 ? 1 : 0
        }

        if lane == .F32
        {
            checkKept!{f32}(ref module, seed)
        }
        else
        {
            checkKept!{f64}(ref module, seed)
        }
    }

    // The numbers without a register stay in the frame.
    Swag.require(wide > seeds / 2 and crowded > seeds / 10, Format.toString("% %", wide, crowded).toString())
}
