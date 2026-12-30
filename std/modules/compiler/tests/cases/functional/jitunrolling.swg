#global private
#global #[Swag.Safety(.Overflow, false)]

using Core

const Elements = 80_u32

// Writes functions with a small loop inside another, that the machine code can hold several times.
struct LoopWriter
{
    b:       IrBuilder
    dice:    IrDice
    type:    IrType
    counter: IrType
    memory:  u32
    index:   u32
    locals:  Array!{u32}
    totals:  [3] u32
}

impl LoopWriter
{
    // Returns an address of the table, close to the element of the counter.
    mtd address()->u32
    {
        var at = .index
        switch .dice.below(5)
        {
        case 0:
            at = .b.binary(.Sub, .counter, .b.constant(.counter, Elements - 1), at)

        case 1:
            at = .totals[.dice.below(3)]
            if .type != .counter
            {
                at = .b.emit(.type == .I64 ? .Truncate : .ExtendU, .counter, .counter, at)
            }

            at = .b.binary(.And, .counter, at, .b.constant(.counter, 63))

        default:
            break
        }

        if .counter != .I64
        {
            at = .b.emit(.ExtendU, .I64, .I64, at)
        }

        let scaled = .b.binary(.Shl, .I64, at, .b.constant(.I64, X64.sizeLog2(.type)))
        return .b.binary(.Add, .I64, .memory, scaled)
    }

    // Returns the counter in the type of the elements.
    mtd position()->u32
    {
        if .type == .counter
        {
            return .index
        }

        return .b.emit(.type == .I64 ? .ExtendU : .Truncate, .type, .type, .index)
    }

    mtd operand()->u32
    {
        switch .dice.below(5)
        {
        case 0:  return .position()
        case 1:  return .b.constant(.type, .dice.below(200))
        case 2:  return .b.load(.type, .address(), cast(u64, .dice.below(2)) << X64.sizeLog2(.type))
        case 3:  return .locals.count ? .locals[.dice.below(cast(u32, .locals.count))] : .totals[0]
        default: return .totals[.dice.below(3)]
        }
    }

    mtd statement(isNested = false)
    {
        const Ops:   [6] IrOp = [.Add, .Sub, .And, .Or, .Xor, .Mul]
        const Tests: [4] IrOp = [.Eq, .Ne, .LtS, .LtU]
        switch .dice.below(8)
        {
        case 7:

            // A sequence of numbers, that other statements can read or break.
            let total   = .totals[.dice.below(3)]
            let product = .b.binary(.Mul, .type, total, .b.constant(.type, 2 + .dice.below(300)))
            .b.copy(total, .b.binary(.Add, .type, product, .b.constant(.type, .dice.below(70000))))

        case 0, 1:
            let left  = .operand()
            let value = .b.binary(Ops[.dice.below(6)], .type, left, .operand())
            if not isNested
            {
                .locals.add(value)
            }

            .b.copy(.totals[.dice.below(3)], value)

        case 2:
            let value = .operand()
            .b.store(.type, .address(), value, cast(u64, .dice.below(2)) << X64.sizeLog2(.type))

        case 3:
            let left  = .operand()
            let truth = .b.compare(Tests[.dice.below(4)], .type, left, .operand())
            let yes   = .totals[.dice.below(3)]
            .b.raw(.Select, .type, .totals[.dice.below(3)], yes, .totals[.dice.below(3)], cast(u64, truth))

        case 4:
            if isNested
            {
                return
            }

            let half  = .b.constant(.counter, .dice.below(40))
            let truth = .dice.below(2) ? .b.compare(Tests[.dice.below(4)], .counter, .index, half) : .b.compare(.LtS, .type, .operand(), .operand())
            let yes   = .b.newBlock()
            let join  = .b.newBlock()
            .b.branch(truth, yes, join)
            .b.enter(yes)
            .statement(isNested: true)
            .b.jump(join)
            .b.enter(join)

        default:
            .b.copy(.totals[.dice.below(3)], .b.binary(.Add, .type, .totals[.dice.below(3)], .operand()))
        }
    }

    mtd write(seed: u64)
    {
        const Counts: [14] u32 = [1, 2, 3, 7, 8, 9, 15, 16, 17, 18, 32, 60, 63, 64]
        .dice    = IrDice{seed}
        .type    = .dice.below(2) ? .I32 : .I64
        .counter = .dice.below(2) ? .I32 : .I64
        discard .b.begin("loops", .I64, [.I64, .I64, .I64, .I64])
        .memory = .b.emit(.SlotAddress, .I64, .I64, .b.slot((Elements + 2) * 8), NoValue)
        .b.raw(.MemZero, .Void, NoValue, .memory, NoValue, (Elements + 2) * 8)
        for i in 3_u32
        {
            .totals[i] = .b.value(.type)
            .b.copy(.totals[i], .type == .I64 ? i : .b.emit(.Truncate, .type, .type, i))
            .b.store(.I64, .memory, i, i * 40)
        }

        // The outer loop starts the counter again, except when it does so only once.
        let outer = .b.value(.I64)
        let next  = .b.newBlock()
        let loop  = .b.newBlock()
        let after = .b.newBlock()
        let end   = .b.newBlock()
        let step  = 1 + .dice.below(3) / 2
        let start = .dice.below(3) ? 0 : .dice.below(8)
        .index = .b.value(.counter)
        .b.copy(outer, .b.constant(.I64, 0))
        let isShared = .dice.below(8) == 0
        if isShared
        {
            .b.copy(.index, .b.constant(.counter, start))
        }

        .b.jump(next)
        .b.enter(next)
        if not isShared
        {
            .b.copy(.index, .b.constant(.counter, start))
        }

        .b.copy(.totals[0], .b.binary(.Mul, .type, .totals[0], .b.constant(.type, 7)))
        .b.jump(loop)
        .b.enter(loop)
        for _ in 1 + .dice.below(4)
        {
            .statement()
        }

        // A loop can end early, before what follows changes the values.
        let hasBreak = .dice.below(4) == 0
        if hasBreak
        {
            let rest = .b.newBlock()
            .b.branch(.b.compare(.Eq, .type, .totals[1], .operand()), after, rest)
            .b.enter(rest)
            .statement()
        }

        // The number of turns is a multiple of the number of copies, or not.
        let limit = start + step * Counts[.dice.below(14)] + .dice.below(4) / 3
        .b.copy(.index, .b.binary(.Add, .counter, .index, .b.constant(.counter, step)))
        if not .dice.below(8)
        {
            .b.copy(.totals[0], .b.binary(.Xor, .type, .totals[0], .position()))
        }

        let bound = .b.constant(.counter, Math.min(limit, Elements - 1))
        switch .dice.below(7)
        {
        case 6:

            // The test reads the counter of the turn that ends.
            let old = .b.binary(.Sub, .counter, .index, .b.constant(.counter, step))
            .b.branch(.b.compare(.LtU, .counter, old, .b.constant(.counter, Math.min(limit, Elements - 5))), loop, after)

        case 0:
            .b.branch(.b.compare(.LtU, .counter, bound, .index), after, loop)

        case 1:
            .b.branch(.b.compare(.LeS, .counter, bound, .index), after, loop)

        case 2:
            .b.branch(.b.compare(.LeU, .counter, .index, bound), loop, after)

        case 3:
            .b.branch(.b.compare(.LtU, .counter, .index, bound), loop, after)

        default:
            .b.branch(.b.compare(.LtS, .counter, .index, bound), loop, after)
        }

        .b.enter(after)
        if .dice.below(2)
        {
            .b.copy(.totals[1], .b.binary(.Add, .type, .totals[1], .position()))
        }

        if .locals.count and not hasBreak and .dice.below(2)
        {
            .b.copy(.totals[2], .b.binary(.Xor, .type, .totals[2], .locals[.dice.below(cast(u32, .locals.count))]))
        }

        .b.copy(outer, .b.binary(.Add, .I64, outer, .b.constant(.I64, 1)))
        .b.branch(.b.compare(.LtU, .I64, outer, .b.constant(.I64, isShared and limit > 60 ? 1 : 3)), next, end)
        .b.enter(end)
        var result = .b.constant(.I64, 0)
        for i in 13_u32
        {
            var value = i < 3 ? .totals[i] : .b.load(.I64, .memory, i * 48)
            if i < 3 and .type != .I64
            {
                value = .b.emit(.ExtendU, .I64, .I64, value)
            }

            result = .b.binary(.Add, .I64, .b.binary(.Mul, .I64, result, .b.constant(.I64, 31)), value)
        }

        .b.ret(.I64, result)
    }
}

// Returns how many blocks are left of a loop that adds elements `turns` times.
func countBlocks(turns: u32)->u64
{
    var b: IrBuilder
    discard b.begin("sum", .I64, [.I64])
    let index = b.value(.I64)
    let total = b.value(.I64)
    b.copy(index, b.constant(.I64, 0))
    b.copy(total, b.constant(.I64, 0))
    let loop = b.newBlock()
    let done = b.newBlock()
    b.jump(loop)
    b.enter(loop)
    let value = b.load(.I64, b.binary(.Add, .I64, 0, b.binary(.Shl, .I64, index, b.constant(.I64, 3))))
    b.copy(total, b.binary(.Add, .I64, total, value))
    b.copy(index, b.binary(.Add, .I64, index, b.constant(.I64, 1)))
    b.branch(b.compare(.LtU, .I64, index, b.constant(.I64, turns)), loop, done)
    b.enter(done)
    b.ret(.I64, total)
    optimizeModule(ref b.module, .Full)
    return b.module.functions[0].blocks.count
}

// A loop of a few turns is written without a loop.
#test
{
    Swag.require(countBlocks(turns: 1) == 1)
    Swag.require(countBlocks(turns: 8) == 1)
    Swag.require(countBlocks(turns: 17) > 1)
}

// What a loop of any number of turns does with the counter of the loop of four turns around it.
enum CounterUse
{
    Shift       // `x >> (counter * 8)`
    Test        // `counter == 2 ? x : total`
    Address     // The element it reads
    Sum         // `x + counter`
    Table       // `x >> table[counter]`, with a table that never changes
    Written     // The same, with one that can
}

func addPasses(b: *IrBuilder, use: CounterUse)
{
    discard b.begin("passes", .I64, [.I64, .I64, .I64, .I64])
    let memory = b.emit(.SlotAddress, .I64, .I64, b.slot(32), NoValue)
    for i in 4_u32
    {
        b.store(.I64, memory, i, i * 8)
    }

    let count = b.binary(.And, .I64, 0, b.constant(.I64, 63))
    let pass  = b.value(.I64)
    let index = b.value(.I64)
    let total = b.value(.I64)
    b.copy(pass, b.constant(.I64, 0))
    b.copy(total, 1)
    let outer = b.newBlock()
    let inner = b.newBlock()
    let last  = b.newBlock()
    let done  = b.newBlock()
    b.jump(outer)
    b.enter(outer)
    b.copy(index, b.constant(.I64, 0))
    b.jump(inner)

    b.enter(inner)
    let scaled = b.binary(.Mul, .I64, pass, b.constant(.I64, 8))
    let place  = b.binary(.Add, .I64, memory, use == .Address ? scaled : b.binary(.Mul, .I64, b.binary(.And, .I64, index, b.constant(.I64, 3)), b.constant(.I64, 8)))
    var item   = b.load(.I64, place)
    switch use
    {
    case .Shift:
        item = b.binary(.And, .I64, b.binary(.ShrU, .I64, item, scaled), b.constant(.I64, 255))

    case .Test:
        let truth = b.compare(.Eq, .I64, pass, b.constant(.I64, 2))
        let value = b.value(.I64)
        b.raw(.Select, .I64, value, item, total, cast(u64, truth))
        item = value

    case .Address:
        break

    case .Sum:
        item = b.binary(.Add, .I64, item, pass)

    case .Table, .Written:
        const Counts: [4] u64 = [1, 8, 7, 9]
        let module = ref b.module
        module.data.resize(#sizeof(Counts))
        Memory.copy(ref module.data[0], ref Counts[0], #sizeof(Counts))
        module.variables.add(IrVariable{0, #sizeof(Counts), 8, use == .Table})
        let start = b.emit(.GlobalAddress, .I64, .I64)
        item = b.binary(.ShrU, .I64, item, b.load(.I64, b.binary(.Add, .I64, start, scaled)))
    }

    b.copy(total, b.binary(.Add, .I64, b.binary(.Mul, .I64, total, b.constant(.I64, 31)), item))
    b.copy(index, b.binary(.Add, .I64, index, b.constant(.I64, 1)))
    b.branch(b.compare(.LtU, .I64, index, count), inner, last)

    b.enter(last)
    b.copy(pass, b.binary(.Add, .I64, pass, b.constant(.I64, 1)))
    b.branch(b.compare(.LtU, .I64, pass, b.constant(.I64, 4)), outer, done)
    b.enter(done)
    b.ret(.I64, total)
}

// The copies of a loop keep the ones inside, when these compute something that is a constant in each copy.
#test
{
    for use in CounterUse
    {
        var b: IrBuilder
        addPasses(ref b, use)
        let place = Format.toString("%", use)
        let check = verifyModule(ref b.module)
        Swag.require(check.isValid(), check.message.toString())
        markConstants(ref b.module)
        var module   = b.module
        let function = ref module.functions[0]
        var graph: FlowGraph
        graph.build(function)
        graph.findLoops()
        var unroller: LoopUnroller
        Swag.require(unroller.run(function, ref graph) == (use == .Shift or use == .Test or use == .Table), place.toString())
        Swag.require(checkModule(ref module, ref b.module), place.toString())
        optimizeModule(ref module, .Full)
        Swag.require(checkModule(ref module, ref b.module), place.toString())
    }
}

// Runs the loops as they are written, and once optimized.
#test
{
    for seed in seedCount(500)
    {
        var writer: LoopWriter
        writer.write(seed)
        let source = ref writer.b.module
        let check  = verifyModule(source)
        if not check.isValid()
        {
            Console.println(check.message)
            Swag.require(false)
        }

        var module = deref source
        optimizeModule(ref module, .Full)
        if not checkModule(source) or not checkModule(ref module, source)
        {
            Console.println("seed ", seed)
            Swag.require(false)
        }
    }
}

// Folds a sequence into a checksum. The last addend can depend on that checksum.
func addSequence(b: *IrBuilder, factor: u64, isMixed: bool, twice = false)
{
    discard b.begin("sequence", .I64, [.I64, .I64, .I64, .I64])
    let index = b.value(.I64)
    let state = b.value(.I32)
    let total = b.value(.I32)
    b.copy(index, b.constant(.I64, 0))
    b.copy(state, b.emit(.Truncate, .I32, .I32, 0))
    b.copy(total, b.constant(.I32, 0))
    let loop = b.newBlock()
    let done = b.newBlock()
    b.jump(loop)
    b.enter(loop)
    var input = state
    if twice
    {
        let first = b.binary(.Mul, .I32, state, b.constant(.I32, factor + 2))
        input = b.binary(.Add, .I32, first, b.constant(.I32, 13))
        b.copy(total, b.binary(.Xor, .I32, total, input))
    }

    let product = b.binary(.Mul, .I32, input, b.constant(.I32, factor))
    b.copy(state, b.binary(.Add, .I32, product, isMixed ? total : b.constant(.I32, 7)))
    b.copy(total, b.binary(.Xor, .I32, total, state))
    b.copy(index, b.binary(.Add, .I64, index, b.constant(.I64, 1)))
    b.branch(b.compare(.LtU, .I64, index, b.constant(.I64, 80)), loop, done)
    b.enter(done)
    b.ret(.I64, b.emit(.ExtendU, .I64, .I64, total))
}

// Tells whether the machine code has the four bytes of `mark`.
func holds(program: *const JitProgram, mark: u32)->bool
{
    let code = Swag.makeSlice(cast(*const u8, program.address(0)), program.machineCodeSize())
    for i in code.count - 3
    {
        var found: u32
        Memory.copy(ref found, ref code[i], 4)
        if found == mark
        {
            return true
        }
    }

    return false
}

// The second number of a copied sequence comes from the state before the first one, with the square of the factor.
#test
{
    const Factor = 1664525_u64
    for isMixed in [false, true]
    {
        var b: IrBuilder
        addSequence(ref b, Factor, isMixed)
        Swag.require(checkModule(ref b.module))
        let program = expect JitProgram.compile(ref b.module)
        Swag.require(holds(ref program, cast(u32, Factor)))
        Swag.require(holds(ref program, cast #wrap(u32, Factor * Factor)) != isMixed)
    }
}

// Each copy advances by the product of both factors, even with different addends.
#test
{
    const Factor = 1664525_u64
    for isMixed in [false, true]
    {
        var b: IrBuilder
        addSequence(ref b, Factor, isMixed, twice: true)
        Swag.require(checkModule(ref b.module))
        let program = expect JitProgram.compile(ref b.module)
        let step    = cast #wrap(u32, (Factor + 2) * Factor)
        Swag.require(holds(ref program, step * #wrap step) != isMixed)
    }
}

// Two small multipliers still fit together when four no longer do.
#test
{
    const Factor = 517_u64
    for term in [23_u64, 9000000]
    {
        var b: IrBuilder
        discard b.begin("successive", .I64, [.I64, .I64, .I64, .I64])
        let index = b.value(.I64)
        let state = b.value(.I64)
        let total = b.value(.I64)
        b.copy(index, b.constant(.I64, 0))
        b.copy(state, 0)
        b.copy(total, 1)
        let loop = b.newBlock()
        let done = b.newBlock()
        b.jump(loop)
        b.enter(loop)
        let a     = b.binary(.Mul, .I64, state, b.constant(.I64, Factor))
        let first = b.binary(.Add, .I64, a, b.constant(.I64, term))
        let c     = b.binary(.Mul, .I64, first, b.constant(.I64, Factor))
        b.copy(state, b.binary(.Add, .I64, c, b.constant(.I64, term)))
        b.copy(total, b.binary(.Add, .I64, total, b.binary(.Xor, .I64, state, first)))
        b.copy(index, b.binary(.Add, .I64, index, b.constant(.I64, 1)))
        b.branch(b.compare(.LtU, .I64, index, b.constant(.I64, 80)), loop, done)
        b.enter(done)
        b.ret(.I64, b.binary(.Xor, .I64, total, state))
        Swag.require(checkModule(ref b.module))
        let program = expect JitProgram.compile(ref b.module)
        Swag.require(holds(ref program, cast(u32, Factor * Factor)) == (term == 23))
    }
}

// A copied store advances by the step times the element size. A product also used as data must still advance.
#test
{
    for size in [16_u64, 24, 40]
    {
        for isShared in [false, true]
        {
            var b: IrBuilder
            discard b.begin("stride", .I64, [.I64, .I64, .I64, .I64])
            let memory = b.emit(.SlotAddress, .I64, .I64, b.slot(32 * 40), NoValue)
            b.raw(.MemZero, .Void, NoValue, memory, NoValue, 32 * 40)
            let index = b.value(.I64)
            b.copy(index, b.constant(.I64, 1))
            let loop = b.newBlock()
            let done = b.newBlock()
            b.jump(loop)
            b.enter(loop)
            let offset  = b.binary(.Mul, .I64, index, b.constant(.I64, size))
            let address = b.binary(.Add, .I64, memory, offset)
            b.store(.I64, address, isShared ? offset : index, 8)
            b.copy(index, b.binary(.Add, .I64, index, b.constant(.I64, 2)))
            b.branch(b.compare(.LtU, .I64, index, b.constant(.I64, 32)), loop, done)
            b.enter(done)
            var total = 0_u32
            for i in 32_u64
            {
                total = b.binary(.Add, .I64, total, b.load(.I64, memory, i * size + 8))
            }

            b.ret(.I64, total)
            Swag.require(checkModule(ref b.module))
        }
    }
}

// The fast loop jumps back to a shared return. Its counter can start before the guard only if the entry preserves it.
#test
{
    for isReset in [false, true]
    {
        var b: IrBuilder
        discard b.begin("guarded", .I64, [.I64, .I64, .I64, .I64])
        let index = b.value(.I64)
        let total = b.value(.I64)
        let slow  = b.newBlock()
        let done  = b.newBlock()
        let entry = b.newBlock()
        let fast  = b.newBlock()
        b.copy(index, b.constant(.I64, 0))
        b.copy(total, 1)
        b.branch(b.compare(.LtU, .I64, 0, 2), entry, slow)
        b.enter(slow)
        if isReset
        {
            b.jump(done)
        }
        else
        {
            b.copy(total, b.binary(.Xor, .I64, total, index))
            b.copy(index, b.binary(.Add, .I64, index, b.constant(.I64, 1)))
            b.branch(b.compare(.LtU, .I64, index, b.constant(.I64, 32)), slow, done)
        }

        b.enter(done)
        b.ret(.I64, total)
        b.enter(entry)
        if isReset
        {
            b.copy(index, b.constant(.I64, 3))
        }

        b.copy(total, 3)
        b.jump(fast)
        b.enter(fast)
        b.copy(total, b.binary(.Add, .I64, total, index))
        b.copy(index, b.binary(.Add, .I64, index, b.constant(.I64, 1)))
        b.branch(b.compare(.LtU, .I64, index, b.constant(.I64, 32)), fast, done)
        Swag.require(checkModule(ref b.module))
    }
}
