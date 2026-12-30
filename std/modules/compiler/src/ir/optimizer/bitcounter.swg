#global internal

using Core

// Turns the loops that count the bits of a number into the operations that count them at once.
//
// ```text
// while bits != 0                         count += ones(bits)
// {                                       bits = 0
//     bits  &= bits - 1
//     count += 1
// }
// ```
//
// So do the loops that shift a number to the right until it is zero, or until its low bit is one, and those that add up
// this low bit. The turns of such a loop depend on the number, so the processor often guesses the last one wrong.
struct BitCounter
{
    private
    {
        code:    Array!{IrInst}
        blocks:  Array!{IrBlock}
        results: Array!{BitResult}
    }
}

// Tells when a loop stops.
private enum BitLoopKind: u8
{
    Clears     // Each turn clears the lowest one, until there is none
    Shifts     // Each turn shifts by one, until there is no one
    Lowest     // Each turn shifts by one, until the low bit is one
}

// Tells what a value that the loop writes holds after it.
private struct BitResult
{
    value:  u32
    from:   u32 = NoValue     // Its value before the loop when it is a total; otherwise it is the number itself
    step:   s64      // What each turn adds, or each one when `isOnes`
    isOnes: bool     // Each turn adds the low bit
}

private struct BitLoop
{
    block:  u32
    exit:   u32
    kind:   BitLoopKind
    number: u32     // The variable whose bits are counted
    next:   u32     // The instruction that computes it for the next turn
    enter:  u32 = NoValue     // A block whose test only skips a loop without turns
}

// Finds what a value read at some place of a loop is: the result of instruction `at`, or what variable `name` holds when
// the turn starts.
private struct BitSource
{
    at:   u32 = NoValue
    name: u32
}

// Instructions of a loop, at most.
private const MaxBitLoop = 12_u32

impl BitCounter
{
    // Changes `function`, for which `graph` is built, and tells whether it did.
    mtd run(function: *IrFunction, graph: *FlowGraph)->bool
        where ends .code
        where ends .results
        where function.blocks keeps me
        where .blocks keeps function
    {
        var hasFound = false
        for i in cast(u32, function.blocks.count)
        {
            let last = function.terminatorOf(i)
            if last.op != .Branch or
               last.a == last.b or
               function.blocks[i].count > MaxBitLoop
            {
                continue
            }

            if last.a != i and last.b != i
            {
                if .checkedLowest(function, graph, i)
                {
                    graph.forgetValues()
                    graph.build(function)
                    hasFound = true
                }

                continue
            }

            let definitions = graph.describeValues(function)
            var loop        = BitLoop{block: i}
            if .find(function, definitions, ref loop)
            {
                if .canBeSkipped(loop)
                {
                    .findEntry(function, graph, ref loop)
                }

                .replace(function, loop)
            }
            else if not .countDivisions(function, definitions, i)
            {
                continue
            }

            graph.forgetValues()
            graph.build(function)
            hasFound = true
        }

        return hasFound
    }
}

private impl BitCounter
{
    // A nonzero word reaches its first set bit before a checked counter can overflow.
    // The original loop still handles zero and reports overflow at its source.
    mtd checkedLowest(function: *IrFunction, graph: *FlowGraph, header: u32)->bool
    {
        let check = function.blocks[header]
        if check.count != 4
        {
            return false
        }

        let code   = function.code.toSlice()
        let seen   = code[check.first]
        let bit    = code[check.first + 1]
        let zero   = code[check.first + 2]
        let branch = code[check.first + 3]
        if seen.op != .Copy or seen.type != .I32 or bit.op != .And or bit.type != .I32 or
           zero.op != .Eq or zero.a != bit.dst or branch.dst != zero.dst
        {
            return false
        }

        let update = function.blocks[branch.a]
        if update.count != 4 or branch.a == header or branch.b == header
        {
            return false
        }

        let shift = code[update.first]
        let count = code[update.first + 1]
        let carry = code[update.first + 2]
        let step  = code[update.first + 3]
        if shift.op != .ShrU or shift.type != .I32 or shift.a != bit.a or shift.dst != shift.a or
           count.op != .Add or count.type != .I32 or count.a != seen.a or count.dst != count.a or
           shift.dst == count.dst or seen.dst == seen.a or seen.dst == shift.dst or
           carry.op != .LtS or carry.a != count.dst or carry.b != seen.dst or
           step.op != .Branch or step.dst != carry.dst or step.b != header
        {
            return false
        }

        let trap = function.terminatorOf(step.a)
        let paths = graph.predecessorsOf(header)
        if trap.op != .Trap or trap.imm != cast(u8, IrTrap.Overflow) or function.blocks[step.a].count != 1 or
           paths.count != 2 or (paths[0] != branch.a and paths[1] != branch.a)
        {
            return false
        }

        let entry = paths[paths[0] == branch.a ? 1 : 0]
        let enter = function.terminatorOf(entry)
        if enter.op != .Jump or enter.a != header
        {
            return false
        }

        let preds = graph.predecessorsOf(branch.a)
        if preds.count != 1 or preds[0] != header
        {
            return false
        }

        let defs = graph.describeValues(function)
        if defs.isVariable[bit.dst] or defs.isVariable[zero.dst] or defs.isVariable[carry.dst] or
           not isNumber(function, defs, zero.b, 0) or not isNumber(function, defs, bit.b, 1) or
           not isNumber(function, defs, count.b, 1) or not isNumber(function, defs, shift.b, 1)
        {
            return false
        }

        let before = function.blocks[entry]
        var seed   = Swag.U64.Max
        for ref inst in code[before.first until before.first + before.count - 1] where writesValue(inst) and inst.dst == count.a
        {
            seed = inst.op == .Copy ? defs.numberOf(function, inst.a, Swag.U64.Max) : Swag.U64.Max
        }

        if seed > Swag.S32.Max - 31
        {
            return false
        }

        for value in [shift.dst, count.dst, bit.dst, zero.dst, carry.dst]
        {
            if isReadOutside(function, value, check, update)
            {
                return false
            }
        }

        .writeCheckedLowest(function, entry, header, branch.b, seen.dst, shift.dst, seed, shift.position)
        return true
    }

    mtd writeCheckedLowest(function: *IrFunction, entry, header, exit, result, input: u32, seed: u64, place: u32)
    {
        let check = function.addBlock()
        let fast  = function.addBlock()
        function.terminatorOf(entry).a = check
        let zero  = function.addValue(.I32)
        let valid = function.addValue(.I8)
        let turns = function.addValue(.I32)
        let start = function.addValue(.I32)
        function.blocks[check] = {cast(u32, function.code.count), 3}
        function.code.add(IrInst{op: .Const, type: .I32, dst: zero, position: place})
        function.code.add(IrInst{op: .Ne, type: .I32, dst: valid, a: input, b: zero, position: place})
        function.code.add(IrInst{op: .Branch, dst: valid, a: fast, b: header, position: place})
        function.blocks[fast] = {cast(u32, function.code.count), 4}
        function.code.add(IrInst{op: .TrailingZeros, type: .I32, dst: turns, a: input, position: place})
        function.code.add(IrInst{op: .Const, type: .I32, dst: start, imm: seed, position: place})
        function.code.add(IrInst{op: .Add, type: .I32, dst: result, a: turns, b: start, position: place})
        function.code.add(IrInst{op: .Jump, dst: NoValue, a: exit, position: place})
    }

    // A turn divides by a constant and increments a counter. Only the counter is read afterwards.
    // The test already uses the dividend: the quotient is at least the base when the dividend
    // is at least its square. The five instructions leave no room for an overflow guard.
    mtd countDivisions(function: *IrFunction, defs: *const Definitions, block: u32)->bool
    {
        let range = function.blocks[block]
        if range.count != 5
        {
            return false
        }

        let saved = function.code[range.first]
        let div   = function.code[range.first + 1]
        let add   = function.code[range.first + 2]
        let test  = function.code[range.first + 3]
        let last  = function.code[range.first + 4]
        let type  = div.type
        if saved.op != .Copy or
           div.op != .DivU or
           (type != .I64 and type != .I32) or
           div.dst != div.a or
           div.a != saved.a or
           saved.dst == saved.a or
           add.op != .Add or
           add.type != type or
           add.dst != add.a or
           add.dst == saved.a or
           add.dst == saved.dst or
           test.op != .LeU or
           test.b != saved.dst or
           last.dst != test.dst or
           last.a != block or
           not isNumber(function, defs, add.b, 1)
        {
            return false
        }

        let base = defs.numberOf(function, div.b, 0)
        let most = maskOf(type)
        if base < 2 or
           base > most / base or
           not isNumber(function, defs, test.a, base * base) or
           isReadOutside(function, saved.dst, range) or
           isReadOutside(function, div.dst, range) or
           isReadOutside(function, test.dst, range)
        {
            return false
        }

        // A group of four divisions is equivalent to one by the fourth power.
        // The loop always executes once, even on zero. Count that turn first, then take
        // four at a time while the quotient will still be at least the base afterwards.
        let square = base * base
        if square > most / square
        {
            return false
        }

        let group = square * square
        if group > most / base
        {
            return false
        }

        .code.clear()
        .code.add(function.code.toSlice()[0 until range.first])
        let place = div.position
        let first = cast(u32, function.blocks.count)
        let value = div.a
        let count = add.a
        .code.add(add)
        let more = .emit(function, .LeU, type, test.a, value, place)
        .code.add(IrInst{op: .Branch, dst: more, a: first, b: last.b, position: place})
        let size = cast(u32, .code.count) - range.first
        .code.add(function.code.toSlice()[range.first + range.count until function.code.count])
        function.blocks[block].count = size
        for ref next in function.blocks where next.first > range.first
        {
            next.first = next.first - range.count + size
        }

        var start = cast(u32, .code.count)
        let limit = .constant(function, type, group * base, place)
        let large = .emit(function, .LeU, type, limit, value, place)
        .code.add(IrInst{op: .Branch, dst: large, a: first + 1, b: first + 2, position: place})
        function.blocks.add(IrBlock{start, cast(u32, .code.count) - start})

        start = cast(u32, .code.count)
        let divisor = .constant(function, type, group, place)
        let four    = .constant(function, type, 4, place)
        .code.add(IrInst{op: .DivU, type: type, dst: value, a: value, b: divisor, position: place})
        .code.add(IrInst{op: .Add, type: type, dst: count, a: count, b: four, position: add.position})
        let again = .emit(function, .LeU, type, limit, value, place)
        .code.add(IrInst{op: .Branch, dst: again, a: first + 1, b: first + 2, position: place})
        function.blocks.add(IrBlock{start, cast(u32, .code.count) - start})

        // The quotient is below the fifth power. Every remaining turn is just a comparison.
        start = cast(u32, .code.count)
        var total = count
        for threshold in [square, square * base, group]
        {
            let yes = .emit(function, .LeU, type, .constant(function, type, threshold, place), value, place)
            total = .emit(function, .Add, type, total, .convert(function, yes, type, place), place)
        }

        .code.add(IrInst{op: .Copy, type: type, dst: count, a: total, position: add.position})
        .code.add(IrInst{op: .Jump, dst: NoValue, a: last.b, position: last.position})
        function.blocks.add(IrBlock{start, cast(u32, .code.count) - start})
        swap(ref .code, ref function.code)
        return true
    }

    mtd find(function: *IrFunction, definitions: *const Definitions, loop: *BitLoop)->bool
    {
        let range = function.blocks[loop.block]
        let end   = range.first + range.count - 1
        for at in range.first until end
        {
            let inst = ref function.code[at]
            if traitsOf(inst) & (.Effect | .LoadsMemory | .Divides) or not isInteger(inst.type)
            {
                return false
            }

            // Another write of the same value would hide what this one gives.
            for other in range.first until at where function.code[other].dst == inst.dst
            {
                return false
            }
        }

        if not .findTest(function, definitions, loop)
        {
            return false
        }

        .results.clear()
        for at in range.first until end
        {
            let value = function.code[at].dst
            if not isReadOutside(function, value, range)
            {
                continue
            }

            var result = BitResult{value: value}
            if not totalOf(function, definitions, loop, ref result)
            {
                return false
            }

            .results.add(result)
        }

        return true
    }

    // Recognizes the test that ends a turn, and what changes the number.
    mtd findTest(function: *IrFunction, definitions: *const Definitions, loop: *BitLoop)->bool
    {
        let range = function.blocks[loop.block]
        let end   = range.first + range.count - 1
        let last  = function.code[end]
        let test  = sourceOf(function, range, last.dst, end).at
        if test == NoValue
        {
            return false
        }

        let compare = function.code[test]
        if (compare.op != .Ne and compare.op != .Eq) or not isNumber(function, definitions, compare.b, 0)
        {
            return false
        }

        // The loop goes on when the compared value is zero, or when it is not.
        let staysAtZero = (compare.op == .Eq) == (last.a == loop.block)
        var next        = sourceOf(function, range, compare.a, test).at
        loop.exit = last.a == loop.block ? last.b : last.a
        if next == NoValue
        {
            return false
        }

        if staysAtZero
        {
            let low = function.code[next]
            if low.op != .And or not isNumber(function, definitions, low.b, 1)
            {
                return false
            }

            next = sourceOf(function, range, low.a, next).at
            if next == NoValue
            {
                return false
            }
        }

        // What it was when the turn started is a variable that takes the result.
        let step   = function.code[next]
        let before = sourceOf(function, range, step.a, next)
        loop.next = next
        if step.op == .ShrU or (step.op == .ShrS and staysAtZero)
        {
            loop.kind   = staysAtZero ? .Lowest : .Shifts
            loop.number = before.name
            return before.at == NoValue and
                   isNumber(function, definitions, step.b, 1) and
                   sourceOf(function, range, loop.number, end).at == next
        }

        if step.op != .And or staysAtZero
        {
            return false
        }

        loop.kind = .Clears
        let other = sourceOf(function, range, step.b, next)
        let less  = before.at == NoValue ? other.at : before.at
        loop.number = before.at == NoValue ? before.name : other.name
        if less == NoValue or (before.at != NoValue and other.at != NoValue)
        {
            return false
        }

        let minus  = function.code[less]
        let source = sourceOf(function, range, minus.a, less)
        return source.at == NoValue and
               source.name == loop.number and
               (minus.op == .Add and isNumber(function, definitions, minus.b, maskOf(minus.type)) or minus.op == .Sub and isNumber(function, definitions, minus.b, 1)) and
               sourceOf(function, range, loop.number, end).at == next
    }

    // Tells whether what the loop starts with is what its results are without a turn.
    mtd canBeSkipped(loop: BitLoop)->bool
    {
        for result in .results where result.value != (result.from == NoValue ? loop.number : result.from)
        {
            return false
        }

        return true
    }

    // Looks for a block that jumps over the loop when it has no turn to make: what replaces it then changes nothing.
    mtd findEntry(function: *IrFunction, graph: *FlowGraph, loop: *BitLoop)
    {
        let definitions = graph.describeValues(function)
        var from        = loop.block
        var into        = loop.block
        for _ in 2
        {
            let sources = graph.predecessorsOf(from)
            let isLoop  = from == loop.block
            if sources.count != (isLoop ? 2_u64 : 1)
            {
                return
            }

            into = from
            from = sources[0] == loop.block ? sources[1] : sources[0]
            let last = function.terminatorOf(from)
            if last.op == .Branch
            {
                break
            }

            // Its code will always run.
            let range = function.blocks[from]
            for at in range.first until range.first + range.count - 1
            {
                let inst = ref function.code[at]
                if inst.op != .Const or definitions.isVariable[inst.dst]
                {
                    return
                }
            }
        }

        let last = function.terminatorOf(from)
        if last.op != .Branch or last.a == last.b or (last.a == into ? last.b : last.a) != loop.exit
        {
            return
        }

        let range = function.blocks[from]
        let end   = range.first + range.count - 1
        let test  = sourceOf(function, range, last.dst, end).at
        if test == NoValue
        {
            return
        }

        let compare     = function.code[test]
        let entersAtOne = last.a == into
        if not isNumber(function, definitions, compare.b, 0) or
           (compare.op != .Ne and compare.op != .Eq) or
           (compare.op == .Eq) != ((loop.kind == .Lowest) == entersAtOne)
        {
            return
        }

        var place = test
        var value = compare.a
        if loop.kind == .Lowest
        {
            place = sourceOf(function, range, value, test).at
            if place == NoValue or
               function.code[place].op != .And or
               not isNumber(function, definitions, function.code[place].b, 1)
            {
                return
            }

            value = function.code[place].a
        }

        // Both are the same number when the same instruction computes them.
        let tested  = sourceOf(function, range, value, place)
        let counted = sourceOf(function, range, loop.number, end)
        let isSame  = tested.at != NoValue ? tested.at == counted.at : counted.at == NoValue and
                                                                       tested.name == counted.name
        loop.enter = isSame ? from : NoValue
    }

    mtd replace(function: *IrFunction, loop: BitLoop)
    {
        let number = loop.number
        let type   = function.values[number]
        let place  = function.code[loop.next].position
        let count  = cast(u32, function.blocks.count)

        // Without a turn to skip, the loop makes one more turn from zero than there are bits. When it looks for a one,
        // it never ends. Unless something tells that the number is even, its first turn loses the low bit without looking.
        let isTested = loop.kind == .Lowest or loop.enter == NoValue
        let isMasked = loop.kind == .Lowest and loop.enter == NoValue
        .code.clear()
        .blocks.clear()
        for i in count
        {
            let block = function.blocks[i]
            if i != loop.block
            {
                .blocks.add(IrBlock{cast(u32, .code.count), block.count})
                .copy(function, block)
                continue
            }

            if isTested
            {
                let first  = cast(u32, .code.count)
                let tested = isMasked ? .withoutLowBit(function, number, place) : number
                let zero   = .constant(function, type, 0, place)
                let truth  = function.addValue(.I8)
                .blocks.add(IrBlock{first, cast(u32, .code.count) - first + 2})
                .code.add(IrInst{op: .Ne, type: type, dst: truth, a: tested, b: zero, position: place})
                .code.add(IrInst{op: .Branch, dst: truth, a: count, b: count + 1, position: place})
            }
            else
            {
                .blocks.add(IrBlock{})
            }
        }

        let first = cast(u32, .code.count)
        .writeResults(function, loop, place)
        .code.add(IrInst{op: .Jump, dst: NoValue, a: loop.exit, position: place})
        let written = IrBlock{first, cast(u32, .code.count) - first}
        if isTested
        {
            .blocks.add(written)
            .blocks.add(IrBlock{cast(u32, .code.count), function.blocks[loop.block].count})
            .copy(function, function.blocks[loop.block])
            let last = .code.backPtr()
            last.a = last.a == loop.block ? count + 1 : last.a
            last.b = last.b == loop.block ? count + 1 : last.b
        }
        else
        {
            .blocks[loop.block] = written
        }

        if loop.enter != NoValue
        {
            let block = .blocks[loop.enter]
            let last  = ref .code[block.first + block.count - 1]
            let into  = last.a == loop.exit ? last.b : last.a
            deref last = IrInst{op: .Jump, dst: NoValue, a: into, position: last.position}
        }

        function.exchangeBlocks(ref .code, ref .blocks)
    }

    mtd copy(function: *IrFunction, block: IrBlock)
    {
        for ref inst in function.code.toSlice()[block.first until block.first + block.count]
        {
            .code.add(inst)
        }
    }

    // Computes every result before it writes one, because they read what the loop starts with.
    mtd writeResults(function: *IrFunction, loop: BitLoop, place: u32)
    {
        let type   = function.values[loop.number]
        let wide   = type == .I64 ? IrType.I64 : .I32
        let isEven = loop.kind != .Lowest or loop.enter != NoValue
        let number = .convert(function, isEven ? loop.number : .withoutLowBit(function, loop.number, place), wide, place)
        var ones   = NoValue
        var turns  = NoValue
        if loop.kind != .Lowest
        {
            ones = .emit(function, .CountOnes, wide, number, NoValue, place)
        }

        switch loop.kind
        {
        case .Clears:
            turns = ones

        case .Shifts:
            let zeros = .emit(function, .LeadingZeros, wide, number, NoValue, place)
            turns = .emit(function, .Sub, wide, .constant(function, wide, sizeOf(wide) * 8, place), zeros, place)

        case .Lowest:
            turns = .emit(function, .TrailingZeros, wide, number, NoValue, place)
        }

        for ref result in .results
        {
            let kind = function.values[result.value]
            if result.from == NoValue
            {
                discard loop.kind == .Lowest ? .emit(function,
                                                     function.code[loop.next].op,
                                                     kind,
                                                     loop.number,
                                                     .convert(function, turns, kind, place),
                                                     place) : .constant(function, kind, 0, place)
            }
            else
            {
                var added = .convert(function, result.isOnes ? ones : turns, kind, place)
                if result.step != 1 and result.step != -1
                {
                    let step = .constant(function, kind, cast #bit (u64, result.step) & maskOf(kind), place)
                    added = .emit(function, .Mul, kind, added, step, place)
                }

                discard .emit(function, result.step == -1 ? .Sub : .Add, kind, result.from, added, place)
            }

            // Kept here until all are known.
            result.from = cast(u32, function.values.count - 1)
        }

        for result in .results
        {
            .code.add(IrInst{op: .Copy, type: function.values[result.value], dst: result.value, a: result.from, position: place})
        }
    }

    mtd withoutLowBit(function: *IrFunction, value, place: u32)->u32
    {
        let type = function.values[value]
        return .emit(function, .And, type, value, .constant(function, type, maskOf(type) - 1, place), place)
    }

    mtd emit(function: *IrFunction, op: IrOp, type: IrType, a, b, place: u32)->u32
    {
        return function.compute(ref .code, IrInst{op: op, type: type, dst: NoValue, a: a, b: b, position: place})
    }

    mtd constant(function: *IrFunction, type: IrType, bits: u64, place: u32)->u32
    {
        return function.constant(ref .code, type, bits, place)
    }

    // Returns `value` as an integer of type `type`: it is small enough when it loses bits.
    mtd convert(function: *IrFunction, value: u32, type: IrType, place: u32)->u32
    {
        let from = function.values[value]
        if from == type
        {
            return value
        }

        return .emit(function, sizeOf(from) < sizeOf(type) ? .ExtendU : .Truncate, type, value, NoValue, place)
    }
}

// Tells what `value`, read by the instruction at `at` of block `range`, is.
private func sourceOf(function: *const IrFunction, range: IrBlock, value, at: u32)->BitSource
{
    var name  = value
    var place = at
    while place > range.first
    {
        place -= 1
        let inst = ref function.code[place]
        if writesValue(inst) and inst.dst == name
        {
            if inst.op != .Copy
            {
                return BitSource{place, name}
            }

            name = inst.a
        }
    }

    return BitSource{NoValue, name}
}

private func isNumber(function: *const IrFunction, definitions: *const Definitions, value: u32, bits: u64)->bool
{
    let at = value < definitions.at.count and definitions.isConstant[value] ? definitions.at[value] : NoValue
    return at != NoValue and (function.code[at].imm & maskOf(function.code[at].type)) == bits
}

private func isReadOutside(function: *IrFunction, value: u32, range: IrBlock, second = IrBlock{})->bool
{
    var isFound = false
    for ref inst, i in function.code
    {
        if i >= range.first and i < range.first + range.count or i >= second.first and i < second.first + second.count
        {
            continue
        }

        visitReads(function, inst)
        {
            isFound = isFound or deref operand == value
        }

        if isFound
        {
            return true
        }
    }

    return false
}

// Finds what `result.value` holds after the loop, and tells whether it could.
private func totalOf(function: *IrFunction, definitions: *const Definitions, loop: *const BitLoop, result: *BitResult)->bool
{
    let range = function.blocks[loop.block]
    let end   = range.first + range.count - 1
    let at    = sourceOf(function, range, result.value, end).at
    if at == loop.next
    {
        return true
    }

    if at == NoValue
    {
        return false
    }

    let inst = function.code[at]
    if inst.op != .Add and inst.op != .Sub
    {
        return false
    }

    var from  = sourceOf(function, range, inst.a, at)
    var added = inst.b
    if inst.op == .Add and (from.at != NoValue or sourceOf(function, range, from.name, end).at != at)
    {
        from  = sourceOf(function, range, inst.b, at)
        added = inst.a
    }

    if from.at != NoValue or sourceOf(function, range, from.name, end).at != at
    {
        return false
    }

    result.from = from.name
    let isMinus = inst.op == .Sub
    if definitions.isConstant[added]
    {
        result.step = signedOf(function.code[definitions.at[added]].imm, inst.type)
        if isMinus and result.step == Swag.S64.Min
        {
            return false
        }

        result.step = isMinus ? -result.step : result.step
        return true
    }

    // The low bit that a shift is about to lose.
    if loop.kind != .Shifts
    {
        return false
    }

    var low = sourceOf(function, range, added, at).at
    while low != NoValue and (function.code[low].op == .ExtendU or function.code[low].op == .Truncate)
    {
        low = sourceOf(function, range, function.code[low].a, low).at
    }

    if low == NoValue or
       function.code[low].op != .And or
       not isNumber(function, definitions, function.code[low].b, 1)
    {
        return false
    }

    var number = sourceOf(function, range, function.code[low].a, low)
    while number.at != NoValue and function.code[number.at].op == .Truncate
    {
        number = sourceOf(function, range, function.code[number.at].a, number.at)
    }

    result.step   = isMinus ? -1 : 1
    result.isOnes = true
    return number.at == NoValue and number.name == loop.number
}
