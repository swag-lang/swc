#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Work that a turn of a loop does not need: undoing the step of its counter, computing what never changes, keeping an
// address that another one gives.

private func built(module: *IrModule)->FlowGraph
{
    var graph: FlowGraph
    graph.build(ref module.functions[0])
    graph.findLoops()
    return graph
}

// Writes `do { counter += step; ...; sum += low bytes of counter - step } while counter < limit`.
private func addSteps(module: *IrModule, dice: *IrDice)
{
    let type    = dice.chance(50) ? IrType.I32 : .I64
    var b       = IrWriter.start(module, "steps", .I64, [.I64, .I64, .I64, .I64])
    let counter = b.value(type)
    let sum     = b.value(.I64)
    b.copy(counter, b.integer(type, cast(s64, dice.below(8)) - 5))
    b.copy(sum, 0)
    let loop = b.addBlock()
    let done = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    let step = cast(s64, 1 + dice.below(3))
    b.copy(sum, b.op(.Mul, .I64, sum, b.integer(.I64, 31)))
    b.emit({op: .Add, type: type, dst: counter, a: counter, b: b.integer(type, step)})
    for _ in dice.below(4)
    {
        b.copy(sum, b.op(.Xor, .I64, sum, dice.below(4)))
    }

    if dice.chance(20)
    {
        b.emit({op: .Add, type: type, dst: counter, a: counter, b: b.integer(type, 1)})
    }

    // One time in three, it is another number.
    let undone = b.op(.Add, type, counter, b.integer(type, dice.chance(30) ? 1 - step : -step))
    if dice.chance(30)
    {
        b.copy(sum, b.op(.Add, .I64, sum, type == .I64 ? counter : b.op(.ExtendU, .I64, counter)))
    }

    let wide = type == .I64 ? undone : b.op(dice.chance(50) ? .ExtendS : .ExtendU, .I64, undone)
    b.copy(sum, b.op(.Add, .I64, sum, b.op(.Mul, .I64, wide, b.integer(.I64, 7))))
    if dice.chance(30) and type == .I32
    {
        b.copy(sum, b.op(.Xor, .I64, sum, b.op(.ExtendS, .I64, undone)))
    }

    b.branch(b.op(.LtU, type, counter, b.integer(type, 20)), loop, done)
    b.begin(done)
    b.ret(sum)
}

#test
{
    var dice    = IrDice{31}
    var changed = 0_u32
    for seed in seedCount(300)
    {
        var source: IrModule
        addSteps(ref source, ref dice)
        let check = verifyModule(ref source)
        Swag.require(check.isValid(), check.message.toString())
        var module = source
        var graph  = built(ref module)
        var reader: StepReader
        if reader.run(ref module.functions[0], ref graph)
        {
            changed += 1
            Swag.require(verifyModule(ref module).isValid(), Format.toString("seed %", seed).toString())
            Swag.require(checkModule(ref module, ref source), Format.toString("seed %", seed).toString())
        }

        optimizeModule(ref module, .Full)
        Swag.require(checkModule(ref module, ref source), Format.toString("seed %", seed).toString())
    }

    Swag.require(changed > seedCount(300) / 3 and changed < seedCount(300) * 9 / 10, Format.toString("%", changed).toString())
}

// What the test of a loop computes again.
private enum Limit
{
    Sum         // `count + 1`, which never changes
    Loaded      // The memory, which nothing writes
    Written     // The memory, which each turn writes
    Grown       // `sum + 1`, which changes
}

private func addLimit(module: *IrModule, limit: Limit)
{
    var b       = IrWriter.start(module, "limit", .I64, [.I64, .I64, .I64, .I64])
    let counter = b.value(.I64)
    let sum     = b.value(.I64)
    let place   = b.op(.SlotAddress, .I64, b.slot(8))
    b.store(.I64, place, b.op(.And, .I64, 0, b.integer(.I64, 31)))
    b.copy(counter, b.integer(.I64, 0))
    b.copy(sum, 1)
    let head = b.addBlock()
    let body = b.addBlock()
    let rest = b.addBlock()
    let last = b.addBlock()
    let done = b.addBlock()
    b.jump(head)
    b.begin(head)
    let isLoaded = limit == .Loaded or limit == .Written
    let first    = isLoaded ? b.op(.Load, .I64, place) : b.op(.And, .I64, limit == .Sum ? 0 : sum, b.integer(.I64, 31))
    let end      = b.op(.Mul, .I64, first, b.integer(.I64, 3))
    b.branch(b.op(.LtU, .I64, counter, end), body, done)

    b.begin(body)
    b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 5)), counter))
    b.branch(b.op(.Eq, .I64, b.op(.And, .I64, sum, b.integer(.I64, 3)), b.integer(.I64, 0)), rest, last)
    b.begin(rest)
    b.copy(sum, b.op(.Xor, .I64, sum, 2))
    b.jump(last)
    b.begin(last)
    if limit == .Written
    {
        b.store(.I64, place, b.op(.And, .I64, sum, b.integer(.I64, 15)))
    }

    b.copy(counter, b.op(.Add, .I64, counter, b.integer(.I64, 1)))
    b.jump(head)
    b.begin(done)

    // What the test computed last.
    b.ret(b.op(.Add, .I64, sum, end))
}

// The test at the end of a turn only computes what changes.
#test
{
    for limit in Limit
    {
        var source: IrModule
        addLimit(ref source, limit)
        let place = Format.toString("limit %", limit)
        Swag.require(verifyModule(ref source).isValid(), place.toString())
        var module = source
        var graph  = built(ref module)
        var rotator: LoopRotator
        Swag.require(rotator.run(ref module.functions[0], [], ref graph), place.toString())
        let isFixed = limit == .Sum or limit == .Loaded
        Swag.require(countOf(ref module, 0, .Mul) == (isFixed ? 2_u32 : 3), place.toString())
        Swag.require(checkModule(ref module, ref source), place.toString())
        optimizeModule(ref module, .Full)
        Swag.require(checkModule(ref module, ref source), place.toString())
    }
}

// Writes a loop that reads `item` and `item + 8`, both in the frame. `kind` is what makes the difference.
private func addBases(module: *IrModule, kind: u32)
{
    var b       = IrWriter.start(module, "bases", .I64, [.I64, .I64, .I64, .I64])
    let counter = b.value(.I64)
    let sum     = b.value(.I64)
    let item    = b.op(.SlotAddress, .I64, b.slot(32))
    for i in 4_u32
    {
        b.store(.I64, item, i, i * 8)
    }

    let next = b.value(.I64)
    b.emit({op: .Add, type: .I64, dst: next, a: item, b: b.integer(.I64, 8)})
    if kind == 5
    {
        // It is another address when the loop starts.
        b.copy(sum, b.op(.Load, .I64, next))
        b.copy(next, b.op(.Add, .I64, item, b.op(.And, .I64, 0, b.integer(.I64, 8))))
    }

    b.copy(counter, b.integer(.I64, 0))
    b.copy(sum, kind == 5 ? sum : 1)
    let loop = b.addBlock()
    let done = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 5)), b.op(.Load, .I64, item, imm: 16)))
    b.store(.I64, item, sum, 24)
    if kind != 1
    {
        // The address goes elsewhere too.
        b.copy(sum, b.op(.Add, .I64, sum, b.op(.Load, .I64, b.op(.Add, .I64, next, b.op(.And, .I64, counter, b.integer(.I64, 8))))))
    }

    if kind == 2
    {
        b.copy(sum, b.op(.Add, .I64, sum, b.op(.Load, .I64, b.op(.Add, .I64, item, b.op(.And, .I64, counter, b.integer(.I64, 8))))))
    }

    if kind == 4
    {
        // The object holds its own address, which stays needed.
        b.store(.I64, item, item)
        b.store(.I64, item, sum)
    }

    if kind == 3
    {
        b.copy(next, b.op(.Add, .I64, item, b.op(.And, .I64, sum, b.integer(.I64, 8))))
    }

    b.copy(counter, b.op(.Add, .I64, counter, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, counter, b.integer(.I64, 30)), loop, done)
    b.begin(done)
    b.ret(sum)
}

// The loop reads and writes from the only address that it needs.
#test
{
    for kind in 6_u32
    {
        var source: IrModule
        addBases(ref source, kind)
        let place = Format.toString("kind %", kind)
        Swag.require(verifyModule(ref source).isValid(), place.toString())
        var module = source
        var graph  = built(ref module)
        var merger: BaseMerger
        Swag.require(merger.run(ref module.functions[0], ref graph) == (kind == 0), place.toString())
        Swag.require(verifyModule(ref module).isValid(), place.toString())
        Swag.require(checkModule(ref module, ref source), place.toString())
        if kind == 0
        {
            // The offsets go down by the constant of the sum.
            let function = ref module.functions[0]
            for ref inst in function.code.toSlice()[function.blocks[1].first until function.blocks[1].first + function.blocks[1].count]
            {
                Swag.require(inst.op != .Store or inst.imm == 16, place.toString())
            }
        }

        optimizeModule(ref module, .Full)
        Swag.require(checkModule(ref module, ref source), place.toString())
    }
}
