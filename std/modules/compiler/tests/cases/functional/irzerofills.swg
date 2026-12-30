#global private
#global #[Swag.Safety(.Math | .Overflow, false)]     // The IR defines these results

using Core

// Variables that are cleared, then filled by a loop. What the loop does not write must still be zero.

private struct FilledModule
{
    module:  IrModule
    isWhole: bool     // The loop writes all the bytes, and nothing prevents to see it
}

private func buildFill(seed: u64)->FilledModule
{
    var module: IrModule
    var dice  = IrDice{seed}
    var b     = IrWriter.start(ref module, "fill", .I64, [.I64, .I64, .I64, .I64])
    let type  = dice.pick([IrType.I8, .I16, .I32, .I64])
    let size  = cast(u32, sizeOf(type))
    let count = 1 + dice.below(dice.chance(50) ? 24_u32 : 200)
    let bytes = (count * size + 7) / 8 * 8

    // The loop can start late, stop early, write further, or leave holes.
    let isEven  = dice.chance(50)
    let first   = isEven ? 0_u32 : dice.below(3)
    let limit   = isEven ? bytes / size : first + 1 + dice.below(bytes / size - Math.min(first, bytes / size - 1))
    let scale   = isEven or dice.chance(70) ? size : dice.pick([1_u32, 2, 4, 8, 16])
    let offset  = isEven ? 0_u32 : dice.pick([0_u32, 0, 1, 4, 8, 16])
    let trouble = dice.chance(40) ? 1 + dice.below(6) : 0
    let room    = 64 + bytes + 200 * 16 + 64
    let slot    = b.slot(room, 16)
    let whole   = b.op(.SlotAddress, .I64, slot)
    for i in cast(u64, room / 8)
    {
        b.store(.I64, whole, 2, i * 8)
    }

    // What is cleared is somewhere in the variable.
    let start  = dice.chance(50) ? 0_u64 : 32
    let base   = b.op(.SlotAddress, .I64, slot, imm: start)
    let clear  = b.addBlock()
    let loop   = b.addBlock()
    let done   = b.addBlock()
    let kind   = dice.pick([IrType.I32, .I64, .I64])
    let index  = b.value(kind)
    let test   = dice.pick([IrOp.LtU, .LtS, .Ne])
    let isLate = dice.chance(50)
    let sum    = b.value(.I64)
    b.copy(sum, 0)
    b.jump(clear)
    b.begin(clear)
    if isLate
    {
        b.copy(index, b.integer(kind, first))
    }

    b.emit(IrInst{op: .MemZero, dst: NoValue, a: base, b: NoValue, imm: bytes})
    if not isLate
    {
        b.copy(index, b.integer(kind, first))
    }

    if trouble == 1
    {
        // The start is not the one that comes first.
        b.copy(index, b.integer(kind, cast(s64, limit - 1)))
    }

    if dice.chance(30)
    {
        b.store(.I64, base, 1, dice.below(bytes / 8) * 8)
    }

    b.jump(loop)
    b.begin(loop)
    if trouble == 6 and test != .Ne
    {
        // The counter skips some numbers.
        b.copy(index, b.op(.Or, kind, index, b.integer(kind, 1)))
    }

    let next = b.op(.Add, kind, index, b.integer(kind, 1))
    if trouble == 2
    {
        // The addresses are those of the next turn.
        b.copy(index, next)
    }

    var place = kind == .I64 ? index : b.op(.ExtendU, .I64, index)
    if scale != 1 or dice.chance(20)
    {
        place = dice.chance(50) ? b.op(.Mul, .I64, place, b.integer(.I64, scale)) : b.op(.Shl, .I64, place, b.integer(.I64, Swag.trailingZeros(cast(u64, scale))))
    }

    if trouble == 3
    {
        // The variable is read before it is filled.
        let from = dice.chance(50) ? b.op(.Add, .I64, base, place) : b.op(.SlotAddress, .I64, slot, imm: start + dice.below(bytes))
        b.copy(sum, b.op(.Add, .I64, sum, b.op(.ExtendU, .I64, b.op(.Load, .I8, from))))
    }

    let address = dice.chance(50) ? b.op(.Add, .I64, base, place) : b.op(.Add, .I64, place, base)
    let mixed   = b.op(.Add, .I64, b.op(.Mul, .I64, 3, b.integer(.I64, 0x1E37_79B9_7F4A_7C15)), place)
    if trouble == 4
    {
        // Only some turns write.
        let write = b.addBlock()
        let after = b.addBlock()
        b.branch(b.op(.LtU, .I64, place, b.integer(.I64, scale * dice.below(limit + 1))), write, after)
        b.begin(write)
        b.store(type, address, type == .I64 ? mixed : b.op(.Truncate, type, mixed), offset)
        b.jump(after)
        b.begin(after)
    }
    else
    {
        b.store(type, address, type == .I64 ? mixed : b.op(.Truncate, type, mixed), offset)
    }

    if trouble != 2
    {
        b.copy(index, next)
    }

    let isLast = b.op(test, kind, next, b.integer(kind, limit))
    if trouble == 5
    {
        b.branch(b.op(.And, .I8, isLast, b.op(.LtU, .I64, place, b.integer(.I64, scale * dice.below(limit + 1)))), loop, done)
    }
    else
    {
        b.branch(isLast, loop, done)
    }

    b.begin(done)
    var hash = sum
    for i in cast(u64, room / 8)
    {
        hash = b.op(.Add, .I64, b.op(.Mul, .I64, hash, b.integer(.I64, 31)), b.op(.Load, .I64, whole, imm: i * 8))
    }

    b.ret(hash)
    return FilledModule{module, isEven and trouble == 0}
}

private func trimZeros(module: *IrModule)->bool
{
    var graph: FlowGraph
    graph.build(ref module.functions[0])
    var trimmer: ZeroTrimmer
    return trimmer.run(ref module.functions[0], ref graph)
}

#test
{
    for seed in seedCount(1500)
    {
        let fill   = buildFill(seed)
        let source = ref fill.module
        let place  = Format.toString("seed %", seed)
        let check  = verifyModule(source)
        Swag.require(check.isValid(), check.message.toString())
        Swag.require(hasZeroToTrim(ref source.functions[0]), place.toString())
        var module = deref source
        if trimZeros(ref module)
        {
            Swag.require(verifyModule(ref module).isValid(), place.toString())
            Swag.require(checkModule(ref module, source), place.toString())
        }

        if fill.isWhole
        {
            for ref inst in module.functions[0].code
            {
                Swag.require(inst.op != .MemZero, place.toString())
            }
        }

        if seed % 8 == 0
        {
            optimizeModule(ref module, .Full)
            Swag.require(checkModule(ref module, source), place.toString())
        }
    }
}

// The final loop can update its counter in place, writing several rows at once.
// A gap, an early read or a counter that skips a cell still needs a clearing.
#test
{
    enum Rows
    {
        Adjacent
        Reverse
        Gap
        EarlyRead
        EarlyStep
        SecondStep
        LateStep
    }

    for kind in Rows
    {
        var source: IrModule
        var b    = IrWriter.start(ref source, "rows", .I64, [.I64, .I64, .I64, .I64])
        let slot = b.slot(80, 8)
        let base = b.op(.SlotAddress, .I64, slot)
        for i in 10_u64
        {
            b.store(.I64, base, 0, i * 8)
        }

        let zero  = b.integer(.I64, 0)
        let one   = b.integer(.I64, 1)
        let end   = b.integer(.I64, 4)
        let index = b.value(.I64)
        let loop  = b.addBlock()
        let done  = b.addBlock()
        let step  = IrInst{op: .Add, type: .I64, dst: index, a: index, b: one}
        b.emit({op: .MemZero, dst: NoValue, a: base, b: NoValue, imm: 64})
        b.copy(index, zero)
        b.jump(loop)
        b.begin(loop)
        if kind == .EarlyStep or kind == .SecondStep
        {
            b.emit(step)
        }

        let address = b.op(.Add, .I64, base, b.op(.Shl, .I64, index, b.integer(.I64, 3)))
        let value   = kind == .EarlyRead ? b.op(.Load, .I64, address) : 1_u32
        b.store(.I64, address, value, kind == .Reverse ? 32_u64 : 0)
        b.store(.I64, address, 2, kind == .Reverse ? 0_u64 : kind == .Gap ? 40 : 32)
        if kind != .EarlyStep and kind != .LateStep
        {
            b.emit(step)
        }

        let test = b.op(.LtU, .I64, index, end)
        if kind == .LateStep
        {
            b.emit(step)
        }

        b.branch(test, loop, done)
        b.begin(done)
        var hash = 3_u32
        for i in 10_u64
        {
            hash = b.op(.Add, .I64, b.op(.Mul, .I64, hash, b.integer(.I64, 31)), b.op(.Load, .I64, base, imm: i * 8))
        }

        b.ret(hash)
        Swag.require(verifyModule(ref source).isValid())
        var module = source
        discard trimZeros(ref module)
        var left = 0_u64
        for ref inst in module.functions[0].code where inst.op == .MemZero
        {
            left += inst.imm
        }

        Swag.require(left == (kind <= .Reverse ? 0_u64 : kind == .Gap ? 8 : 64))
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(checkModule(ref module, ref source))
    }
}

// Two nested counters fill a matrix. Keep bytes not reached by a full row
// or read before their store, including reads between rows.
#test
{
    enum Matrix
    {
        Full
        Reverse
        SkipRow
        ShortRow
        ReadTop
        ReadInner
        ReadTail
        AdvanceTop
        AdvanceInner
        AdvanceTail
    }

    for kind in Matrix
    {
        var source: IrModule
        var b    = IrWriter.start(ref source, "matrix", .I64, [.I64, .I64, .I64, .I64])
        let base = b.op(.SlotAddress, .I64, b.slot(256, 8))
        for i in 32_u64
        {
            b.store(.I64, base, 0, i * 8)
        }

        let zero  = b.integer(.I64, 0)
        let one   = b.integer(.I64, 1)
        let end   = b.integer(.I64, 4)
        let row   = b.value(.I64)
        let col   = b.value(.I64)
        let sum   = b.value(.I64)
        let top   = b.addBlock()
        let inner = b.addBlock()
        let tail  = b.addBlock()
        let done  = b.addBlock()
        let step  = IrInst{op: .Add, type: .I64, dst: row, a: row, b: one}
        b.copy(sum, 3)
        b.emit({op: .MemZero, dst: NoValue, a: base, b: NoValue, imm: 128})
        b.copy(row, kind == .SkipRow ? one : zero)
        b.jump(top)
        b.begin(top)
        b.copy(col, zero)
        if kind == .ReadTop
        {
            b.copy(sum, b.op(.Add, .I64, sum, b.op(.Load, .I64, base, imm: 120)))
        }

        if kind == .AdvanceTop
        {
            b.emit(step)
        }

        let offset = b.op(.Shl, .I64, row, b.integer(.I64, 5))
        let line   = kind == .Reverse ? b.op(.Add, .I64, offset, base) : b.op(.Add, .I64, base, offset)
        b.jump(inner)
        b.begin(inner)
        let address = b.op(.Add, .I64, line, b.op(.Shl, .I64, col, b.integer(.I64, 3)))
        if kind == .ReadInner
        {
            b.copy(sum, b.op(.Add, .I64, sum, b.op(.Load, .I64, address)))
        }

        b.store(.I64, address, 1)
        if kind == .AdvanceInner
        {
            b.emit(step)
        }

        b.emit({op: .Add, type: .I64, dst: col, a: col, b: one})
        b.branch(b.op(.LtU, .I64, col, kind == .ShortRow ? b.integer(.I64, 3) : end), inner, tail)
        b.begin(tail)
        if kind == .ReadTail
        {
            b.copy(sum, b.op(.Add, .I64, sum, b.op(.Load, .I64, base, imm: 120)))
        }

        if kind == .AdvanceTail
        {
            b.emit(step)
        }

        b.emit(step)
        b.branch(b.op(.LtU, .I64, row, end), top, done)
        b.begin(done)
        var hash = sum
        for i in 32_u64
        {
            hash = b.op(.Add, .I64, b.op(.Mul, .I64, hash, b.integer(.I64, 31)), b.op(.Load, .I64, base, imm: i * 8))
        }

        b.ret(hash)
        Swag.require(verifyModule(ref source).isValid())
        var module = source
        discard trimZeros(ref module)
        var left = 0_u64
        for ref inst in module.functions[0].code where inst.op == .MemZero
        {
            left += inst.imm
        }

        Swag.require(left == (kind <= .Reverse ? 0_u64 : kind == .SkipRow ? 32 : 128))
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(checkModule(ref module, ref source))
    }
}

// The first loop fills a temporary. Only its unconditional exit can lead
// to the second loop, which writes the output that was cleared earlier.
#test
{
    enum Pass
    {
        Full
        ReadFirst
        ReadBetween
        ReadSecond
        SkipSecond
    }

    for kind in Pass
    {
        var source: IrModule
        var b         = IrWriter.start(ref source, "passes", .I64, [.I64, .I64, .I64, .I64])
        let target    = b.op(.SlotAddress, .I64, b.slot(32, 8))
        let temporary = b.op(.SlotAddress, .I64, b.slot(32, 8))
        for i in 4_u64
        {
            b.store(.I64, target, 0, i * 8)
        }

        let zero    = b.integer(.I64, 0)
        let one     = b.integer(.I64, 1)
        let shift   = b.integer(.I64, 3)
        let end     = b.integer(.I64, 4)
        let index   = b.value(.I64)
        let first   = b.addBlock()
        let between = b.addBlock()
        let second  = b.addBlock()
        let done    = b.addBlock()
        let step    = IrInst{op: .Add, type: .I64, dst: index, a: index, b: one}
        b.emit({op: .MemZero, dst: NoValue, a: target, b: NoValue, imm: 32})
        b.copy(index, zero)
        b.jump(first)
        b.begin(first)
        let slot = b.op(.Add, .I64, temporary, b.op(.Shl, .I64, index, shift))
        b.store(.I64, slot, kind == .ReadFirst ? b.op(.Load, .I64, target) : 1_u32)
        b.emit(step)
        b.branch(b.op(.LtU, .I64, index, end), first, between)
        b.begin(between)
        let bias = kind == .ReadBetween ? b.op(.Load, .I64, target) : 2_u32
        b.copy(index, zero)
        if kind == .SkipSecond
        {
            b.branch(b.op(.LtU, .I64, 0, 1), second, done)
        }
        else
        {
            b.jump(second)
        }

        b.begin(second)
        let offset = b.op(.Shl, .I64, index, shift)
        let from   = b.op(.Add, .I64, kind == .ReadSecond ? target : temporary, offset)
        let output = b.op(.Add, .I64, target, offset)
        b.store(.I64, output, b.op(.Add, .I64, b.op(.Load, .I64, from), bias))
        b.emit(step)
        b.branch(b.op(.LtU, .I64, index, end), second, done)
        b.begin(done)
        b.ret(b.op(.Load, .I64, target, imm: 24))
        Swag.require(verifyModule(ref source).isValid())
        var module = source
        Swag.require(trimZeros(ref module) == (kind == .Full))
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(checkModule(ref module, ref source))
    }
}
