#global internal

using Core

// Separates, in the addresses that a loop computes, what the loop changes from what it does not.
//
// The address of `cells[row * width + column]` is `cells + (row * width + column) * 8`. Read this
// way, nothing leaves the loop over `column`. Written `(cells + row * width * 8) + column * 8`, the
// first sum does, and the machine adds the rest while it accesses memory.
//
// Indices are often 32-bit integers, and the extension of a sum is not the sum of the extensions
// unless it never wraps. The bounds of the loop counters tell when that is so.
//
// This pass writes the computations where they are used. [[Compiler.LoopInvariantMover]] moves them.
struct IndexSimplifier
{
    internal
    {
        definitions: maybe *Definitions
        writers:     Array!{Writer}     // Instructions that write each variable, as linked lists
        firstWriter: Array!{u32}
        isExtended:  Array!{bool}     // An extension reads the value, directly or through a sum
        wide:        Array!{u32}      // Its 64-bit form, or `NoValue`
        isSigned:    Array!{bool}     // Something reads the counter as a signed number
        home:        Array!{u32}      // Innermost loop that changes the value, or `NoValue`
        replaced:    Array!{Replacement}
        terms:       Array!{Term}
        code:        Array!{IrInst}
        blocks:      Array!{IrBlock}
    }
}

struct Writer
{
    at:    u32
    block: u32
    next:  u32
}

// Holds `value * factor`, a part of an address.
struct Term
{
    value:  u32
    depth:  u32     // Loops around the access that change it, counted from the outermost
    factor: u64
}

private struct Replacement
{
    block: u32 = NoValue
    value: u32
}

private const MaxSteps  = 6_u32     // Instructions followed from a value to what it is made of
private const MaxTerms  = 8_u64
private const Unbounded = Swag.U64.Max

impl IndexSimplifier
{
    // Rewrites the addresses, and tells whether there was one. `graph` must know the loops.
    mtd run(function: *IrFunction, graph: *FlowGraph)->bool
    {
        if graph.loops.count == 0
        {
            return false
        }

        .prepare(function, graph)
        let isFolded  = .foldTests(function, graph)
        var isWidened = .widenIndices(function, graph)
        if isWidened
        {
            graph.forgetValues()
            .prepare(function, graph)
        }

        if .widenCounters(function, graph)
        {
            isWidened = true
            graph.forgetValues()
            .prepare(function, graph)
        }

        return .splitAddresses(function, graph) or isWidened or isFolded
    }
}

private impl IndexSimplifier
{
    internal mtd prepare(function: *IrFunction, graph: *FlowGraph)
        where .definitions keeps graph
        where ends .firstWriter
        where ends .writers
    {
        .definitions = graph.describeValues(function)
        reset(ref .firstWriter, function.values.count, NoValue)
        .writers.clear()
        for ref block, i in function.blocks
        {
            for at in block.first until block.first + block.count
            {
                let inst = ref function.code[at]
                if writesValue(inst) and .definitions.isVariable[inst.dst]
                {
                    .writers.add(Writer{at, cast(u32, i), .firstWriter[inst.dst]})
                    .firstWriter[inst.dst] = cast(u32, .writers.count - 1)
                }
            }
        }
    }

    // Returns the only instruction that computes `value`, or null.
    internal mtd definitionOf(function: *IrFunction, value: u32)->maybe *IrInst
        where result from function
    {
        let at = .definitions!.at[value]
        return .definitions.isVariable[value] or at == NoValue ? null : ref function.code[at]
    }

    internal mtd isConstant(function: *IrFunction, value: u32, bits: *u64)->bool
    {
        let def = .definitionOf(function, value)
        if not def or def.op != .Const
        {
            return false
        }

        deref bits = def.imm & maskOf(def.type)
        return true
    }

    // Adds an instruction that computes a new value.
    mtd emit(function: *IrFunction, inst: IrInst)->u32
    {
        let value = cast(u32, function.values.count)
        function.values.add(inst.type)
        deref append(ref .code) = inst
        .code.backPtr().dst     = value
        return value
    }

    mtd constant(function: *IrFunction, bits: u64, position: u32)->u32
    {
        return .emit(function, IrInst{.Const, .I64, NoValue, NoValue, NoValue, position, imm: bits})
    }

    // Calls `stmt` for every instruction, to write what replaces it in `code`.
    #[Swag.Macro]
    mtd rewrite(function: *IrFunction, stmt: #code(at: u32, inst: IrInst, block: u32))
    {
        .code.clear()
        .blocks.clear()
        for i in cast(u32, function.blocks.count)
        {
            let old   = function.blocks[i]
            let first = cast(u32, .code.count)
            for at in old.first until old.first + old.count
            {
                #inject(stmt, at = at, inst = function.code[at], block = i)
            }

            .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
        }

        swap(ref function.code, ref .code)
        swap(ref function.blocks, ref .blocks)
    }
}

// Bounds.
private impl IndexSimplifier
{
    // Returns a number that `value`, an integer, never exceeds.
    internal mtd mostOf(function: *IrFunction, graph: *const FlowGraph, value, steps: u32)->u64
    {
        let limit = maskOf(function.values[value])
        if not steps
        {
            return limit
        }

        if .definitions!.isVariable[value]
        {
            return Swag.min(limit, .mostOfCounter(function, graph, value, steps - 1))
        }

        let def = .definitionOf(function, value)
        if not def
        {
            return limit
        }

        var bits: u64
        switch def.op
        {
        case .Const:           return def.imm & limit
        case .Copy, .ExtendU:  return .mostOf(function, graph, def.a, steps - 1)
        case .CountOnes, .LeadingZeros, .TrailingZeros: return cast(u64, sizeOf(def.type)) * 8
        case .And:             return .isConstant(function, def.b, ref bits) ? bits : limit
        case .RemU:            return .isConstant(function, def.b, ref bits) and bits ? bits - 1 : limit
        case .DivU:            return .isConstant(function, def.b, ref bits) and bits ? .mostOf(function, graph, def.a, steps - 1) / bits : limit
        case .Add, .Mul, .Shl: return def.type == .I32 ? Swag.min(limit, .mostOfResult(function, graph, def, steps)) : def.type == .I64 ? .mostOfWide(function, graph, def, steps) : limit
        default:               return limit
        }
    }

    // Returns a number that the result of `inst`, on 64 bits, never exceeds: the greatest one when it can wrap.
    mtd mostOfWide(function: *IrFunction, graph: *const FlowGraph, inst: *const IrInst, steps: u32)->u64
    {
        let a = .mostOf(function, graph, inst.a, steps - 1)
        let b = a == Swag.U64.Max ? a : .mostOf(function, graph, inst.b, steps - 1)
        switch inst.op
        {
        case .Add: return b <= Swag.U64.Max - a ? a + b : Swag.U64.Max
        case .Mul: return not a or b <= Swag.U64.Max / a ? a * b : Swag.U64.Max
        default:   return b < 64 and a <= Swag.U64.Max >> cast(u32, b) ? a << cast(u32, b) : Swag.U64.Max
        }
    }

    // Returns a number that the result of `inst`, on 32 bits, would never exceed if it could not wrap.
    mtd mostOfResult(function: *IrFunction, graph: *const FlowGraph, inst: *const IrInst, steps: u32)->u64
    {
        let a = .mostOf(function, graph, inst.a, steps - 1)
        let b = .mostOf(function, graph, inst.b, steps - 1)
        switch inst.op
        {
        case .Add:
            let less = .decreaseOf(function, inst)
            return not less ? a + b : .leastOf(function, graph, inst.a, steps - 1) >= less ? a - less : Unbounded

        case .Mul:
            return a * b

        default:
            return b < 32 ? a << cast(u32, b) : Unbounded
        }
    }

    // Tells whether `inst` adds a constant to a multiple of a greater power of two, such as the place of a byte in a pixel to
    // the place of this pixel. The constant only sets bits that are zero, so the sum cannot wrap.
    mtd isInGap(function: *IrFunction, inst: *const IrInst)->bool
    {
        var bits: u64
        return inst.op == .Add and
               .isConstant(function, inst.b, ref bits) and
               bits < .multipleOf(function, inst.a, NoValue, MaxSteps)
    }

    // Returns a power of two that divides `value`, an integer of 32 bits or more, up to 2^31.
    //
    // All the numbers that `variable` gets are multiples of it when they are, starting from what does not depend on it.
    mtd multipleOf(function: *IrFunction, value, variable, steps: u32)->u64
    {
        const Top = 1_u64 << 31

        if value == variable
        {
            return Top
        }

        if not steps or sizeOf(function.values[value]) < 4
        {
            return 1
        }

        if .definitions!.isVariable[value]
        {
            if variable != NoValue or value < function.paramCount
            {
                return 1
            }

            var least  = Top
            var writer = .firstWriter[value]
            while writer != NoValue and least > 1
            {
                least  = Swag.min(least, .multipleOfResult(function, ref function.code[.writers[writer].at], value, steps - 1))
                writer = .writers[writer].next
            }

            return least
        }

        let def = .definitionOf(function, value)
        return def ? .multipleOfResult(function, def, variable, steps - 1) : 1
    }

    // Returns a power of two that divides the result of `inst`.
    mtd multipleOfResult(function: *IrFunction, inst: *const IrInst, variable, steps: u32)->u64
    {
        const Top = 1_u64 << 31

        var bits: u64
        switch inst.op
        {
        case .Const:
            let whole = inst.imm & maskOf(inst.type)
            return whole ? Swag.min(whole & (0 - #wrap whole), Top) : Top

        case .Copy, .ExtendU, .ExtendS, .Truncate:
            return .multipleOf(function, inst.a, variable, steps)

        case .Add, .Sub:
            let a = .multipleOf(function, inst.a, variable, steps)
            return a == 1 ? 1 : Swag.min(a, .multipleOf(function, inst.b, variable, steps))

        case .Mul:
            return Swag.min(.multipleOf(function, inst.a, variable, steps) * .multipleOf(function, inst.b, variable, steps), Top)

        case .Shl:
            let count = .isConstant(function, inst.b, ref bits) ? bits & (sizeOf(inst.type) * 8 - 1) : 0
            return Swag.min(.multipleOf(function, inst.a, variable, steps) << Swag.min(count, 31), Top)

        default:
            return 1
        }
    }

    // Returns what `inst`, a sum on 32 bits, takes away when its constant is a negative number, or zero.
    mtd decreaseOf(function: *IrFunction, inst: *const IrInst)->u64
    {
        var bits: u64
        return inst.op == .Add and .isConstant(function, inst.b, ref bits) and bits > Swag.S32.Max ? (1_u64 << 32) - bits : 0
    }

    // Returns a number that `value`, an integer, never goes below.
    mtd leastOf(function: *IrFunction, graph: *const FlowGraph, value, steps: u32)->u64
    {
        var bits: u64
        if .isConstant(function, value, ref bits)
        {
            return bits
        }

        // A counter only grows from its first value, which is written once before the loop.
        if not steps or
           not .definitions!.isVariable[value] or
           .mostOfCounter(function, graph, value, steps - 1) == Unbounded
        {
            return 0
        }

        let first = .firstWriter[value]
        for at in [.writers[first].at, .writers[.writers[first].next].at]
        {
            let start = ref function.code[at]
            if start.op == .Const
            {
                return start.imm & maskOf(start.type)
            }

            if start.op == .Copy and .isConstant(function, start.a, ref bits)
            {
                return bits
            }
        }

        return 0
    }

    // Returns the greatest value of a variable that a loop increases while it is below a limit.
    internal mtd mostOfCounter(function: *IrFunction, graph: *const FlowGraph, value, steps: u32)->u64
    {
        // One instruction gives the first value, and another one makes it grow.
        let first = .firstWriter[value]
        if value < function.paramCount or first == NoValue
        {
            return Unbounded
        }

        var step   = .writers[first]
        let second = step.next
        if second == NoValue or .writers[second].next != NoValue
        {
            return Unbounded
        }

        var start = .writers[second]
        if not isLoopStep(graph, start, step)
        {
            swap(ref step, ref start)
            if not isLoopStep(graph, start, step)
            {
                return Unbounded
            }
        }

        // The loop goes on while the test holds.
        let last   = function.terminatorOf(step.block)
        let header = graph.loops[graph.loopOf[step.block]].header
        if last.op != .Branch or last.a != header or last.b == header
        {
            return Unbounded
        }

        // The step adds a constant or shifts to the left, in one instruction or two.
        var sum   = function.code[step.at]
        var sumAt = step.at
        if sum.op == .Copy
        {
            sumAt = .definitions!.at[sum.a]
            let def = .definitionOf(function, sum.a)
            if not def
            {
                return Unbounded
            }

            // The sum of this turn can be in another block, as the variable only changes here.
            let block = .definitions.block[sum.a]
            if block == step.block ? sumAt > step.at : graph.loopOf[block] != graph.loopOf[step.block]
            {
                return Unbounded
            }

            sum = deref def
        }

        // The test that ends the loop comes after, on the new value, by either of its names.
        let test = .definitionOf(function, last.dst)
        var growth: u64
        if (sum.op != .Add and (sum.op != .Shl or sum.type != .I64)) or
           sum.a != value or
           not .isConstant(function, sum.b, ref growth) or
           not test or
           .definitions!.block[last.dst] != step.block or
           .definitions!.at[last.dst] < step.at or
           (test.a != value and test.a != sum.dst) or
           test.type != function.values[value]
        {
            return Unbounded
        }

        let isSigned = test.op == .LtS or test.op == .LeS
        let isStrict = test.op == .LtS or test.op == .LtU
        if not isSigned and not isStrict and test.op != .LeU
        {
            return Unbounded
        }

        // Read as signed, a value that is not negative is below the limit too.
        let begin = function.code[start.at]
        var most  = Unbounded
        if begin.op == .Const
        {
            most = begin.imm & maskOf(begin.type)
        }
        else if begin.op == .Copy
        {
            most = .mostOf(function, graph, begin.a, steps)
        }

        // One that can be negative ends the loop then, which leaves the greatest signed number.
        let top   = maskOf(test.type) >> (isSigned ? 1_u32 : 0)
        let limit = Swag.min(top, .mostOf(function, graph, test.b, steps))
        most = Swag.max(most, isStrict and limit ? limit - 1 : limit)
        if sum.op == .Shl
        {
            return growth < 64 and most <= top >> cast(u32, growth) ? most << cast(u32, growth) : Unbounded
        }

        return most <= top and growth <= top - most ? most + growth : Unbounded
    }
}

// Tests.
private impl IndexSimplifier
{
    // Replaces the tests that the bounds of the counters decide, such as `end < start` for a slice from `i * width` to
    // `i * width + width`. The length of the slice is then a constant.
    mtd foldTests(function: *IrFunction, graph: *const FlowGraph)->bool
    {
        var found: bool
        for ref inst in function.code where traitsOf(inst.op) & .Compares and (inst.type == .I64 or inst.type == .I32)
        {
            let result = .resultOf(function, graph, inst)
            if result == NoValue
            {
                continue
            }

            deref inst = IrInst{.Const, function.values[inst.dst], inst.dst, NoValue, NoValue, inst.position, imm: result}
            found      = true
        }

        return found
    }

    // Returns 0 or 1 for a test that always gives the same result, or `NoValue`.
    mtd resultOf(function: *IrFunction, graph: *const FlowGraph, inst: *const IrInst)->u32
    {
        if inst.op != .LtU and inst.op != .LtS and inst.op != .LeU and inst.op != .LeS
        {
            return NoValue
        }

        // A signed test is the same one when both numbers are positive.
        let isStrict = inst.op == .LtU or inst.op == .LtS
        let top      = maskOf(inst.type) >> (inst.op == .LtS or inst.op == .LeS ? 1_u32 : 0)
        let mostA    = .mostOf(function, graph, inst.a, MaxSteps)
        let mostB    = .mostOf(function, graph, inst.b, MaxSteps)
        if mostA > top or mostB > top
        {
            return NoValue
        }

        // Such a sum did not wrap. A variable could have changed since.
        let sum = .definitionOf(function, inst.a)
        if isStrict and
           sum and
           sum.op == .Add and
           sum.type == .I64 and
           mostA < top and
           not .definitions!.isVariable[inst.b] and
           (sum.a == inst.b or sum.b == inst.b)
        {
            return 0
        }

        let leastA = .leastOf(function, graph, inst.a, MaxSteps)
        let leastB = .leastOf(function, graph, inst.b, MaxSteps)
        if isStrict ? mostA < leastB : mostA <= leastB
        {
            return 1
        }

        return (isStrict ? leastA >= mostB : leastA > mostB) ? 0 : NoValue
    }
}

// Returns whether `step` ends each turn of a loop that nothing enters without executing `start`.
private func isLoopStep(graph: *const FlowGraph, start, step: Writer)->bool
{
    const MaxDistance = 8

    let loop = graph.loopOf[step.block]
    if loop == NoValue or graph.isInLoop(start.block, loop)
    {
        return false
    }

    let header = graph.loops[loop].header
    var entry  = NoValue
    for block in graph.predecessorsOf(header) where block != step.block
    {
        if entry != NoValue or graph.isInLoop(block, loop)
        {
            return false
        }

        entry = block
    }

    // Without a predecessor in the loop, this block would not be the one that goes back.
    var goesBack: bool
    for block in graph.predecessorsOf(header)
    {
        goesBack = goesBack or block == step.block
    }

    if not goesBack or entry == NoValue
    {
        return false
    }

    // Go back from the loop while there is only one way.
    for _ in MaxDistance
    {
        if entry == start.block
        {
            return true
        }

        let before = graph.predecessorsOf(entry)
        if before.count != 1
        {
            return false
        }

        entry = before[0]
    }

    return false
}

// Extensions.
private impl IndexSimplifier
{
    // Extends the operands of the sums and the products of 32 bits instead of their result.
    mtd widenIndices(function: *IrFunction, graph: *const FlowGraph)->bool
    {
        var found: bool
        reset(ref .isExtended, function.values.count, false)
        reset(ref .wide, function.values.count, NoValue)
        var i = function.code.count
        while i
        {
            i -= 1
            let inst = ref function.code[i]
            if isExtension(function, inst)
            {
                .isExtended[inst.a] = true
            }
            else if writesValue(inst) and .isExtended[inst.dst] and .canSplit(graph, inst)
            {
                .isExtended[inst.a] = true
                .isExtended[inst.b] = true
                found = true
            }
        }

        if not found
        {
            return false
        }

        found = false
        .rewrite(function)
        {
            if isExtension(function, ref inst) and
               .wide[inst.a] != NoValue and
               (inst.op == .ExtendU or .mostOf(function, graph, inst.a, MaxSteps) <= cast(u64, Swag.S32.Max))
            {
                .code.add(IrInst{.Copy, .I64, inst.dst, .wide[inst.a], NoValue, inst.position})
            }
            else
            {
                deref append(ref .code) = inst
                if writesValue(ref inst) and
                   .isExtended[inst.dst] and
                   .canSplit(graph, ref inst) and
                   (.mostOfResult(function, graph, ref inst, MaxSteps) <= cast(u64, Swag.U32.Max) or .isInGap(function, ref inst))
                {
                    let a    = .widen(function, inst.a, inst.position)
                    let less = .decreaseOf(function, ref inst)
                    let b    = less ? .constant(function, 0 - #wrap less, inst.position) : .widen(function, inst.b, inst.position)
                    .wide[inst.dst] = .emit(function, IrInst{inst.op, .I64, NoValue, a, b, inst.position})
                    found = true
                }
            }
        }

        return found
    }

    // Returns whether `inst` can be computed on 64 bits, provided that it does not wrap.
    mtd canSplit(graph: *const FlowGraph, inst: *const IrInst)->bool
    {
        return (inst.op == .Add or inst.op == .Mul or inst.op == .Shl) and
               inst.type == .I32 and
               not .definitions!.isVariable[inst.dst] and
               graph.loopOf[.definitions!.block[inst.dst]] != NoValue
    }

    mtd widen(function: *IrFunction, value, position: u32)->u32
    {
        var bits: u64
        if .isConstant(function, value, ref bits)
        {
            return .constant(function, bits, position)
        }

        let known = .wide[value]
        return known != NoValue ? known : .emit(function, IrInst{.ExtendU, .I64, NoValue, value, NoValue, position})
    }
}

private func isExtension(function: *IrFunction, inst: *const IrInst)->bool
{
    return (inst.op == .ExtendU or inst.op == .ExtendS) and
           inst.type == .I64 and
           function.values[inst.a] == .I32
}

// Counters.
private impl IndexSimplifier
{
    // Counts on 64 bits what loops count on 32 bits to compute addresses, when the counter cannot wrap.
    //
    // Nothing is left to extend then, and some processors add a constant for free, but only to 64 bits.
    mtd widenCounters(function: *IrFunction, graph: *const FlowGraph)->bool
    {
        reset(ref .isExtended, function.values.count, false)
        reset(ref .isSigned, function.values.count, false)
        reset(ref .wide, function.values.count, NoValue)
        for ref inst in function.code
        {
            if isExtension(function, inst)
            {
                .isExtended[inst.a] = true
                .isSigned[inst.a]   = .isSigned[inst.a] or inst.op == .ExtendS
            }
            else if (inst.op == .LtS or inst.op == .LeS) and inst.type == .I32
            {
                .isSigned[inst.a] = true
                .isSigned[inst.b] = true
            }
        }

        var found: bool
        for value in cast(u32, .isExtended.count) where .definitions!.isVariable[value] and function.values[value] == .I32
        {
            // Another value can hold the sum, before the counter gets it.
            let sum = .sumOf(function, value)
            if not .isExtended[value] and (sum == NoValue or not .isExtended[sum])
            {
                continue
            }

            let isSigned = .isSigned[value] or sum != NoValue and .isSigned[sum]
            let most     = .mostOfCounter(function, graph, value, MaxSteps)
            if most > (isSigned ? cast(u64, Swag.S32.Max) : cast(u64, Swag.U32.Max))
            {
                continue
            }

            .wide[value] = function.addValue(.I64)
            if sum != NoValue
            {
                .wide[sum] = function.addValue(.I64)
            }

            found = true
        }

        if found
        {
            .countWide(function, graph)
        }

        return found
    }

    // Returns the value that an instruction copies in the counter `value`, once it has grown.
    mtd sumOf(function: *IrFunction, value: u32)->u32
    {
        var writer = .firstWriter[value]
        for _ in 2
        {
            if writer == NoValue
            {
                break
            }

            let inst = ref function.code[.writers[writer].at]
            if inst.op == .Copy
            {
                let def = .definitionOf(function, inst.a)
                if def and def.op == .Add and def.a == value
                {
                    return inst.a
                }
            }

            writer = .writers[writer].next
        }

        return NoValue
    }

    mtd wideOf(value: u32)->u32 => value < .wide.count ? .wide[value] : NoValue

    // Writes the counters that have a 64-bit form with it, and reads this form everywhere.
    mtd countWide(function: *IrFunction, graph: *const FlowGraph)
    {
        .rewrite(function)
        {
            var copy = inst
            if writesValue(ref inst) and .wideOf(inst.dst) != NoValue and .writeWide(function, ref inst)
            {
                continue
            }

            if isExtension(function, ref inst) and .wideOf(inst.a) != NoValue
            {
                copy = IrInst{.Copy, .I64, inst.dst, .wide[inst.a], NoValue, inst.position}
            }
            else if not .compareWide(function, graph, ref copy, block)
            {
                visitReads(function, ref copy)
                {
                    if .wideOf(deref operand) != NoValue
                    {
                        deref operand = .emit(function, IrInst{.Truncate, .I32, NoValue, .wide[deref operand], NoValue, inst.position})
                    }
                }
            }

            deref append(ref .code) = copy
            if writesValue(ref inst) and .wideOf(inst.dst) != NoValue
            {
                .code.add(IrInst{.ExtendU, .I64, .wide[inst.dst], inst.dst, NoValue, inst.position})
            }
        }
    }

    // Writes only the 64-bit form of what `inst` gives to a counter, and returns whether it can be.
    mtd writeWide(function: *IrFunction, inst: *const IrInst)->bool
    {
        var result = IrInst{inst.op, .I64, .wide[inst.dst], NoValue, NoValue, inst.position}
        switch inst.op
        {
        case .Const:
            result.imm = inst.imm & cast(u64, Swag.U32.Max)

        case .Copy:
            let known = .wideOf(inst.a)
            result.op = known != NoValue ? .Copy : .ExtendU
            result.a  = known != NoValue ? known : inst.a

        case .Add:

            // This is the step when the counter gets the result, at once or by this other name.
            if inst.a != inst.dst and (.wideOf(inst.a) == NoValue or .definitions!.isVariable[inst.dst])
            {
                return false
            }

            result.a = .wide[inst.a]
            result.b = .widen(function, inst.b, inst.position)

        default:
            return false
        }

        .code.add(result)
        return true
    }

    // Compares a counter on 64 bits with what its loop does not change. Returns whether `inst` is such a test.
    mtd compareWide(function: *IrFunction, graph: *const FlowGraph, inst: *IrInst, block: u32)->bool
    {
        if not (traitsOf(inst.op) & .Compares) or
           inst.type != .I32 or
           .wideOf(inst.a) == NoValue or
           .wideOf(inst.b) != NoValue
        {
            return false
        }

        let at = .definitions!.at[inst.b]
        if .definitions.isVariable[inst.b] or
           at != NoValue and
           graph.loopOf[.definitions.block[inst.b]] == graph.loopOf[block] and
           function.code[at].op != .Const
        {
            return false
        }

        // Both forms of the counter are the same, since it is not negative when a signed test reads it.
        let extension = inst.op == .LtS or inst.op == .LeS ? IrOp.ExtendS : IrOp.ExtendU
        inst.a    = .wide[inst.a]
        inst.b    = .emit(function, IrInst{extension, .I64, NoValue, inst.b, NoValue, inst.position})
        inst.type = .I64
        return true
    }
}

// Addresses.
private impl IndexSimplifier
{
    mtd splitAddresses(function: *IrFunction, graph: *const FlowGraph)->bool
    {
        .findHomes(function, graph)
        if not .hasSplit(function, graph)
        {
            return false
        }

        reset(ref .replaced, function.values.count, Replacement{})
        .rewrite(function)
        {
            var copy = inst
            if (inst.op == .Load or inst.op == .Store) and graph.loopOf[block] != NoValue
            {
                if .replaced[inst.a].block != block
                {
                    var offset: u64
                    let isSplit = .findParts(function, graph, at, graph.loopOf[block], ref offset)
                    let address = isSplit ? .addParts(function, offset, inst.position) : inst.a
                    .replaced[inst.a] = Replacement{block, address}
                }

                copy.a = .replaced[inst.a].value
            }

            deref append(ref .code) = copy
        }

        return true
    }

    // Tells whether an address is worth another computation. Few functions have one.
    mtd hasSplit(function: *IrFunction, graph: *const FlowGraph)->bool
    {
        reset(ref .replaced, function.values.count, Replacement{})
        for ref range, i in function.blocks where graph.loopOf[i] != NoValue
        {
            let block = cast(u32, i)
            for at in range.first until range.first + range.count
            {
                let inst = ref function.code[at]
                if inst.op != .Load and inst.op != .Store or .replaced[inst.a].block == block
                {
                    continue
                }

                var offset: u64
                if .findParts(function, graph, at, graph.loopOf[block], ref offset)
                {
                    return true
                }

                .replaced[inst.a].block = block
            }
        }

        return false
    }

    // Finds the innermost loop around each value where something it is computed from changes.
    mtd findHomes(function: *IrFunction, graph: *const FlowGraph)
    {
        reset(ref .home, function.values.count, NoValue)
        for block in graph.order where graph.loopOf[block] != NoValue
        {
            let range = function.blocks[block]
            for at in range.first until range.first + range.count
            {
                let inst = ref function.code[at]
                if not writesValue(inst) or .definitions!.isVariable[inst.dst]
                {
                    continue
                }

                var loop = graph.loopOf[block]
                if not (traitsOf(inst.op) & IrTraits.Effect) and not (traitsOf(inst.op) & IrTraits.LoadsMemory)
                {
                    while loop != NoValue
                    {
                        var changes: bool
                        visitReads(function, inst)
                        {
                            changes = changes or .changesIn(graph, deref operand, loop)
                        }

                        if changes
                        {
                            break
                        }

                        loop = graph.loops[loop].parent
                    }
                }

                .home[inst.dst] = loop
            }
        }
    }

    // Returns whether `value` may change from one turn of `loop` to the next.
    mtd changesIn(graph: *const FlowGraph, value, loop: u32)->bool
    {
        const MaxWriters = 32

        if not .definitions!.isVariable[value]
        {
            return isInside(graph, .home[value], loop)
        }

        var writer = .firstWriter[value]
        for _ in MaxWriters
        {
            if writer == NoValue
            {
                return false
            }

            if isInside(graph, graph.loopOf[.writers[writer].block], loop)
            {
                return true
            }

            writer = .writers[writer].next
        }

        return true
    }

    // Finds the parts of the address that access `at` reads, with their depth, and tells whether more of it can leave
    // `loop`.
    mtd findParts(function: *IrFunction, graph: *const FlowGraph, at, loop: u32, offset: *u64)->bool
    {
        if .definitions!.isVariable[function.code[at].a] or
           .isSeparate(function, graph, at, loop) or
           not .splitAddress(function, at, offset)
        {
            return false
        }

        var fixed   = 0_u64
        let deepest = depthOf(graph, loop)
        for ref term in .terms
        {
            var changing = loop
            while changing != NoValue and not .changesIn(graph, term.value, changing)
            {
                changing = graph.loops[changing].parent
            }

            term.depth = depthOf(graph, changing)
            fixed      += term.depth < deepest ? 1 : 0
            if not term.factor
            {
                return false
            }
        }

        // One part leaves by itself, and all of them do together.
        return fixed >= 2 and fixed + 1 == .terms.count
    }

    // Computes the sum of the parts that `findParts` found, and returns its value.
    mtd addParts(function: *IrFunction, offset: u64, position: u32)->u32
    {
        // Start with what leaves the most loops.
        for i in 1 until .terms.count
        {
            var k = i
            while k and .terms[k - 1].depth > .terms[k].depth
            {
                swap(ref .terms[k - 1], ref .terms[k])
                k -= 1
            }
        }

        var sum = NoValue
        for term in .terms
        {
            let part = .scale(function, term, position)
            sum = sum == NoValue ? part : .emit(function, IrInst{.Add, .I64, NoValue, sum, part, position})
        }

        if not offset
        {
            return sum
        }

        let last = .constant(function, offset, position)
        return .emit(function, IrInst{.Add, .I64, NoValue, sum, last, position})
    }

    // Returns whether the address of access `at` already adds one part that changes to all the others.
    mtd isSeparate(function: *IrFunction, graph: *const FlowGraph, at, loop: u32)->bool
    {
        var bits: u64
        var def = .definitionOf(function, function.code[at].a)
        if def and def.op == .Add and .isConstant(function, def.b, ref bits)
        {
            def = .definitionOf(function, def.a)
        }

        if not def or def.op != .Add
        {
            return false
        }

        let isFirst = .changesIn(graph, def.a, loop)
        if isFirst == .changesIn(graph, def.b, loop)
        {
            return false
        }

        .terms.clear()
        return .collect(function, isFirst ? def.a : def.b, 1, MaxSteps, ref bits, at) and .terms.count == 1
    }

    // Returns whether access `at` can read the operand `value` of instruction `from` itself.
    mtd isKept(function: *IrFunction, value: u32, from: *const IrInst, at: u32)->bool
    {
        const MaxWriters = 32

        if not .definitions!.isVariable[value]
        {
            return true
        }

        // Both must be in one block, without a write in between.
        let start = .definitions.at[from.dst]
        let block = .definitions.block[from.dst]
        let range = function.blocks[block]
        if at < start or at >= range.first + range.count
        {
            return false
        }

        var writer = .firstWriter[value]
        for _ in MaxWriters
        {
            if writer == NoValue
            {
                return true
            }

            if .writers[writer].at >= start and .writers[writer].at <= at
            {
                return false
            }

            writer = .writers[writer].next
        }

        return false
    }

    mtd scale(function: *IrFunction, term: Term, position: u32)->u32
    {
        if term.factor == 1
        {
            return term.value
        }

        let isShift = isPowerOfTwo(term.factor)
        let factor  = .constant(function, isShift ? Swag.trailingZeros(term.factor) : term.factor, position)
        return .emit(function, IrInst{isShift ? .Shl : .Mul, .I64, NoValue, term.value, factor, position})
    }

    // Finds in `terms`, and in `offset` for its constant part, what the address of access `at` adds up.
    internal mtd splitAddress(function: *IrFunction, at: u32, offset: *u64)->bool
        where ends .terms
    {
        deref offset = 0
        .terms.clear()
        return .collect(function, function.code[at].a, 1, MaxSteps, offset, at)
    }

    // Adds the parts of `value * factor` to `terms`, and its constant part to `offset`. Access `at` reads them.
    mtd collect(function: *IrFunction, value: u32, factor: u64, steps: u32, offset: *u64, at: u32)->bool
    {
        let def = .definitionOf(function, value)
        if def and steps and def.type == .I64
        {
            var bits: u64
            switch def.op
            {
            case .Const:
                deref offset = deref offset + #wrap (def.imm * #wrap factor)
                return true

            case .Copy:
                if .isKept(function, def.a, def, at)
                {
                    return .collect(function, def.a, factor, steps - 1, offset, at)
                }

            case .Add:
                if .isKept(function, def.a, def, at) and .isKept(function, def.b, def, at)
                {
                    return .collect(function, def.a, factor, steps - 1, offset, at) and
                           .collect(function, def.b, factor, steps - 1, offset, at)
                }

            case .Mul:
                if .isKept(function, def.a, def, at) and .isConstant(function, def.b, ref bits)
                {
                    return .collect(function, def.a, factor * #wrap bits, steps - 1, offset, at)
                }

            case .Shl:
                if .isKept(function, def.a, def, at) and
                   .isConstant(function, def.b, ref bits) and
                   bits < 64
                {
                    return .collect(function, def.a, factor * #wrap (1_u64 << cast(u32, bits)), steps - 1, offset, at)
                }

            default:
                break
            }
        }

        for ref term in .terms where term.value == value
        {
            term.factor = term.factor + #wrap factor
            return true
        }

        .terms.add(Term{value, 0, factor})
        return .terms.count <= MaxTerms
    }
}

private func depthOf(graph: *const FlowGraph, loop: u32)->u32
{
    var depth = 0_u32
    var at    = loop
    while at != NoValue
    {
        depth += 1
        at    = graph.loops[at].parent
    }

    return depth
}
