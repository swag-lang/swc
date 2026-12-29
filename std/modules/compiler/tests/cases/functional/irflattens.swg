#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Tells what the turns of a loop do.
enum FlatShape
{
    Plain        // Two tests in a row choose a number
    Between      // The second one reads a place between two others that each turn reads
    Named        // A variable that each turn writes is a part of the address
    Kept         // One way leaves what the turn wrote before the tests
    Called       // The end of the loop gives the number to a function
    Outside      // It reads the place after them
    Before       // It reads a place before the first one
    Far          // The places are too far from each other
    Other        // It reads the same places from another address
    Moved        // The address changes between the reads
    Carried      // One way leaves the number of the turn before
    Passed       // The same, and the end of the loop gives the number to a function
    Final        // The end of the loop reads the number
    Dividing     // One way divides
    Storing      // One way writes in memory
    Leaving      // One way leaves the loop
    Tangled      // Two blocks lead to each other, and a turn starts by either of them
}

const FirstRefused = FlatShape.Outside

// Writes a loop that chooses what it writes in memory with two tests.
func addChoices(module: *IrModule, shape: FlatShape)
{
    const Count = 32

    let isCalling = shape == .Called or shape == .Passed
    if isCalling
    {
        var called = IrWriter.start(module, "called", .I8, [.I8])
        called.ret(called.op(.Add, .I8, 0, called.integer(.I8, 3)))
    }

    var b     = IrWriter.start(module, "main", .I64, [.I64, .I64, .I64, .I64])
    let place = b.op(.SlotAddress, .I64, b.slot(10000))
    let first = b.op(.SlotAddress, .I64, b.slot(64))
    b.emit({op: .MemZero, dst: NoValue, a: place, imm: 10000})
    b.emit({op: .MemZero, dst: NoValue, a: first, imm: 64})
    for i in 5
    {
        let mask = b.integer(.I64, 0x0303010301030103)
        b.store(.I64, place, b.op(.And, .I64, b.op(.ShrU, .I64, cast(u32, i & 1), b.integer(.I64, i * 5)), mask), i * 8)
    }

    let loop  = b.addBlock()
    let other = b.addBlock()
    let yes   = b.addBlock()
    let no    = b.addBlock()
    let last  = b.addBlock()
    let done  = b.addBlock()
    let zero  = b.integer(.I64, 0)
    let one   = b.integer(.I64, 1)
    let index = b.value(.I64)
    let next  = b.value(.I64)
    let kind  = b.value(.I8)
    let row   = b.value(.I64)
    b.copy(index, one)
    b.copy(next, one)
    b.copy(row, place)
    b.copy(kind, b.integer(.I8, 7))
    b.jump(loop)

    b.begin(loop)
    let at = b.op(.Add, .I64, row, index)
    if shape == .Named
    {
        b.copy(next, b.op(.Add, .I64, index, zero))
    }

    let from   = shape == .Named ? b.op(.Add, .I64, row, next) : at
    let before = b.op(.Load, .I8, from, imm: 0)
    let after  = b.op(.Load, .I8, from, imm: shape == .Far ? 8000 : 2)
    let sum    = b.op(.Add, .I8, before, after)
    if shape == .Moved
    {
        b.copy(row, b.op(.Xor, .I64, b.op(.Xor, .I64, row, place), b.op(.Add, .I64, place, b.integer(.I64, 64))))
    }

    if shape == .Kept
    {
        b.copy(kind, b.op(.Xor, .I8, sum, b.integer(.I8, 9)))
    }

    b.branch(b.op(.Eq, .I8, sum, b.integer(.I8, 3)), yes, other)

    b.begin(other)
    var test = 0_u32
    switch shape
    {
    case .Plain, .Kept, .Called, .Carried, .Passed, .Final, .Dividing, .Storing, .Leaving: test = b.op(.LtU, .I8, before, b.integer(.I8, 2))
    case .Outside: test = b.op(.Ne, .I8, b.op(.Load, .I8, from, imm: 3), b.integer(.I8, 0))
    case .Moved:   test = b.op(.Ne, .I8, b.op(.Load, .I8, b.op(.Add, .I64, row, index), imm: 1), b.integer(.I8, 0))
    case .Other:   test = b.op(.Ne, .I8, b.op(.Load, .I8, b.op(.Add, .I64, first, index), imm: 1), b.integer(.I8, 0))
    case .Before:  test = b.op(.Ne, .I8, b.op(.Load, .I8, from, imm: cast #bit(u64, -1_s64)), b.integer(.I8, 0))
    default:       test = b.op(.Ne, .I8, b.op(.Load, .I8, from, imm: 1), b.integer(.I8, 0))
    }

    b.branch(test, yes, shape == .Leaving ? done : no)

    b.begin(yes)
    if shape == .Dividing
    {
        b.copy(kind, b.op(.DivU, .I8, before, b.integer(.I8, 3)))
    }
    else
    {
        b.copy(kind, b.integer(.I8, 5))
    }

    if shape == .Tangled
    {
        b.branch(b.op(.Eq, .I64, index, b.integer(.I64, Count * 2)), other, last)
    }
    else
    {
        b.jump(last)
    }

    b.begin(no)
    if shape == .Storing
    {
        b.store(.I8, first, before)
    }

    if shape != .Kept and shape != .Carried and shape != .Passed
    {
        b.copy(kind, before)
    }

    b.jump(last)

    b.begin(last)
    b.store(.I8, b.op(.Add, .I64, place, index), isCalling ? b.call(.Call, .I8, 0, [kind]) : kind, 100)
    b.copy(index, b.op(.Add, .I64, index, one))
    b.branch(b.op(.LtU, .I64, index, b.integer(.I64, Count)), loop, done)

    b.begin(done)
    var total = shape == .Final ? b.op(.ExtendU, .I64, kind) : b.op(.Add, .I64, b.op(.ExtendU, .I64, b.op(.Load, .I8, first)), index)
    for i in 5
    {
        total = b.op(.Add, .I64, b.op(.Mul, .I64, total, b.integer(.I64, 31)), b.op(.Load, .I64, place, imm: 100 + i * 8))
    }

    b.ret(total)
    Swag.require(verifyModule(module).isValid(), verifyModule(module).message)
}

func flatten(module: *IrModule, function: *IrFunction)->bool
{
    var graph:     FlowGraph
    var flattener: BranchFlattener
    var cfg:       CfgSimplifier
    discard cfg.run(function)
    graph.build(function)
    graph.findLoops()
    if not flattener.run(function, ref graph)
    {
        return false
    }

    discard cfg.run(function)
    Swag.require(verifyModule(module).isValid(), verifyModule(module).message)
    return true
}

// The loop has one block when all of a turn can run each time.
#test
{
    for shape in FlatShape
    {
        var module: IrModule
        addChoices(ref module, shape)
        let source = module
        let main   = module.functions.count - 1
        let isFlat = flatten(ref module, ref module.functions[main])
        Swag.require(isFlat == (shape < FirstRefused), Format.toString("%", shape).toString())

        // A refused loop is as it was: its calls keep their arguments.
        Swag.require(isFlat or module.functions[main].arguments == source.functions[main].arguments, Format.toString("%", shape).toString())
        Swag.require(checkModule(ref module, ref source), Format.toString("%", shape).toString())
        if isFlat
        {
            var count = 0_u32
            for ref block, i in module.functions[main].blocks
            {
                let last = module.functions[main].code[block.first + block.count - 1]
                count += last.op == .Branch ? 1 : 0
                Swag.require(last.op != .Branch or last.a == i or last.b == i)
            }

            Swag.require(count == 1, Format.toString("% %", shape, count).toString())
        }

        optimizeModule(ref module)
        Swag.require(checkModule(ref module, ref source), Format.toString("optimized %", shape).toString())
    }
}

// Writes loops with some tests, each of which leads further or to the end of the turn.
struct FlatWriter
{
    dice:  IrDice
    b:     IrWriter
    place: u32
    index: u32
    kinds: [2] u32
    test:  u32     // A condition that a few of the ways write
    pool:  Array!{u32}
}

impl FlatWriter
{
    mtd pick()->u32 => .pool[.pool.count - 1 - .dice.below(Math.min(cast(u32, .pool.count), 6))]

    mtd compute()
    {
        const Ops: [5] IrOp = [.Add, .Sub, .Xor, .And, .Or]
        .pool.add(.b.op(.dice.pick(Ops), .I32, .pick(), .pick()))
    }

    mtd write()
    {
        let b = ref .b
        .place = b.op(.SlotAddress, .I64, b.slot(256))
        for i in 16
        {
            b.store(.I64, .place, b.op(.Mul, .I64, cast(u32, i & 1), b.integer(.I64, i * 0x1234_5677 + 3)), i * 8)
        }

        let head  = b.addBlock()
        let last  = b.addBlock()
        let done  = b.addBlock()
        let count = 2 + .dice.below(5)
        var steps: Array!{u32}
        steps.add(head)
        for _ in count
        {
            steps.add(b.addBlock())
        }

        steps.add(last)
        .index = b.value(.I64)
        .test  = b.value(.I8)
        b.copy(.test, b.integer(.I8, 1))
        b.copy(.index, b.integer(.I64, 0))
        for ref kind in .kinds
        {
            deref kind = b.value(.I32)
            b.copy(deref kind, b.integer(.I32, 1))
        }

        b.jump(head)
        b.begin(head)
        let at = b.op(.Add, .I64, .place, b.op(.Shl, .I64, .index, b.integer(.I64, 2)))
        .pool.add(b.op(.Load, .I32, at))
        .pool.add(b.op(.Load, .I32, at, imm: 8))
        .pool.add(b.integer(.I32, 0x4000_0000))
        for kind in .kinds where .dice.chance(80)
        {
            b.copy(kind, .pick())
        }

        for step in cast(u32, count) + 1
        {
            if step
            {
                b.begin(steps[step])
            }

            let size = .pool.count
            for _ in .dice.below(3)
            {
                .compute()
            }

            if .dice.chance(30)
            {
                .pool.add(b.op(.Load, .I32, at, imm: .dice.chance(70) ? 4 : 12))
            }

            for kind in .kinds where .dice.chance(40)
            {
                b.copy(kind, .pick())
            }

            // Only the first block computes what the others can always read.
            if step == count or .dice.chance(25)
            {
                b.jump(steps[step + 1 + .dice.below(count + 1 - step)])
            }
            else
            {
                var test = b.op(.dice.pick([IrOp.LtU, .LtS, .Eq]), .I32, .pick(), .pick())
                if .dice.chance(20)
                {
                    if .dice.chance(70)
                    {
                        b.copy(.test, test)
                    }

                    test = .test
                }

                b.branch(test, steps[step + 1 + .dice.below(count + 1 - step)], steps[step + 1 + .dice.below(count + 1 - step)])
            }

            if step
            {
                .pool.resize(size)
            }
        }

        b.begin(last)
        b.store(.I32, at, b.op(.Add, .I32, .kinds[0], b.op(.Mul, .I32, .kinds[1], b.integer(.I32, 3))), 128)
        b.copy(.index, b.op(.Add, .I64, .index, b.integer(.I64, 1)))
        b.branch(b.op(.LtU, .I64, .index, b.integer(.I64, 27)), head, done)
        b.begin(done)
        var sum = b.integer(.I64, 7)
        for i in 13
        {
            sum = b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 31)), b.op(.Load, .I64, .place, imm: 128 + i * 8))
        }

        b.ret(sum)
    }
}

// Random turns give the same numbers.
#test
{
    let seeds   = seedCount(1200)
    var changed = 0_u32
    for seed in seeds
    {
        var module: IrModule
        var writer = FlatWriter{dice: IrDice{seed}, b: IrWriter.start(ref module, "main", .I64, [.I64, .I64, .I64, .I64]), pool: {}, kinds: [0, 0], test: 0}
        writer.write()
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        let source = module
        changed += flatten(ref module, ref module.functions[0]) ? 1 : 0
        Swag.require(checkModule(ref module, ref source), Format.toString("seed %", seed).toString())
        optimizeModule(ref module)
        Swag.require(checkModule(ref module, ref source), Format.toString("optimized seed %", seed).toString())
    }

    Swag.require(changed > seeds / 8, Format.toString("only % functions", changed).toString())
}
