#global private

using Core

private const TableBytes = 1024_u32

// Tells how the counter of the inner loop changes.
private enum CounterShape
{
    Step           // By a constant, once
    Named          // The same, through another value
    TwoSteps       // Twice
    Conditional    // By one of two constants
    Multiplied     // By a product
    FromInput      // By a constant, from a number that only the caller knows
}

// Writes two loops that read and write a table at products of their counters.
private func addTable(module: *IrModule, shape: CounterShape, seed: u64)
{
    const Factors: [6] u32 = [12, 20, 24, 28, 36, 40]
    var dice  = IrDice{seed}
    var b     = IrWriter.start(module, "table", .I64, [.I64, .I64, .I64, .I64])
    let table = b.op(.SlotAddress, .I64, b.slot(TableBytes))
    for i in TableBytes / 8
    {
        b.store(.I64, b.op(.Add, .I64, table, b.integer(.I64, i * 8)), b.op(.Mul, .I64, b.op(.Add, .I64, i & 3, b.integer(.I64, i)), b.integer(.I64, 0x9E37_79B1)))
    }

    let factor = b.integer(.I64, dice.pick(Factors))
    let other  = b.integer(.I64, dice.chance(50) ? 8 : dice.pick(Factors))
    let step   = 1 + dice.below(2)
    let zero   = b.integer(.I64, 0)
    let row    = b.value(.I64)
    let k      = b.value(.I64)
    let sum    = b.value(.I32)
    let limit  = b.op(.And, .I64, 0, b.integer(.I64, 7))
    b.copy(row, zero)
    b.copy(sum, b.integer(.I32, 1))
    let outer = b.addBlock()
    let inner = b.addBlock()
    let next  = b.addBlock()
    let done  = b.addBlock()
    b.jump(outer)
    b.begin(outer)
    b.copy(k, shape == .FromInput ? b.op(.And, .I64, 1, b.integer(.I64, 3)) : dice.chance(50) ? row : b.integer(.I64, dice.below(3)))
    let scale = b.op(.Load, .I32, b.op(.Add, .I64, table, b.op(.Mul, .I64, row, factor)))
    b.jump(inner)
    b.begin(inner)

    // At most 15 * 40 + 7 * 40 bytes from the start.
    let near  = b.op(.And, .I64, k, b.integer(.I64, 15))
    let plain = shape == .Multiplied ? near : k
    let first = b.op(.Add, .I64, b.op(.Add, .I64, table, b.op(.Mul, .I64, plain, factor)), b.op(.Mul, .I64, row, other))
    let last  = b.op(.Add, .I64, table, b.op(.Mul, .I64, plain, other))
    let value = b.op(.Load, .I32, first)
    let one   = b.op(.Mul, .I32, b.op(.Mul, .I32, dice.chance(50) ? scale : value, value), dice.chance(50) ? scale : b.op(.Truncate, .I32, 2))
    b.copy(sum, b.op(.Add, .I32, b.op(.Mul, .I32, sum, b.integer(.I32, 31)), one))
    if dice.chance(50)
    {
        b.store(.I32, last, sum)
    }

    let half    = b.op(.Truncate, .I32, k)
    let grown   = b.op(.Add, .I64, k, b.integer(.I64, step))
    let isEarly = dice.chance(50)
    if isEarly
    {
        addScaled(ref b, table, sum, half)
    }

    switch shape
    {
    case .Step, .FromInput:
        b.copy(k, grown)

    case .Named:
        b.store(.I32, table, b.op(.Truncate, .I32, grown))
        b.copy(k, grown)

    case .TwoSteps:
        b.copy(k, grown)
        b.copy(sum, b.op(.Xor, .I32, sum, b.op(.Load, .I32, b.op(.Add, .I64, table, b.op(.Mul, .I64, k, factor)))))
        b.copy(k, b.op(.Add, .I64, k, b.integer(.I64, 1)))

    case .Conditional:
        let isOdd = b.op(.Ne, .I32, b.op(.And, .I32, sum, b.integer(.I32, 1)), b.integer(.I32, 0))
        b.copy(k, b.op(.Select, .I64, grown, b.op(.Add, .I64, k, b.integer(.I64, 1)), isOdd))

    case .Multiplied:
        b.copy(k, b.op(.Add, .I64, b.op(.Mul, .I64, k, b.integer(.I64, 3)), b.integer(.I64, 1)))
    }

    // The counter may have changed since.
    if not isEarly
    {
        addScaled(ref b, table, sum, dice.chance(50) ? half : b.op(.Truncate, .I32, k))
    }

    b.branch(b.op(.LtU, .I64, k, b.integer(.I64, 12)), inner, next)
    b.begin(next)
    b.copy(row, b.op(.Add, .I64, row, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, row, limit), outer, done)
    b.begin(done)
    b.ret(b.op(.Add, .I64, b.op(.ExtendU, .I64, sum), b.op(.Mul, .I64, k, factor)))
}

// Adds what the table has at `half * 408 >> 5` to `sum`.
private func addScaled(b: *IrWriter, table, sum, half: u32)
{
    let place = b.op(.ShrU, .I32, b.op(.Mul, .I32, half, b.integer(.I32, 408)), b.integer(.I32, 5))
    let index = b.op(.ExtendU, .I64, b.op(.And, .I32, place, b.integer(.I32, 255)))
    b.copy(sum, b.op(.Xor, .I32, sum, b.op(.Load, .I32, b.op(.Add, .I64, table, b.op(.Mul, .I64, index, b.integer(.I64, 4))))))
}

// Products of counters become counters, and products of what does not change leave the loop.
#test
{
    for shape in CounterShape
    {
        for seed in seedCount(50)
        {
            var module: IrModule
            addTable(ref module, shape, seed)
            Swag.require(verifyModule(ref module).isValid())
            var reduced = module
            optimizeModule(ref reduced, .Full)
            Swag.require(checkModule(ref reduced, ref module), Format.toString("shape % seed %", cast(u32, shape), seed).toString())
        }
    }
}

// Returns the number of products in the loops of the only function of `module`.
private func countLoopProducts(module: *IrModule, type: IrType)->u32
{
    var graph: FlowGraph
    var count    = 0_u32
    let function = ref module.functions[0]
    graph.build(function)
    graph.findLoops()
    for ref block, i in function.blocks where graph.loopOf[i] != NoValue
    {
        for at in block.first until block.first + block.count where function.code[at].op == .Mul and function.code[at].type == type
        {
            count += 1
        }
    }

    return count
}

// Writes `sum += p[i * 800] * a * b`, or a loop that uses the product `i * 800` as a number.
private func addColumn(module: *IrModule, factor: u64, isNumber: bool)
{
    var b     = IrWriter.start(module, "column", .I32, [.I64, .I64, .I32, .I32])
    let i     = b.value(.I64)
    let sum   = b.value(.I32)
    b.copy(i, b.integer(.I64, 0))
    b.copy(sum, b.integer(.I32, 0))
    let loop = b.addBlock()
    let done = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    let place = b.op(.Mul, .I64, i, b.integer(.I64, factor))
    let value = isNumber ? b.op(.Truncate, .I32, place) : b.op(.Load, .I32, b.op(.Add, .I64, 0, place))
    b.copy(sum, b.op(.Add, .I32, sum, b.op(.Mul, .I32, b.op(.Mul, .I32, 2, value), 3)))
    b.copy(i, b.op(.Add, .I64, i, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, i, 1), loop, done)
    b.begin(done)
    b.ret(sum)
    optimizeModule(module, .Full)
}

// The low half of a counter has its products too, when they tell a place.
#test
{
    for isPlace in [true, false]
    {
        var module: IrModule
        var b     = IrWriter.start(ref module, "scale", .I64, [.I64, .I64])
        let i     = b.value(.I64)
        let sum   = b.value(.I64)
        let loop  = b.addBlock()
        let done  = b.addBlock()
        b.copy(i, b.integer(.I64, 0))
        b.copy(sum, i)
        b.jump(loop)
        b.begin(loop)
        let wide  = b.op(.Mul, .I32, b.op(.Truncate, .I32, i), b.integer(.I32, 408))
        let place = b.op(.ExtendU, .I64, b.op(.ShrU, .I32, wide, b.integer(.I32, 8)))
        b.copy(sum, b.op(.Xor, .I64, b.op(.Add, .I64, sum, sum), isPlace ? b.op(.Load, .I64, b.op(.Add, .I64, 0, place)) : place))
        b.copy(i, b.op(.Add, .I64, i, b.integer(.I64, 1)))
        b.branch(b.op(.LtU, .I64, i, 1), loop, done)
        b.begin(done)
        b.ret(sum)
        optimizeModule(ref module, .Full)
        Swag.require(countLoopProducts(ref module, .I32) == (isPlace ? 0 : 1))
    }
}

#test
{
    var column, number: IrModule
    addColumn(ref column, 800, false)
    addColumn(ref number, 800, true)
    Swag.require(countLoopProducts(ref column, .I64) == 0)
    Swag.require(countLoopProducts(ref column, .I32) == 1)
    Swag.require(countLoopProducts(ref number, .I32) + countLoopProducts(ref number, .I64) == 2)
}
