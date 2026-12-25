#global private
#global #[Swag.Safety(.Overflow, false)]

using Core

// Totals of eight elements: one vector holds them all, and no counter remains.

// Writes `for i in 8 { sum += from[i] * table[i] }` for each row, and more where `dice` says so.
private func buildTotal(dice: *IrDice, isSimple: *bool)->IrModule
{
    const Narrow: [3] IrType = [.I8, .I16, .I32]

    var module: IrModule
    var b     = IrWriter.start(ref module, "total", .I64, [.I64, .I64, .I64, .I64])
    let lane  = dice.pick(Narrow)
    let size  = sizeOf(lane)
    let table = b.op(.SlotAddress, .I64, b.slot(256))
    for i in 32_u64
    {
        let mix = b.op(.Mul, .I64, b.op(.Add, .I64, cast(u32, i % 4), b.integer(.I64, cast(s64, i))), b.integer(.I64, 0x1E37_79B9_7F4A_7C15))
        b.store(.I64, table, mix, i * 8)
    }

    let row   = b.value(.I64)
    let all   = b.value(.I64)
    let sum   = b.value(.I32)
    let index = b.value(.I64)
    b.copy(row, b.integer(.I64, 0))
    b.copy(all, b.integer(.I64, 0))
    let outer = b.addBlock()
    let loop  = b.addBlock()
    let next  = b.addBlock()
    let done  = b.addBlock()
    b.jump(outer)
    b.begin(outer)
    let start  = dice.below(3)
    let turns  = dice.chance(75) ? 8_u32 : 6 + dice.below(5)
    let stride = dice.chance(75) ? 1_u32 : 2
    let from   = b.op(.Add, .I64, table, b.op(.Mul, .I64, row, b.integer(.I64, 8)))
    b.copy(sum, dice.chance(60) ? b.integer(.I32, 0) : b.op(.Truncate, .I32, 1))
    b.copy(index, b.integer(.I64, start))
    b.jump(loop)
    b.begin(loop)
    let one  = b.op(.Add, .I64, from, b.op(.Mul, .I64, index, b.integer(.I64, stride * size)))
    let two  = b.op(.Add, .I64, table, b.op(.Mul, .I64, index, b.integer(.I64, 4)))
    let read = b.op(.Load, lane, one)
    let left = lane == .I32 ? read : b.op(dice.chance(50) ? .ExtendU : .ExtendS, .I32, read)
    let part = b.op(.Mul, .I32, left, b.op(.Load, .I32, two, imm: 64))
    b.copy(sum, b.op(.Add, .I32, sum, part))
    b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, index, b.integer(.I64, start + turns)), loop, next)
    b.begin(next)
    b.copy(all, b.op(.Add, .I64, b.op(.Mul, .I64, all, b.integer(.I64, 31)), b.op(.ExtendS, .I64, sum)))
    b.copy(row, b.op(.Add, .I64, row, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, row, b.integer(.I64, 11)), outer, done)
    b.begin(done)
    b.ret(all)
    deref isSimple = turns == 8 and stride == 1
    return module
}

#test
{
    var dice = IrDice{8}
    for seed in seedCount(150)
    {
        var isSimple: bool
        let source = buildTotal(ref dice, ref isSimple)
        let place  = Format.toString("seed %", seed)
        let check  = verifyModule(ref source)
        Swag.require(check.isValid(), check.message.toString())
        var module = source
        optimizeModule(ref module, .Full)
        if isSimple
        {
            var body: X64.Body
            body.build(ref module, 0)
            Swag.require(body.vectorLoops.count != 0, place.toString())
        }

        Swag.require(checkModule(ref module, ref source), place.toString())
    }
}

// Writes `for i in n { ... work(i) }` where `work` keeps `size` bytes in its frame and nothing else calls it.
private func buildLarge(size: u32, isShared: bool)->IrModule
{
    var module: IrModule
    var work  = IrWriter.start(ref module, "work", .I64, [.I64])
    let place = work.op(.SlotAddress, .I64, work.slot(size))
    let at    = work.op(.Mul, .I64, work.op(.And, .I64, 0, work.integer(.I64, 15)), work.integer(.I64, 8))
    let entry = work.op(.Add, .I64, place, at)
    let other = work.op(.Add, .I64, place, work.op(.Xor, .I64, at, work.integer(.I64, 8)))
    work.store(.I64, entry, work.op(.Mul, .I64, 0, 0))
    work.store(.I64, other, 0)
    work.ret(work.op(.Add, .I64, work.op(.Load, .I64, entry), work.op(.Load, .I64, other)))
    module.functions[0].isLocal = true

    var b   = IrWriter.start(ref module, "main", .I64, [.I64, .I64, .I64, .I64])
    var sum = b.call(.Call, .I64, 0, [0])
    if isShared
    {
        sum = b.op(.Xor, .I64, sum, b.call(.Call, .I64, 0, [1]))
    }

    b.ret(sum)
    return module
}

// A function called once goes in its caller with a frame of some size.
#test
{
    for size in [1024_u32, 8192]
    {
        let source = buildLarge(size, false)
        var module = source
        optimizeModule(ref module, .Full)
        let main = ref module.functions[module.functions.count - 1]
        var calls: u32
        for ref inst in main.code where inst.op == .Call
        {
            calls += 1
        }

        Swag.require(calls == (size == 1024 ? 0_u32 : 1), Format.toString("%", size).toString())
        Swag.require(checkModule(ref module, ref source))
    }
}
