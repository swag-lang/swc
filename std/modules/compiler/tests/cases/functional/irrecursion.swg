#global private

using Core

enum TotalShape: u8
{
    Merged     // Returns the merge of two calls
    Three      // The same, with a call more
    Stored     // Writes the result of a call to memory too
    Mixed      // Merges one of the calls in another way
    Larger     // Returns the larger of two calls
}

// Writes a recursive function on an integer, whose results are merged with `op`.
func addTotal(module: *IrModule, shape: TotalShape, op: IrOp, type: IrType)
{
    var b    = IrWriter.start(module, "walk", type, [.I32, .I64])
    let stop = b.addBlock()
    let next = b.addBlock()
    b.branch(b.op(.LtS, .I32, 0, b.integer(.I32, 2)), stop, next)
    b.begin(stop)
    b.ret(b.op(type == .I64 ? .ExtendS : .Truncate, type, b.op(.Add, .I32, 0, b.integer(.I32, 3))))

    b.begin(next)
    let first = b.call(.Call, type, 0, [b.op(.Sub, .I32, 0, b.integer(.I32, 1)), 1])
    if shape == .Stored
    {
        b.store(type, 1, first)
    }

    var second = b.call(.Call, type, 0, [b.op(.Sub, .I32, 0, b.integer(.I32, 2)), 1])
    switch shape
    {
    case .Three:
        let third = b.call(.Call, type, 0, [b.op(.Sub, .I32, 0, b.integer(.I32, 3)), 1])
        second = b.op(op, type, second, third)

    case .Mixed:
        second = b.op(.Sub, type, second, b.call(.Call, type, 0, [b.op(.Sub, .I32, 0, b.integer(.I32, 4)), 1]))

    default:
        break
    }

    if shape == .Larger
    {
        b.ret(b.op(.Select, type, first, second, imm: b.op(.LtS, type, second, first)))
        return
    }

    b.ret(b.op(op, type, first, second))
}

#test
{
    // Several levels of a recursion in one call give the same result, and share the total they fill.
    const Merges: [5] IrOp = [.Add, .Mul, .And, .Or, .Xor]
    for shape in TotalShape
    {
        for op in Merges
        {
            for type in [IrType.I8, .I64]
            {
                var module: IrModule
                addTotal(ref module, shape, op, type)
                Swag.require(verifyModule(ref module).isValid())
                let original = module
                optimizeModule(ref module)
                Swag.require(verifyModule(ref module).isValid())
                Swag.require(countOf(ref module, 0, .Call) != 0)

                let program = expect JitProgram.compile(ref module)
                #[Swag.CallingConvention(.C)]
                alias Walk = func(u32, *u64)->u64
                for n in 16_u32
                {
                    var wanted: Interpreter
                    var found:  Interpreter
                    var places: [3] u64
                    requireLoaded(ref wanted, ref original)
                    requireLoaded(ref found, ref module)
                    wanted.allowMemory(ref places[0], 8)
                    found.allowMemory(ref places[1], 8)
                    let result = wanted.call(0, [n, cast(u64, ref places[0])])
                    let other  = found.call(0, [n, cast(u64, ref places[1])])
                    let walk   = cast(Walk, program.address(0))
                    let native = walk(n, ref places[2])
                    Swag.require(result.isFinished() and other.isFinished())
                    Swag.require(result.value == other.value)
                    Swag.require(result.value == (native & maskOf(type)))
                    Swag.require(places[0] == places[1] and places[0] == places[2])
                }
            }
        }
    }
}

#test
{
    // The copies stay few when the function is large, or keeps many values during its calls.
    var module: IrModule
    var b    = IrWriter.start(ref module, "wide", .I64, [.I64, .I64, .I64, .I64, .I64])
    let stop = b.addBlock()
    let next = b.addBlock()
    b.branch(b.op(.LtS, .I64, 0, b.integer(.I64, 1)), stop, next)
    b.begin(stop)
    b.ret(1)
    b.begin(next)
    let less  = b.op(.Sub, .I64, 0, b.integer(.I64, 1))
    let left  = b.call(.Call, .I64, 0, [less, 2, 3, 4, 1])
    let right = b.call(.Call, .I64, 0, [less, 4, 1, 2, 3])
    var sum   = b.op(.DivU, .I64, left, b.op(.Or, .I64, right, b.integer(.I64, 1)))
    for i in 1 to 4_u32
    {
        sum = b.op(.Sub, .I64, b.op(.Mul, .I64, sum, i), left)
    }

    b.ret(sum)
    let original = module
    optimizeModule(ref module)
    Swag.require(countOf(ref module, 0, .Call) == 2)
    for n in 8_u64
    {
        Swag.require(runOnce(ref original, 0, [n, 5, 7, 11, 13]).value == runOnce(ref module, 0, [n, 5, 7, 11, 13]).value)
    }
}

// A small function that calls itself twice is copied in its own code, even when each level keeps two values.
#test
{
    var module: IrModule
    discard addFib(ref module)

    // Keep the entry opaque to constant evaluation to exercise recursive inlining.
    module.functions[0].isKept = true
    let original = module
    optimizeModule(ref module)

    // A level less leaves 43 of them.
    let size = module.functions[0].code.count
    Swag.require(size > 45 and size <= 160, Format.toString("% instructions", size).toString())
    for n in 20_u64
    {
        Swag.require(runOnce(ref original, 0, [n]).value == runOnce(ref module, 0, [n]).value)
    }
}

// Writes a function that calls itself, and that returns early for some arguments, before a loop or without one.
struct SearchWriter
{
    dice:   IrDice
    b:      IrBuilder
    values: Array!{u32}
}

impl SearchWriter
{
    mtd pick()->u32 => .dice.pick(.values.toSlice())

    mtd compute(count: u32)
    {
        const Ops: [7] IrOp = [.Add, .Sub, .Xor, .And, .Or, .Mul, .LtU]
        for _ in count
        {
            let op = .dice.pick(Ops)
            if op == .LtU
            {
                .values.add(.b.emit(.ExtendU, .I64, .I64, .b.compare(.LtU, .I64, .pick(), .pick())))
                continue
            }

            .values.add(.b.binary(op, .I64, .pick(), .dice.chance(30) ? .b.constant(.I64, .dice.below(9)) : .pick()))
        }
    }

    // Goes to `yes` or to `no`, often because of a comparison with zero.
    mtd choose(yes, no: u32)
    {
        let mask  = .b.binary(.And, .I64, .pick(), .b.constant(.I64, 1 + .dice.below(7)))
        let zero  = .b.constant(.I64, 0)
        let other = .dice.chance(60) ? zero : .dice.chance(50) ? .b.constant(.I64, 1) : .pick()
        let test  = .b.compare(.dice.pick([IrOp.Eq, .Ne, .LtU, .LtS]), .I64, mask, other)
        let isYes = .dice.chance(50)
        .b.branch(test, isYes ? yes : no, isYes ? no : yes)
    }

    mtd write(seed: u64)
    {
        .dice = IrDice{seed}
        discard .b.begin("search", .I64, [.I64, .I64, .I64, .I64])
        .b.current().isKept = true
        .values.add([0, 1, 2])

        // The first argument says how many levels are left.
        let hasLateEnd = .dice.chance(30)
        var common     = NoValue
        if not hasLateEnd
        {
            .leaveAtEnd()
        }

        for _ in .dice.below(4)
        {
            .compute(.dice.below(3))
            if .dice.chance(10)
            {
                .b.copy(1 + .dice.below(2), .pick())
            }

            if .dice.chance(10)
            {
                .count()
            }

            let away = .dice.chance(75) or common == NoValue ? .b.newBlock() : common
            let next = .b.newBlock()
            .choose(away, next)
            if common == NoValue and .dice.chance(25)
            {
                common = away
            }
            else if away != common
            {
                .b.enter(away)
                .b.ret(.I64, .pick())
            }

            .b.enter(next)
        }

        if hasLateEnd
        {
            .leaveAtEnd()
        }

        let less  = .b.binary(.Sub, .I64, 0, .b.constant(.I64, 1))
        let total = .b.value(.I64)
        .b.copy(total, .pick())
        if .dice.chance(60)
        {
            // The test of the loop is the last one of the short way.
            let left  = .b.value(.I64)
            let head  = .b.newBlock()
            let inner = .b.newBlock()
            let after = .b.newBlock()
            .b.copy(left, .b.binary(.And, .I64, .pick(), .b.constant(.I64, 3)))
            .b.jump(head)
            .b.enter(head)
            .b.branch(.b.compare(.Ne, .I64, left, .b.constant(.I64, 0)), inner, after)
            .b.enter(inner)
            let count = .values.count
            .values.add(left)
            .call(less, total)
            .values.resize(count)
            .b.copy(left, .b.binary(.And, .I64, left, .b.binary(.Sub, .I64, left, .b.constant(.I64, 1))))
            .b.jump(head)
            .b.enter(after)
        }
        else
        {
            for _ in 1 + .dice.below(3)
            {
                .call(less, total)
            }
        }

        .count()
        .compute(.dice.below(120))
        .b.ret(.I64, .b.binary(.Xor, .I64, total, .values.back()))
        if common != NoValue
        {
            .b.enter(common)
            .b.ret(.I64, .b.constant(.I64, 77))
        }

        discard .b.begin("main", .I64, [.I64, .I64, .I64, .I64])
        let depth  = .b.binary(.And, .I64, 0, .b.constant(.I64, 3))
        let memory = .b.emit(.SlotAddress, .I64, .I64, .b.slot(8), NoValue)
        .b.store(.I64, memory, 3)
        let result = .b.call(.Call, .I64, 0, [depth, .b.binary(.Xor, .I64, 1, 3), 2, memory])
        .b.ret(.I64, .b.binary(.Xor, .I64, result, .b.load(.I64, memory)))
    }

    // Changes what the last argument is the address of.
    mtd count()
    {
        .b.store(.I64, 3, .b.binary(.Add, .I64, .b.binary(.Mul, .I64, .b.load(.I64, 3), .b.constant(.I64, 5)), .pick()))
    }

    mtd leaveAtEnd()
    {
        let away = .b.newBlock()
        let next = .b.newBlock()
        .b.branch(.b.compare(.LeS, .I64, 0, .b.constant(.I64, 0)), away, next)
        .b.enter(away)
        .b.ret(.I64, .pick())
        .b.enter(next)
    }

    mtd call(less, total: u32)
    {
        .compute(.dice.below(4))
        let result = .b.call(.Call, .I64, 0, [less, .pick(), .pick(), 3])
        .b.copy(total, .b.binary(.Add, .I64, .b.binary(.Mul, .I64, total, .b.constant(.I64, 31)), result))
    }
}

// Doing the short way of a function before it calls itself changes no result.
#test
{
    let seeds  = seedCount(300)
    var quicks = 0_u32
    for seed in seeds
    {
        var writer: SearchWriter
        writer.write(seed)
        let source = ref writer.b.module
        requireValid(source)

        // The function alone first, then with all the passes.
        var part:   IrFunction
        var graph:  FlowGraph
        var finder: QuickPart
        graph.build(ref source.functions[0])
        graph.findLoops()
        if finder.run(ref source.functions[0], 0, ref graph, ref part)
        {
            quicks += 1
            var module = deref source
            let index  = cast(u32, module.functions.count)
            part.name = "part"
            module.functions.add(part)
            module.functions.swap(index, index - 1)
            for ref inst in module.functions[index].code where inst.op == .Call
            {
                inst.a = index - 1
            }

            requireValid(ref module)
            Swag.require(checkModule(ref module, source), Format.toString("seed %", seed).toString())
        }

        var module = deref source
        optimizeModule(ref module, .Full)
        requireValid(ref module)
        Swag.require(checkModule(ref module, source), Format.toString("seed %", seed).toString())
    }

    Swag.require(quicks > seeds / 4, Format.toString("% of %", quicks, seeds).toString())
}

// What makes the tests before a call differ from those that the function starts with.
enum Mistake: u8
{
    None
    Memory        // They read a place that then changes
    Variable      // They read a variable that then changes
    Parameter     // The function writes one of its parameters
    Constant      // They compare with something else
    Taken         // They test another value
    Other
    Join     // Another way leads to the call
}

// Writes a search that takes one bit of a set at each turn of its loop, and does the first tests of the call itself, or
// others that look like them.
func addBitSearch(b: *IrBuilder, dice: *IrDice)
{
    // The first test, then what is left to take.
    func addLeft(b: *IrBuilder, dice: *IrDice, all, taken, other: u32, form: u64)->u32
    {
        let used = form & 1 ? taken : dice.chance(50) ? b.binary(.Or, .I32, taken, other) : b.binary(.Or, .I32, other, taken)
        return b.binary(.And, .I32, all, b.emit(.Not, .I32, .I32, used))
    }

    func addEnd(b: *IrBuilder, dice: *IrDice, all, taken, other: u32, form: u64, isWrong = false)->u32
    {
        let left = form & 2 ? other : taken
        return form & 4 ? b.compare(.Eq, .I32, b.binary(.And, .I32, left, b.constant(.I32, isWrong ? 4 : 5)), b.constant(.I32, 5))
               : form & 8 ? b.compare(.LtU, .I32, b.load(.I32, 3, isWrong ? 4 : 0), left)
               : dice.chance(50) ? b.compare(.Eq, .I32, left, all)
               : b.compare(.Eq, .I32, all, left)
    }

    let form = dice.next()
    discard b.begin("search", .I64, [.I32, .I32, .I32, .I64])
    let count  = b.value(.I64)
    let left   = b.value(.I32)
    let end    = b.newBlock()
    let next   = b.newBlock()
    let none   = b.newBlock()
    let loop   = b.newBlock()
    let done   = b.newBlock()
    let zero   = b.constant(.I32, 0)
    let one    = b.constant(.I32, 1)
    let result = 1 + dice.below(3)
    b.branch(addEnd(b, dice, 0, 1, 2, form), end, next)
    b.enter(end)
    b.ret(.I64, b.constant(.I64, result))
    b.enter(next)
    b.copy(count, b.constant(.I64, 0))
    b.copy(left, addLeft(b, dice, 0, 1, 2, form))
    let isNe = dice.chance(50)
    b.branch(b.compare(isNe ? .Ne : .Eq, .I32, left, zero), isNe ? loop : none, isNe ? none : loop)
    b.enter(none)
    b.ret(.I64, b.constant(.I64, 0))

    b.enter(loop)
    let bit   = b.binary(.And, .I32, left, b.emit(.Neg, .I32, .I32, left))
    let mistake: Mistake = dice.chance(60) ? dice.pick([Mistake.Memory, .Variable, .Parameter, .Constant, .Taken, .Other, .Join]) : .None
    var taken = b.binary(.Or, .I32, 1, bit)
    if mistake == .Variable
    {
        let copy = b.value(.I32)
        b.copy(copy, taken)
        taken = copy
    }

    var other = 2_u32
    if dice.chance(60)
    {
        other = b.binary(dice.pick([IrOp.Or, .Xor, .Add]), .I32, 2, dice.chance(50) ? bit : one)
    }

    if dice.chance(20)
    {
        b.store(.I32, 3, b.binary(.Add, .I32, b.load(.I32, 3), bit))
    }

    let after = b.newBlock()
    let value = b.value(.I64)
    if dice.chance(75)
    {
        // The same tests, but for a detail from time to time.
        let away  = b.newBlock()
        let step  = b.newBlock()
        let again = b.newBlock()
        let empty = b.newBlock()
        let seen  = mistake == .Taken ? 1_u32 : taken
        b.branch(addEnd(b, dice, 0, seen, other, form, mistake == .Constant), away, step)
        b.enter(away)
        b.copy(value, b.constant(.I64, result))
        b.jump(mistake == .Join ? again : after)
        b.enter(step)
        let rest   = addLeft(b, dice, 0, seen, mistake == .Other ? 2_u32 : other, form)
        let isRest = dice.chance(50)
        b.branch(b.compare(isRest ? .Ne : .Eq, .I32, rest, zero), isRest ? again : empty, isRest ? empty : again)
        b.enter(empty)
        b.copy(value, b.constant(.I64, 0))
        b.jump(after)
        b.enter(again)
        switch mistake
        {
        case .Memory:    b.store(.I32, 3, b.constant(.I32, dice.below(16)))
        case .Variable:  b.copy(taken, b.binary(.Or, .I32, taken, one))
        case .Parameter: b.copy(2, taken)
        default:         break
        }
    }

    b.copy(value, b.call(.Call, .I64, 0, [0, taken, other, 3]))
    b.jump(after)
    b.enter(after)
    b.copy(count, b.binary(.Add, .I64, b.binary(.Mul, .I64, count, b.constant(.I64, 3)), value))
    b.copy(left, b.binary(.And, .I32, left, b.binary(.Sub, .I32, left, one)))
    b.branch(b.compare(.Ne, .I32, left, zero), loop, done)
    b.enter(done)
    b.ret(.I64, count)

    discard b.begin("main", .I64, [.I64, .I64, .I64, .I64])
    let memory = b.emit(.SlotAddress, .I64, .I64, b.slot(8), NoValue)
    b.store(.I64, memory, b.constant(.I64, 0x7_0000_0003))
    var total = b.constant(.I64, 0)
    for _ in 6
    {
        var args: [4] u32
        for i in 3_u32
        {
            let bits = b.binary(.Xor, .I32, b.emit(.Truncate, .I32, .I32, i), b.constant(.I32, dice.below(32)))
            args[i] = b.binary(.And, .I32, bits, b.constant(.I32, i ? 9 : 31))
        }

        args[3] = memory
        total   = b.binary(.Add, .I64, b.binary(.Mul, .I64, total, b.constant(.I64, 7)), b.call(.Call, .I64, 0, args))
    }

    b.ret(.I64, b.binary(.Xor, .I64, total, b.load(.I64, memory)))
}

// Once such a function is cut after its short way, the rest calls itself where this short way was done.
#test
{
    let seeds   = seedCount(1500)
    var skipped = 0_u32
    for seed in seeds
    {
        var dice = IrDice{seed}
        var b: IrBuilder
        addBitSearch(ref b, ref dice)
        requireValid(ref b.module)
        var module = b.module
        var main   = module.functions.popBack()
        if seed & 1
        {
            optimizeModule(ref module, .Full)
        }

        let count = cast(u32, module.functions.count)
        splitEntries(ref module, isWindows: (seed & 6) == 0)
        for i in count until cast(u32, module.functions.count)
        {
            skipped += countCalls(ref module, i, i) ? 1 : 0
        }

        module.functions.add(#move main)
        requireValid(ref module)
        Swag.require(checkModule(ref module, ref b.module), Format.toString("seed %", seed).toString())
    }

    Swag.require(skipped > seeds / 6, Format.toString("% of %", skipped, seeds).toString())
}

// Returns how many calls of the function `caller` run the function `callee`.
func countCalls(module: *const IrModule, caller, callee: u32)->u32
{
    var result = 0_u32
    for ref inst in module.functions[caller].code where inst.op == .Call and inst.a == callee
    {
        result += 1
    }

    return result
}

// Writes a function called in two places by another one, which calls itself back or not.
private func addPairCaller(module: *IrModule, size: u32, isRecursive: bool)
{
    var small = IrWriter.start(module, "small", .I64, [.I64])
    var value = 0_u32
    for i in size / 4
    {
        value = small.op(.Add, .I64, small.op(.Mul, .I64, value, small.integer(.I64, 31)), small.integer(.I64, i + 1))
    }

    small.ret(value)
    small.function().isLocal = true
    var b     = IrWriter.start(module, "main", .I64, [.I64, .I64, .I64, .I64])
    let stop  = b.addBlock()
    let next  = b.addBlock()
    let count = b.op(.And, .I64, 0, b.integer(.I64, 7))
    b.branch(b.op(.Eq, .I64, count, b.integer(.I64, 0)), stop, next)
    b.begin(stop)
    b.ret(b.call(.Call, .I64, small.index, [1_u32]))
    b.begin(next)
    let first = b.op(.Sub, .I64, count, b.integer(.I64, 1))
    let given = b.call(.Call, .I64, small.index, [2_u32])
    let rest  = isRecursive ? b.call(.Call, .I64, b.index, [first, given, 1, 3]) : first
    b.ret(b.op(.Xor, .I64, rest, b.op(.Mul, .I64, given, rest)))
}

// A function called in two places goes in the one that calls itself back, which runs often.
#test
{
    for size in [16_u32, 40, 90]
    {
        for isRecursive in [false, true]
        {
            var module: IrModule
            addPairCaller(ref module, size, isRecursive)
            Swag.require(verifyModule(ref module).isValid())
            var source = module
            optimizeModule(ref module, .Full)
            var calls = 0_u32
            for ref inst in module.functions[1].code where inst.op == .Call and inst.a == 0
            {
                calls += 1
            }

            let isCopied = size < 24 or (isRecursive and size < 64)
            Swag.require((calls == 0) == isCopied, Format.toString("size %, % calls", size, calls).toString())
            Swag.require(checkModule(ref module, ref source))
        }
    }
}

// A tree with two different step sizes. Values zero through seven fit in a register.
// Negative inputs and the first inputs outside the shortcut still take the original path.
#test
{
    for type in [IrType.I32, .I64]
    {
        for fails in [false, true]
        {
            var module: IrModule
            var b    = IrWriter.start(ref module, "branches", type, [type])
            let leaf = b.addBlock()
            let next = b.addBlock()
            b.branch(b.op(.LtS, type, 0, b.integer(type, 3)), leaf, next)
            b.begin(leaf)
            b.ret(b.op(.Add, type, 0, b.integer(type, 1)))
            b.begin(next)
            if fails
            {
                let stop = b.addBlock()
                let rest = b.addBlock()
                b.branch(b.op(.Eq, type, 0, b.integer(type, 6)), stop, rest)
                b.begin(stop)
                b.trap(.Overflow)
                b.begin(rest)
            }

            let first  = b.call(.Call, type, 0, [b.op(.Sub, type, 0, b.integer(type, 1))])
            let second = b.call(.Call, type, 0, [b.op(.Sub, type, 0, b.integer(type, 3))])
            b.ret(b.op(.Add, type, first, second))
            let original = module
            optimizeModule(ref module)
            let check = verifyModule(ref module)
            if not check.isValid()
            {
                Swag.panic(check.message.toString(), #curlocation)
            }

            Swag.require((countOf(ref module, 0, .ShrU) != 0) == not fails)
            Swag.require((countOf(ref module, 0, .Call) != 0) == fails)
            for i in 16_u64
            {
                let args   = [(i - #wrap 2) & maskOf(type)]
                let before = runOnce(ref original, 0, args)
                let after  = runOnce(ref module, 0, args)
                Swag.require(before.status == after.status)
                Swag.require(before.isFinished() ? before.value == after.value : after.trap == .Overflow)
            }
        }
    }
}

// After the first eight answers the loop still adds the current argument and
// branches to the same trap, even when the caller asked for a later answer.
#test
{
    var module: IrModule
    var b    = IrWriter.start(ref module, "checked", .I64, [.I64])
    let leaf = b.addBlock()
    let next = b.addBlock()
    let stop = b.addBlock()
    let done = b.addBlock()
    b.branch(b.op(.LtS, .I64, 0, b.integer(.I64, 2)), leaf, next)
    b.begin(leaf)
    b.ret(0)
    b.begin(next)
    let first  = b.call(.Call, .I64, 0, [b.op(.Sub, .I64, 0, b.integer(.I64, 1))])
    let second = b.call(.Call, .I64, 0, [b.op(.Sub, .I64, 0, b.integer(.I64, 2))])
    let sum    = b.op(.Add, .I64, b.op(.Add, .I64, first, second), 0)
    b.branch(b.op(.LtU, .I64, b.integer(.I64, 255), sum), stop, done)
    b.begin(stop)
    b.trap(.Overflow)
    b.begin(done)
    b.ret(sum)
    let original = module
    optimizeModule(ref module)
    Swag.require(verifyModule(ref module).isValid())
    Swag.require(countOf(ref module, 0, .Call) == 0)
    Swag.require(countOf(ref module, 0, .Trap) == 1)
    for n in 16_u64
    {
        let before = runOnce(ref original, 0, [n])
        let after  = runOnce(ref module, 0, [n])
        Swag.require(before.status == after.status)
        Swag.require(before.isFinished() ? before.value == after.value : after.trap == .Overflow)
    }
}

// An inner loop shares the first level of a recursion. Its calls still go to the function.
#test
{
    for nested in [false, true]
    {
        var module: IrModule
        var f    = IrWriter.start(ref module, "fold", .I64, [.I64, .I64])
        let leaf = f.addBlock()
        let next = f.addBlock()
        f.branch(f.op(.Eq, .I64, 0, f.integer(.I64, 0)), leaf, next)
        f.begin(leaf)
        f.ret(1)
        f.begin(next)
        let rest = f.call(.Call, .I64, f.index, [f.op(.Sub, .I64, 0, f.integer(.I64, 1)), 1])
        f.ret(f.op(.Xor, .I64, 1, f.op(.Add, .I64, rest, 0)))

        var b     = IrWriter.start(ref module, "scan", .I64, [.I64, .I64])
        let outer = b.addBlock()
        let inner = b.addBlock()
        let step  = b.addBlock()
        let done  = b.addBlock()
        let i     = b.value(.I64)
        let j     = b.value(.I64)
        let sum   = b.value(.I64)
        b.copy(i, b.integer(.I64, 0))
        b.copy(sum, b.integer(.I64, 0))
        b.jump(outer)
        b.begin(outer)
        b.copy(j, b.integer(.I64, 0))
        b.jump(inner)
        b.begin(inner)
        let item = b.call(.Call, .I64, f.index, [j, i])
        b.copy(sum, b.op(.Add, .I64, sum, item))
        b.nextTurn(j, 0, inner, step)
        if nested
        {
            b.nextTurn(i, 1, outer, done)
        }
        else
        {
            b.jump(done)
            b.begin(done)
        }

        b.ret(sum)
        let original = module
        optimizeModule(ref module)
        Swag.require(verifyModule(ref module).isValid())
        Swag.require((countOf(ref module, 1, .Xor) != 0) == nested)
        Swag.require(countOf(ref module, 1, .Call) != 0)
        for n in 10_u64
        {
            let args   = [n, 4]
            let before = runOnce(ref original, 1, args)
            let after  = runOnce(ref module, 1, args)
            Swag.require(before.isFinished() and after.isFinished() and before.value == after.value)
        }
    }
}
