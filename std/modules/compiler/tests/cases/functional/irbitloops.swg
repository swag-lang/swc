#global #[Swag.StrictSafety]
#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

private enum Turn: u32
{
    Clears     // `n &= n - 1` until zero
    Shifts     // `n >>= 1` until zero
    Adds       // The same, which adds up the low bit
    Lowest     // `n >>= 1` until the low bit is one
}

// Describes a loop that counts bits.
private struct BitCase
{
    turn:      Turn
    type:      IrType
    total:     IrType
    step:      s64 = 1
    isGuarded: bool     // The loop tests its condition first
    readsLast: bool     // The number is read after the loop too
    readsSum:  bool     // And what the last turn computed
    canBeZero: bool     // For a loop that never ends then
    isOdd:     bool     // Something makes it another loop
}

private func addCount(module: *IrModule, it: BitCase, dice: *IrDice)
{
    var b      = IrWriter.start(module, "count", .I64, [.I64, .I64, .I64, .I64])
    let number = b.value(it.type)
    let total  = b.value(it.total)
    var start  = b.op(.Mul, .I64, 0, b.integer(.I64, cast(s64, dice.below(1000)) * 2 + 1))
    start = b.op(.ShrU, .I64, b.op(.Xor, .I64, start, b.integer(.I64, dice.below(4))), b.integer(.I64, dice.below(60)))
    start = it.canBeZero ? 0 : start
    start = it.type == .I64 ? start : b.op(.Truncate, it.type, start)
    if it.turn == .Lowest and not it.canBeZero
    {
        start = b.op(.Or, it.type, start, b.integer(it.type, cast #bit (s64, 1_u64 << (sizeOf(it.type) * 8 - 1))))
    }

    b.copy(number, start)
    b.copy(total, it.total == .I64 ? 1 : b.op(.Truncate, it.total, 1))
    let loop = b.addBlock()
    let done = b.addBlock()
    if it.isGuarded
    {
        b.branch(addTest(ref b, it, number), loop, done)
    }
    else
    {
        b.jump(loop)
    }

    b.begin(loop)
    var added = b.integer(it.total, it.step)
    if it.turn == .Adds
    {
        added = b.op(.And, it.type, number, b.integer(it.type, 1))
        let from = sizeOf(it.type)
        let into = sizeOf(it.total)
        added = from == into ? added : b.op(from < into ? .ExtendU : .Truncate, it.total, added)
    }

    let sum = b.op(it.step < 0 ? .Sub : .Add, it.total, total, added)
    b.copy(total, sum)
    let amount = b.integer(it.type, it.isOdd ? 2 : 1)
    let next   = it.turn == .Clears ? b.op(.And, it.type, number, b.op(.Sub, it.type, number, amount)) :
                 b.op(.ShrU, it.type, number, amount)
    b.copy(number, next)
    b.branch(addTest(ref b, it, number), loop, done)

    b.begin(done)
    var result = it.total == .I64 ? total : b.op(.ExtendU, .I64, total)
    if it.readsLast
    {
        let last = it.type == .I64 ? number : b.op(.ExtendU, .I64, number)
        result = b.op(.Add, .I64, b.op(.Mul, .I64, result, b.integer(.I64, 31)), last)
    }

    if it.readsSum
    {
        let last = it.total == .I64 ? sum : b.op(.ExtendU, .I64, sum)
        result = b.op(.Add, .I64, b.op(.Mul, .I64, result, b.integer(.I64, 31)), last)
    }

    b.ret(result)
}

private func addTest(b: *IrWriter, it: BitCase, number: u32)->u32
{
    if it.turn == .Lowest
    {
        return b.op(.Eq, it.type, b.op(.And, it.type, number, b.integer(it.type, 1)), b.integer(it.type, 0))
    }

    return b.op(.Ne, it.type, number, b.integer(it.type, 0))
}

private func countsBits(module: *const IrModule)->bool
{
    return countOf(module, 0, .CountOnes) + countOf(module, 0, .LeadingZeros) + countOf(module, 0, .TrailingZeros) != 0
}

private func hasLoop(module: *const IrModule)->bool
{
    for ref block, i in module.functions[0].blocks
    {
        let last = module.functions[0].code[block.first + block.count - 1]
        if (last.op == .Jump or last.op == .Branch) and (last.a == i or (last.op == .Branch and last.b == i))
        {
            return true
        }
    }

    return false
}

const Types: [4] IrType = [.I8, .I16, .I32, .I64]

// Every loop gives the same results without its turns.
#test
{
    var dice = IrDice{4711}
    for turn in Turn
    {
        for type in Types
        {
            for total in Types
            {
                for form in 8_u32
                {
                    const Steps: [4] s64 = [1, -1, 3, -7]
                    let isGuarded = (form & 1) != 0
                    let it        = BitCase{turn: turn, type: type, total: total, step: Steps[dice.below(4)], isGuarded: isGuarded, readsLast: (form & 2) != 0, readsSum: not isGuarded and (form & 4) != 0}
                    var source: IrModule
                    addCount(ref source, it, ref dice)
                    requireValid(ref source)
                    var module = source
                    optimizeModule(ref module, .Full)

                    // From zero, the first turn of a loop without guard is one too many.
                    let place = Format.toString("turn %, type %, total %, form %", cast(u32, turn), cast(u32, cast(u8, type)), cast(u32, cast(u8, total)), form)
                    Swag.require(countsBits(ref module), place.toString())
                    Swag.require(not isGuarded or turn == .Lowest or not hasLoop(ref module), place.toString())
                    Swag.require(checkModule(ref module, ref source), place.toString())
                }
            }
        }
    }
}

// A loop with another step is not one of these.
#test
{
    var dice = IrDice{1789}
    for turn in Turn
    {
        for type in Types
        {
            var source: IrModule
            addCount(ref source, {turn: turn, type: type, total: .I64, isGuarded: true, isOdd: true}, ref dice)
            var module = source
            optimizeModule(ref module, .Full)
            Swag.require(not countsBits(ref module))
            Swag.require(checkModule(ref module, ref source))
        }
    }
}

// A loop that looks for a one in zero still never ends.
#test
{
    for isGuarded in [false, true]
    {
        var dice = IrDice{1}
        var module: IrModule
        addCount(ref module, {turn: .Lowest, type: .I64, total: .I64, isGuarded: isGuarded, canBeZero: true}, ref dice)
        let source = module
        optimizeModule(ref module, .Full)
        Swag.require(countsBits(ref module) and hasLoop(ref module))
        var endless = 0_u32
        for input in 40_u64
        {
            var before = IrInterpreter{module: ref source}
            var after  = IrInterpreter{module: ref module}
            let wanted = before.run(0, [input, 5, 6, 7])
            let found  = after.run(0, [input, 5, 6, 7])
            Swag.require(before.trap == after.trap and (before.trap != NoValue or wanted == found), Format.toString("%", input).toString())
            endless += before.trap == NoValue ? 0 : 1
        }

        Swag.require(endless != 0)
    }
}

// The quotient is divided at least once. After a turn the old value tells whether
// another turn follows. The count can wrap in the middle of a group.
#test
{
    enum Shape
    {
        Count
        Saved
        Quotient
        Condition
        Step
        Limit
    }

    const Widths: [2] IrType = [.I32, .I64]
    const Bases:  [6] u64    = [3, 5, 10, 31, 255, 65535]
    for type in Widths
    {
        let mask: u64 = type == .I32 ? 0xFFFF_FFFF : 0xFFFF_FFFF_FFFF_FFFF
        for base in Bases
        {
            for shape in Shape
            {
                var module: IrModule
                var b       = IrWriter.start(ref module, "divisions", .I64, [type, type])
                let number  = b.value(type)
                let total   = b.value(type)
                let saved   = b.value(type)
                let divisor = b.integer(type, cast(s64, base))
                let step    = b.integer(type, shape == .Step ? 2 : 1)
                let bound   = b.integer(type, cast(s64, base * base) + (shape == .Limit ? 1 : 0))
                let loop    = b.addBlock()
                let done    = b.addBlock()
                b.copy(number, 0)
                b.copy(total, 1)
                b.jump(loop)
                b.begin(loop)
                b.copy(saved, number)
                b.emit({op: .DivU, type: type, dst: number, a: number, b: divisor})
                b.emit({op: .Add, type: type, dst: total, a: total, b: step})
                let test = b.op(.LeU, type, bound, saved)
                b.branch(test, loop, done)
                b.begin(done)
                let result = shape == .Saved ? saved : shape == .Quotient ? number : shape == .Condition ? test : total
                b.ret(shape == .Condition or type == .I32 ? b.op(.ExtendU, .I64, result) : result)
                requireValid(ref module)

                let function = ref module.functions[0]
                var graph: FlowGraph
                graph.build(function)
                var pass: BitCounter
                let fits = base * base <= mask / (base * base * base)
                Swag.require(pass.run(function, ref graph) == (shape == .Count and fits))
                requireValid(ref module)
                if shape != .Count
                {
                    continue
                }

                var folded: Interpreter
                requireLoaded(ref folded, ref module)
                let compiled = compileVariant(ref module, 0)
                var power    = 1_u64
                for
                {
                    for value in [power - 1, power, power + 1, mask]
                    {
                        var wanted = mask - 1
                        var x      = value
                        for
                        {
                            wanted = (wanted + #wrap 1) & mask
                            x      /= base
                            if x < base
                            {
                                break
                            }
                        }

                        Swag.require(folded.call(0, [value, mask - 1]).value == wanted)
                        Swag.require(compiled.call(0, value, mask - 1, 0, 0) == wanted)
                    }

                    if power > mask / base
                    {
                        break
                    }

                    power *= base
                }
            }
        }
    }
}

// A zero word eventually overflows the counter. Nonzero words can take at most
// 31 turns, and a live shifted word or a narrow counter must keep the loop.
#test
{
    for seed in [Swag.S32.Max - 31, Swag.S32.Max - 30]
    {
        for readsLast in [false, true]
        {
            var source: IrModule
            var b     = IrWriter.start(ref source, "lowest", .I64, [.I32])
            let word  = b.value(.I32)
            let count = b.value(.I32)
            let seen  = b.value(.I32)
            let loop  = b.addBlock()
            let step  = b.addBlock()
            let done  = b.addBlock()
            let stop  = b.addBlock()
            let zero  = b.integer(.I32, 0)
            let one   = b.integer(.I32, 1)
            b.copy(word, 0)
            b.copy(count, b.integer(.I32, seed))
            b.jump(loop)

            b.begin(loop)
            b.copy(seen, count)
            let bit = b.op(.And, .I32, word, one)
            b.branch(b.op(.Eq, .I32, bit, zero), step, done)

            b.begin(step)
            b.emit({op: .ShrU, type: .I32, dst: word, a: word, b: one})
            b.emit({op: .Add, type: .I32, dst: count, a: count, b: one})
            b.branch(b.op(.LtS, .I32, count, seen), stop, loop)

            b.begin(done)
            b.ret(b.op(.ExtendU, .I64, readsLast ? word : seen))
            b.begin(stop)
            b.trap(.Overflow)
            requireValid(ref source)

            var module = source
            let function = ref module.functions[0]
            var graph: FlowGraph
            graph.build(function)
            var counter: BitCounter
            Swag.require(counter.run(function, ref graph) == (seed == Swag.S32.Max - 31 and not readsLast))
            requireValid(ref module)

            for input in [0_u64, 1, 2, 3, 7, 256, 0x80000000, 0xFFFFFFFF]
            {
                var before = IrInterpreter{module: ref source, steps: 1000}
                var after  = IrInterpreter{module: ref module, steps: 1000}
                let wanted = before.run(0, [input])
                let found  = after.run(0, [input])
                Swag.require(wanted == found and before.trap == after.trap)
            }
        }
    }
}
