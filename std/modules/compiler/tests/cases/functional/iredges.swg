#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Writes a loop whose turns compare the counter with numbers close to its ends, or not.
struct EdgeWriter
{
    dice:     IrDice
    b:        IrWriter
    type:     IrType
    isSigned: bool
    isKnown:  bool     // The limit is a constant
    start:    s64
    end:      s64
    counter:  u32
    limit:    u32
    sum:      u32
}

impl EdgeWriter
{
    // Returns the counter, or the number that it is compared with.
    mtd operand(isMoving: bool)->u32
    {
        let b      = ref .b
        let near   = cast(s64, .dice.below(9)) - 4
        let number = b.integer(.type, near)
        if isMoving
        {
            return .dice.chance(40) ? .counter : b.op(.Add, .type, .counter, number)
        }

        switch .dice.below(6)
        {
        case 0:  return .limit
        case 1:  return b.integer(.type, .start + near)
        case 2:  return b.integer(.type, .end + near)
        case 3:  return b.integer(.type, cast(s64, .dice.below(80)))
        default: return b.op(.Add, .type, .limit, number)
        }
    }

    // Writes a function that gives a number for the turns of the loop, and what the counter is after it.
    mtd write(module: *IrModule)
    {
        // A function that is too large to be copied where it is called.
        .b = IrWriter.start(module, "leaf", .I64, [.I64, .I64])
        var mixed = 0_u32
        for i in 60
        {
            mixed = .b.op(.Xor, .I64, .b.op(.Mul, .I64, mixed, .b.integer(.I64, i * 2 + 3)), i & 1)
        }

        .b.ret(mixed)
        .b = IrWriter.start(module, "main", .I64, [.I64, .I64, .I64, .I64])
        let b = ref .b
        .type     = .dice.pick([IrType.I64, .I32])
        .isSigned = .dice.chance(50)
        .isKnown  = .dice.chance(40)
        .start    = .dice.chance(60) ? 0 : cast(s64, .dice.below(5))
        .end      = .start + 1 + cast(s64, .dice.below(70))
        .counter  = b.value(.type)
        .sum      = b.value(.I64)
        .limit    = b.integer(.type, .end)
        if not .isKnown
        {
            // The parameters are often large, and this has all the small numbers.
            let mixed = b.op(.ShrU, .I64, b.op(.Mul, .I64, b.op(.Xor, .I64, 0, 1), b.integer(.I64, 0x1E37_79B9_7F4A_7C15)), b.integer(.I64, 57))
            .limit = .type == .I64 ? mixed : b.op(.Truncate, .I32, mixed)
        }

        let less  = .isSigned ? IrOp.LtS : .LtU
        let outer = .dice.chance(30)
        let turns = b.value(.I64)
        let again = b.addBlock()
        let loop  = b.addBlock()
        let next  = b.addBlock()
        let done  = b.addBlock()
        let zero  = b.integer(.type, .start)
        b.copy(.sum, 2)
        b.copy(turns, b.integer(.I64, 0))

        // A loop that does not start again goes on from where it was.
        let starts = .dice.chance(80)
        if not starts
        {
            b.copy(.counter, zero)
        }

        b.jump(again)
        b.begin(again)
        if starts
        {
            b.copy(.counter, zero)
            b.branch(b.op(less, .type, .counter, .limit), loop, next)
        }
        else
        {
            b.jump(loop)
        }

        b.begin(loop)
        for _ in 1 + .dice.below(4)
        {
            const Ops: [4] IrOp = [.LtS, .LeS, .LtU, .LeU]
            let isFirst = .dice.chance(60)
            let one     = .operand(isFirst)
            let two     = .operand(not isFirst)
            let isAlike = .dice.chance(70)
            let op      = isAlike ? (.isSigned ? .dice.pick([IrOp.LtS, .LeS]) : .dice.pick([IrOp.LtU, .LeU])) : .dice.pick(Ops)
            let test    = b.op(op, .type, one, two)
            let picked  = b.op(.Select, .I64, b.integer(.I64, .dice.below(100)), b.integer(.I64, .dice.below(100)), imm: test)
            b.copy(.sum, b.op(.Add, .I64, b.op(.Mul, .I64, .sum, b.integer(.I64, 31)), picked))
        }

        if .dice.chance(15)
        {
            let place = .type == .I64 ? .counter : b.op(.ExtendU, .I64, .counter)
            b.copy(.sum, b.call(.Call, .I64, 0, [.sum, place]))
        }

        let update = b.op(.Add, .type, .counter, b.integer(.type, 1))
        b.copy(.counter, update)
        b.branch(b.op(less, .type, .dice.chance(50) ? update : .counter, .limit), loop, next)
        b.begin(next)
        b.copy(turns, b.op(.Add, .I64, turns, b.integer(.I64, 1)))
        b.branch(b.op(.LtU, .I64, turns, b.integer(.I64, outer ? 3 : 1)), again, done)
        b.begin(done)
        let last = .type == .I64 ? .counter : b.op(.ExtendU, .I64, .counter)
        b.ret(b.op(.Add, .I64, b.op(.Mul, .I64, .sum, b.integer(.I64, 31)), last))
    }
}

// The turns give the same numbers when the ends of a loop are apart from its middle.
#test
{
    let seeds   = seedCount(600)
    var changed = 0_u32
    for seed in seeds
    {
        var module: IrModule
        var writer = EdgeWriter{dice: IrDice{seed}, b: IrWriter{ref module, 0, 0}, type: .I64}
        writer.write(ref module)
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        let source = module

        var graph:    FlowGraph
        var splitter: EdgeSplitter
        graph.build(ref module.functions[1])
        graph.findLoops()
        if not splitter.run(ref module.functions[1], ref graph)
        {
            continue
        }

        changed += 1
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        for x in 40_u64
        {
            var before = IrInterpreter{module: ref source}
            var after  = IrInterpreter{module: ref module}
            let wanted = before.run(1, [x, 5, x * 3, 1])
            Swag.require(wanted == after.run(1, [x, 5, x * 3, 1]), Format.toString("seed %, %", seed, x).toString())
        }

        optimizeModule(ref module)
        Swag.require(checkModule(ref module, ref source), Format.toString("optimized seed %", seed).toString())
    }

    Swag.require(changed > seeds / 4, Format.toString("only % loops", changed).toString())
}

// A reversal can reuse the first element. A fixed bound and a copy
// in just one direction must leave the loop alone.
#test
{
    enum Shape
    {
        Swap
        Fixed
        Copy
    }

    for shape in Shape
    {
        var module: IrModule
        var b   = IrWriter.start(ref module, "reverse", .I64, [.I64])
        let row = b.op(.SlotAddress, .I64, b.slot(64))
        for i in 8_u64
        {
            b.store(.I64, row, b.integer(.I64, i + 1), i * 8)
        }

        let zero  = b.integer(.I64, 0)
        let one   = b.integer(.I64, 1)
        let shift = b.integer(.I64, 3)
        let left  = b.value(.I64)
        let right = b.value(.I64)
        let loop  = b.addBlock()
        let done  = b.addBlock()
        b.copy(left, zero)
        b.copy(right, b.op(.And, .I64, 0, b.integer(.I64, 7)))
        b.branch(b.op(.LtU, .I64, left, right), loop, done)
        b.begin(loop)
        let a     = b.op(.Add, .I64, row, b.op(.Shl, .I64, left, shift))
        let z     = b.op(.Add, .I64, row, b.op(.Shl, .I64, right, shift))
        let value = b.op(.Load, .I64, a)
        b.store(.I64, a, b.op(.Load, .I64, z))
        if shape != .Copy
        {
            b.store(.I64, z, value)
        }

        b.copy(left, b.op(.Add, .I64, left, one))
        if shape != .Fixed
        {
            b.copy(right, b.op(.Sub, .I64, right, one))
        }

        b.branch(b.op(.LtU, .I64, left, right), loop, done)
        b.begin(done)
        var total = zero
        for i in 8_u64
        {
            total = b.op(.Add, .I64, b.op(.Shl, .I64, total, shift), b.op(.Load, .I64, row, imm: i * 8))
        }

        b.ret(total)
        let source   = module
        let function = ref module.functions[0]
        var graph: FlowGraph
        graph.build(function)
        graph.findLoops()
        var splitter: EdgeSplitter
        let changed = splitter.run(function, ref graph)
        Swag.require(changed == (shape == .Swap), Format.toString("%", shape).toString())
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(checkModule(ref module, ref source))
    }
}
