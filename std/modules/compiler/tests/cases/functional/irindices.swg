#global private

using Core

// Runs random loops over indices that wrap or not, before and after the optimizations.
#test
{
    const Count = 400
    for seed in 0_u64 until Count
    {
        let source = IrIndexRandomizer.build(seed)
        let check  = verifyModule(ref source)
        if not check.isValid()
        {
            Console.println(check.message)
            Swag.require(false)
        }

        var module = source
        optimizeModule(ref module, .Full)
        Swag.require(verifyModule(ref module).isValid())
        if not checkModule(ref module, ref source)
        {
            Console.println("seed ", seed)
            Swag.require(false)
        }
    }
}

// Writes `for i < rows: for j < columns: sum += cells[i * width + j + 3]`, with indices of 32 bits.
func buildTable(columns: u32, width: s64)->IrModule
{
    var module: IrModule
    var b   = IrWriter.start(ref module, "table", .I64, [.I64, .I32])
    let one = b.integer(.I32, 1)
    let sum = b.value(.I64)
    let i   = b.value(.I32)
    let j   = b.value(.I32)
    b.copy(sum, b.integer(.I64, 0))
    b.copy(i, b.integer(.I32, 0))
    let rows  = b.addBlock()
    let cells = b.addBlock()
    let next  = b.addBlock()
    let done  = b.addBlock()
    b.jump(rows)
    b.begin(rows)
    b.copy(j, b.integer(.I32, 0))
    b.jump(cells)

    b.begin(cells)
    let index   = b.op(.Add, .I32, b.op(.Add, .I32, b.op(.Mul, .I32, i, b.integer(.I32, width)), j), b.integer(.I32, 3))
    let address = b.op(.Add, .I64, 0, b.op(.Shl, .I64, b.op(.ExtendU, .I64, index), b.integer(.I64, 3)))
    b.copy(sum, b.op(.Add, .I64, sum, b.op(.Load, .I64, address)))
    b.copy(j, b.op(.Add, .I32, j, one))
    b.branch(b.op(.LtU, .I32, j, columns ? b.integer(.I32, columns) : 1), cells, next)

    b.begin(next)
    b.copy(i, b.op(.Add, .I32, i, one))
    b.branch(b.op(.LtU, .I32, i, b.integer(.I32, 100)), rows, done)
    b.begin(done)
    b.ret(sum)
    return module
}

// Returns how many instructions the loop that contains the load has.
func innerCount(module: *const IrModule)->u32
{
    let function = ref module.functions[0]
    for block in function.blocks
    {
        for ref inst in function.code[block.first until block.first + block.count] where inst.op == .Load
        {
            return block.count
        }
    }

    return 0
}

#test
{
    // Everything that depends on the row leaves the inner loop when the index cannot wrap: what remains
    // is the scale of the column and its sum for the address, the load, the sum,
    // the next column, the test and the branch.
    var module = buildTable(100, 100)
    optimizeModule(ref module, .Full)
    let count = innerCount(ref module)
    Swag.require(count == 7)

    // With a limit that is not known, or a product too large, the index stays as it is.
    module = buildTable(0, 100)
    optimizeModule(ref module, .Full)
    Swag.require(innerCount(ref module) > count)
    module = buildTable(100, 0x0400_0000)
    optimizeModule(ref module, .Full)
    Swag.require(innerCount(ref module) > count)
}

// What makes a counter pass the limit it is compared with.
enum Escape
{
    None          // Nothing: it starts again from zero with each turn of the loop around
    Entry         // It goes on from where it was
    OldTest       // It is compared before the step
    Inclusive     // It can be equal to the limit
    TwoWays       // Some turns go back from another place, without a step
    AfterLoop     // It is read after the loop
    Opposite      // The loop ends when the test holds, which it never does
    Endless       // No test follows the step
}

// Writes a loop, run 20 times, whose counter goes from `first` to 10, and adds `extension(counter + distance)`.
func buildCounter(escape: Escape, extension: IrOp, distance: s64, first = 0_s64)->IrModule
{
    var module: IrModule
    var b    = IrWriter.start(ref module, "counter", .I64, [.I64, .I64, .I64, .I64])
    let one  = b.integer(.I32, 1)
    let sum  = b.value(.I64)
    let turn = b.value(.I32)
    let i    = b.value(.I32)
    b.copy(sum, b.integer(.I64, 0))
    b.copy(turn, b.integer(.I32, 0))
    b.copy(i, b.integer(.I32, first))
    let outer = b.addBlock()
    let inner = b.addBlock()
    b.jump(outer)

    func add(b: *IrWriter, sum, i: u32, extension: IrOp, distance: s64)
    {
        let index = b.op(.Add, .I32, i, b.integer(.I32, distance))
        b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 31)), b.op(extension, .I64, index)))
    }

    b.begin(outer)
    if escape != .Entry
    {
        b.copy(i, b.integer(.I32, first))
    }

    b.copy(sum, b.op(.Xor, .I64, sum, b.op(.ExtendU, .I64, turn)))
    b.jump(inner)
    b.begin(inner)
    if escape != .AfterLoop
    {
        add(ref b, sum, i, extension, distance)
    }
    else
    {
        // Something that keeps the loop.
        b.copy(sum, b.op(.Xor, .I64, sum, b.op(.ExtendU, .I64, i)))
    }

    if escape == .TwoWays
    {
        let other = b.addBlock()
        let next  = b.addBlock()
        b.branch(b.op(.Eq, .I64, b.op(.And, .I64, sum, b.integer(.I64, 3)), b.integer(.I64, 1)), other, next)
        b.begin(other)
        b.copy(sum, b.op(.Add, .I64, sum, b.integer(.I64, 5)))
        b.jump(inner)
        b.begin(next)
    }

    var test: u32
    if escape == .OldTest
    {
        test = b.op(.LtU, .I32, i, b.integer(.I32, 10))
    }

    b.copy(i, b.op(.Add, .I32, i, one))
    switch escape
    {
    case .OldTest:   break
    case .Inclusive: test = b.op(.LeU, .I32, i, b.op(.And, .I32, b.op(.Truncate, .I32, 1), b.integer(.I32, 10)))
    case .Opposite:  test = b.op(.LtU, .I32, i, b.integer(.I32, 1))
    default:         test = b.op(.LtU, .I32, i, b.integer(.I32, 10))
    }

    let next = b.addBlock()
    if escape == .Opposite or escape == .Endless
    {
        // Something else stops the loop.
        let stop = b.addBlock()
        let back = b.addBlock()
        let fuel = b.op(.Eq, .I32, i, b.op(.Or, .I32, b.op(.And, .I32, b.op(.Truncate, .I32, 1), one), b.integer(.I32, 30)))
        b.branch(escape == .Opposite ? test : fuel, next, back)
        b.begin(back)
        if escape == .Opposite
        {
            b.branch(fuel, stop, inner)
        }
        else
        {
            b.jump(inner)
        }

        b.begin(stop)
        b.jump(next)
    }
    else
    {
        b.branch(test, inner, next)
    }

    b.begin(next)
    if escape == .AfterLoop
    {
        add(ref b, sum, i, extension, distance)
    }

    let done = b.addBlock()
    b.copy(turn, b.op(.Add, .I32, turn, one))
    b.branch(b.op(.LtU, .I32, turn, b.integer(.I32, 20)), outer, done)
    b.begin(done)
    b.ret(sum)
    return module
}

// The index wraps, or changes sign, for one value of the counter that a wrong bound would forget.
#test
{
    for escape in [Escape.None, .Entry, .OldTest, .Inclusive, .TwoWays, .AfterLoop, .Opposite, .Endless]
    {
        for extension in [IrOp.ExtendU, .ExtendS]
        {
            for near in 0 until 45
            {
                let first  = near % 3
                let source = buildCounter(escape, extension, (extension == .ExtendU ? 0x1_0000_0000 : 0x8000_0000) - near / 3, first)
                Swag.require(verifyModule(ref source).isValid())
                var module = source
                optimizeModule(ref module, .Full)
                Swag.require(checkModule(ref module, ref source))
            }
        }
    }
}

// Writes a loop that stops when its counter is below ten, which happens once it has wrapped.
func buildWrapping(factor: s64)->IrModule
{
    var module: IrModule
    var b    = IrWriter.start(ref module, "wrapping", .I64, [.I64, .I64, .I64, .I64])
    let sum  = b.value(.I64)
    let i    = b.value(.I32)
    let loop = b.addBlock()
    let done = b.addBlock()
    b.copy(sum, 0)
    b.copy(i, b.integer(.I32, 5))
    b.jump(loop)
    b.begin(loop)
    b.copy(sum, b.op(.Add, .I64, sum, b.op(.ExtendU, .I64, b.op(.Mul, .I32, i, b.integer(.I32, factor)))))
    b.copy(i, b.op(.Add, .I32, i, b.integer(.I32, 0x1000_0000)))
    b.branch(b.op(.LtU, .I32, i, b.integer(.I32, 10)), done, loop)
    b.begin(done)
    b.ret(sum)
    return module
}

#test
{
    for factor in [1, 2, 3, 7, 8, 12]
    {
        let source = buildWrapping(factor)
        var module = source
        optimizeModule(ref module, .Full)
        Swag.require(checkModule(ref module, ref source))
    }
}

// Adds the counter of a loop that goes on while it is below a limit that is not known, which can be negative.
private func buildOpenLoop(test, extension: IrOp, first, step: s64)->IrModule
{
    var module: IrModule
    var b     = IrWriter.start(ref module, "open", .I64, [.I64, .I64, .I64, .I64])
    let limit = b.op(.Truncate, .I32, 0)
    let sum   = b.value(.I64)
    let i     = b.value(.I32)
    let loop  = b.addBlock()
    let done  = b.addBlock()
    b.copy(sum, 0)
    b.copy(i, b.integer(.I32, first))
    b.jump(loop)
    b.begin(loop)
    b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 31)), b.op(extension, .I64, i)))
    b.copy(i, b.op(.Add, .I32, i, b.integer(.I32, step)))
    b.branch(b.op(test, .I32, i, limit), loop, done)
    b.begin(done)
    b.ret(b.op(.Add, .I64, sum, b.op(.ExtendS, .I64, i)))
    return module
}

// Returns whether a loop of `module` counts on 32 bits.
private func countsNarrow(module: *const IrModule)->bool
{
    for ref inst in module.functions[0].code where inst.op == .Add and inst.type == .I32
    {
        return true
    }

    return false
}

#test
{
    for first in [0, 7, 0x7FFF_FFF0, 0x7FFF_FFFF, 0xFFFF_FFF0]
    {
        for test in [IrOp.LtS, .LtU, .LeS, .LeU, .Ne]
        {
            for extension in [IrOp.ExtendS, .ExtendU]
            {
                for step in [1, 3]
                {
                    let source = buildOpenLoop(test, extension, first, step)
                    var module = source
                    optimizeModule(ref module, .Full)
                    Swag.require(verifyModule(ref module).isValid())
                    Swag.require(checkModule(ref module, ref source))
                }
            }
        }
    }

    func isNarrow(test: IrOp, first, step: s64)->bool
    {
        var module = buildOpenLoop(test, test == .LtU ? .ExtendU : .ExtendS, first, step)
        optimizeModule(ref module, .Full)
        return countsNarrow(ref module)
    }

    // A counter that grows by one stops at the limit. By three, or up to the limit itself, it could wrap.
    Swag.require(not isNarrow(.LtS, 0, 1))
    Swag.require(isNarrow(.LtS, 0, 3))
    Swag.require(isNarrow(.LeS, 0, 1))
    Swag.require(isNarrow(.Ne, 0, 1))
    Swag.require(isNarrow(.LtS, 0x7FFF_FFFF, 1))
}

// Writes a loop that computes the next index in its first block, and gives it to the counter in its last one.
private func buildSplitLoop(first, step: s64, test: IrOp)->IrModule
{
    var module: IrModule
    var b     = IrWriter.start(ref module, "split", .I64, [.I64, .I64, .I64, .I64])
    let limit = b.op(.Truncate, .I32, 0)
    let place = b.op(.SlotAddress, .I64, b.slot(64))
    let sum   = b.value(.I64)
    let i     = b.value(.I32)
    let loop  = b.addBlock()
    let odd   = b.addBlock()
    let last  = b.addBlock()
    let done  = b.addBlock()
    b.emit({op: .MemZero, dst: NoValue, a: place, imm: 64})
    b.copy(sum, 0)
    b.copy(i, b.integer(.I32, first))
    b.branch(b.op(test, .I32, i, limit), loop, done)
    b.begin(loop)
    let wide = b.op(.ExtendU, .I64, i)
    let next = b.op(.Add, .I32, i, b.integer(.I32, step))
    b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 31)), b.op(.Xor, .I64, wide, b.op(.Shl, .I64, b.op(.ExtendU, .I64, next), b.integer(.I64, 3)))))
    b.branch(b.op(.Eq, .I64, b.op(.And, .I64, sum, b.integer(.I64, 5)), b.integer(.I64, 1)), odd, last)
    b.begin(odd)
    b.store(.I64, b.op(.Add, .I64, place, b.op(.And, .I64, sum, b.integer(.I64, 56))), wide)
    b.jump(last)
    b.begin(last)
    b.copy(i, next)
    b.branch(b.op(test, .I32, next, limit), loop, done)
    b.begin(done)
    for at in 8
    {
        b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 31)), b.op(.Load, .I64, place, imm: at * 8)))
    }

    b.ret(sum)
    return module
}

#test
{
    for first in [0, 7, 0x7FFF_FFF0, 0xFFFF_FFF0]
    {
        for test in [IrOp.LtU, .LtS, .LeU, .Ne]
        {
            for step in [1, 3]
            {
                let source = buildSplitLoop(first, step, test)
                var module = source
                Swag.require(verifyModule(ref source).isValid(), verifyModule(ref source).message)
                optimizeModule(ref module, .Full)
                Swag.require(checkModule(ref module, ref source))
                if first == 0 and test != .LtS
                {
                    Swag.require(countsNarrow(ref module) == (test != .LtU or step != 1), Format.toString("% %", test, step).toString())
                }
            }
        }
    }
}

// Where the same number is an index on one side of a test, and can be negative elsewhere.
private enum Order: u8
{
    IndexFirst
    IndexLast
    TwoSides     // Each one is on its own side
}

// Reads an integer around the middle of eight ones, at a distance from -4 to 3, as an index when it is not negative.
private func buildSharedIndex(order: Order)->IrModule
{
    var module: IrModule
    var b      = IrWriter.start(ref module, "shared", .I64, [.I64, .I64, .I64, .I64])
    let start  = b.op(.SlotAddress, .I64, b.slot(64))
    let middle = b.op(.Add, .I64, start, b.integer(.I64, 32))
    for i in 8
    {
        b.store(.I64, start, b.op(.Add, .I64, 1, b.integer(.I64, i * i + 1)), cast(u64, i) * 8)
    }

    func extend(b: *IrWriter, number: u32, isIndex: bool)->u32
    {
        let result = b.value(.I64)
        b.emit({op: .ExtendS, type: .I64, dst: result, a: number, detail: isIndex ? 1 : 0})
        return result
    }

    func read(b: *IrWriter, middle, distance: u32)->u32
        => b.op(.Load, .I64, b.op(.Add, .I64, middle, b.op(.Shl, .I64, distance, b.integer(.I64, 3))))

    let number  = b.op(.ShrS, .I32, b.op(.Shl, .I32, b.op(.Truncate, .I32, 0), b.integer(.I32, 29)), b.integer(.I32, 29))
    let test    = b.op(.LtS, .I32, number, b.integer(.I32, 0))
    let sum     = b.value(.I64)
    let below   = b.addBlock()
    let above   = b.addBlock()
    let done    = b.addBlock()
    let isApart = order == .TwoSides
    let index   = order == .IndexFirst ? extend(ref b, number, true) : NoValue
    let whole   = isApart ? NoValue : extend(ref b, number, false)
    let last    = order == .IndexLast ? extend(ref b, number, true) : index
    b.copy(sum, isApart ? 2 : read(ref b, middle, whole))
    b.branch(test, below, above)
    b.begin(below)
    if isApart
    {
        b.copy(sum, b.op(.Add, .I64, sum, read(ref b, middle, extend(ref b, number, false))))
    }

    b.jump(done)
    b.begin(above)
    b.copy(sum, b.op(.Sub, .I64, sum, read(ref b, middle, isApart ? extend(ref b, number, true) : last)))
    b.jump(done)
    b.begin(done)
    b.ret(sum)
    return module
}

// Returns whether `module` extends a number with its sign.
private func readsSign(module: *const IrModule)->bool
{
    for ref inst in module.functions[0].code where inst.op == .ExtendS
    {
        return true
    }

    return false
}

// An index needs no sign, and gives none to the same number elsewhere.
#test
{
    for order in Order
    {
        let source = buildSharedIndex(order)
        Swag.require(verifyModule(ref source).isValid())
        for level in [OptimizationLevel.Fast, .Full]
        {
            var module = source
            optimizeModule(ref module, level)
            Swag.require(verifyModule(ref module).isValid())
            Swag.require(checkModule(ref module, ref source), Format.toString("% %", order, level).toString())
            Swag.require(readsSign(ref module))
        }
    }
}

// Nothing tells the sign of the number, except that it is an index.
#test
{
    for isIndex in [false, true]
    {
        var module: IrModule
        var b      = IrWriter.start(ref module, "element", .I64, [.I64, .I32])
        let number = b.value(.I64)
        b.emit({op: .ExtendS, type: .I64, dst: number, a: 1, detail: isIndex ? 1 : 0})
        b.ret(b.op(.Load, .I64, b.op(.Add, .I64, 0, b.op(.Shl, .I64, number, b.integer(.I64, 3)))))
        optimizeModule(ref module, .Full)
        Swag.require(readsSign(ref module) == not isIndex)
    }
}

// Writes a loop that goes around the 32 bits, and mixes `extension(x + distance)` for numbers `x` made of multiples.
// Tells whether a power of two greater than the distance divides `x`.
private func buildMultiples(seed: u64, distance: s64, isMultiple: *bool)->IrModule
{
    var dice  = IrDice{seed}
    var module: IrModule
    var b     = IrWriter.start(ref module, "multiples", .I64, [.I64, .I64, .I64, .I64])
    let sum   = b.value(.I64)
    let turn  = b.value(.I32)
    let place = b.value(.I32)

    // Both the first place and the step can have less zeros than the other.
    let shift = 1 + dice.below(4)
    let step  = (cast(s64, dice.below(5)) - 2) << cast(s64, shift)
    let first = -(cast(s64, 1 + dice.below(8)) << cast(s64, dice.chance(70) ? shift : dice.below(4)))
    b.copy(sum, b.integer(.I64, 7))
    b.copy(turn, b.integer(.I32, 0))
    b.copy(place, b.integer(.I32, first))
    let loop = b.addBlock()
    let done = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    let count = dice.below(5)
    let whole = b.op(.Truncate, .I32, b.op(.Add, .I64, dice.below(4), b.op(.ExtendU, .I64, turn)))
    let part  = dice.chance(50) ? b.op(.Shl, .I32, whole, b.integer(.I32, count)) : b.op(.Mul, .I32, whole, b.integer(.I32, 3_s64 << cast(s64, count)))
    let x     = dice.chance(30) ? part : dice.chance(40) ? place : b.op(dice.chance(70) ? IrOp.Add : .Sub, .I32, place, part)
    let index = b.op(.Add, .I32, x, b.integer(.I32, distance))
    let from  = b.op(dice.chance(70) ? IrOp.ExtendU : .ExtendS, .I64, index)
    b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 31)), from))
    b.copy(place, b.op(.Add, .I32, place, b.integer(.I32, step)))
    b.copy(turn, b.op(.Add, .I32, turn, b.integer(.I32, 1)))
    b.branch(b.op(.LtU, .I32, turn, b.integer(.I32, 40)), loop, done)
    b.begin(done)
    b.ret(sum)
    deref isMultiple = x == part and 1_u32 << count > cast(u32, distance)
    return module
}

// A sum that wraps on 32 bits is not one on 64 bits, but the low bits that a multiple does not have can be set there.
#test
{
    for seed in seedCount(1200)
    {
        var isMultiple: bool
        let distance = 1 + cast(s64, seed % 9)
        let source   = buildMultiples(seed, distance, ref isMultiple)
        let place    = Format.toString("seed %", seed)
        let check    = verifyModule(ref source)
        Swag.require(check.isValid(), check.message.toString())
        var module = source
        var graph: FlowGraph
        graph.build(ref module.functions[0])
        graph.findLoops()
        var simplifier: IndexSimplifier
        let isChanged = simplifier.run(ref module.functions[0], ref graph)
        Swag.require(isChanged or not isMultiple, place.toString())
        Swag.require(verifyModule(ref module).isValid(), place.toString())
        Swag.require(checkModule(ref module, ref source), place.toString())
        optimizeModule(ref module, .Full)
        Swag.require(checkModule(ref module, ref source), place.toString())
    }
}
