#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Writes nests of loops that make few turns, and loops that almost can be counted.
//
// Starts, steps and limits are small constants, or come from the counter of a loop around. A counter can
// wrap, keep its value from the last time the loop ran, be tested before it grows, or change in the middle
// of a turn. Turns can leave a loop early or skip a part of it. Each one adds to a hash what it reads.
struct IrCountedWriter
{
    dice:     IrDice
    builder:  IrWriter
    hash:     u32
    memory:   u32
    counters: Array!{u32}     // The ones that have a value here
    kept:     Array!{u32}     // Counters with a value since the entry
    type:     IrType
}

private const CountedTypes: [4] IrType = [.I32, .I32, .I64, .I8]
private const CountedTests: [5] IrOp   = [.LtS, .LtU, .LeS, .LeU, .Ne]

func buildCountedModule(seed: u64)->IrModule
{
    var module: IrModule
    var writer = IrCountedWriter{dice: IrDice{seed}, builder: IrWriter{ref module, 0, 0}}
    writer.write(ref module)
    return module
}

// Returns whether the loops of `seed` do the same in the interpreter, optimized or not, and as machine code.
func checkCounted(seed: u64)->bool
{
    var module = buildCountedModule(seed)
    let source = module
    optimizeModule(ref module, .Full)
    return verifyModule(ref source).isValid() and
           verifyModule(ref module).isValid() and
           checkModule(ref module, ref source)
}

// Returns whether a jump of the last function of `module` goes back.
func hasLoop(module: *const IrModule)->bool
{
    var function = module.functions[module.functions.count - 1]
    var graph: FlowGraph
    graph.build(ref function)
    graph.findLoops()
    return graph.loops.count != 0
}

impl IrCountedWriter
{
    mtd write(module: *IrModule)
    {
        .type    = .dice.pick(CountedTypes)
        .builder = IrWriter.start(module, "main", .I64, [.I64, .I64, .I64, .I64])
        let b    = ref .builder
        let slot = b.slot(256, 16)
        .hash   = b.value(.I64)
        .memory = b.op(.SlotAddress, .I64, slot)
        b.copy(.hash, 0)
        for i in 32_u64
        {
            b.store(.I64, .memory, b.op(.Add, .I64, 1, b.integer(.I64, i * 77)), i * 8)
        }

        for i in 4
        {
            .kept.add(b.value(.type))
            b.copy(.kept[i], b.integer(.type, i))
        }

        for _ in 1 + .dice.below(2)
        {
            .writeLoop(1 + .dice.below(3))
        }

        b.ret(.hash)
    }

    private mtd mix(value: u32)
    {
        let b = ref .builder
        b.copy(.hash, b.op(.Add, .I64, b.op(.Mul, .I64, .hash, b.integer(.I64, 31)), value))
    }

    private mtd wide(value: u32)->u32
    {
        return .type == .I64 ? value : .builder.op(.dice.chance(50) ? .ExtendU : .ExtendS, .I64, value)
    }

    // Returns a small constant, or one added to the counter of a loop around.
    private mtd bound(limit: u32)->u32
    {
        let b     = ref .builder
        var value = cast(s64, .dice.below(limit))
        if .dice.chance(8)
        {
            value += 125
        }

        let constant = b.integer(.type, value)
        return .counters.count and .dice.chance(35) ? b.op(.Add, .type, .dice.pick(.counters.toSlice()), constant) : constant
    }

    private mtd writeLoop(depth: u32)
    {
        let b       = ref .builder
        let around  = .counters.count
        let isKept  = around and .kept.count and .dice.chance(10)
        let counter = isKept ? .kept.popBack() : b.value(.type)
        let header  = b.addBlock()
        let done    = b.addBlock()
        let isEarly = .dice.chance(10)     // It is tested before it grows
        if isKept
        {
            // Only the first turn of the loop around gives it a start.
            let some = b.addBlock()
            b.branch(b.op(.Eq, .type, .counters.back(), b.integer(.type, .dice.below(3))), some, header)
            b.begin(some)
        }

        // Without a start, it goes on from where it was.
        if not isKept or .dice.chance(50)
        {
            b.copy(counter, .bound(4))
        }

        b.jump(header)
        b.begin(header)
        .counters.add(counter)
        let step  = b.integer(.type, 1 + .dice.below(8) / 5)
        let limit = .bound(9)
        for _ in 1 + .dice.below(3)
        {
            .writeTurn(done)
        }

        if depth > 1
        {
            .writeLoop(depth - 1)
        }

        if .dice.chance(5)
        {
            b.copy(counter, b.op(.Add, .type, counter, step))
        }

        let op    = .dice.pick(CountedTests)
        let early = b.op(op, .type, counter, limit)
        let sum   = b.op(.Add, .type, counter, step)
        b.copy(counter, sum)
        let test = isEarly ? early : b.op(op, .type, .dice.chance(50) ? sum : counter, limit)
        if .dice.chance(15)
        {
            // The loop goes on when the test fails.
            b.branch(b.op(.Eq, .I8, test, b.integer(.I8, 0)), done, header)
        }
        else
        {
            b.branch(test, header, done)
        }

        // The value it ends with is known too, but not that of a loop inside, which a turn can leave out.
        .counters.resize(around)
        b.begin(done)
        .mix(.wide(counter))
        if .dice.chance(15)
        {
            .counters.add(counter)
        }
    }

    private mtd writeTurn(done: u32)
    {
        let b       = ref .builder
        let counter = .dice.pick(.counters.toSlice())
        switch .dice.below(8)
        {
        case 0:
            let next = b.addBlock()
            b.branch(b.op(.Eq, .I64, b.op(.And, .I64, .hash, b.integer(.I64, 15)), b.integer(.I64, 3)), done, next)
            b.begin(next)

        case 1:
            let some = b.addBlock()
            let next = b.addBlock()
            b.branch(b.op(.LtS, .type, counter, b.integer(.type, 2)), some, next)
            b.begin(some)
            .mix(.wide(counter))
            if .dice.chance(10)
            {
                b.copy(counter, b.op(.Add, .type, counter, b.integer(.type, 1)))
            }

            b.jump(next)
            b.begin(next)

        case 2, 3:
            let index = b.op(.And, .I64, .wide(counter), b.integer(.I64, 31))
            let place = b.op(.Add, .I64, .memory, b.op(.Shl, .I64, index, b.integer(.I64, 3)))
            b.store(.I64, place, b.op(.Xor, .I64, b.op(.Load, .I64, place), .hash))

        case 4, 5:
            let index = b.op(.And, .I64, .wide(counter), b.integer(.I64, 31))
            .mix(b.op(.Load, .I64, b.op(.Add, .I64, .memory, b.op(.Shl, .I64, index, b.integer(.I64, 3)))))

        default:
            .mix(.wide(counter))
        }
    }
}
