#global internal

using Core

// A signed division or remainder with a strictly positive divisor.
const PositiveDivisor = 0x8000_0000_u32

// Removes the tests that lead to a trap when what comes before shows that they always pass, divides as unsigned numbers the
// ones that are never negative, computes on 64 bits the indices of 32 bits that never wrap, and takes the only side that a
// selection in a loop can give.
//
// Each test asks a question such as `is index + 1 at most count`, and the answer is looked for from the value to what it is
// computed from, through the branches that the program took to reach the test. A counter is proven by induction: what holds
// when its loop starts, and when a turn that began with it goes on, holds at each turn.
//
// A name stands for what a value holds between one of its definitions and the next one. `Definitions` tells the values that
// have a single one, and each definition or merge of the others gets a name of its own.
struct GuardProver
{
    private
    {
        data:        [..] const u8        = []
        places:      [..] const KeptPlace = []
        written:     Array!{WrittenTable}
        matrices:    Array!{MatrixProof}
        prefixes:    Array!{PrefixProof}
        checksPrefix: bool
        slotBounds:  Array!{SlotBound}
        writes:      Array!{TableWrite}
        byteWrites:  Array!{TableWrite}
        byteBlocks:  Array!{bool}
        byteWork:    Array!{u32}
        checksBytes: bool
        missedWrite: bool
        knowsWrites: bool
        readsOffset: bool
        readsChoice: bool
        readsRatio:  bool
        indexReads:  Array!{u32}
        finder:      PlaceFinder
        graph:       maybe *FlowGraph
        definitions: maybe *Definitions
        placer:      MergePlacer
        walk:        TreeWalk
        names:       Array!{Name}       // The values of the function first
        code:        Array!{IrInst}     // Code of the function, on names
        current:     Array!{u32}        // Name of each variable at this point of the walk
        saved:       Array!{Merge}      // Names to restore when the walk leaves a block
        inputs:      Array!{u32}        // Names that reach each merge, in the order of the predecessors
        mergeNames:  Array!{u32}        // Name of each merge of `placer`
        facts:       Array!{Fact}
        derived:     Array!{Derived}
        assumed:     Array!{Assumption}     // Conditions of the choices being followed
        firstNow:    u32                    // From this one on, `assumed` tells about the moment being looked at
        active:      Array!{Question}       // Questions on merges being answered, which the turns before can use
        ranges:      Array!{KnownRange}     // Ends found for the test being looked at
        entries:     u32                    // Table entries left to read for this test
        steps:       u32                    // What can still be tried for this test
        findsScale:  bool                   // Comparing an index with its divisor
        findsSum:    bool                   // Looking at the contribution of one turn to a sum
        findsSign:   bool                   // The question is already about a sign
        isDerived:   bool                   // The question is already about what is made of the value that another one is about
        passes:      Array!{Pass}
        longs:       Array!{Long}     // 64-bit form of each value that has one
        newCode:     Array!{IrInst}
        newBlocks:   Array!{IrBlock}
        function:    maybe *IrFunction
        loop:        u32 = NoValue     // The answers can need something of what enters this loop
    }

    needs:      Array!{Need}     // What the last answers need, when they are about a loop
    hasDivided:         bool     // The last run changed divisions or indices, which can be simpler now
    removedPrefixGuard: bool
}

// Holds what must be true before a loop for a test in it to always pass, between numbers that the loop does not change.
struct Need
{
    question: Question
    op:       IrOp = .Const     // A comparison of `value` with `base` when it is one, in place of the question
    holds:    bool
    span:     u64     // Exclusive constant limit for the sum of an initial index and a trip count
}

// One bit for each known word. A failed scan is cached with no
// bits set, so each table is read only once.
private const TableWords   = 64_u64
private const MaxTables    = 4
private const MaxTableCode = 4096

private struct WrittenTable
{
    place:  u32
    known:  u64
    type:   IrType
    source: u32 = NoValue
    primaryAddress: u32 = NoValue
    overwrite: u32 = NoValue
    overwriteBlock: u32 = NoValue
    words:  [TableWords] u64
    copied: bool
    bytePaths: bool
    filledOnEntry: bool
    filled: u32     // Block containing the final store
}

// Every word lies between zero and half the signed maximum after `exit`.
// A failed proof is kept with no exit, so the writes are checked only once.
private struct MatrixProof
{
    place: u32
    exit:  u32
}

private struct MatrixLoop
{
    count: u64
    exit:  u32
}

private struct MatrixAddress
{
    place:   u32 = NoValue
    offsets: [2] u32
    indices: [2] u32
    scales:  [2] u64
}

// Records the nondecreasing prefix established by one loop after its zero.
// A missing loop records a proof that was tried and failed.
private struct PrefixProof
{
    place: u32
    loop:  u32 = NoValue
    index: u32 = NoValue
    write: u32 = NoValue
    limit: u64
    value: u32 = NoValue
}

private struct PrefixCell
{
    place: u32 = NoValue
    index: u32 = NoValue
}

private struct RecordField
{
    index: u32
    first: u64
    base: u64
    stride: u64
    count: u64
}

private struct RecordFilter
{
    field: RecordField
    width: u64
    bits:  u64
    equal: bool
}

private struct TableWrite
{
    block:  u32
    at:     u32
    target: MemoryPlace
}

private struct SlotBound
{
    slot:  u32
    clear: u32 = NoValue
    least: Wide
    most:  Wide
}

private struct Name
{
    at:    u32     // Index of its definition in the code, or [[Compiler.NoValue]] for a parameter or a merge
    block: u32     // Block of this definition
    value: u32     // Value of the function that holds it
    type:  IrType
    input: u32 = NoValue     // First entry in `inputs`, for a merge
    facts: u32 = NoValue     // First of its facts
    maker: u32 = NoValue     // First of the names that are made of this one, in `derived`
}

// Names a value that is computed from another one, and that can tell about it.
private struct Derived
{
    name: u32
    next: u32     // Next one made of the same value
}

// Tells what a fact says of a name `x` and of another number `y`.
private enum Relation: u8
{
    Equal
    Different
    BelowS     // `x < y`, both read as signed
    AtMostS
    AboveS
    AtLeastS
    BelowU     // The same, both read as unsigned
    AtMostU
    AboveU
    AtLeastU
    ExactS     // `x` is a sum, a difference or a truncation that loses nothing, read as signed
    ExactU
    Successor        // Both are nonnegative in signed order and x = y + 1
    FitsDivision     // The pair is not the signed minimum and minus one
}

private struct Fact
{
    relation: Relation
    other:    u32     // Name of `y`, or [[Compiler.NoValue]] when it is `bits`
    bits:     u64
    block:    u32     // The fact holds in this block and in those that it dominates
    from:     u32     // When it is not [[Compiler.NoValue]], the fact only holds on the way from this block to `block`
    next:     u32     // Next fact on the same name
}

// Holds a value that a test tells to have lost a part of its number.
private struct Result
{
    name:     u32     = NoValue
    isSigned: bool
    positive: [2] u32 = [NoValue, NoValue]     // Factors of the product that the test takes for numbers that are not negative
}

// Holds the result of `rangeOf` for the same arguments.
private struct KnownRange
{
    value:    u32
    depth:    u32
    moment:   Moment
    isSigned: bool
    isLeast:  bool
    end:      Wide
}

private struct Assumption
{
    condition: u32
    isTrue:    bool
}

// Tells how to compute on 64 bits a sum of 32 bits that one of its extensions was proven to read without a loss.
private struct Long
{
    value:    u32 = NoValue     // Its 64-bit form, or [[Compiler.NoValue]] when it has none
    isSigned: bool     // Its first operand can be negative
}

private struct Pass
{
    block:  u32
    target: u32
}

// Stands for a moment of the program: the end of a block, or the way from this block to one that follows it.
private struct Moment
{
    block: u32
    next:  u32 = NoValue
}

// Holds a number of 65 bits or more.
struct Wide
{
    low:  u64
    high: s64
}

// Asks whether `value` is at most `base + offset`, or at least when `isLeast` is set.
struct Question
{
    value:        u32
    base:         u32      // [[Compiler.NoValue]] stands for zero
    isSigned:     bool     // Reads `value` as a signed number
    isBaseSigned: bool     // Reads `base` as one
    isLeast:      bool
    offset:       Wide
}

private const MaxSteps = 400_u32     // Work spent on one test
private const MaxDepth = 24_u32      // Definitions and facts between a value and what it is compared with
private const MaxRange = 5_u32       // The same, to find the range of a value

impl Wide
{
    #[Swag.Inline]
    func of(bits: u64, isSigned: bool)->Wide => Wide{bits, isSigned ? cast #bit (s64, bits) >> 63 : 0}

    #[Swag.Inline]
    func of(value: s64)->Wide => Wide{cast #bit (u64, value), value >> 63}

    #[Swag.Inline]
    mtd const plus(other: Wide)->Wide
    {
        let low = .low + #wrap other.low
        return Wide{low, .high + #wrap other.high + #wrap (low < .low ? 1_s64 : 0)}
    }

    #[Swag.Inline]
    mtd const negated()->Wide
    {
        return Wide{0 - #wrap .low, 0 - #wrap .high - #wrap (.low != 0 ? 1_s64 : 0)}
    }

    #[Swag.Inline]
    mtd const minus(other: Wide)->Wide => .plus(other.negated())

    #[Swag.Inline]
    mtd const isBelow(other: Wide)->bool => .high != other.high ? .high < other.high : .low < other.low

    #[Swag.Inline]
    mtd const isAtMost(other: Wide)->bool => not other.isBelow(me)

    mtd const isNegative()->bool => .high < 0
    mtd const isZero()->bool     => .high == 0 and .low == 0
}

impl GuardProver
{
    // Reading table entries has its own budget so one table does not exhaust the proof.
    private mtd beginProof(steps: u32)
    {
        .steps   = steps
        .entries = steps * 4
        .ranges.clear()
    }

    mtd foldByteShifts(function: *IrFunction, graph: *FlowGraph, data: [..] const u8, places: [..] const KeptPlace)->bool
    {
        if places.count == 0 or function.code.count > MaxTableCode
        {
            return false
        }

        var hasShift = false
        var hasByte  = false
        for ref inst in function.code
        {
            hasShift = hasShift or (inst.op == .Trap and inst.imm == cast(u8, IrTrap.BadShift))
            hasByte  = hasByte or (inst.op == .Load and inst.type == .I8)
        }

        if not hasShift or not hasByte
        {
            return false
        }

        graph.build(function)
        .data   = data
        .places = places
        .start(function, graph)
        .passes.clear()
        for block in graph.order
        {
            let last = function.terminatorOf(block)
            if last.op != .Branch
            {
                continue
            }

            let stop = function.terminatorOf(last.a)
            if stop.op != .Trap or stop.imm != cast(u8, IrTrap.BadShift) or function.blocks[last.a].count != 1
            {
                continue
            }

            let cmp = .definitionOf(last.dst)
            if not cmp or cmp.op != .LeU or not .countsFromByte(cmp.b)
            {
                continue
            }

            .beginProof(MaxSteps)
            if .decide(last.dst, false, {block}, MaxDepth)
            {
                .passes.add(Pass{block, last.b})
            }
        }

        for pass in .passes
        {
            let last = function.terminatorOf(pass.block)
            deref last = {op: .Jump, dst: NoValue, a: pass.target, b: NoValue, position: last.position}
        }

        return .passes.count != 0
    }

    // Before rotating a short loop, a checked shift may be the only
    // branch that prevents it from being unrolled.
    private mtd countsFromByte(value: u32)->bool
    {
        var input = value
        for _ in 4
        {
            let inst = .definitionOf(input)
            if not inst
            {
                return false
            }

            if inst.op == .Load
            {
                return inst.type == .I8
            }

            if inst.op != .Copy and inst.op != .ExtendU and inst.op != .ShrU
            {
                return false
            }

            input = inst.a
        }

        return false
    }

    // Improves `function`, and tells whether it changed. `graph` must be built.
    //
    // A test that always passes becomes a jump. The blocks that nothing reaches any more stay.
    // With the module data and its places, a read of a constant table can also give a bound.
    mtd run(function: *IrFunction, graph: *FlowGraph, data: [..] const u8 = [], places: [..] const KeptPlace = [])->bool
    {
        // What enters the function and a loop at the same place has no merge.
        let isTested = hasStop(function)
        .removedPrefixGuard = false
        .hasDivided         = false
        if (not isTested and not readsSigns(function) and not hasSelection(function)) or graph.predecessorsOf(0).count != 0
        {
            return false
        }

        .data   = data
        .places = places
        .start(function, graph)
        .hasDivided = .divideUnsigned(function, graph)
        if .decideSelections(function, graph)
        {
            .hasDivided = true
        }

        let hasLong = .extendExactly(function, graph)
        .passes.clear()
        for block in graph.order where isTested
        {
            let last = ref .code[function.blocks[block].first + function.blocks[block].count - 1]
            if last.op != .Branch or last.a == last.b
            {
                continue
            }

            // A positive width also makes the first test of a row and its divisor check redundant.
            let cmp = .definitionOf(last.dst)
            if cmp and cmp.type == .I64 and (cmp.op == .LtS or cmp.op == .LtU or cmp.op == .Eq)
            {
                let left  = .constantOf(cmp.a)
                let right = .constantOf(cmp.b)
                if (left.isKnown and not left.bits and .growsByTwo(cmp.b)) or
                   (cmp.op == .Eq and right.isKnown and not right.bits and .growsByTwo(cmp.a))
                {
                    .passes.add(Pass{block, cmp.op == .Eq ? last.b : last.a})
                    continue
                }
            }

            let stopsYes = isStop(function, last.a)
            if stopsYes == isStop(function, last.b)
            {
                if not stopsYes and .removesPrefixGuard(function, last, cmp, block)
                {
                    .passes.add(Pass{block, last.b})
                    .removedPrefixGuard = true
                }

                continue
            }

            .beginProof(MaxSteps)
            if .decide(last.dst, not stopsYes, {block}, MaxDepth)
            {
                .passes.add(Pass{block, stopsYes ? last.b : last.a})
            }
        }

        // The proofs above read the code where it was.
        for pass in .passes
        {
            let last = function.terminatorOf(pass.block)
            deref last = {op: .Jump, dst: NoValue, a: pass.target, b: NoValue, position: last.position}
        }

        // Match checks before computeLong moves their instructions. When indices
        // change, only combine digits whose extension is still in place.
        var changed = false
        if isTested
        {
            .indexReads.clear()
            for block in graph.order
            {
                if .combineChecks(function, graph, block, hasLong or .hasDivided)
                {
                    changed = true
                }
            }
        }

        if isTested and hasIndexStop(function, graph) and .foldRecords(function, graph)
        {
            .hasDivided = true
        }

        if hasLong
        {
            .computeLong(function)
            .hasDivided = true
        }

        return changed or .passes.count != 0 or .hasDivided
    }

    // A previous pass folded checked subtractions into a sign test and two
    // overflow sites. A newly proven prefix difference can make both unreachable.
    mtd removesPrefixGuard(function: *IrFunction, branch: *const IrInst, cmp: maybe *const IrInst, block: u32)->bool
    {
        if not cmp or cmp.op != .LtS or cmp.type != .I32
        {
            return false
        }

        let split = function.terminatorOf(branch.a)
        if split.op != .Branch
        {
            return false
        }

        for target in [split.a, split.b]
        {
            let trap = function.terminatorOf(target)
            if trap.op != .Trap or trap.imm != cast(u8, IrTrap.Overflow)
            {
                return false
            }
        }

        let value = .definitionOf(.beforeCopy(cmp.a))
        let zero  = .constantOf(cmp.b)
        if not value or value.op != .Sub or not zero.isKnown or zero.bits != 0
        {
            return false
        }

        .beginProof(MaxSteps)
        return .prefixDifference(value, {block}) < Swag.S32.Max
    }

    // Combine a pair of checks when one test suffices on the common path.
    mtd combineChecks(function: *IrFunction, graph: *FlowGraph, block: u32, onlyDigits: bool)->bool
    {
        let range = function.blocks[block]
        let end   = range.first + range.count - 1
        let first = function.code[end]
        // The second test of a pair may already lead to a new block outside the graph.
        if first.op != .Branch or range.count < 2 or first.a != .code[end].a
        {
            return false
        }

        let compare = function.code[end - 1]
        if compare.op == .LtS and (compare.type == .I32 or compare.type == .I64) and compare.dst == first.dst
        {
            if compare.type == .I32 and range.count >= 3 and
               function.code[end - 2].op == .Add and function.blocks[first.b].count == 4 and
               .combineSignedIndex(function, graph, end, first)
            {
                return true
            }

            if compare.type == .I32 and range.count >= 3 and function.code[end - 2].op == .Add and
               function.blocks[first.b].count == 6 and .combineDifferences(function, graph, block, end, first)
            {
                return true
            }

            if range.count >= 6 and function.blocks[first.b].count == 2 and
               .checkedAddOrSub(function, end - 5) and .foldSignTest(function, graph, end - 5, block)
            {
                return true
            }

            return compare.type == .I32 and .checkedChoice(function, graph, end, first)
        }

        // A negative signed index exceeds the limit after either extension.
        // On the continuing edge both extensions produce the same address.
        // Leave counters in their signed form for the loop proofs.
        if compare.op == .LeU and compare.type == .I64 and compare.dst == first.dst and
           range.count >= 3 and isIndex(function, ref function.code[end - 2]) and
           compare.b == function.code[end - 2].dst and isIndexStop(function, first.a) and
           not .definitions!.isVariable[compare.b] and
           not .definitions!.isVariable[function.code[end - 2].a]
        {
            .beginProof(MaxSteps)
            let count = .rangeOf(.code[end - 1].a, false, false, {block}, MaxRange)
            if count.high == 0 and count.low <= 0x8000_0000
            {
                function.code[end - 2].op = .ExtendU
                return true
            }
        }

        // For x * k + c, the last x whose product fits may be the first whose sum does not.
        // Test that single boundary once and distinguish the two trap sites only on failure.
        if function.blocks[first.a].count != 1 or
           not isStop(function, first.a) or
           compare.op != .LtU or
           compare.dst != first.dst or
           compare.dst == compare.a or
           compare.dst == compare.b
        {
            return false
        }

        if not onlyDigits and
           compare.type == .I32 and
           range.count >= 3 and
           function.code[function.blocks[first.b].first].op == .ExtendU and
           (function.blocks[first.b].count == 3 or function.blocks[first.b].count == 4)
        {
            return .combineIndex(function, graph, end, first)
        }

        // The product, optional constant and sum must be the only work before the carry test.
        let next = function.blocks[first.b]
        if compare.type == .I64 and (next.count == 3 or (next.count == 5 and .code[next.first + 1].op == .ExtendU))
        {
            return .combineDigit(function, graph, block, end, first, compare)
        }

        if onlyDigits or next.count != 4 and (next.count != 5 or .code[next.first + 1].op != .Const)
        {
            return false
        }

        let last   = next.first + next.count - 1
        let second = function.code[last]
        if second.op != .Branch or
           function.blocks[second.a].count != 1 or
           not isStop(function, second.a) or
           graph.predecessorsOf(first.b).count != 1
        {
            return false
        }

        let test    = .code[end - 1]
        let product = .code[next.first]
        let sum     = .code[last - 2]
        let carry   = .code[last - 1]
        if product.op != .Mul or
           product.type != test.type or
           product.a != test.b or
           sum.op != .Add or
           sum.type != test.type or
           sum.a != product.dst or
           carry.op != .LtU or
           carry.type != test.type or
           carry.a != sum.dst or
           carry.b != product.dst or
           .code[last].dst != carry.dst
        {
            return false
        }

        let limit  = .constantOf(test.a)
        let factor = .constantOf(product.b)
        let extra  = .constantOf(sum.b)
        if not limit.isKnown or not factor.isKnown or factor.bits < 2 or not extra.isKnown
        {
            return false
        }

        let most = maskOf(test.type)
        if most / factor.bits != limit.bits or (most - extra.bits) / factor.bits != limit.bits - 1
        {
            return false
        }

        // Equality now goes to the same cold block as a larger input. No other use of the
        // comparison can see a different result, since both failures end in bare traps.
        let cold  = function.addBlock()
        let truth = function.addValue(.I8)
        function.code[end - 1].op = .LeU
        function.code[end].a      = cold
        function.code[last]       = {op: .Jump, dst: NoValue, a: second.b, b: NoValue, position: second.position}
        function.blocks[cold]     = {cast(u32, function.code.count), 2}
        var which = compare
        which.dst = truth
        function.code.add(which)
        function.code.add(IrInst{op: .Branch, dst: truth, a: first.a, b: second.a, position: first.position})
        return true
    }

    // Count once, when the first pair of checks needs it.
    mtd countReads(function: *IrFunction)
    {
        if .indexReads.isEmpty()
        {
            countReads(function, ref .indexReads)
        }
    }

    // Recognizes a checked signed addition or subtraction whose overflow calculation has no other use.
    mtd checkedAddOrSub(f: *IrFunction, start: u32)->bool
    {
        let calc  = f.code[start]
        let left  = f.code[start + 1]
        let right = f.code[start + 2]
        let both  = f.code[start + 3]
        let test  = f.code[start + 4]
        let last  = f.code[start + 5]
        let isSum = calc.op == .Add
        if not isSum and calc.op != .Sub or calc.type != .I32 and calc.type != .I64 or
           left.op != .Xor or left.a != calc.a or left.b != (isSum ? calc.dst : calc.b) or
           right.op != .Xor or right.a != (isSum ? calc.b : calc.a) or right.b != calc.dst or
           both.op != .And or both.a != left.dst or both.b != right.dst or
           test.op != .LtS or test.type != calc.type or test.a != both.dst or
           last.op != .Branch or last.dst != test.dst or
           f.blocks[last.a].count != 1 or not isStop(f, last.a)
        {
            return false
        }

        let zero = .constantOf(.code[start + 4].b)
        if not zero.isKnown or zero.bits != 0
        {
            return false
        }

        .countReads(f)
        for value in [left.dst, right.dst, both.dst] where .indexReads[value] != 1 or .definitions!.isVariable[value]
        {
            return false
        }

        return not .definitions!.isVariable[calc.dst] and not .definitions.isVariable[test.dst]
    }

    // Testing a small unsigned bound rejects both a negative index and a
    // wrapped signed decrement. Recover the right trap only on failure.
    mtd combineSignedIndex(f: *IrFunction, graph: *FlowGraph, end: u32, first: IrInst)->bool
    {
        let at       = f.blocks[first.b].first
        let dec      = f.code[end - 2]
        let test     = f.code[end - 1]
        let extend   = f.code[at]
        let bound    = f.code[at + 2]
        let next     = f.code[at + 3]
        let original = .code[at]
        if dec.type != .I32 or test.a != dec.a or test.b != dec.dst or
           original.op != .ExtendS or original.a != .code[end - 2].dst or
           (extend.op != .ExtendS and extend.op != .Copy) or extend.type != .I64 or
           f.code[at + 1].op != .Const or f.code[at + 1].type != .I64 or
           bound.op != .LeU or bound.type != .I64 or bound.b != extend.dst or
           bound.a != f.code[at + 1].dst or
           next.op != .Branch or next.dst != bound.dst or
           graph.predecessorsOf(first.b).count != 1 or
           f.blocks[first.a].count != 1 or not isStop(f, first.a) or
           not isIndexStop(f, next.a)
        {
            return false
        }

        const Sign = 0x8000_0000_u64
        let amount = .constantOf(.code[end - 2].b)
        let count  = f.code[at + 1].imm
        if not amount.isKnown or amount.bits < Sign or count > amount.bits - Sign
        {
            return false
        }

        .countReads(f)
        for value in [test.dst, bound.dst, bound.a] where
            .definitions!.isVariable[value] or .indexReads[value] != 1
        {
            return false
        }

        let cold = f.addBlock()
        let size = f.addValue(.I32)
        f.code[end - 1] = {op: .Nop, dst: NoValue}
        f.code[end]     = {op: .Jump, dst: NoValue, a: first.b, position: first.position}
        f.code[at]      = {op: .ExtendU, dst: extend.dst, a: dec.dst, type: .I64, position: extend.position}
        f.code[at + 1]  = {op: .Const, dst: size, type: .I32, imm: count, position: bound.position}
        f.code[at + 2]  = {op: .LeU, dst: bound.dst, a: size, b: dec.dst, type: .I32, position: bound.position}
        f.code[at + 3].a = cold
        f.blocks[cold]  = {cast(u32, f.code.count), 2}
        f.code.add(test)
        f.code.add(IrInst{op: .Branch, dst: test.dst, a: first.a, b: next.a, position: first.position})
        return true
    }

    // For w - (x - k), use (w + k) - x when w is nonnegative and w + k fits.
    // If x - k is below the signed minimum, the new difference must overflow too.
    mtd combineDifferences(f: *IrFunction, graph: *FlowGraph, block, end: u32, first: IrInst)->bool
    {
        let start = f.blocks[first.b].first
        let dec   = f.code[end - 2]
        let check = f.code[end - 1]
        let sub   = f.code[start]
        let last  = f.code[start + 5]
        if graph.predecessorsOf(first.b).count != 1 or
           dec.type != .I32 or check.a != dec.a or check.b != dec.dst or sub.op != .Sub or sub.b != dec.dst or
           f.blocks[first.a].count != 1 or not isStop(f, first.a) or
           not .checkedAddOrSub(f, start)
        {
            return false
        }

        let step = .constantOf(.code[end - 2].b)
        if not step.isKnown or step.bits <= 0x8000_0000 or
           .definitions!.isVariable[dec.dst] or .definitions!.isVariable[check.dst] or
           .indexReads[check.dst] != 1 or .indexReads[dec.dst] != 3 or .longs[dec.dst].value != NoValue
        {
            return false
        }

        .beginProof(MaxSteps)
        let k     = 0x1_0000_0000_u64 - step.bits
        let width = .rangeOf(.code[start].a, false, false, {block}, MaxRange)
        if width.high != 0 or width.low > 0x7FFF_FFFF - k
        {
            return false
        }

        // On overflow, distinguish the two trap positions by testing x < Min + k.
        let cold = f.addBlock()
        let low  = f.addValue(.I32)
        f.code[end - 2]     = {op: .Sub, type: .I32, dst: dec.dst, a: sub.a, b: dec.b, position: dec.position}
        f.code[end - 1]     = {op: .Nop, dst: NoValue}
        f.code[end]         = {op: .Jump, dst: NoValue, a: first.b, position: first.position}
        f.code[start].a     = dec.dst
        f.code[start].b     = dec.a
        f.code[start + 1].a = dec.dst
        f.code[start + 1].b = dec.a
        f.code[start + 2].a = dec.dst
        f.code[start + 5].a = cold
        f.blocks[cold]      = {cast(u32, f.code.count), 3}
        f.code.add(IrInst{op: .Const, type: .I32, dst: low, imm: 0x8000_0000 + k, position: dec.position})
        f.code.add(IrInst{op: .LtS, type: .I32, dst: check.dst, a: dec.a, b: low, position: check.position})
        f.code.add(IrInst{op: .Branch, dst: check.dst, a: first.a, b: last.a, position: first.position})

        discard .foldSignTest(f, graph, start)
        return true
    }

    // A nonnegative left operand can only overflow upwards: a sum
    // with another nonnegative operand, or a difference with a negative
    // one. The wrapped result in both cases has the sign bit set. Test
    // the right operand only when the result is negative.
    mtd foldSignTest(f: *IrFunction, graph: *FlowGraph, start: u32, block = NoValue)->bool
    {
        let calc   = f.code[start]
        let test   = f.code[start + 4]
        let last   = f.code[start + 5]
        let follow = f.blocks[last.b]
        if follow.count != 2 or last.b != .code[start + 5].b or
           graph.predecessorsOf(last.b).count != 1 or .indexReads[test.dst] != 1
        {
            return false
        }

        let sign = f.code[follow.first]
        let exit = f.code[follow.first + 1]
        if sign.op != .LtS or sign.type != calc.type or sign.a != calc.dst or sign.b != test.b or
           exit.op != .Branch or exit.dst != sign.dst or
           .definitions!.isVariable[sign.dst] or .indexReads[sign.dst] != 1
        {
            return false
        }

        // A combined difference already has a nonnegative left operand.
        if block != NoValue
        {
            .beginProof(MaxSteps)
            let width = .rangeOf(.code[start].a, false, false, {block}, MaxRange)
            if width.high != 0 or width.low > maskOf(calc.type) >> 1
            {
                return false
            }
        }

        let isSum    = calc.op == .Add
        let negative = f.addBlock()
        for at in start + 1 until start + 4
        {
            f.code[at] = {op: .Nop, dst: NoValue}
        }

        f.code[start + 4].a      = calc.dst
        f.code[start + 5].a      = negative
        f.code[follow.first]     = {op: .Nop, dst: NoValue}
        f.code[follow.first + 1] = {op: .Jump, a: exit.b, dst: NoValue, position: exit.position}
        f.blocks[negative]       = {cast(u32, f.code.count), 2}
        f.code.add(IrInst{op: .LtS, type: calc.type, dst: sign.dst, a: calc.b, b: test.b, position: sign.position})
        f.code.add(IrInst{op: .Branch, dst: sign.dst, a: isSum ? exit.a : last.a, b: isSum ? last.a : exit.a, position: exit.position})
        return true
    }

    // For x * base + digit, only the last fitting product can carry a
    // digit below the base. Keep both error positions on the cold path.
    mtd combineDigit(f: *IrFunction, graph: *FlowGraph, block, end: u32, first, compare: IrInst)->bool
    {
        let next    = f.blocks[first.b]
        var at      = next.first + 1
        let product = .code[next.first]
        if product.op != .Mul or
           product.type != compare.type or
           product.a != .code[end - 1].b or
           graph.predecessorsOf(first.b).count != 1
        {
            return false
        }

        // A proven subtraction guard may still separate the product and digit.
        if next.count == 3 and f.code[at].op == .LtU and f.code[at + 1].op == .Jump
        {
            let tail = f.code[at + 1].a
            if graph.predecessorsOf(tail).count != 1 or f.blocks[tail].count != 4
            {
                return false
            }

            at = f.blocks[tail].first
        }
        else if next.count != 5
        {
            return false
        }

        let wide   = .code[at]
        let sum    = .code[at + 1]
        let carry  = .code[at + 2]
        let branch = f.code[at + 3]
        if wide.op != .ExtendU or
           f.code[at].op != .ExtendU or
           wide.type != compare.type or
           sum.op != .Add or
           sum.type != compare.type or
           sum.a != product.dst or
           sum.b != wide.dst or
           carry.op != .LtU or
           carry.a != sum.dst or
           carry.b != product.dst or
           branch.op != .Branch or
           .code[at + 3].dst != carry.dst or
           f.blocks[branch.a].count != 1 or
           not isStop(f, branch.a)
        {
            return false
        }

        let digit = f.code[at].a
        let defs  = unwrap .definitions
        if defs.isVariable[digit] or
           digit == compare.dst or
           (defs.at[digit] != NoValue and not graph.dominates(defs.block[digit], block))
        {
            return false
        }

        let base  = .constantOf(product.b)
        let limit = .constantOf(.code[end - 1].a)
        let most  = maskOf(compare.type)
        if not base.isKnown or base.bits < 2 or not limit.isKnown or most / base.bits != limit.bits
        {
            return false
        }

        .beginProof(MaxSteps)
        let upper = .rangeOf(wide.a, false, false, {block}, MaxRange)
        let rest  = most % base.bits
        if upper.high != 0 or upper.low >= base.bits or upper.low <= rest
        {
            return false
        }

        let cold     = f.addBlock()
        let boundary = f.addBlock()
        let type     = f.values[digit]
        let max      = f.addValue(type)
        let bad      = f.addValue(.I8)
        f.code[end - 1].op = .LeU
        f.code[end].a      = cold
        f.code[at + 3]     = {op: .Jump, dst: NoValue, a: branch.b, position: branch.position}

        // Restore the original comparison result on the equality edge as well.
        f.blocks[cold] = {cast(u32, f.code.count), 2}
        f.code.add(compare)
        f.code.add(IrInst{op: .Branch, dst: compare.dst, a: first.a, b: boundary, position: first.position})
        f.blocks[boundary] = {cast(u32, f.code.count), 3}
        f.code.add(IrInst{op: .Const, type: type, dst: max, imm: rest, position: branch.position})
        f.code.add(IrInst{op: .LtU, type: type, dst: bad, a: max, b: digit, position: branch.position})
        f.code.add(IrInst{op: .Branch, dst: bad, a: branch.a, b: first.b, position: branch.position})
        return true
    }

    // In x < n ? items[x] : fallback, one unsigned comparison both
    // selects the item and checks its index. Only the other path needs
    // to distinguish a negative index from a request for the fallback.
    mtd checkedChoice(f: *IrFunction, graph: *FlowGraph, end: u32, first: IrInst)->bool
    {
        let after = f.blocks[first.a]
        if first.a == first.b or after.count < 3 or after.count > 5 or graph.predecessorsOf(first.a).count != 1
        {
            return false
        }

        let at   = after.first + (f.code[after.first].op == .GlobalAddress ? 1_u32 : 0)
        let last = after.first + after.count - 1
        if at + 2 != last and (at + 3 != last or f.code[at + 1].op != .Const)
        {
            return false
        }

        let wide = .code[at]
        let test = .code[last - 1]
        let next = f.code[last]
        if wide.op != .ExtendS or
           wide.type != .I64 or
           wide.a != .code[end - 1].a or
           f.code[at].op != .ExtendS or
           test.op != .LeU or
           test.b != wide.dst or
           next.op != .Branch or
           .code[last].dst != test.dst or
           not isIndexStop(f, next.a)
        {
            return false
        }

        let limit = .constantOf(.code[end - 1].b)
        let count = .constantOf(test.a)
        if not limit.isKnown or limit.bits > 0x7FFF_FFFF or not count.isKnown or count.bits != limit.bits
        {
            return false
        }

        let compare = f.code[end - 1]
        let cold    = f.addBlock()
        let zero    = f.addValue(.I32)
        let bad     = f.addValue(.I8)
        f.code[end - 1].op = .LtU
        f.code[end].b      = cold
        f.code[at].op      = .ExtendU
        f.code[last - 1]   = {op: .Const, type: .I8, dst: next.dst, position: test.position}
        f.code[last]       = {op: .Jump, dst: NoValue, a: next.b, position: next.position}
        f.blocks[cold]     = {cast(u32, f.code.count), 3}
        f.code.add(IrInst{op: .Const, type: .I32, dst: zero, position: compare.position})
        f.code.add(IrInst{op: .LtS, type: .I32, dst: bad, a: compare.a, b: zero, position: compare.position})
        f.code.add(IrInst{op: .Branch, dst: bad, a: next.a, b: first.b, position: first.position})
        return true
    }

    // A wide sum that fits the array also fits the original index. Distinguish
    // an overflowing addition from an out-of-range index only on failure.
    mtd combineIndex(function: *IrFunction, graph: *FlowGraph, end: u32, first: IrInst)->bool
    {
        let sum   = function.code[end - 2]
        let carry = function.code[end - 1]
        let after = function.blocks[first.b]
        let start = after.first
        let last  = start + after.count - 1
        if after.count == 4 and function.code[start + 1].op != .Const
        {
            return false
        }

        let wide = function.code[start]
        let test = function.code[last - 1]
        let next = function.code[last]
        if sum.op != .Add or
           sum.type != .I32 or
           carry.a != sum.dst or
           carry.b != sum.a or
           wide.op != .ExtendU or
           wide.a != sum.dst or
           wide.type != .I64 or
           test.op != .LeU or
           test.b != wide.dst or
           next.op != .Branch or
           next.dst != test.dst or
           function.blocks[next.a].count != 1 or
           not isStop(function, next.a) or
           graph.predecessorsOf(first.b).count != 1
        {
            return false
        }

        let limit = .constantOf(.code[last - 1].a)
        if not limit.isKnown or
           limit.bits > 0x1_0000_0000 or
           .definitions!.isVariable[sum.dst] or
           .definitions!.isVariable[carry.dst] or
           .definitions!.isVariable[wide.dst]
        {
            return false
        }

        // Only the carry test and the extension may read the narrow sum.
        .countReads(function)
        if .indexReads[sum.dst] != 2 or .indexReads[carry.dst] != 1
        {
            return false
        }

        let cold  = function.addBlock()
        let left  = function.addValue(.I64)
        let right = function.addValue(.I64)
        let max   = function.addValue(.I64)
        function.code[end - 2] = {op: .ExtendU, type: .I64, dst: left, a: sum.a, position: sum.position}
        function.code[end - 1] = {op: .ExtendU, type: .I64, dst: right, a: sum.b, position: sum.position}
        function.code[end]     = {op: .Jump, dst: NoValue, a: first.b, position: first.position}
        function.code[start]   = {op: .Add, type: .I64, dst: wide.dst, a: left, b: right, position: sum.position}
        function.code[last].a  = cold
        function.blocks[cold]  = {cast(u32, function.code.count), 3}
        function.code.add(IrInst{op: .Const, type: .I64, dst: max, imm: 0xFFFF_FFFF, position: carry.position})
        function.code.add(IrInst{op: .LtU, type: .I64, dst: carry.dst, a: max, b: wide.dst, position: carry.position})
        function.code.add(IrInst{op: .Branch, dst: carry.dst, a: first.a, b: next.a, position: first.position})
        return true
    }

    // Reads `function` for [[Compiler.GuardProver.passesInLoop]].
    mtd start(function: *IrFunction, graph: *FlowGraph)
        where .definitions keeps graph
        where .function keeps function
        where .graph keeps graph
        where ends .code
        where ends .derived
        where ends .facts
        where ends .names
    {
        .written.clear()
        .matrices.clear()
        .prefixes.clear()
        .checksPrefix = false
        .slotBounds.clear()
        .writes.clear()
        .missedWrite = false
        .knowsWrites = false
        .indexReads.clear()
        .function    = function
        .graph       = graph
        .definitions = graph.describeValues(function)
        .nameValues(function)
        .findFacts(function)
    }

    // Tells whether the unsigned offset added at `at` is at most `limit` on entry to `block`.
    mtd offsetFits(at, block: u32, limit: u64)->bool
    {
        .beginProof(MaxSteps)
        let bound = .rangeOf(.code[at].b, false, false, {block}, MaxRange)
        return bound.high == 0 and bound.low <= limit
    }

    // Concentrate the span tests on loops with a relative index. This can
    // replace both the checks of the destination and the checks of the source.
    mtd hasRelativeIndex(function: *IrFunction, loop: u32)->bool
    {
        let graph = unwrap .graph
        for block in graph.order where graph.loopOf[block] == loop
        {
            let place = function.blocks[block]
            let last  = .code[place.first + place.count - 1]
            if last.op != .Branch or not isIndexStop(function, last.a)
            {
                continue
            }

            let check = .definitionOf(last.dst)
            if check and check.op == .LeU and check.type == .I64
            {
                let index = .definitionOf(check.b)
                if index and index.op == .Sub
                {
                    return true
                }
            }
        }

        return false
    }

    // Returns whether the test that ends `block` always passes in `loop`, once `needs`, which it adds to, holds before it.
    mtd passesInLoop(function: *IrFunction, block, loop: u32, movesSpans: bool)->bool
        where ends .needs
    {
        const MaxLoopSteps = 2 * MaxSteps
        let first = .needs.count
        let last  = ref .code[function.blocks[block].first + function.blocks[block].count - 1]
        .loop = loop
        defer .loop = NoValue
        .beginProof(MaxLoopSteps)
        if movesSpans and isIndexStop(function, last.a) and .spanNeed(last.dst, loop)
        {
            return true
        }

        let body = function.blocks[block]
        if movesSpans and isStop(function, last.a) and body.count >= 6 and function.blocks[last.b].count == 2 and
           (unwrap .graph).predecessorsOf(last.b).count == 1
        {
            let next = function.blocks[last.b].first + 1
            if .code[next].op == .Branch and isIndexStop(function, .code[next].a) and
               .checkedAddOrSub(function, body.first + body.count - 6) and
               .spanNeed(.code[next].dst, loop, .code[body.first + body.count - 6].dst)
            {
                return true
            }
        }

        if isStop(function, last.a) and (.canCount(last.dst, loop) or .accumulatesInLoop(last.dst, loop))
        {
            return true
        }

        if .decide(last.dst, not isStop(function, last.a), {block}, MaxDepth)
        {
            return true
        }

        .needs.resize(first)
        return false
    }

    // Returns the value of the function that holds a name.
    mtd valueOf(name: u32)->u32   => .names[name].value
    mtd typeOf(name: u32)->IrType => .names[name].type

    // Returns the constant that a name is, with the bits above its type at zero.
    #[Swag.Inline]
    mtd constantOf(name: u32)->Folded
    {
        let def = .definitionOf(name)
        return def and def.op == .Const ? Folded{true, def.imm & maskOf(def.type)} : Folded{}
    }

    // Tells whether a test of `function` can end the program.
    func hasStop(function: *IrFunction)->bool
    {
        for i in cast(u32, function.blocks.count)
        {
            let last = function.terminatorOf(i)
            if last.op == .Branch and isStop(function, last.a) != isStop(function, last.b)
            {
                return true
            }
        }

        return false
    }
}

// Returns whether `block` stops the program.
#[Swag.Inline]
func isStop(function: *IrFunction, block: u32)->bool => function.terminatorOf(block).op == .Trap

// Tells whether an index error is all that happens on this path.
func isIndexStop(function: *IrFunction, block: u32)->bool
{
    let last = function.terminatorOf(block)
    return function.blocks[block].count == 1 and last.op == .Trap and last.imm == cast(u8, IrTrap.Bounds)
}

// Like the record proofs, this only looks at reachable blocks.
private func hasIndexStop(function: *IrFunction, graph: *const FlowGraph)->bool
{
    for block in graph.order where isIndexStop(function, block)
    {
        return true
    }

    return false
}

// Tells whether `inst` depends on the sign of its first operand, which a division by a power of two looks for too.
private func readsSign(inst: *const IrInst)->bool => inst.op == .DivS or inst.op == .RemS or inst.op == .ShrS

// Tells whether `inst` makes a signed index of 64 bits.
#[Swag.Inline]
private func isIndex(function: *const IrFunction, inst: *const IrInst)->bool
{
    return inst.op == .ExtendS and inst.type == .I64 and function.values[inst.a] == .I32
}

private func readsSigns(function: *const IrFunction)->bool
{
    for ref inst in function.code where readsSign(inst) or isIndex(function, inst)
    {
        return true
    }

    return false
}

private func hasSelection(function: *const IrFunction)->bool
{
    for ref inst in function.code where inst.op == .Select and not isVector(inst.type)
    {
        return true
    }

    return false
}

// Selections.
private impl GuardProver
{
    // Makes copies of the selections on a comparison that a loop only reaches with one result. What does not change in a
    // loop is what [[Compiler.ValueNumbering]] knows.
    //
    // ```text
    // while left != 0:
    //     bit = left != 0 ? 31 - leadingZeros(left) : 0
    //     left ^= 1 << bit
    // ```
    mtd decideSelections(function: *IrFunction, graph: *FlowGraph)->bool
    {
        var hasChanged = false
        for block in graph.order
        {
            let first = function.blocks[block].first
            for at in first until first + function.blocks[block].count
                where function.code[at].op == .Select and not isVector(function.code[at].type)
            {
                let condition = cast(u32, .code[at].imm)
                let test      = .definitionOf(condition)
                if not test or not (traitsOf(test.op) & .Compares) or .names[test.a].input == NoValue
                {
                    continue
                }

                for holds in [true, false]
                {
                    .beginProof(MaxSteps)
                    if .decide(condition, holds, {block}, MaxDepth)
                    {
                        let inst = ref function.code[at]
                        deref inst = IrInst{op: .Copy, type: inst.type, dst: inst.dst, a: holds ? inst.a : inst.b, position: inst.position}
                        hasChanged = true
                        break
                    }
                }
            }
        }

        return hasChanged
    }
}

// Divisions.
private impl GuardProver
{
    // Makes unsigned the divisions of what is never negative, such as a counter, by a positive constant.
    mtd divideUnsigned(function: *IrFunction, graph: *FlowGraph)->bool
    {
        var hasChanged = false
        for block in graph.order
        {
            let first = function.blocks[block].first
            for at in first until first + function.blocks[block].count where readsSign(ref function.code[at])
            {
                let inst     = ref .code[at]
                let constant = .constantOf(inst.b)
                if not constant.isKnown and
                   inst.op != .ShrS and
                   not inst.detail and
                   (inst.type == .I32 or inst.type == .I64)
                {
                    .beginProof(MaxSteps)
                    if .prove({inst.b, NoValue, isSigned: true, isBaseSigned: true, isLeast: true, offset: Wide{1}}, {block}, MaxDepth)
                    {
                        // Only the backend reads this fact. The operands and the graph stay the same.
                        function.code[at].detail = PositiveDivisor
                    }

                    continue
                }

                let isSign = inst.op == .ShrS and constant.bits == sizeOf(inst.type) * 8 - 1
                if not constant.isKnown or
                   (inst.op == .ShrS and not isSign) or
                   constant.bits == 0 or
                   numberOf(constant.bits, inst.type, true).isNegative()
                {
                    continue
                }

                .beginProof(MaxSteps)
                if not .prove({inst.a, NoValue, isSigned: true, isBaseSigned: true, isLeast: true, offset: Wide{}}, {block}, MaxDepth)
                {
                    continue
                }

                hasChanged = true
                if isSign
                {
                    function.code[at] = IrInst{op: .Const, type: inst.type, dst: function.code[at].dst, position: inst.position}
                    continue
                }

                let most = .rangeOf(inst.a, true, false, {block}, MaxRange)
                let bits = 64 - cast(u32, Swag.leadingZeros(most.low))
                function.code[at].op     = inst.op == .DivS ? .DivU : .RemU
                function.code[at].detail = Math.max(bits, 1)
            }
        }

        return hasChanged
    }
}

// Indices.
private impl GuardProver
{
    // Keep the sign extension of a checked square so the backend can
    // use the overflow flag of a single signed 32-bit multiplication.
    func feedsCheckedSquare(f: *IrFunction, at, end: u32)->bool
    {
        if end - at != 6 or f.code[at].detail
        {
            return false
        }

        let mul = f.code[at + 1]
        if mul.op != .Mul or mul.type != .I64 or mul.a != f.code[at].dst or mul.b != mul.a
        {
            return false
        }

        let low    = f.code[at + 2]
        let back   = f.code[at + 3]
        let test   = f.code[at + 4]
        let branch = f.code[at + 5]
        return low.op == .Truncate and
               low.type == .I32 and
               low.a == mul.dst and
               back.op == .ExtendS and
               back.a == low.dst and
               test.op == .Ne and
               test.a == back.dst and
               test.b == mul.dst and
               branch.op == .Branch and
               branch.dst == test.dst and
               isStop(f, branch.a)
    }

    // Finds the extensions of 32-bit numbers that need no sign, or that can be done before a constant is added, and tells
    // whether [[computeLong]] has something to write.
    //
    // The operand of a sum is often extended for another access, and the constant goes in the address.
    mtd extendExactly(function: *IrFunction, graph: *FlowGraph)->bool
    {
        reset(ref .longs, function.values.count, Long{})
        var hasChanged = false
        for block in graph.order
        {
            let first = function.blocks[block].first
            for at in first until first + function.blocks[block].count where isIndex(function, ref function.code[at])
            {
                if feedsCheckedSquare(function, at, first + function.blocks[block].count)
                {
                    continue
                }

                .beginProof(MaxSteps)
                let inst = ref function.code[at]
                let name = .code[at].a
                let def  = .definitionOf(name)
                // A store of the sum already needs it at 32 bits. Extend that result for the index
                // instead of repeating the addition at 64 bits.
                if def and
                   def.op == .Add and
                   not .definitions!.isVariable[inst.a] and
                   not (.code[first].op == .Store and .code[first].b == name) and
                   .constantOf(def.b).isKnown and
                   .isExact(name, true, {block}, MaxDepth)
                {
                    let isSigned = not .isNeverNegative(def.a, block)
                    let long     = ref .longs[inst.a]
                    if long.value == NoValue
                    {
                        deref long = Long{function.addValue(.I64), isSigned}
                    }

                    if long.isSigned or not isSigned
                    {
                        deref inst = IrInst{op: .Copy, type: .I64, dst: inst.dst, a: long.value, position: inst.position}
                        hasChanged = true
                        continue
                    }
                }

                if inst.detail or .isNeverNegative(name, block)
                {
                    inst.op     = .ExtendU
                    inst.detail = 0
                    hasChanged  = true
                }
            }
        }

        return hasChanged
    }

    mtd isNeverNegative(name, block: u32)->bool
    {
        return .prove({name, NoValue, isSigned: true, isBaseSigned: true, isLeast: true, offset: Wide{}}, {block}, MaxDepth)
    }

    // Writes the 64-bit form of the sums after them.
    mtd computeLong(function: *IrFunction)
    {
        .newCode.clear()
        .newBlocks.clear()
        for block in function.blocks
        {
            let first = cast(u32, .newCode.count)
            for i in block.first until block.first + block.count
            {
                let inst = function.code[i]
                if writesValue(ref inst) and
                   inst.dst < .longs.count and
                   .longs[inst.dst].value != NoValue
                {
                    let long  = .longs[inst.dst]
                    let whole = function.addValue(.I64)
                    let added = function.addValue(.I64)
                    let bits  = .constantOf(.code[i].b).bits
                    .newCode.add(IrInst{op: long.isSigned ? .ExtendS : .ExtendU, type: .I64, dst: whole, a: inst.a, position: inst.position})
                    .newCode.add(IrInst{op: .Const, type: .I64, dst: added, position: inst.position, imm: cast #bit (u64, signedOf(bits, .I32))})
                    .newCode.add(inst)
                    .newCode.add(IrInst{op: .Add, type: .I64, dst: long.value, a: whole, b: added, position: inst.position})
                }
                else
                {
                    .newCode.add(inst)
                }
            }

            .newBlocks.add(IrBlock{first, cast(u32, .newCode.count) - first})
        }

        swap(ref function.code, ref .newCode)
        swap(ref function.blocks, ref .newBlocks)
    }
}

// Names.
private impl GuardProver
{
    mtd nameValues(function: *IrFunction)
    {
        let definitions = unwrap .definitions
        let count       = function.values.count
        .names.clear()
        .facts.clear()
        for i in count
        {
            let home = definitions.block[i]
            deref append(ref .names) = Name{definitions.at[i], home == NoValue ? 0_u32 : home, cast(u32, i), function.values[i]}
        }

        .code.clear()
        .code.add(rangeOf(ref function.code, 0, function.code.count))
        if definitions.hasVariables
        {
            .placeMerges(function)
            .nameVariables(function)
        }
    }

    mtd placeMerges(function: *IrFunction)
    {
        let graph      = unwrap .graph
        let isVariable = .definitions!.isVariable.storage()
        .placer.start(function.blocks.count, function.values.count)
        reset(ref .current, function.values.count, NoValue)
        for ref block, i in function.blocks
        {
            for at in block.first until block.first + block.count
            {
                let inst = ref function.code[at]
                visitReads(function, inst)
                {
                    // `current` holds the last block that writes each variable for now.
                    if isVariable[deref operand] and .current[deref operand] != i
                    {
                        .placer.addRead(deref operand, cast(u32, i))
                    }
                }

                if writesValue(inst) and isVariable[inst.dst]
                {
                    .current[inst.dst] = cast(u32, i)
                    .placer.addDefinition(inst.dst, cast(u32, i))
                }
            }
        }

        graph.findFrontiers()
        .placer.place(graph, onlyLive: true)
        reset(ref .mergeNames, .placer.merges.count, NoValue)
        .inputs.clear()
        for block in graph.order
        {
            let sources = graph.predecessorsOf(block).count
            var merge   = .placer.head[block]
            while merge != NoValue
            {
                .mergeNames[merge]       = cast(u32, .names.count)
                deref append(ref .names) = Name{NoValue, block, .placer.merges[merge].value, function.values[.placer.merges[merge].value], input: cast(u32, .inputs.count)}
                for _ in sources
                {
                    .inputs.add(NoValue)
                }

                merge = .placer.merges[merge].next
            }
        }
    }

    mtd nameVariables(function: *IrFunction)
    {
        let graph      = unwrap .graph
        let isVariable = .definitions!.isVariable.storage()
        .saved.clear()
        reset(ref .current, function.values.count, NoValue)
        for i in function.paramCount
        {
            .current[i] = i
            if isVariable[i]
            {
                .names[i] = Name{NoValue, 0, i, function.values[i]}
            }
        }

        .walk.start()
        while .walk.next(graph)
        {
            if .walk.leaves
            {
                restoreNames(ref .current, ref .saved, .walk.mark)

                continue
            }

            .walk.mark = cast(u32, .saved.count)
            let index = .walk.block
            var merge = .placer.head[index]
            while merge != NoValue
            {
                rename(ref .current, ref .saved, .placer.merges[merge].value, .mergeNames[merge])
                merge = .placer.merges[merge].next
            }

            let block = function.blocks[index]
            for at in block.first until block.first + block.count
            {
                // The arguments of the calls keep their values, which nothing looks at.
                let inst   = ref .code[at]
                let traits = traitsOf(inst)
                if not (traits & .ReadsList)
                {
                    visitReads(function, inst)
                    {
                        if isVariable[deref operand]
                        {
                            deref operand = .current[deref operand]
                        }
                    }
                }

                if traits & .Writes and inst.dst != NoValue and isVariable[inst.dst]
                {
                    let name = cast(u32, .names.count)
                    deref append(ref .names) = Name{at, index, inst.dst, function.values[inst.dst]}
                    rename(ref .current, ref .saved, inst.dst, name)
                    inst.dst = name
                }
            }

            let next = successorsOf(function.terminatorOf(index))
            if next.count > 0
            {
                .feed(index, next.first)
            }

            if next.count > 1
            {
                .feed(index, next.second)
            }
        }
    }

    // Gives the names at the end of `block` to the merges of `target`.
    mtd feed(block, target: u32)
    {
        var merge = .placer.head[target]
        if merge == NoValue
        {
            return
        }

        var place = 0_u32
        for source, i in .graph!.predecessorsOf(target) where source == block
        {
            place = cast(u32, i)
        }

        while merge != NoValue
        {
            .inputs[.names[.mergeNames[merge]].input + place] = .current[.placer.merges[merge].value]
            merge = .placer.merges[merge].next
        }
    }

    // Returns the instruction that computes a name, or null.
    #[Swag.Inline]
    mtd definitionOf(name: u32)->maybe *IrInst
    {
        let at = name == NoValue ? NoValue : .names[name].at
        return at == NoValue ? null : ref .code[at]
    }
}

// Facts.
private impl GuardProver
{
    // Lists what the branches tell about the names, each one where it holds.
    mtd findFacts(function: *IrFunction)
    {
        let graph = unwrap .graph
        .derived.clear()
        for i in cast(u32, .names.count)
        {
            let def = .definitionOf(i)
            if not def
            {
                continue
            }

            switch def.op
            {
            case .Truncate, .ShrU, .RemU:
                .addDerived(def.a, i)

            case .Load:
                let field = .recordField(def)
                if field.count
                {
                    .addDerived(field.index, i)
                }

            case .DivU:
                .addDerived(def.a, i)
                .addDerived(def.b, i)     // A product can find its limit from the divisor

            case .Add, .And, .Select where def.type != .I8:
                .addDerived(def.a, i)
                .addDerived(def.b, i)

            default:
                break
            }
        }

        for block in graph.order
        {
            let last = ref .code[function.blocks[block].first + function.blocks[block].count - 1]
            if last.op != .Branch or last.a == last.b
            {
                continue
            }

            for target, side in [last.a, last.b]
            {
                let isAlone = graph.predecessorsOf(target).count == 1
                .addCondition(last.dst, side == 0, target, isAlone ? NoValue : block, 6)
            }
        }
    }

    // For an exact unsigned product, x <= x*x and x <= x*k for k > 0.
    mtd addProductOrder(value, block, from: u32)
    {
        let product = .definitionOf(value)
        if not product or product.op != .Mul or product.a == NoValue
        {
            return
        }

        let factor = .constantOf(product.b)
        if product.a != product.b and (not factor.isKnown or factor.bits == 0)
        {
            return
        }

        if from == NoValue
        {
            .addFact(product.a, .AtMostU, value, 0, block, from)
            return
        }

        // Loop rotation can carry a value and its product through two merges.
        // On this edge the check gives their order. The other edge must
        // supply two constants in the same order.
        let paths = .graph!.predecessorsOf(block)
        if paths.count != 2 or not .definitions!.hasVariables
        {
            return
        }

        let side  = paths[0] == from ? 0_u32 : 1_u32
        var lower = NoValue
        var upper = NoValue
        var merge = .placer.head[block]
        const MaxMerges = 8
        for _ in MaxMerges
        {
            if merge == NoValue
            {
                break
            }

            let name = .mergeNames[merge]
            merge = .placer.merges[merge].next
            if .names[name].type != product.type
            {
                continue
            }

            let input = .beforeCopy(.inputs[.names[name].input + side])
            if input == product.a
            {
                lower = name
            }

            if input == value
            {
                upper = name
            }
        }

        if lower == NoValue or upper == NoValue
        {
            return
        }

        let first = .constantOf(.beforeCopy(.inputs[.names[lower].input + (1 - side)]))
        let limit = .constantOf(.beforeCopy(.inputs[.names[upper].input + (1 - side)]))
        if first.isKnown and limit.isKnown and first.bits <= limit.bits
        {
            .addFact(lower, .AtMostU, upper, 0, block, NoValue)
        }
    }

    mtd addDerived(name, from: u32)
    {
        if name != NoValue and not .constantOf(name).isKnown
        {
            deref append(ref .derived) = Derived{from, .names[name].maker}
            .names[name].maker         = cast(u32, .derived.count - 1)
        }
    }

    mtd addFact(name: u32, relation: Relation, other: u32, bits: u64, block, from: u32)
    {
        let owner = ref .names[name]
        .facts.add(Fact{relation, other, bits, block, from, owner.facts})
        owner.facts = cast(u32, .facts.count - 1)
    }

    // Adds what a condition tells when it holds, or when it does not.
    mtd addCondition(condition: u32, holds: bool, block, from, depth: u32)
    {
        let def = .definitionOf(condition)
        if not def or depth == 0 or not isInteger(def.type)
        {
            return
        }

        switch def.op
        {
        case .Copy:
            .addCondition(def.a, holds, block, from, depth - 1)

        case .And, .Or where def.type == .I8:
            if holds == (def.op == .And)
            {
                .addCondition(def.a, holds, block, from, depth - 1)
                .addCondition(def.b, holds, block, from, depth - 1)
            }
            else if def.op == .And
            {
                .checkDivision(def, block, from)
            }

        case .Select where def.type == .I8:

            // One side of a choice between truth values is often a constant: the other side then holds, and so does the choice.
            let yes = .constantOf(def.a)
            let no  = .constantOf(def.b)
            if yes.isKnown and (yes.bits != 0) != holds
            {
                .addCondition(cast(u32, def.imm), false, block, from, depth - 1)
                .addCondition(def.b, holds, block, from, depth - 1)
            }
            else if no.isKnown and (no.bits != 0) != holds
            {
                .addCondition(cast(u32, def.imm), true, block, from, depth - 1)
                .addCondition(def.a, holds, block, from, depth - 1)
            }

        case .Eq, .Ne, .LtS, .LeS, .LtU, .LeU:
            if def.a == NoValue or def.b == NoValue
            {
                return
            }

            let result = holds ? Result{} : .resultTestedBy(def)
            if result.name != NoValue
            {
                // The order of the operands follows from it.
                .addFact(result.name, result.isSigned ? .ExactS : .ExactU, NoValue, 0, block, from)
                if not result.isSigned
                {
                    .addProductOrder(result.name, block, from)
                }

                return
            }

            let relation = relationOf(def.op, holds)
            .addFact(def.a, relation, def.b, 0, block, from)
            .addFact(def.b, mirrorOf(relation), def.a, 0, block, from)
            let bits = .constantOf(def.b)
            if bits.isKnown and bits.bits == 0 and .isTruth(def.a) and def.op <= .Ne
            {
                .addCondition(def.a, holds == (def.op == .Ne), block, from, depth - 1)
            }

            .addShifted(def.a, relation, .constantOf(def.b), block, from)
            .addShifted(def.b, mirrorOf(relation), .constantOf(def.a), block, from)

        default:
            break
        }
    }

    // The usual signed division guard excludes one pair of operands.
    mtd checkDivision(test: *const IrInst, block, from: u32)
    {
        let left  = .definitionOf(test.a)
        let right = .definitionOf(test.b)
        if not left or not right or left.op != .Eq or right.op != .Eq or left.type != right.type
        {
            return
        }

        let first = .constantOf(left.b)
        let last  = .constantOf(right.b)
        if left.a == NoValue or right.a == NoValue or not first.isKnown or not last.isKnown
        {
            return
        }

        let mask    = maskOf(left.type)
        let minimum = (mask >> 1) + 1
        if first.bits == minimum and last.bits == mask
        {
            .addFact(left.a, .FitsDivision, right.a, 0, block, from)
        }
        else if last.bits == minimum and first.bits == mask
        {
            .addFact(right.a, .FitsDivision, left.a, 0, block, from)
        }
    }

    // Returns whether a name is only 0 or 1.
    mtd isTruth(name: u32)->bool
    {
        let def = .definitionOf(name)
        if not def
        {
            return false
        }

        return traitsOf(def.op) & .Compares or
               def.op == .MemEqual or
               def.type == .I8 and
               (def.op == .And or def.op == .Or) and
               .isCompared(def.a) and
               .isCompared(def.b)
    }

    mtd isCompared(name: u32)->bool
    {
        let def = .definitionOf(name)
        return def and traitsOf(def.op) & .Compares
    }

    // Returns the sum, the difference or the conversion that `def` tells to lose a part of its number.
    mtd resultTestedBy(def: *const IrInst)->Result
    {
        if def.op != .LtU and def.op != .LtS and def.op != .Ne
        {
            return {}
        }

        let left  = .definitionOf(def.a)
        let right = .definitionOf(def.b)
        switch def.op
        {
        case .LtU:
            if not left or left.op != .Add or left.a != def.b and left.b != def.b
            {
                return {}
            }

            // A constant whose highest bit is set is read as a number that the sum takes away.
            return .isTaken(left.a) or .isTaken(left.b) ? Result{} : Result{def.a, false}

        case .LtS:

            // One operand is a constant whose sign tells which side to test.
            for i in 2_u32
            {
                let sum = i == 0 ? left : right
                if not sum or sum.op != .Add
                {
                    continue
                }

                let source = i == 0 ? def.b : def.a
                let added  = sum.a == source ? .constantOf(sum.b) : sum.b == source ? .constantOf(sum.a) : Folded{}
                if added.isKnown and (signedOf(added.bits, sum.type) < 0) == (i == 1)
                {
                    return Result{i == 0 ? def.a : def.b, true}
                }
            }

            let zero = .constantOf(def.b)
            return zero.isKnown and zero.bits == 0 ? Result{.resultOf(def.a), true} : Result{}

        case .Ne:
            let product = .productTestedBy(def)
            if product.name != NoValue and
               product.positive[0] == NoValue and
               product.positive[1] == NoValue
            {
                return product
            }

            for i in 2_u32
            {
                let wide   = i == 0 ? left : right
                let whole  = i == 0 ? def.b : def.a
                let narrow = wide and (wide.op == .ExtendS or wide.op == .ExtendU) ? .definitionOf(wide.a) : null
                if wide and narrow and narrow.op == .Truncate and narrow.a == whole
                {
                    return Result{wide.a, wide.op == .ExtendS}
                }
            }

            return {}

        default:
            return {}
        }
    }

    // Returns the product of 64 bits whose high half `def` compares with what it is when nothing is lost.
    //
    // This is zero for unsigned numbers. For signed ones, it is the sign of the low half, and `b` is taken from the high half when
    // `a` is negative, then `a` when `b` is.
    mtd productTestedBy(def: *const IrInst)->Result
    {
        let zero = .constantOf(def.b)
        if zero.isKnown and zero.bits == 0
        {
            return Result{.lowOf(def.a), false}
        }

        for i in 2_u32
        {
            let sign = .definitionOf(i == 0 ? def.b : def.a)
            if not sign or sign.op != .ShrS or sign.type != .I64 or .constantOf(sign.b).bits != 63
            {
                continue
            }

            // What is taken away is above the high half.
            let whole = i == 0 ? def.a : def.b
            var top   = whole
            for _ in 2
            {
                let step = .definitionOf(top)
                if not step or step.op != .Sub
                {
                    break
                }

                top = step.a
            }

            let high = .definitionOf(top)
            let low  = .definitionOf(sign.a)
            if not high or high.op != .MulHigh or not low or not .isLowHalf(low, high)
            {
                continue
            }

            // It is gone when the optimizer knows the sign of a factor.
            let factors: [2] u32  = [high.a, high.b]
            var left:    [2] bool = [not .isKnownPositive(high.a), not .isKnownPositive(high.b)]
            var name = whole
            for
            {
                let step = .definitionOf(name)
                if not step or step.op != .Sub
                {
                    break
                }

                var isFound = false
                for side in 2_u32 where left[side] and not isFound
                {
                    if .isTakenWhen(step.b, factors[side], factors[1 - side])
                    {
                        left[side] = false
                        isFound    = true
                    }
                }

                if not isFound
                {
                    return {}
                }

                name = step.a
            }

            return Result{sign.a, true, [left[0] ? high.a : NoValue, left[1] ? high.b : NoValue]}
        }

        return {}
    }

    // Tells whether `low` is the other half of the product, which is a shift when a factor is a power of two.
    mtd isLowHalf(low, high: *const IrInst)->bool
    {
        if low.op == .Mul
        {
            return isPair(low, high.a, high.b)
        }

        let count = .constantOf(low.b)
        if low.op != .Shl or not count.isKnown or count.bits >= 63
        {
            return false
        }

        let isFirst = low.a == high.a
        let factor  = .constantOf(isFirst ? high.b : high.a)
        return (isFirst or low.a == high.b) and
               factor.isKnown and
               factor.bits == 1_u64 << cast(u32, count.bits)
    }

    mtd isKnownPositive(name: u32)->bool
    {
        let bits = .constantOf(name)
        return bits.isKnown and signedOf(bits.bits, .I64) >= 0
    }

    // Tells whether a name is `other` when `number` is negative, and zero when it is not.
    mtd isTakenWhen(name, number, other: u32)->bool
    {
        let bits = .constantOf(number)
        if bits.isKnown and signedOf(bits.bits, .I64) < 0 and name == other
        {
            return true
        }

        let both = .definitionOf(name)
        if not both or both.op != .And or both.a != other and both.b != other
        {
            return false
        }

        let sign = .definitionOf(both.a == other ? both.b : both.a)
        return sign != null and
               sign.op == .ShrS and
               sign.a == number and
               .constantOf(sign.b).isKnown and
               .constantOf(sign.b).bits == 63
    }

    // Returns the low half of the product whose high half is `name`, which comes just after it, or [[Compiler.NoValue]].
    mtd lowOf(name: u32)->u32
    {
        const MaxDistance = 4_u32
        let high = .definitionOf(name)
        if not high or high.op != .MulHigh
        {
            return NoValue
        }

        for i in 1 until MaxDistance
        {
            let next = ref .code[.names[name].at + i]
            if traitsOf(next.op) & .Ends
            {
                break
            }

            if next.op == .Mul and next.type == .I64 and isPair(next, high.a, high.b)
            {
                return next.dst
            }
        }

        return NoValue
    }

    // Tells whether adding a name takes a number away, which is how a constant whose highest bit is set is read.
    mtd isTaken(name: u32)->bool
    {
        let bits = .constantOf(name)
        return bits.isKnown and signedOf(bits.bits, .names[name].type) < 0
    }

    // Returns the sum or the difference that `name` tells to overflow when it is negative, or [[Compiler.NoValue]].
    //
    // The name is `(a ^ r) & (b ^ r)` for a sum `r`, and `(a ^ b) & (a ^ r)` for a difference.
    mtd resultOf(name: u32)->u32
    {
        let both = .definitionOf(name)
        if not both or both.op != .And
        {
            return NoValue
        }

        let first  = .definitionOf(both.a)
        let second = .definitionOf(both.b)
        if not first or not second or first.op != .Xor or second.op != .Xor
        {
            return NoValue
        }

        for result in [first.a, first.b, second.a, second.b]
        {
            let def = .definitionOf(result)
            if not def or def.op != .Add and def.op != .Sub
            {
                continue
            }

            let pairs: [2] struct {x, y: u32} = [def.op == .Add ? {def.a, result} : {def.a, def.b},
                                          def.op == .Add ? {def.b, result} : {def.a, result}]
            if isPair(first, pairs[0].x, pairs[0].y) and isPair(second, pairs[1].x, pairs[1].y) or isPair(second, pairs[0].x, pairs[0].y) and isPair(first, pairs[1].x, pairs[1].y)
            {
                return result
            }
        }

        return NoValue
    }

    // A rotated loop may carry both a checked index and its successor.
    // Match the same unit difference on every incoming edge, modulo the
    // word size. The strict unsigned test rules out wrapping on this edge.
    mtd boundSuccessor(index: u32, limit: u64, block, from: u32)
    {
        let start = .names[index]
        if .graph!.predecessorsOf(start.block).count != 2
        {
            return
        }

        var merge = .placer.head[start.block]
        for _ in 8
        {
            if merge == NoValue
            {
                return
            }

            let next = .mergeNames[merge]
            merge = .placer.merges[merge].next
            if .names[next].type != start.type or next == index
            {
                continue
            }

            let other = .names[next].input
            if .follows(.inputs[start.input], .inputs[other]) and .follows(.inputs[start.input + 1], .inputs[other + 1])
            {
                .addFact(next, .AtMostU, NoValue, limit, block, from)
                if limit <= maskOf(start.type) >> 1
                {
                    .addFact(next, .Successor, index, 0, block, from)
                }
            }
        }
    }

    mtd follows(first, second: u32)->bool
    {
        let input = .beforeCopy(first)
        let next  = .definitionOf(.beforeCopy(second))
        if input == NoValue or not next or next.op != .Add
        {
            return false
        }

        let k = .constantOf(next.b)
        if not k.isKnown
        {
            return false
        }

        if next.a == input
        {
            return k.bits == 1
        }

        let base = .definitionOf(input)
        if not base or base.op != .Add or base.a == NoValue or base.a != next.a
        {
            return false
        }

        let offset = .constantOf(base.b)
        return offset.isKnown and offset.bits + #wrap 1 == k.bits
    }

    // Reads `x - first <= last - first`, which tells both ends of `x`.
    mtd addShifted(name: u32, relation: Relation, limit: Folded, block, from: u32)
    {
        // An unsigned upper bound below the sign bit also gives a signed lower bound of zero.
        if limit.isKnown and (relation == .BelowU or relation == .AtMostU)
        {
            let most = maskOf(.names[name].type) >> 1
            if limit.bits <= most or relation == .BelowU and limit.bits == most + 1
            {
                .addFact(name, .AtLeastS, NoValue, 0, block, from)
            }
        }

        if limit.isKnown and relation == .BelowU and .names[name].input != NoValue
        {
            .boundSuccessor(name, limit.bits, block, from)
        }

        let def = .definitionOf(name)

        // A bound on a zero extension also holds for the original unsigned value.
        if limit.isKnown and
           def and
           def.op == .ExtendU and
           def.a != NoValue and
           (relation == .BelowU or relation == .AtMostU) and
           limit.bits <= maskOf(.names[def.a].type)
        {
            .addFact(def.a, relation, NoValue, limit.bits, block, from)
        }

        if not limit.isKnown or not def or def.op != .Add
        {
            return
        }

        let added = .constantOf(def.b)
        let mask  = maskOf(def.type)
        if not added.isKnown
        {
            return
        }

        // The sum is between `least` and `least + most`.
        var least, most: u64
        switch relation
        {
        case .AtMostU:
            most = limit.bits

        case .BelowU where limit.bits != 0:
            most = limit.bits - 1

        case .AtLeastU:
            least = limit.bits
            most  = mask - least

        case .AboveU where limit.bits != mask:
            least = limit.bits + 1
            most  = mask - least

        default:
            return
        }

        let first = (least - #wrap added.bits) & mask
        if first <= maskOf(def.type) - most
        {
            .addFact(def.a, .AtLeastU, NoValue, first, block, from)
            .addFact(def.a, .AtMostU, NoValue, first + most, block, from)
            return
        }

        // The range goes through zero, from a negative number.
        let below = 0 - #wrap cast #bit (u64, signedOf(first, def.type))
        if signedOf(first, def.type) < 0 and below <= most and most - below <= maskOf(def.type) >> 1
        {
            .addFact(def.a, .AtLeastS, NoValue, first, block, from)
            .addFact(def.a, .AtMostS, NoValue, most - below, block, from)
        }
    }

    // Returns whether a fact holds at a moment.
    #[Swag.Inline]
    mtd holdsAt(fact: *const Fact, moment: Moment)->bool
    {
        return fact.from == NoValue
               ? .graph!.dominates(fact.block, moment.block)
               : fact.from == moment.block and fact.block == moment.next
    }

    // Returns whether a fact of this kind is known about a name.
    mtd hasFact(name: u32, relation: Relation, moment: Moment, other: u32 = NoValue)->bool
    {
        var at = .names[name].facts
        while at != NoValue
        {
            let fact = ref .facts[at]
            if fact.relation == relation and fact.other == other and .holdsAt(fact, moment)
            {
                return true
            }

            at = fact.next
        }

        return false
    }
}

private func isPair(inst: *const IrInst, x, y: u32)->bool => inst.a == x and inst.b == y or inst.a == y and inst.b == x

// Returns what a comparison tells of its first operand.
private func relationOf(op: IrOp, holds: bool)->Relation
{
    switch op
    {
    case .Eq:  return holds ? .Equal : .Different
    case .Ne:  return holds ? .Different : .Equal
    case .LtS: return holds ? .BelowS : .AtLeastS
    case .LeS: return holds ? .AtMostS : .AboveS
    case .LtU: return holds ? .BelowU : .AtLeastU
    default:   return holds ? .AtMostU : .AboveU
    }
}

// Returns what the same comparison tells of its second operand.
private func mirrorOf(relation: Relation)->Relation
{
    switch relation
    {
    case .BelowS:   return .AboveS
    case .AtMostS:  return .AtLeastS
    case .AboveS:   return .BelowS
    case .AtLeastS: return .AtMostS
    case .BelowU:   return .AboveU
    case .AtMostU:  return .AtLeastU
    case .AboveU:   return .BelowU
    case .AtLeastU: return .AtMostU
    default:        return relation
    }
}

// Reads a relation of order as a bound: `x` is at most, or at least, `y + offset`.
private struct Bound
{
    isOrder:  bool     // The relation is one of order
    isSigned: bool
    isLeast:  bool
    offset:   s64
}

private func boundOf(relation: Relation)->Bound
{
    switch relation
    {
    case .BelowS:   return {true, true, false, -1}
    case .AtMostS:  return {true, true, false, 0}
    case .AboveS:   return {true, true, true, 1}
    case .AtLeastS: return {true, true, true, 0}
    case .BelowU:   return {true, false, false, -1}
    case .AtMostU:  return {true, false, false, 0}
    case .AboveU:   return {true, false, true, 1}
    case .AtLeastU: return {true, false, true, 0}
    default:        return {}
    }
}

// Tests.
private impl GuardProver
{
    // Returns whether `condition` is always `holds` at `moment`.
    mtd decide(condition: u32, holds: bool, moment: Moment, depth: u32)->bool
    {
        let def = .definitionOf(condition)
        if not def or depth == 0
        {
            return false
        }

        let result = holds ? Result{} : .resultTestedBy(def)
        if result.name != NoValue
        {
            let isExact = .isExact(result.name, result.isSigned, moment, depth)
            if isExact or .loop == NoValue
            {
                return isExact
            }
        }

        if .loop != NoValue and
           traitsOf(def.op) & .Compares and
           isInteger(def.type) and
           .isBefore(def.a) and
           .isBefore(def.b)
        {
            let need = Need{Question{value: def.a, base: def.b}, def.op, holds}
            return .withoutNeeds(.decide(condition, holds, moment, depth - 1)) or .addNeed(need)
        }

        switch def.op
        {
        case .Const:
            return def.imm & 0xFF == (holds ? 1_u64 : 0)

        case .Copy:
            return .decide(def.a, holds, moment, depth - 1)

        case .And, .Or where def.type == .I8:
            let first = .decide(def.a, holds, moment, depth - 1)
            if holds == (def.op == .And)
            {
                return first and .decide(def.b, holds, moment, depth - 1)
            }

            return first or .decide(def.b, holds, moment, depth - 1)

        case .Eq, .Ne where def.a != NoValue and def.b != NoValue:
            return .decideEquality(def, holds == (def.op == .Eq), moment, depth)

        case .LtS, .LeS, .LtU, .LeU:
            if not isInteger(def.type) or def.a == NoValue or def.b == NoValue
            {
                return false
            }

            let isSigned = def.op == .LtS or def.op == .LeS
            let isStrict = def.op == .LtS or def.op == .LtU
            if holds
            {
                return .isBelow(def.a, def.b, isSigned, isStrict ? -1 : 0, moment)
            }

            return .isBelow(def.b, def.a, isSigned, isStrict ? 0 : -1, moment)

        default:
            return false
        }
    }

    // Returns whether both operands of `def` are always equal, or always different.
    mtd decideEquality(def: *const IrInst, isEqual: bool, moment: Moment, depth: u32)->bool
    {
        if not isInteger(def.type)
        {
            return false
        }

        let zero = .constantOf(def.b)
        if zero.isKnown and zero.bits == 0 and .isTruth(def.a)
        {
            return .decide(def.a, not isEqual, moment, depth - 1)
        }

        if not isEqual
        {
            // Zero is the smallest number, and nothing is below it.
            return .isBelow(def.b, def.a, false, -1, moment) or
                   not (zero.isKnown and zero.bits == 0) and
                   (.isBelow(def.a, def.b, false, -1, moment) or
                    .isBelow(def.b, def.a, true, -1, moment) or
                    .isBelow(def.a, def.b, true, -1, moment))
        }

        if .undoes(def.a, def.b, moment) or .undoes(def.b, def.a, moment)
        {
            return true
        }

        let product = .productTestedBy(def)
        if product.name != NoValue
        {
            for name in product.positive where name != NoValue and not .isPositive(name, moment, MaxDepth)
            {
                return false
            }

            return .isExact(product.name, product.isSigned, moment, MaxDepth)
        }

        return .isBelow(def.a, def.b, false, 0, moment) and .isBelow(def.b, def.a, false, 0, moment)
    }

    // Returns whether `name` takes a number out of `whole` and puts it back, without a loss: `whole` converted to fewer
    // bits and back, or `other` for `whole / a`, where `whole` is `a * other`.
    mtd undoes(name, other: u32, moment: Moment)->bool
    {
        let def = .definitionOf(name)
        if not def or def.op != .ExtendS and def.op != .ExtendU and def.op != .DivS and def.op != .DivU
        {
            return false
        }

        let inner = .definitionOf(def.a)
        if not inner
        {
            return false
        }

        if def.op == .ExtendS or def.op == .ExtendU
        {
            return inner.op == .Truncate and
                   inner.a == other and
                   .isExact(def.a, def.op == .ExtendS, moment, MaxDepth)
        }

        return inner.op == .Mul and
               isPair(inner, def.b, other) and
               .isExact(def.a, def.op == .DivS, moment, MaxDepth)
    }

    // Returns whether `a` is at most `b + offset`.
    mtd isBelow(a, b: u32, isSigned: bool, offset: s64, moment: Moment)->bool
    {
        let first = Question{value: a, base: b, isSigned: isSigned, isBaseSigned: isSigned, isLeast: false, offset: Wide.of(offset)}
        if .proveFrom(first, moment)
        {
            return true
        }

        return .proveFrom(Question{value: b, base: a, isSigned: isSigned, isBaseSigned: isSigned, isLeast: true, offset: Wide.of(-offset)}, moment)
    }

    // Answers a question, then the same one with what the base is made of.
    mtd proveFrom(question: Question, moment: Moment)->bool
    {
        const MaxParts = 4

        var it = question
        for _ in MaxParts
        {
            let bits = .constantOf(it.base)
            if bits.isKnown
            {
                it.offset = it.offset.plus(numberOf(bits.bits, .names[it.base].type, it.isBaseSigned))
                it.base   = NoValue
            }

            if .prove(it, moment, MaxDepth)
            {
                return true
            }

            let def = .definitionOf(it.base)
            if not def
            {
                return false
            }

            if def.op == .Copy or def.op == .ExtendU or def.op == .ExtendS and it.isBaseSigned
            {
                it.base         = def.a
                it.isBaseSigned = def.op == .ExtendS or def.op == .Copy and it.isBaseSigned
            }
            else if def.op == .Add and
                    .constantOf(def.b).isKnown and
                    .isExact(it.base, it.isBaseSigned, moment, MaxDepth)
            {
                let added = signedOf(.constantOf(def.b).bits, def.type)
                it.offset = it.offset.plus(Wide.of(added))
                it.base   = def.a
            }
            else if def.op == .Truncate and .isExact(it.base, it.isBaseSigned, moment, MaxDepth)
            {
                it.base = def.a
            }
            else
            {
                return false
            }
        }

        return false
    }
}

// Returns the number that `bits` is, for an integer of type `type`.
#[Swag.Inline]
private func numberOf(bits: u64, type: IrType, isSigned: bool)->Wide
{
    return isSigned ? Wide.of(signedOf(bits, type)) : Wide{bits & maskOf(type), 0}
}

// Returns the largest number of a type, or the smallest one.
private func limitOf(type: IrType, isSigned, isLeast: bool)->Wide
{
    if not isSigned
    {
        return isLeast ? Wide{} : Wide{maskOf(type), 0}
    }

    let most = maskOf(type) >> 1
    return isLeast ? Wide.of(~cast #bit (s64, most)) : Wide{most, 0}
}

// Loops.
private impl GuardProver
{
    // A checked index based on a zero-based counter fits when its entire span fits.
    mtd spanNeed(condition, loop: u32, result = NoValue)->bool
    {
        let check = .definitionOf(condition)
        if not check or check.op != .LeU or check.type != .I64 or result != NoValue and check.b != result
        {
            return false
        }

        let limit  = .constantOf(check.a)
        let index  = .definitionOf(check.b)
        if not limit.isKnown or limit.bits == 0 or limit.bits > cast(u64, Swag.S64.Max) or not index
        {
            return false
        }

        let distance = index.op == .Sub ? index.b : NoValue
        let sum      = distance == NoValue ? index : .definitionOf(index.a)
        if not sum or sum.op != .Add or distance != NoValue and not .isBefore(distance)
        {
            return false
        }

        let graph  = unwrap .graph
        let header = graph.loops[loop].header
        let paths  = graph.predecessorsOf(header)
        if paths.count != 2
        {
            return false
        }

        let back  = graph.isInLoop(paths[0], loop) ? 0_u32 : 1_u32
        let latch = paths[back]
        if not graph.isInLoop(latch, loop) or graph.isInLoop(paths[1 - back], loop)
        {
            return false
        }

        let block = .function!.blocks[latch]
        let last  = .code[block.first + block.count - 1]
        if last.op != .Branch or last.a != header or graph.isInLoop(last.b, loop)
        {
            return false
        }

        let test = .definitionOf(last.dst)
        if not test or test.op != .LtS or test.type != .I64 or not .isBefore(test.b)
        {
            return false
        }

        let next = .beforeCopy(test.a)
        let step = .definitionOf(next)
        if not step or step.op != .Add or step.type != .I64
        {
            return false
        }

        let stride = .constantOf(step.b)
        let name   = .names[step.a]
        if not stride.isKnown or stride.bits != 1 or name.block != header or name.input == NoValue or
           .beforeCopy(.inputs[name.input + back]) != next
        {
            return false
        }

        let seed = .constantOf(.beforeCopy(.inputs[name.input + (1 - back)]))
        let base = sum.a == step.a ? sum.b : sum.a
        if not seed.isKnown or seed.bits != 0 or (sum.a != step.a and sum.b != step.a) or not .isBefore(base)
        {
            return false
        }

        // The shifted index is also in range if its distance is smaller
        // than the initial index. Both values are then nonnegative.
        return .addNeed(Need{question: Question{value: base, base: test.b}, span: limit.bits}) and
               (distance == NoValue or .addNeed(Need{Question{distance, base}, .LeU, true}))
    }

    // A comparison adds at most one per turn. Leave enough room in the
    // initial sum for every back edge and the last turn, which can fail.
    mtd canCount(condition, loop: u32)->bool
    {
        let test = .definitionOf(condition)
        if not test or test.op != .LtU
        {
            return false
        }

        let sum = .definitionOf(test.a)
        if not sum or sum.op != .Add or sum.a != test.b or sum.type != .I64
        {
            return false
        }

        let part = .definitionOf(sum.b)
        if not part or part.op != .ExtendU or not .isTruth(part.a)
        {
            return false
        }

        let graph  = unwrap .graph
        let header = graph.loops[loop].header
        let name   = .names[sum.a]
        let paths  = graph.predecessorsOf(header)
        if name.block != header or name.input == NoValue or paths.count != 2
        {
            return false
        }

        let back = graph.isInLoop(paths[0], loop) ? 0_u32 : 1_u32
        if not graph.isInLoop(paths[back], loop) or
           graph.isInLoop(paths[1 - back], loop) or
           .beforeCopy(.inputs[name.input + back]) != test.a
        {
            return false
        }

        let seed = .inputs[name.input + (1 - back)]
        if not .isBefore(seed)
        {
            return false
        }

        var divisor = NoValue
        let count   = .backEdges(header, paths[back], back, ref divisor)
        return count != Swag.U64.Max and .addNeed(Need{Question{seed, NoValue, false, false, false, {Swag.U64.Max - count - 1, 0}}})
    }

    // A loop may advance a bounded radix accumulation. Protect both the sum and
    // the product with the same bound on the number of characters it can visit.
    mtd accumulatesInLoop(condition, loop: u32)->bool
    {
        let check = .definitionOf(condition)
        if not check
        {
            return false
        }

        let result = .resultTestedBy(check)
        let value  = .definitionOf(result.name)
        if not result.isSigned or not value or value.type != .I64 or value.op != .Add and value.op != .Mul
        {
            return false
        }

        let graph  = unwrap .graph
        let header = graph.loops[loop].header
        let paths  = graph.predecessorsOf(header)
        if paths.count != 2
        {
            return false
        }

        let back = graph.isInLoop(paths[0], loop) ? 0_u32 : 1_u32
        if not graph.isInLoop(paths[back], loop) or graph.isInLoop(paths[1 - back], loop)
        {
            return false
        }

        // The back edge can carry either the sum or the product for the next turn.
        var sum = value
        if value.op == .Mul
        {
            let input = .radixInput(value).value
            if input == NoValue
            {
                return false
            }

            let carry = .names[input]
            let from  = carry.block == header and carry.input != NoValue ? .beforeCopy(.inputs[carry.input + back]) : input
            sum = .definitionOf(from)
        }

        if not sum or sum.op != .Add or sum.type != .I64
        {
            return false
        }

        for partial in [sum.a, sum.b]
        {
            let first   = .radixInput(.definitionOf(partial))
            let hasMul  = first.value != NoValue
            let carry   = hasMul ? first.value : partial
            let phi     = .names[carry]
            if phi.block != header or phi.input == NoValue
            {
                continue
            }

            let seed = .constantOf(.beforeCopy(.inputs[phi.input + (1 - back)]))
            let next = .beforeCopy(.inputs[phi.input + back])
            if not seed.isKnown or seed.bits != 0
            {
                continue
            }

            let last = hasMul ? first : .radixInput(.definitionOf(next))
            if (hasMul ? next != sum.dst : last.value != sum.dst) or
               (value.op == .Mul and result.name != (hasMul ? partial : next))
            {
                continue
            }

            let term   = partial == sum.a ? sum.b : sum.a
            let low    = .rangeOf(term, true, true, {header}, MaxRange)
            let high   = .rangeOf(term, true, false, {header}, MaxRange)
            let largest = high.isBelow(low.negated()) ? low.negated() : high
            let limit  = .unitStepLimit(loop, header, paths[back], back)
            if limit == NoValue or largest.high != 0 or largest.low > cast(u64, Swag.S64.Max)
            {
                continue
            }

            let turns = accumulationTurns(last.radix, largest.low)
            if turns != 0
            {
                return .addNeed(Need{Question{limit, NoValue, false, false, false, {turns, 0}}})
            }
        }

        return false
    }

    // Give the variable of a signed product and its constant positive factor.
    mtd radixInput(inst: maybe *const IrInst)->struct {value: u32, radix: u64}
    {
        if not inst or inst.op != .Mul or inst.type != .I64
        {
            return {NoValue, 0}
        }

        let b = .constantOf(inst.b)
        let k = b.isKnown ? b : .constantOf(inst.a)
        if not k.isKnown or k.bits < 2 or k.bits > cast(u64, Swag.S64.Max)
        {
            return {NoValue, 0}
        }

        return {b.isKnown ? inst.a : inst.b, k.bits}
    }

    // Find the exclusive bound of an increasing unsigned index. A check at
    // the latch can be reached after the index has already been tested.
    mtd unitStepLimit(loop, header, latch, back: u32)->u32
    {
        let graph = unwrap .graph
        let f     = unwrap .function
        var block = latch
        var enter = header
        var last  = f.terminatorOf(block)
        if last.op != .Branch or graph.isInLoop(last.b, loop)
        {
            let paths = graph.predecessorsOf(latch)
            if paths.count != 1 or not graph.isInLoop(paths[0], loop)
            {
                return NoValue
            }

            block = paths[0]
            enter = latch
            last  = f.terminatorOf(block)
        }

        if last.op != .Branch or last.a != enter or graph.isInLoop(last.b, loop)
        {
            return NoValue
        }

        let place = f.blocks[block]
        let test  = .definitionOf(.code[place.first + place.count - 1].dst)
        if not test or test.op != .LtU or not .isBefore(test.b)
        {
            return NoValue
        }

        let next = .beforeCopy(test.a)
        let step = .definitionOf(next)
        if not step or step.op != .Add
        {
            return NoValue
        }

        let stride = .constantOf(step.b)
        if not stride.isKnown or stride.bits != 1
        {
            return NoValue
        }

        let phi = .names[step.a]
        if phi.block != header or phi.input == NoValue or .beforeCopy(.inputs[phi.input + back]) != next
        {
            return NoValue
        }

        // Only the first increment can start at a value that the test has not seen.
        let seed = .inputs[phi.input + (1 - back)]
        let from = graph.predecessorsOf(header)[1 - back]
        let most = .rangeOf(seed, false, false, {from, header}, MaxRange)
        return most.high == 0 and most.low < maskOf(step.type) ? test.b : NoValue
    }

    // Bound the magnitude after each addition and multiplication. A larger
    // radix reaches the limit sooner, as does a larger term.
    func accumulationTurns(radix, term: u64)->u64
    {
        const MaxAccumulationTurns = 63_u64
        let most = cast(u64, Swag.S64.Max) / radix
        var size, turns: u64
        while turns < MaxAccumulationTurns and term <= most and size <= most - term
        {
            size = (size + term) * radix
            turns += 1
        }

        return turns
    }

    // Answers a question with what is known only.
    #[Swag.Macro]
    mtd withoutNeeds(answer: #code->bool)->bool
    {
        let loop = .loop
        .loop = NoValue
        let result = #inject(answer)
        .loop = loop
        return result
    }

    // Lists something that the loop needs, unless it cannot be true.
    mtd addNeed(need: Need)->bool
    {
        const MaxOffset = 0x7FFF_FFFF_s64

        let question = ref need.question
        if need.op == .Const and question.base == NoValue
        {
            let type = .names[question.value].type
            if question.offset.isBelow(limitOf(type, question.isSigned, true)) or
               limitOf(type, question.isSigned, false).isBelow(question.offset)
            {
                return false
            }
        }
        else if Wide.of(MaxOffset).isBelow(question.offset) or question.offset.isBelow(Wide.of(-MaxOffset))
        {
            return false
        }

        for ref it in .needs
        {
            let other = ref it.question
            if it.op == need.op and
               it.holds == need.holds and
               it.span == need.span and
               other.value == question.value and
               other.base == question.base and
               other.isSigned == question.isSigned and
               other.isBaseSigned == question.isBaseSigned and
               other.isLeast == question.isLeast and
               isSame(other.offset, question.offset)
            {
                return true
            }
        }

        .needs.add(need)
        return true
    }

    // Returns whether a name has its value when the loop starts, and is still in the value that it was written to.
    mtd isBefore(name: u32)->bool
    {
        if name == NoValue
        {
            return false
        }

        if .constantOf(name).isKnown
        {
            return true
        }

        let graph = unwrap .graph
        if graph.isInLoop(.names[name].block, .loop)
        {
            return false
        }

        let value = .names[name].value
        if not .definitions!.isVariable[value]
        {
            return true
        }

        // Looks for the last name of the variable before the loop.
        let blocks = ref .function!.blocks
        var block  = graph.dominator[graph.loops[.loop].header]
        for
        {
            for i in blocks[block].count
            {
                let inst = ref .code[blocks[block].first + blocks[block].count - 1 - i]
                if writesValue(inst) and .names[inst.dst].value == value
                {
                    return inst.dst == name
                }
            }

            var merge = .placer.head[block]
            while merge != NoValue
            {
                if .placer.merges[merge].value == value
                {
                    return .mergeNames[merge] == name
                }

                merge = .placer.merges[merge].next
            }

            if block == 0
            {
                return name == value
            }

            block = graph.dominator[block]
        }
    }
}

// Proofs.
private impl GuardProver
{
    // Returns whether the answer to `question` is yes each time that the program is at `moment`.
    mtd prove(question: Question, moment: Moment, depth: u32)->bool
    {
        if .loop == NoValue
        {
            return .proveValue(question, moment, depth)
        }

        // A question about a constant becomes one about the base.
        let def      = .definitionOf(question.value)
        let isTurned = def != null and (def.op == .Copy or def.op == .Const and question.base != NoValue)
        if depth != 0 and
           not isTurned and
           .isBefore(question.value) and
           (question.base == NoValue or .isBefore(question.base))
        {
            return .withoutNeeds(.proveValue(question, moment, depth)) or .addNeed(Need{question})
        }

        let first = .needs.count
        if .proveValue(question, moment, depth)
        {
            return true
        }

        .needs.resize(first)
        return false
    }

    mtd proveValue(question: Question, moment: Moment, depth: u32)->bool
    {
        if .steps == 0 or depth == 0 or question.value == NoValue
        {
            return false
        }

        .steps -= 1
        let value = question.value
        if value == question.base
        {
            return .isSelf(question, moment, depth)
        }

        let type = .names[value].type
        if not isInteger(type)
        {
            return false
        }

        let bits = .constantOf(value)
        if bits.isKnown
        {
            let number = numberOf(bits.bits, type, question.isSigned)
            if question.base == NoValue
            {
                return question.isLeast ? question.offset.isAtMost(number) : number.isAtMost(question.offset)
            }

            // `number <= base + offset` is a question about the base.
            let other = Question{question.base, NoValue, question.isBaseSigned, false, not question.isLeast, number.minus(question.offset)}
            return .prove(other, moment, depth - 1)
        }

        if question.base == NoValue
        {
            var limit = limitOf(type, question.isSigned, question.isLeast)
            if .isTruth(value)
            {
                limit = question.isLeast ? Wide{} : Wide{1, 0}
            }

            if question.isLeast ? question.offset.isAtMost(limit) : limit.isAtMost(question.offset)
            {
                return true
            }
        }

        return .proveByFacts(question, moment, depth) or .proveByDefinition(question, moment, depth)
    }

    // Answers a question about a value and itself.
    mtd isSelf(question: Question, moment: Moment, depth: u32)->bool
    {
        let isRight = question.isLeast ? question.offset.isAtMost({}) : Wide{}.isAtMost(question.offset)
        if not isRight or question.isSigned == question.isBaseSigned
        {
            return isRight
        }

        // Read as unsigned, a number is never smaller than read as signed.
        return question.isLeast != question.isSigned or .isPositive(question.value, moment, depth)
    }

    // Returns whether a value is the same number read as signed and as unsigned.
    mtd isPositive(value: u32, moment: Moment, depth: u32)->bool
    {
        if .findsSign or value == NoValue
        {
            return false
        }

        .findsSign = true
        defer .findsSign = false
        let least = Question{value, NoValue, true, false, true, {}}
        return .prove(least, moment, depth - 1) or
               .prove(Question{value, NoValue, false, false, false, limitOf(.names[value].type, true, false)}, moment, depth - 1)
    }

    mtd proveByFacts(question: Question, moment: Moment, depth: u32)->bool
    {
        var at = .names[question.value].facts
        while at != NoValue
        {
            let fact = ref .facts[at]
            let next = fact.next
            if .holdsAt(fact, moment) and .proveByFact(question, fact.relation, fact.other, fact.bits, moment, depth)
            {
                return true
            }

            at = next
        }

        for i in .firstNow until cast(u32, .assumed.count)
        {
            let it  = .assumed[i]
            let def = .definitionOf(it.condition)
            if not def or def.op < .Eq or def.op > .LeU or not isInteger(def.type)
            {
                continue
            }

            let relation = relationOf(def.op, it.isTrue)
            if def.a == question.value and .proveByFact(question, relation, def.b, 0, moment, depth) or def.b == question.value and .proveByFact(question, mirrorOf(relation), def.a, 0, moment, depth)
            {
                return true
            }
        }

        return .proveByDerived(question, moment, depth)
    }

    // Goes on with what is known of the values made of this one: a test of `i + 1` or of `i / 2` tells about `i`.
    mtd proveByDerived(question: Question, moment: Moment, depth: u32)->bool
    {
        if .isDerived or .names[question.value].maker == NoValue
        {
            return false
        }

        .isDerived = true
        defer .isDerived = false
        var at = .names[question.value].maker
        while at != NoValue
        {
            let name = .derived[at].name
            at = .derived[at].next
            if .names[name].facts == NoValue or not .graph!.dominates(.names[name].block, moment.block)
            {
                continue
            }

            let def = unwrap .definitionOf(name)
            if def.op == .Load
            {
                if .recordSelectsIndex(name, def, question, moment)
                {
                    return true
                }

                continue
            }

            if def.op == .DivU and def.a != question.value
            {
                continue
            }

            var next = question
            next.value = name
            if def.op == .Add
            {
                let bits   = .constantOf(def.b)
                let isMore = not question.isSigned and not question.isLeast     // The sum is at least each operand
                if not bits.isKnown and not isMore or not .isExact(name, question.isSigned, moment, depth - 1)
                {
                    continue
                }

                next.offset = question.offset.plus(bits.isKnown ? Wide.of(signedOf(bits.bits, def.type)) : Wide{})
            }
            else if not .prove(Question{value: name, base: question.value, isSigned: question.isSigned, isBaseSigned: question.isSigned, isLeast: not question.isLeast, offset: {}}, moment, depth - 1)
            {
                // The value has to be on the side of the limit that the other one does not pass.
                continue
            }

            var fact = .names[name].facts
            while fact != NoValue
            {
                let it = .facts[fact]
                if it.other != question.value and
                   .holdsAt(ref it, moment) and
                   .proveByFact(next, it.relation, it.other, it.bits, moment, depth - 1)
                {
                    return true
                }

                fact = it.next
            }
        }

        return false
    }

    // Goes on with `other` when the relation of the value with it leads to the answer.
    mtd proveByFact(question: Question, relation: Relation, other: u32, bits: u64, moment: Moment, depth: u32)->bool
    {
        let type  = .names[question.value].type
        let bound = boundOf(relation)
        if bound.isOrder
        {
            if bound.isLeast != question.isLeast
            {
                return false
            }

            // Read as unsigned, a number is never smaller than read as signed.
            if bound.isSigned != question.isSigned and
               question.isLeast == question.isSigned and
               not .isPositive(question.value, moment, depth)
            {
                return false
            }

            return .proveNumber(question, other, bits, type, bound.isSigned, bound.offset, moment, depth)
        }

        if relation == .Successor
        {
            return .proveNumber(question, other, bits, type, question.isSigned, 1, moment, depth)
        }

        if relation == .Equal
        {
            return .proveNumber(question, other, bits, type, question.isSigned, 0, moment, depth)
        }

        if relation != .Different
        {
            return false
        }

        // What is at most `limit + 1` and is not `limit + 1` is at most `limit`.
        var next = question
        next.offset = question.offset.plus(Wide.of(question.isLeast ? -1 : 1))
        if other == question.base and other != NoValue
        {
            return question.isSigned == question.isBaseSigned and
                   next.offset.isZero() and
                   .prove(next, moment, depth - 1)
        }

        let known = other == NoValue ? Folded{true, bits} : .constantOf(other)
        if question.base != NoValue or not known.isKnown
        {
            return false
        }

        let gap = numberOf(known.bits, type, question.isSigned).minus(next.offset)
        return gap.isZero() and .prove(next, moment, depth - 1)
    }

    // Asks the question about `other + offset` in place of the value.
    mtd proveNumber(question: Question, other: u32, bits: u64, type: IrType, isSigned: bool, offset: s64, moment: Moment, depth: u32)->bool
    {
        if other != NoValue
        {
            var next = question
            next.value    = other
            next.isSigned = isSigned
            next.offset   = question.offset.minus(Wide.of(offset))
            return .prove(next, moment, depth - 1)
        }

        let number = numberOf(bits, type, isSigned).plus(Wide.of(offset))
        if question.base == NoValue
        {
            return question.isLeast ? question.offset.isAtMost(number) : number.isAtMost(question.offset)
        }

        return .prove(Question{question.base, NoValue, question.isBaseSigned, false, not question.isLeast, number.minus(question.offset)},
                      moment,
                      depth - 1)
    }

    // Asks the question about an operand, `change` further.
    mtd proveOperand(question: Question, value: u32, isSigned: bool, change: Wide, moment: Moment, depth: u32)->bool
    {
        var next = question
        next.value    = value
        next.isSigned = isSigned
        next.offset   = question.offset.plus(change)
        return .prove(next, moment, depth - 1)
    }

    mtd proveByDefinition(question: Question, moment: Moment, depth: u32)->bool
    {
        let value = question.value
        let def   = .definitionOf(value)
        if not def
        {
            if .names[value].input == NoValue
            {
                return false
            }

            if .proveMerge(question, depth)
            {
                return true
            }

            if question.base != NoValue or .assumed.count != 0
            {
                return false
            }

            let end = .sumBound(value, question.isSigned, question.isLeast, at: moment.next == NoValue ? moment.block : NoValue)
            return question.isLeast ? question.offset.isAtMost(end) : end.isAtMost(question.offset)
        }

        let isSigned = question.isSigned
        let isLeast  = question.isLeast
        switch def.op
        {
        case .Copy:
            return .proveOperand(question, def.a, isSigned, {}, moment, depth)

        case .ExtendU:
            return .proveOperand(question, def.a, false, {}, moment, depth)

        case .ExtendS:

            // Read as unsigned, a number is never smaller than read as signed.
            return (isSigned or isLeast or .isPositive(def.a, moment, depth)) and
                   .proveOperand(question, def.a, true, {}, moment, depth)

        case .Truncate:
            if not isLeast and .proveOperand(question, def.a, false, {}, moment, depth)
            {
                return true
            }

            return .isExact(value, isSigned, moment, depth - 1) and .proveOperand(question, def.a, isSigned, {}, moment, depth)

        case .Add:
            return .proveSum(question, def, moment, depth)

        case .Sub:

            // A positive slice length follows from the strict order of its two ends.
            if isLeast and
               not isSigned and
               question.base == NoValue and
               question.offset.isAtMost(Wide{1, 0}) and
               .prove(Question{def.b, def.a, false, false, false, Wide.of(-1)}, moment, depth - 1)
            {
                return true
            }

            if not .isExact(value, isSigned, moment, depth - 1)
            {
                return false
            }

            // An exact ordered difference is nonnegative. Subtracting a nonnegative
            // lower bound can only reduce the upper bound.
            if isSigned and .isBelow(def.b, def.a, true, 0, moment)
            {
                if isLeast and question.base == NoValue and question.offset.isAtMost(Wide{})
                {
                    return true
                }

                if not isLeast and
                   .prove(Question{def.b, NoValue, true, false, true, {}}, moment, depth - 1) and
                   .proveOperand(question, def.a, true, {}, moment, depth)
                {
                    return true
                }
            }

            let taken = .rangeOf(def.b, isSigned, not isLeast, moment, MaxRange)
            return .proveOperand(question, def.a, isSigned, taken, moment, depth) or .proveByRange(question, moment)

        case .And:
            if isLeast
            {
                return isSigned and
                       question.base == NoValue and
                       not Wide{}.isBelow(question.offset) and
                       (.isPositive(def.a, moment, depth) or .isPositive(def.b, moment, depth))
            }

            return .proveOperand(question, def.b, false, {}, moment, depth) or .proveOperand(question, def.a, false, {}, moment, depth)

        case .ShrU, .DivU:
            return .proveQuotient(question, def, moment, depth) or
                   .proveMiddle(question, def, moment, depth) or
                   .proveByRange(question, moment)

        case .RemU:
            if isLeast
            {
                return isSigned and .proveByRange(question, moment)
            }

            return .proveOperand(question, def.b, false, {1, 0}, moment, depth) or .proveOperand(question, def.a, false, {}, moment, depth)

        case .ShrS, .DivS, .RemS:

            // None of them goes further from zero.
            let isBeforeSign = isLeast ? not Wide{}.isBelow(question.offset) : not question.offset.isBelow({})
            return isSigned and
                   question.base == NoValue and
                   isBeforeSign and
                   (def.op != .DivS or .isPositive(def.b, moment, depth)) and
                   .proveOperand(question, def.a, true, {}, moment, depth) or
                   .proveByRange(question, moment)

        case .Select:
            let first = .assumed.count
            .assumed.add(Assumption{cast(u32, def.imm), true})
            var isProven = .proveOperand(question, def.a, isSigned, {}, moment, depth)
            .assumed.resize(first)
            if isProven
            {
                .assumed.add(Assumption{cast(u32, def.imm), false})
                isProven = .proveOperand(question, def.b, isSigned, {}, moment, depth)
                .assumed.resize(first)
            }

            return isProven

        case .Mul where not isSigned and not isLeast and not question.isBaseSigned:
            if question.base == NoValue
            {
                return .boundedQuotientProduct(question, def, moment, depth) or .proveByRange(question, moment)
            }

            return .proveGroup(question, def, moment, depth) or
                   .orderedProducts(question, def, moment, depth) or
                   .productFits(def, question.base, question.offset, moment, depth) or
                   .boundedQuotientProduct(question, def, moment, depth)

        case .Shl:
            return .proveGroup(question, def, moment, depth) or .proveByRange(question, moment)

        case .Load:
            if question.base != NoValue
            {
                return false
            }

            let limit = .tableBound(def, isSigned, isLeast, moment, MaxRange)
            return isLeast ? question.offset.isAtMost(limit) : limit.isAtMost(question.offset)

        case .Or where isLeast:
            // Setting bits cannot lower an integer unless it changes its sign.
            return (not isSigned or .isPositive(def.a, moment, depth)) and
                   .proveOperand(question, def.b, isSigned, {}, moment, depth) or
                   (not isSigned or .isPositive(def.b, moment, depth)) and
                   .proveOperand(question, def.a, isSigned, {}, moment, depth) or
                   .proveByRange(question, moment)

        case .Or, .Xor:
            let mask = question.offset.low
            return not isLeast and
                   question.base == NoValue and
                   question.offset.high == 0 and
                   (mask & (mask + #wrap 1)) == 0 and
                   .proveField(question, def.a, moment, depth) and
                   .proveField(question, def.b, moment, depth) or
                   .proveByRange(question, moment)

        case .Neg, .Mul, .CountOnes, .LeadingZeros, .TrailingZeros:
            return .proveByRange(question, moment)

        default:
            return false
        }
    }

    // Neither OR nor XOR can set a bit outside a mask of low bits if
    // both fields fit. A shifted field has that many fewer bits available.
    mtd proveField(question: Question, value: u32, moment: Moment, depth: u32)->bool
    {
        let def = .definitionOf(value)
        if def and def.op == .Shl
        {
            let shift = .constantOf(def.b)
            if shift.isKnown and shift.bits < sizeOf(def.type) * 8
            {
                let end = Wide{question.offset.low >> cast(u32, shift.bits), 0}
                return .prove(Question{def.a, NoValue, false, false, false, end}, moment, depth - 1)
            }
        }

        return .proveOperand(question, value, false, {}, moment, depth)
    }

    // Multiplication by a common unsigned factor preserves order if the larger product fits.
    mtd orderedProducts(question: Question, def: *const IrInst, moment: Moment, depth: u32)->bool
    {
        let other = .definitionOf(question.base)
        if not other or
           other.op != .Mul or
           other.type != def.type or
           question.offset.isBelow(Wide.of(-1))
        {
            return false
        }

        for side in 2
        {
            let factor = side == 0 ? def.b : def.a
            if factor == NoValue or factor != other.a and factor != other.b
            {
                continue
            }

            let first  = side == 0 ? def.a : def.b
            let last   = factor == other.a ? other.b : other.a
            let strict = question.offset.isNegative()
            if first == NoValue or last == NoValue
            {
                return false
            }

            if strict and not .prove(Question{factor, NoValue, false, false, true, Wide{1, 0}}, moment, depth - 1)
            {
                return false
            }

            return .isExact(question.base, false, moment, depth - 1) and
                   .prove(Question{last, first, false, false, true, strict ? Wide{1, 0} : Wide{}}, moment, depth - 1)
        }

        return false
    }

    // A quotient bounds the product by its dividend, even when the divisor is a parameter.
    // With no requested dividend, any such bound proves the product cannot overflow.
    mtd productFits(def: *const IrInst, base: u32, offset: Wide, moment: Moment, depth: u32)->bool
    {
        if offset.isBelow(Wide.of(-1)) or def.a == NoValue or def.b == NoValue
        {
            return false
        }

        for side in 2
        {
            let width = side == 0 ? def.b : def.a
            let index = side == 0 ? def.a : def.b
            var at    = .names[width].maker
            while at != NoValue and .steps != 0
            {
                .steps -= 1
                let name = .derived[at].name
                at = .derived[at].next
                let limit = unwrap .definitionOf(name)
                if limit.op != .DivU or
                   limit.b != width or
                   (base != NoValue and limit.a != base) or
                   not .graph!.dominates(.names[name].block, moment.block)
                {
                    continue
                }

                let change = offset.isNegative() ? Wide.of(-1) : Wide{}
                if offset.isNegative() and not .prove(Question{width, NoValue, false, false, true, Wide{1, 0}}, moment, depth - 1)
                {
                    continue
                }

                if .prove(Question{index, name, false, false, false, change}, moment, depth - 1)
                {
                    return true
                }
            }
        }

        return false
    }

    // For 0 <= i < width and n > 0, i * floor(n / width) < n. If the
    // quotient is zero, the product is zero and still below n.
    mtd boundedQuotientProduct(question: Question, def: *const IrInst, moment: Moment, depth: u32)->bool
    {
        for part in [def.a, def.b]
        {
            let quotient = .definitionOf(part)
            if not quotient or quotient.op != .DivU and quotient.op != .DivS
            {
                continue
            }

            let index    = part == def.a ? def.b : def.a
            let isSigned = quotient.op == .DivS
            let positive = Question{quotient.a, NoValue, isSigned, false, true, {1, 0}}
            let dividend = Question{quotient.a, question.base, isSigned, false, false, question.offset.plus(Wide.of(1))}
            let before   = Question{value: index, base: quotient.b, isSigned: isSigned, isBaseSigned: isSigned, offset: Wide.of(-1)}
            if .prove(positive, moment, depth - 1) and
               .prove(dividend, moment, depth - 1) and
               (not isSigned or .isPositive(index, moment, depth)) and
               .prove(before, moment, depth - 1)
            {
                return true
            }
        }

        return false
    }

    // If i < n / width, the whole group fits: i * width <= n - width, without wrapping.
    mtd proveGroup(question: Question, def: *const IrInst, moment: Moment, depth: u32)->bool
    {
        if question.isLeast or question.isSigned or question.isBaseSigned or question.base == NoValue
        {
            return false
        }

        let width = .groupWidth(def)
        if width == 0 or question.offset.isBelow(Wide{width, 0}.negated())
        {
            return false
        }

        var at = .names[question.base].maker
        while at != NoValue and .steps != 0
        {
            .steps -= 1
            let name = .derived[at].name
            at = .derived[at].next
            let limit = unwrap .definitionOf(name)
            if (limit.op == .DivU or limit.op == .ShrU) and
               limit.a == question.base and
               .groupWidth(limit) == width and
               .graph!.dominates(.names[name].block, moment.block) and
               .prove(Question{def.a, name, false, false, false, Wide.of(-1)}, moment, depth - 1)
            {
                return true
            }
        }

        return false
    }

    mtd groupWidth(def: *const IrInst)->u64
    {
        let bits = .constantOf(def.b)
        if not bits.isKnown
        {
            return 0
        }

        if def.op == .Shl or def.op == .ShrU
        {
            return bits.bits < sizeOf(def.type) * 8 ? 1_u64 << cast(u32, bits.bits) : 0
        }

        return bits.bits
    }

    // For d > 1, an unsigned quotient is nonnegative even read as signed. The last
    // dividend that gives q is q * d + d - 1, the first is q * d.
    mtd proveQuotient(question: Question, def: *const IrInst, moment: Moment, depth: u32)->bool
    {
        let width = .groupWidth(def)
        if width <= 1 or question.base != NoValue or question.offset.high != 0
        {
            return not question.isLeast and .proveOperand(question, def.a, false, {}, moment, depth)
        }

        let product = Math.mulU64(question.offset.low, width)
        if product.hi != 0
        {
            return not question.isLeast
        }

        let limit = (Wide{product.lo, 0}).plus({question.isLeast ? 0 : width - 1, 0})
        return .prove(Question{def.a, NoValue, false, false, question.isLeast, limit}, moment, depth - 1)
    }

    // Proves that the middle of two numbers is at most a limit: one of them can go one further.
    mtd proveMiddle(question: Question, def: *const IrInst, moment: Moment, depth: u32)->bool
    {
        let sum  = .definitionOf(def.a)
        let half = .constantOf(def.b)
        if question.isLeast or
           not half.isKnown or
           half.bits != (def.op == .ShrU ? 1_u64 : 2) or
           not sum or
           sum.op != .Add or
           not .isExact(def.a, false, moment, depth - 1)
        {
            return false
        }

        return .proveOperand(question, sum.a, false, Wide{1, 0}, moment, depth) and
               .proveOperand(question, sum.b, false, {}, moment, depth) or
               .proveOperand(question, sum.b, false, Wide{1, 0}, moment, depth) and
               .proveOperand(question, sum.a, false, {}, moment, depth)
    }

    // Compares the range of the value with a constant.
    mtd proveByRange(question: Question, moment: Moment)->bool
    {
        if question.base != NoValue
        {
            return false
        }

        let limit = .rangeOf(question.value, question.isSigned, question.isLeast, moment, MaxRange)
        return question.isLeast ? question.offset.isAtMost(limit) : limit.isAtMost(question.offset)
    }

    // Strip an extension only if it preserves the unsigned value of its input.
    mtd unextended(value: u32, moment: Moment, depth: u32)->u32
    {
        let def = .definitionOf(value)
        if def and (def.op == .ExtendU or def.op == .ExtendS and not .rangeOf(def.a, true, true, moment, depth).isNegative())
        {
            return def.a
        }

        return value
    }

    mtd productOf(value: u32)->maybe *IrInst
    {
        let def     = .definitionOf(value)
        let product = def and def.op == .Truncate ? .definitionOf(def.a) : def
        return product and product.op == .Mul ? product : null
    }

    // x * w + y * (k - w) <= max(x, y) * k for 0 <= w <= k. Dividing by k
    // with x = k gives w + y * (k - w) / k <= max(k, y). An unsigned truncation
    // before the sum or division can only decrease a product.
    mtd weightedBound(sum: *const IrInst, moment: Moment, depth: u32)->Wide
    {
        for reverse in [false, true]
        {
            let first = reverse ? sum.b : sum.a
            let last  = reverse ? sum.a : sum.b
            let term  = .definitionOf(last)
            if not term
            {
                continue
            }

            let divides = term.op == .DivU
            let right   = .productOf(divides ? term.a : last)
            if not right
            {
                continue
            }

            for other in [right.a, right.b]
            {
                let difference = .definitionOf(.unextended(other, moment, depth))
                if not difference or difference.op != .Sub
                {
                    continue
                }

                let total  = .constantOf(difference.a)
                let weight = .unextended(difference.b, moment, depth)
                if not total.isKnown
                {
                    continue
                }

                var upper = Wide{total.bits, 0}
                if divides
                {
                    let divisor = .constantOf(term.b)
                    if .unextended(first, moment, depth) != weight or
                       not divisor.isKnown or
                       divisor.bits == 0 or
                       divisor.bits != total.bits
                    {
                        continue
                    }
                }
                else
                {
                    let left = .productOf(first)
                    if not left
                    {
                        continue
                    }

                    let onLeft = .unextended(left.a, moment, depth) == weight
                    if not onLeft and .unextended(left.b, moment, depth) != weight
                    {
                        continue
                    }

                    let x = onLeft ? left.b : left.a
                    upper = .rangeOf(x, false, false, moment, depth)
                }

                if (Wide{total.bits, 0}).isBelow(.rangeOf(weight, false, false, moment, depth))
                {
                    continue
                }

                let y = other == right.a ? right.b : right.a
                upper = nearest(upper, .rangeOf(y, false, false, moment, depth), true)
                let product = Math.mulU64(upper.low, divides ? 1 : total.bits)
                if upper.high == 0 and product.hi == 0
                {
                    return {product.lo, 0}
                }
            }
        }

        return {0, 1}
    }

    // A row starts at a multiple of 2*w. When w starts at a power of two and doubles up to
    // the same power-of-two limit n, 2*w divides n. Even the second run of w elements fits.
    mtd withinRows(question: Question, def: *const IrInst, moment: Moment, depth: u32)->bool
    {
        if def.type != .I64 or
           question.isLeast or
           question.base != NoValue or
           question.offset.high != 0 or
           question.offset.low >= 1_u64 << 62
        {
            return false
        }

        let limit = question.offset.low + 1
        if not isPowerOfTwo(limit)
        {
            return false
        }

        let first = .definitionOf(def.a)
        let pair  = first and first.op == .Add ? first : def
        let step  = .limitedStep(pair.a, limit, true)
        if not step or step.op != .Add or step.a != pair.a
        {
            return false
        }

        let stride = .definitionOf(step.b)
        if not stride or stride.op != .Shl or not .isOne(stride.b)
        {
            return false
        }

        let width = stride.a
        if width == NoValue
        {
            return false
        }

        let home = .names[width].block
        let row  = .names[pair.a].block
        if (pair != def and def.b != width) or home == row or not .graph!.dominates(home, row)
        {
            return false
        }

        if not .growsByTwo(width, limit)
        {
            return false
        }

        let below = Question{value: pair.b, base: width, isSigned: true, isBaseSigned: true, offset: Wide.of(-1)}
        return .isPositive(pair.b, moment, depth) and .prove(below, moment, depth - 1)
    }

    mtd growsByTwo(value: u32, limit = 0_u64)->bool
    {
        let twice = .limitedStep(value, limit, false)
        return twice and twice.op == .Shl and twice.a == value and .isOne(twice.b)
    }

    mtd isOne(value: u32)->bool
    {
        let factor = .constantOf(value)
        return factor.isKnown and factor.bits == 1
    }

    // The test that goes back must compare the exact next value with the limit.
    mtd limitedStep(value: u32, limit: u64, zero: bool)->maybe *IrInst
    {
        if value == NoValue
        {
            return null
        }

        let merge = .names[value]
        if merge.input == NoValue or merge.type != .I64
        {
            return null
        }

        let graph = unwrap .graph
        let edges = graph.predecessorsOf(merge.block)
        if edges.count != 2
        {
            return null
        }

        let back = graph.dominates(merge.block, edges[0]) ? 0_u32 : 1
        if not graph.dominates(merge.block, edges[back]) or graph.dominates(merge.block, edges[1 - back])
        {
            return null
        }

        let start = .constantOf(.beforeCopy(.inputs[merge.input + 1 - back]))
        if not start.isKnown or (zero ? start.bits != 0 : not isPowerOfTwo(start.bits))
        {
            return null
        }

        let block = .function!.blocks[edges[back]]
        let jump  = .code[block.first + block.count - 1]
        if jump.op != .Branch or jump.a != merge.block or jump.b == merge.block
        {
            return null
        }

        let test = .definitionOf(jump.dst)
        let next = .beforeCopy(.inputs[merge.input + back])
        if not test or (test.op != .LtS and test.op != .LtU) or .beforeCopy(test.a) != next
        {
            return null
        }

        let bound = .constantOf(test.b)
        if not bound.isKnown or
           (limit and bound.bits != limit) or
           not isPowerOfTwo(bound.bits) or
           bound.bits > 1_u64 << 62 or
           start.bits >= bound.bits
        {
            return null
        }

        return .definitionOf(next)
    }

    mtd proveSum(question: Question, def: *const IrInst, moment: Moment, depth: u32)->bool
    {
        if .withinRows(question, def, moment, depth)
        {
            return true
        }

        let isSigned = question.isSigned
        let isLeast  = question.isLeast
        var bits     = .constantOf(def.b)
        var source   = def.a
        if not bits.isKnown
        {
            bits   = .constantOf(def.a)
            source = def.b
        }

        if bits.isKnown
        {
            // A number whose highest bit is set is taken away. A sum that wraps goes to the other side: it is then smaller than
            // the number that it was added to, and greater than the one it was taken from.
            let added = signedOf(bits.bits, def.type)
            if (isLeast == (added < 0) or .isExact(question.value, isSigned, moment, depth - 1)) and
               .proveOperand(question, source, isSigned, Wide.of(added).negated(), moment, depth)
            {
                return true
            }

            // Tests such as `x + 128 < 256`, of a number that can be negative.
            let isBack = not isSigned and
                         question.base == NoValue and
                         added > 0 and
                         .prove(Question{source, NoValue, true, false, true, Wide.of(added).negated()}, moment, depth - 1)
            return isBack and .proveOperand(question, source, true, Wide.of(added).negated(), moment, depth)
        }

        if not isSigned and
           not isLeast and
           question.base == NoValue and
           .weightedBound(def, moment, MaxRange).isAtMost(question.offset)
        {
            return true
        }

        if not .isExact(question.value, isSigned, moment, depth - 1)
        {
            return false
        }

        for i in 2_u32
        {
            let kept  = i == 0 ? def.a : def.b
            let other = i == 0 ? def.b : def.a
            let added = .rangeOf(other, isSigned, isLeast, moment, MaxRange)
            if .proveOperand(question, kept, isSigned, added.negated(), moment, depth)
            {
                return true
            }
        }

        return false
    }

    // Proves what a merge holds on each way to it. A loop can rely on what its turns before had.
    mtd proveMerge(question: Question, depth: u32)->bool
    {
        let graph = unwrap .graph
        let name  = .names[question.value]
        for ref it in .active
        {
            if it.value == question.value and
               it.base == question.base and
               it.isLeast == question.isLeast and
               it.isSigned == question.isSigned and
               (it.base == NoValue or it.isBaseSigned == question.isBaseSigned)
            {
                return question.isLeast ? question.offset.isAtMost(it.offset) : it.offset.isAtMost(question.offset)
            }
        }

        // The base must be the same number for all the turns.
        if question.base != NoValue
        {
            let home = .names[question.base].block
            if home == name.block or not graph.dominates(home, name.block)
            {
                return false
            }
        }

        // What a choice relies on only holds now.
        let first = .firstNow
        .firstNow = cast(u32, .assumed.count)
        defer .firstNow = first
        .active.add(question)
        defer .active.removeBack()
        for source, i in graph.predecessorsOf(name.block)
        {
            var next = question
            next.value = .inputs[name.input + i]
            if not .prove(next, Moment{source, name.block}, depth - 1)
            {
                return false
            }
        }

        return true
    }

    // Return the dividend when the product rounds it towards zero.
    // A signed division of the minimum by -1 must have been ruled out.
    mtd roundedDividend(def: *const IrInst, isSigned: bool, moment: Moment)->u32
    {
        let narrow = def.op == .Truncate
        var product: maybe *const IrInst = def
        if narrow
        {
            product = .definitionOf(def.a)
        }

        if not product or product.op != .Mul
        {
            return NoValue
        }

        var first = product.a
        var last  = product.b
        if narrow
        {
            let left   = .definitionOf(first)
            let right  = .definitionOf(last)
            let extend = isSigned ? IrOp.ExtendS : IrOp.ExtendU
            if not left or not right or left.op != extend or right.op != extend
            {
                return NoValue
            }

            first = left.a
            last  = right.a
        }

        for side in 2
        {
            let quotient = .definitionOf(side == 0 ? first : last)
            if quotient and
               quotient.op == (isSigned ? IrOp.DivS : IrOp.DivU) and
               quotient.type == def.type and
               quotient.b == (side == 0 ? last : first) and
               quotient.b != NoValue and
               quotient.a != NoValue and
               (not isSigned or .hasFact(quotient.a, .FitsDivision, moment, quotient.b))
            {
                return quotient.a
            }
        }

        return NoValue
    }

    // Returns whether a sum, a difference, a product or a truncation is the number that it would be with more bits.
    mtd isExact(value: u32, isSigned: bool, moment: Moment, depth: u32)->bool
    {
        let def = .definitionOf(value)
        if not def or depth == 0
        {
            return false
        }

        if .hasFact(value, isSigned ? .ExactS : .ExactU, moment) or
           (def.op == .Mul or def.op == .Truncate) and
           .roundedDividend(def, isSigned, moment) != NoValue
        {
            return true
        }

        let least = limitOf(def.type, isSigned, true)
        let most  = limitOf(def.type, isSigned, false)
        switch def.op
        {
        case .Truncate:
            if isSigned and .assumed.count == 0
            {
                let value  = .beforeCopy(def.a)
                let update = .definitionOf(value)
                let sum    = update and update.op == .Sub ? .definitionOf(update.a) : update
                if sum and
                   sum.op == .Add and
                   sum.a != NoValue and
                   .names[sum.a].input != NoValue and
                   .sumBound(sum.a, true, false, value).isAtMost(most) and
                   least.isAtMost(.sumBound(sum.a, true, true, value))
                {
                    return true
                }
            }

            return .prove(Question{def.a, NoValue, isSigned, false, false, most}, moment, depth) and
                   (not isSigned or .prove(Question{def.a, NoValue, true, false, true, least}, moment, depth))

        case .Add:

            // A constant is a signed number here, even in a sum of unsigned ones.
            let isSecond = .constantOf(def.b).isKnown
            let bits     = .constantOf(isSecond ? def.b : def.a)
            let source   = isSecond ? def.a : def.b
            if bits.isKnown
            {
                let added = signedOf(bits.bits, def.type)
                return added < 0
                       ? .prove(Question{source, NoValue, isSigned, false, true, least.minus(Wide.of(added))}, moment, depth)
                       : .prove(Question{source, NoValue, isSigned, false, false, most.minus(Wide.of(added))}, moment, depth)
            }

            return .fitsSum(def, false, isSigned, moment) or
                   .fitsWithRange(def.a, def.b, isSigned, moment, depth) or
                   .fitsWithRange(def.b, def.a, isSigned, moment, depth) or
                   isSigned and .matrixSum(def)

        case .Sub:
            if isSigned and .prefixDifference(def, moment) < Swag.S32.Max
            {
                return true
            }

            // For 0 <= b <= a, the signed difference stays between zero and a.
            if isSigned and
               .isBelow(def.b, def.a, true, 0, moment) and
               .prove(Question{def.b, NoValue, true, false, true, {}}, moment, depth - 1)
            {
                return true
            }

            return .fitsSum(def, true, isSigned, moment) or
                   not isSigned and
                   .proveFrom(Question{def.b, def.a, false, false, false, {}}, moment)

        case .Shl:
            let count = .constantOf(def.b)
            let mask  = maskOf(def.type) >> (isSigned ? 1 : 0)
            if not count.isKnown or
               count.bits == 0 or
               count.bits >= 63 or
               mask >> cast(u32, count.bits) == 0
            {
                return false
            }

            let end = cast(s64, mask >> cast(u32, count.bits))
            return .prove(Question{def.a, NoValue, isSigned, false, false, Wide.of(end)}, moment, depth) and
                   (not isSigned or .prove(Question{def.a, NoValue, true, false, true, Wide.of(-end - 1)}, moment, depth))

        case .Mul:
            let limits = .rangeOfProduct(def, isSigned, moment, MaxRange)
            return limits.isKnown and limits.most.isAtMost(most) and least.isAtMost(limits.least) or not isSigned and .productFits(def, NoValue, {}, moment, depth)

        default:
            return false
        }
    }

    // Returns whether `value + other` is exact, from the range of `other`.
    mtd fitsWithRange(value, other: u32, isSigned: bool, moment: Moment, depth: u32)->bool
    {
        let type = .names[value].type
        for isLeast in [false, true] where isSigned or not isLeast
        {
            let limit = limitOf(type, isSigned, isLeast)
            let end   = limit.minus(.rangeOf(other, isSigned, isLeast, moment, MaxRange))
            if not .prove(Question{value, NoValue, isSigned, false, isLeast, end}, moment, depth)
            {
                return false
            }
        }

        return true
    }

    // Returns whether the ranges of the operands keep a sum or a difference in its type.
    mtd fitsSum(def: *const IrInst, isDifference, isSigned: bool, moment: Moment)->bool
    {
        for isLeast in [false, true]
        {
            let first  = .rangeOf(def.a, isSigned, isLeast, moment, MaxRange)
            let second = .rangeOf(def.b, isSigned, isLeast != isDifference, moment, MaxRange)
            let total  = isDifference ? first.minus(second) : first.plus(second)
            let limit  = limitOf(def.type, isSigned, isLeast)
            if not (isLeast ? limit.isAtMost(total) : total.isAtMost(limit))
            {
                return false
            }
        }

        return true
    }
}

// Holds both ends of the values of a product.
private struct ProductRange
{
    isKnown: bool
    least:   Wide
    most:    Wide
}

// Ranges.
private impl GuardProver
{
    // Returns a number that the value never exceeds, or never goes below when `isLeast` is set.
    mtd rangeOf(value: u32, isSigned, isLeast: bool, moment: Moment, depth: u32)->Wide
    {
        if value == NoValue
        {
            return limitOf(.I64, isSigned, isLeast)
        }

        let type = .names[value].type
        var best = limitOf(type, isSigned, isLeast)
        let bits = .constantOf(value)
        if bits.isKnown
        {
            return numberOf(bits.bits, type, isSigned)
        }

        if not depth or .steps == 0 or not isInteger(type)
        {
            return best
        }

        .steps -= 1
        if .isTruth(value)
        {
            return isLeast ? Wide{} : Wide{1, 0}
        }

        for ref it in .ranges
        {
            if it.value == value and
               it.isSigned == isSigned and
               it.isLeast == isLeast and
               it.moment.block == moment.block and
               it.moment.next == moment.next and
               it.depth >= depth
            {
                return it.end
            }
        }

        best = .findRange(value, isSigned, isLeast, moment, depth)
        if .active.count == 0 and .assumed.count == 0 and .steps != 0
        {
            // Nothing that is only true for now was used.
            .ranges.add(KnownRange{value, depth, moment, isSigned, isLeast, best})
        }

        return best
    }

    mtd findRange(value: u32, isSigned, isLeast: bool, moment: Moment, depth: u32)->Wide
    {
        let type = .names[value].type
        var best = limitOf(type, isSigned, isLeast)

        // Read as unsigned, a number is never smaller than read as signed.
        var at = .names[value].facts
        while at != NoValue
        {
            let fact  = ref .facts[at]
            let bound = boundOf(fact.relation)
            at = fact.next
            if bound.isLeast == isLeast and
               (bound.isOrder and (bound.isSigned == isSigned or isLeast != isSigned) or fact.relation == .Equal) and
               .holdsAt(fact, moment)
            {
                let isOtherSigned = bound.isOrder ? bound.isSigned : isSigned
                let number        = fact.other == NoValue
                                    ? numberOf(fact.bits, type, isOtherSigned)
                                    : .rangeOf(fact.other, isOtherSigned, isLeast, moment, depth - 1)
                best = nearest(best, number.plus(Wide.of(bound.offset)), isLeast)
            }
        }

        // A selected value only has to fit on the arm that gives it. This includes
        // nested selections such as x < low ? low : x > high ? high : x.
        for i in .firstNow until cast(u32, .assumed.count)
        {
            let arm  = .assumed[i]
            let test = .definitionOf(arm.condition)
            if not test or
               test.op < .LtS or
               test.op > .LeU or
               test.a != value and test.b != value
            {
                continue
            }

            let relation = relationOf(test.op, arm.isTrue)
            let bound    = boundOf(test.a == value ? relation : mirrorOf(relation))
            let other    = .constantOf(test.a == value ? test.b : test.a)
            if other.isKnown and
               bound.isOrder and
               bound.isSigned == isSigned and
               bound.isLeast == isLeast
            {
                let edge = numberOf(other.bits, type, isSigned).plus(Wide.of(bound.offset))
                best = nearest(best, edge, isLeast)
            }
        }

        let def = .definitionOf(value)
        if not def
        {
            return .names[value].input == NoValue ? best : nearest(best, .rangeOfMerge(value, isSigned, isLeast, depth), isLeast)
        }

        return nearest(best, .rangeOfResult(def, value, isSigned, isLeast, moment, depth), isLeast)
    }

    // Truncating an unsigned product can only lower it. For i < n and k > 0,
    // floor(i * k / n) stays below k, even when i * k wraps.
    mtd scaledBound(def: *const IrInst, moment: Moment)->u64
    {
        let product = .definitionOf(def.a)
        if not product or
           product.op != .Mul and
           product.op != .Shl or
           .loop != NoValue or
           def.b == NoValue or
           .findsScale or
           .active.count != 0
        {
            return 0
        }

        var scale = .constantOf(product.b)
        if not scale.isKnown or scale.bits == 0 or product.op == .Shl and scale.bits >= sizeOf(product.type) * 8
        {
            return 0
        }

        if product.op == .Shl
        {
            scale.bits = 1_u64 << cast(u32, scale.bits)
        }

        .findsScale = true
        defer .findsScale = false
        let below = Question{product.a, def.b, false, false, false, Wide.of(-1)}
        return .prove(below, moment, MaxDepth) ? scale.bits : 0
    }

    mtd rangeOfResult(def: *const IrInst, value: u32, isSigned, isLeast: bool, moment: Moment, depth: u32)->Wide
    {
        let limit = limitOf(def.type, isSigned, isLeast)
        var bits  = traitsOf(def.op) & .ReadsB ? .constantOf(def.b) : Folded{}
        if (def.op == .Shl or def.op == .ShrU or def.op == .ShrS) and bits.bits >= sizeOf(def.type) * 8
        {
            bits.isKnown = false
        }

        switch def.op
        {
        case .Load:
            return .tableBound(def, isSigned, isLeast, moment, depth)

        case .Copy:
            return .rangeOf(def.a, isSigned, isLeast, moment, depth - 1)

        case .ExtendU:
            return .rangeOf(def.a, false, isLeast, moment, depth - 1)

        case .ExtendS:
            return isSigned or not .rangeOf(def.a, true, true, moment, depth - 1).isNegative()
                   ? .rangeOf(def.a, true, isLeast, moment, depth - 1)
                   : limit

        case .Truncate:
            // A checked product uses a wider multiply followed by truncation.
            // Count the pair as one step so its table index remains in reach.
            let source = .definitionOf(def.a)
            let next   = source and source.op == .Mul ? depth : depth - 1
            let least  = .rangeOf(def.a, isSigned, true, moment, next)
            let most   = .rangeOf(def.a, isSigned, false, moment, next)
            let fits  = limitOf(def.type, isSigned, true).isAtMost(least) and most.isAtMost(limitOf(def.type, isSigned, false))
            return fits ? (isLeast ? least : most) : limit

        case .Neg:

            // Negating the smallest signed value gives it back. As an unsigned
            // result a negation is exact whenever the operand is nonpositive.
            let least = .rangeOf(def.a, true, true, moment, depth - 1)
            let most  = .rangeOf(def.a, true, false, moment, depth - 1)
            if isSigned ? isLeast and isSame(least, limit) : (Wide{}).isBelow(most)
            {
                return limit
            }

            return (isLeast ? most : least).negated()

        case .Add, .Sub:
            let isDifference = def.op == .Sub
            if isDifference and isSigned
            {
                let span = .prefixDifference(def, moment)
                if span < Swag.S32.Max
                {
                    return isLeast ? Wide{} : Wide{span, 0}
                }
            }

            if not isDifference and not bits.isKnown and .steps != 0
            {
                let bound = .weightedBound(def, moment, depth - 1)
                if bound.isAtMost(limitOf(def.type, isSigned, false))
                {
                    return isLeast ? Wide{} : bound
                }
            }

            let divisor = .divisorOfRest(def)
            if divisor != 0 and not .rangeOf(def.a, true, true, moment, depth - 1).isNegative()
            {
                return isLeast ? Wide{} : Wide{divisor - 1, 0}
            }

            if not .hasFact(value, isSigned ? .ExactS : .ExactU, moment) and not .fitsSum(def, isDifference, isSigned, moment)
            {
                return .rangeOfDecrease(def, bits, isSigned, isLeast, moment, depth)
            }

            let first  = .rangeOf(def.a, isSigned, isLeast, moment, depth - 1)
            let second = .rangeOf(def.b, isSigned, isLeast != isDifference, moment, depth - 1)
            return isDifference ? first.minus(second) : first.plus(second)

        case .Mul:

            // Rounding towards zero never increases the magnitude.
            if isSigned
            {
                let source = .roundedDividend(def, true, moment)
                if source != NoValue
                {
                    let end = .rangeOf(source, true, isLeast, moment, depth - 1)
                    return end.isNegative() == isLeast ? end : Wide{}
                }
            }

            var product = .rangeOfProduct(def, isSigned, moment, depth)
            if not isSigned and
               def.a == def.b and
               (not product.isKnown or not product.most.isAtMost(limitOf(def.type, false, false)))
            {
                // Both interpretations give the same low bits. The signed
                // square can fit the unsigned result even for a negative input.
                product = .rangeOfProduct(def, true, moment, depth)
            }

            let fits = product.isKnown and
                       limitOf(def.type, isSigned, true).isAtMost(product.least) and
                       product.most.isAtMost(limitOf(def.type, isSigned, false))
            return fits ? (isLeast ? product.least : product.most) : limit

        case .Shl:
            if not bits.isKnown or bits.bits >= sizeOf(def.type) * 8
            {
                return limit
            }

            let least = .rangeOf(def.a, isSigned, true, moment, depth - 1)
            let most  = .rangeOf(def.a, isSigned, false, moment, depth - 1)
            let room  = limitOf(def.type, isSigned, false).low >> cast(u32, bits.bits)

            // The interval that survives a signed shift has one more
            // negative value. Shift the sign-extended end as raw bits.
            if (Wide{room, 0}).isBelow(most) or
               least.isNegative() and (not isSigned or least.isBelow(Wide.of(~cast #bit (s64, room))))
            {
                return limit
            }

            let result = (isLeast ? least : most).low << cast(u32, bits.bits)
            return isSigned ? Wide.of(cast #bit (s64, result)) : Wide{result, 0}

        case .And:

            // A number that is not negative keeps the result under it.
            var best = limit
            for i in 2_u32
            {
                let other = i == 0 ? def.b : def.a
                if i == 1 and (bits.isKnown or isLeast) and not isSame(best, limit)
                {
                    break
                }

                if isSigned and .rangeOf(other, true, true, moment, depth - 1).isNegative()
                {
                    continue
                }

                best = nearest(best, isLeast ? Wide{} : .rangeOf(other, isSigned, false, moment, depth - 1), isLeast)
            }

            return best

        case .Or, .Xor:
            let first  = .rangeOf(def.a, isSigned, true, moment, depth - 1)
            let second = .rangeOf(def.b, isSigned, true, moment, depth - 1)
            if first.isNegative() or second.isNegative()
            {
                return limit
            }

            if isLeast
            {
                return def.op == .Or ? nearest(first, second, true) : Wide{}
            }

            // Above the highest bit shared by the bounds, each set bit
            // must come from its only possible operand to match the maximum.
            // At the first shared one, either operand can leave it clear and
            // supply every lower bit. This applies to both OR and XOR.
            let left  = .rangeOf(def.a, isSigned, false, moment, depth - 1).low
            let right = .rangeOf(def.b, isSigned, false, moment, depth - 1).low
            let free  = cast(u32, Swag.leadingZeros(left & right))
            let low   = free == 64 ? 0_u64 : Swag.U64.Max >> free
            return Wide{left | right | low, 0}

        case .ShrU, .DivU:

            if def.op == .DivU and not bits.isKnown and (not isLeast or isSigned)
            {
                let scale = .scaledBound(def, moment)
                if scale > 0 and (not isSigned or scale - 1 <= maskOf(def.type) >> 1)
                {
                    return isLeast ? Wide{} : Wide{scale - 1, 0}
                }
            }

            // A lower bound on the divisor gives an upper bound on the quotient.
            if def.op == .DivU and not bits.isKnown and not isLeast
            {
                let least = .rangeOf(def.b, false, true, moment, depth - 1)
                if least.high == 0 and least.low > 1
                {
                    bits = Folded{true, least.low}
                }
            }

            let isKnown = bits.isKnown and (def.op == .ShrU or bits.bits != 0)
            let first   = .rangeOf(def.a, false, isLeast, moment, depth - 1).low
            let number  = not isKnown ? (isLeast ? 0_u64 : first) : def.op == .ShrU ? first >> cast(u32, bits.bits) : first / bits.bits
            return not isSigned or number <= maskOf(def.type) >> 1 and (isKnown and (def.op == .DivU ? bits.bits > 1 : bits.bits > 0) or .rangeOf(def.a, false, false, moment, depth - 1).low <= maskOf(def.type) >> 1)
                   ? Wide{number, 0}
                   : limit

        case .RemU:
            let most = bits.isKnown and bits.bits ? bits.bits - 1 : .rangeOf(def.a, false, false, moment, depth - 1).low
            return isSigned and most > maskOf(def.type) >> 1 ? limit : isLeast ? Wide{} : Wide{most, 0}

        case .ShrS, .DivS, .RemS:
            return .rangeOfSigned(def, bits, isSigned, isLeast, moment, depth)

        case .CountOnes, .LeadingZeros, .TrailingZeros:
            return isLeast ? Wide{} : Wide{sizeOf(def.type) * 8, 0}

        case .Select:
            // A signed absolute value has the larger magnitude of the input
            // endpoints, provided the minimum signed integer is excluded.
            let condition = .definitionOf(cast(u32, def.imm))
            let negative = .definitionOf(def.a)
            if condition and condition.op == .LtS and condition.a == def.b and
               condition.type == def.type and .constantOf(condition.b).bits == 0 and
               .constantOf(condition.b).isKnown and negative and negative.op == .Neg and negative.a == def.b
            {
                let low = .rangeOf(def.b, true, true, moment, depth - 1)
                if limitOf(def.type, true, true).isBelow(low)
                {
                    if isLeast
                    {
                        return {}
                    }

                    let high = .rangeOf(def.b, true, false, moment, depth - 1)
                    return nearest(low.negated(), high, true)
                }
            }

            let before = .assumed.count
            .assumed.add(Assumption{cast(u32, def.imm), true})
            let first = .rangeOf(def.a, isSigned, isLeast, moment, depth - 1)
            .assumed[before].isTrue = false
            let second = .rangeOf(def.b, isSigned, isLeast, moment, depth - 1)
            .assumed.resize(before)
            return first.isBelow(second) == isLeast ? first : second

        default:
            return limit
        }
    }

    // Every offset in a multidimensional access must keep the address
    // aligned. A partial write could otherwise splice two different words.
    mtd alignedSlot(value, slot: u32)->bool
    {
        var address = value
        for _ in 4
        {
            let def = .definitionOf(address)
            if not def
            {
                return false
            }

            if def.op == .SlotAddress
            {
                return def.a == slot and (def.imm & 3) == 0
            }

            if def.op != .Add
            {
                return false
            }

            let part = .definitionOf(def.b)
            if not part
            {
                return false
            }

            switch part.op
            {
            case .Const:
                if part.imm & 3 != 0
                {
                    return false
                }

            case .Shl:
                let shift = .constantOf(part.b)
                if not shift.isKnown or shift.bits < 2 or shift.bits >= 64
                {
                    return false
                }

            default:
                return false
            }

            address = def.a
        }

        return false
    }

    // Decreasing updates preserve a positive interval when their inputs both
    // come from the same complete matrix and the sum of its upper bounds fits.
    mtd matrixSum(sum: *const IrInst)->bool
    {
        if sum.type != .I32 or .loop != NoValue or .assumed.count != 0 or .active.count != 0 or
           .readsOffset or .places.count == 0 or .code.count > MaxTableCode
        {
            return false
        }

        let first  = .definitionOf(.beforeCopy(sum.a))
        let second = .definitionOf(.beforeCopy(sum.b))
        if not first or not second or first.op != .Load or second.op != .Load
        {
            return false
        }

        let left  = .matrixAddress(first)
        let right = .matrixAddress(second)
        if left.place == NoValue or left.place != right.place
        {
            return false
        }

        .readsOffset = true
        defer .readsOffset = false
        var exit = NoValue
        for ref matrix in .matrices where matrix.place == left.place
        {
            exit = matrix.exit
            return exit != NoValue and .matrixRead(left, .names[first.dst].block, exit) and
                                        .matrixRead(right, .names[second.dst].block, exit)
        }

        if .matrices.count >= MaxTables or not .findTableWrites()
        {
            return false
        }

        let oldSteps   = .steps
        let oldEntries = .entries
        .steps = 8 * MaxSteps
        exit = .readMatrix(left.place)
        let holds = exit != NoValue and .matrixRead(left, .names[first.dst].block, exit) and
                                       .matrixRead(right, .names[second.dst].block, exit)
        .steps = oldSteps
        .entries = oldEntries
        .matrices.add(MatrixProof{left.place, exit})
        return holds
    }

    mtd matrixAddress(inst: *const IrInst)->MatrixAddress
    {
        if inst.type != .I32 or inst.imm != 0
        {
            return {}
        }

        let address = .definitionOf(inst.a)
        if not address or address.op != .Add or address.type != .I64
        {
            return {}
        }

        let row = .definitionOf(address.a)
        if not row or row.op != .Add or row.type != .I64
        {
            return {}
        }

        let base = .definitionOf(row.a)
        if not base or base.op != .GlobalAddress or base.detail != 0 or base.a == WholeData
        {
            return {}
        }

        let id = KeptCode.findPlace(.places, base.imm)
        if id == NoValue or .places[id].offset != base.imm or .places[id].size < 65
        {
            return {}
        }

        var result = MatrixAddress{place: id, offsets: [row.b, address.b]}
        for value, i in result.offsets
        {
            let step = .definitionOf(value)
            if not step or step.type != .I64 or (step.op != .Shl and step.op != .Mul)
            {
                return {}
            }

            let amount = .constantOf(step.b)
            if not amount.isKnown or (step.op == .Shl and amount.bits >= 63)
            {
                return {}
            }

            let scale = step.op == .Shl ? 1_u64 << cast(u32, amount.bits) : amount.bits
            if scale == 0 or scale & 3 != 0
            {
                return {}
            }

            result.indices[i] = .beforeCopy(step.a)
            result.scales[i]  = scale
            let extend = .definitionOf(result.indices[i])
            if extend and (extend.op == .ExtendS or extend.op == .ExtendU)
            {
                result.indices[i] = .beforeCopy(extend.a)
            }
        }

        return result
    }

    mtd matrixRead(address: MatrixAddress, block, exit: u32)->bool
    {
        let last = .function!.terminatorOf(block).op
        if last == .Trap or last == .Return or not .graph!.dominates(exit, block)
        {
            return false
        }

        let first = .rangeOf(address.offsets[0], false, false, {block}, MaxRange)
        let next  = .rangeOf(address.offsets[1], false, false, {block}, MaxRange)
        let end   = first.plus(next)
        return end.high == 0 and end.low <= .places[address.place].size - 5
    }

    // A unit-stride loop with a single successful exit visits every index.
    // The store or the completed inner loop must precede every latch.
    mtd matrixLoop(counter, required: u32)->MatrixLoop
    {
        let index = .names[counter]
        if index.input == NoValue
        {
            return {}
        }

        let graph = unwrap .graph
        let home  = index.block
        let loop  = graph.loopOf[home]
        let paths = graph.predecessorsOf(home)
        if loop == NoValue or graph.loops[loop].header != home or paths.count != 2 or
           graph.isInLoop(paths[0], loop) == graph.isInLoop(paths[1], loop)
        {
            return {}
        }

        let back  = graph.isInLoop(paths[0], loop) ? 0_u32 : 1
        let latch = paths[back]
        let seed  = .constantOf(.beforeCopy(.inputs[index.input + 1 - back]))
        let next  = .beforeCopy(.inputs[index.input + back])
        let step  = .definitionOf(next)
        let program = unwrap .function
        let jump    = program.terminatorOf(latch)
        let tail    = program.blocks[latch]
        let test    = .definitionOf(.code[tail.first + tail.count - 1].dst)
        if not seed.isKnown or seed.bits != 0 or not step or step.op != .Add or step.a != counter or
           not graph.isInLoop(required, loop) or not graph.dominates(required, latch) or
           jump.op != .Branch or jump.a != home or
           graph.isInLoop(jump.b, loop) or graph.predecessorsOf(jump.b).count != 1 or
           not test or (test.op != .LtS and test.op != .LtU) or test.a != next
        {
            return {}
        }

        let one   = .constantOf(step.b)
        let bound = .constantOf(test.b)
        if not one.isKnown or one.bits != 1 or not bound.isKnown or bound.bits == 0 or bound.bits > Swag.S32.Max
        {
            return {}
        }

        for block in graph.order where graph.isInLoop(block, loop)
        {
            let last = program.terminatorOf(block)
            let edges = successorsOf(last)
            for at in [edges.first, edges.second] where at != NoValue and not graph.isInLoop(at, loop)
            {
                if (block != latch or at != jump.b) and not isStop(.function, at)
                {
                    return {}
                }
            }
        }

        return {bound.bits, jump.b}
    }

    // A chain of choices may join other choices before reaching the store.
    mtd matrixInitial(name, block, depth: u32)->bool
    {
        if depth == 0 or .steps == 0
        {
            return false
        }

        .steps -= 1
        let value = .beforeCopy(name)
        let from  = .names[value]
        if from.input != NoValue
        {
            for pred, i in .graph!.predecessorsOf(from.block)
            {
                let other = .inputs[from.input + i]
                if other == NoValue or .graph.dominates(from.block, pred) or not .matrixInitial(other, pred, depth - 1)
                {
                    return false
                }
            }

            return true
        }

        let low  = .rangeOf(value, true, true, {block}, MaxRange)
        let high = .rangeOf(value, true, false, {block}, MaxRange)
        return not low.isNegative() and high.isAtMost(Wide.of(Swag.S32.Max / 2))
    }

    // Two complete loops cover every word, with no gaps between the rows.
    // Later writes must preserve the bound even when the input rows overlap.
    mtd readMatrix(place: u32)->u32
    {
        .graph!.findLoops()
        var exit = NoValue
        for ref write in .writes where write.target.object == .Variable and write.target.number == place
        {
            let store   = ref .code[write.at]
            let address = .matrixAddress(store)
            if store.op != .Store or address.place != place
            {
                return NoValue
            }

            if exit != NoValue
            {
                if not .decreasesMatrix(store, address, write.block, exit)
                {
                    return NoValue
                }

                continue
            }

            if address.scales[1] != 4
            {
                return NoValue
            }

            let inner = .matrixLoop(address.indices[1], write.block)
            if inner.count == 0 or inner.count * 4 != address.scales[0]
            {
                return NoValue
            }

            let outer = .matrixLoop(address.indices[0], inner.exit)
            if outer.count == 0 or (.places[place].size - 1) / address.scales[0] != outer.count or
               (.places[place].size - 1) % address.scales[0] != 0
            {
                return NoValue
            }

            if not .matrixInitial(store.b, write.block, MaxDepth)
            {
                return NoValue
            }

            exit = outer.exit
        }

        return exit
    }

    // Both summands are already in the interval. The sum fits and is
    // nonnegative. Taking it only when smaller preserves the upper end.
    mtd decreasesMatrix(store: *const IrInst, address: MatrixAddress, block, exit: u32)->bool
    {
        let graph = unwrap .graph
        let preds = graph.predecessorsOf(block)
        if preds.count != 1 or not .matrixRead(address, block, exit)
        {
            return false
        }

        let source = .function!.blocks[preds[0]]
        let last   = ref .code[source.first + source.count - 1]
        let test   = .definitionOf(last.dst)
        if last.op != .Branch or last.a != block or not test or test.op != .LtS or test.a != store.b
        {
            return false
        }

        let old = .definitionOf(test.b)
        let sum = .definitionOf(store.b)
        if not old or old.op != .Load or old.a != store.a or old.imm != store.imm or
           not .matrixRead(address, .names[old.dst].block, exit) or not sum or sum.op != .Add
        {
            return false
        }

        for name in [sum.a, sum.b]
        {
            let operand = .definitionOf(.beforeCopy(name))
            if not operand or operand.op != .Load
            {
                return false
            }

            let input = .matrixAddress(operand)
            if input.place != address.place or not .matrixRead(input, .names[operand.dst].block, exit)
            {
                return false
            }
        }

        return true
    }

    mtd prefixCell(inst: *const IrInst)->PrefixCell
    {
        if inst.type != .I32 or inst.imm != 0
        {
            return {}
        }

        let address = .definitionOf(inst.a)
        if not address or address.op != .Add or address.type != .I64
        {
            return {}
        }

        let base  = .definitionOf(address.a)
        let scale = .definitionOf(address.b)
        if not base or base.op != .GlobalAddress or base.detail != 0 or base.a == WholeData or
           not scale or scale.op != .Shl or scale.type != .I64
        {
            return {}
        }

        let bits = .constantOf(scale.b)
        let id   = KeptCode.findPlace(.places, base.imm)
        if not bits.isKnown or bits.bits != 2 or id == NoValue or .places[id].offset != base.imm
        {
            return {}
        }

        var index = .beforeCopy(scale.a)
        let extend = .definitionOf(index)
        if extend and (extend.op == .ExtendU or extend.op == .ExtendS)
        {
            index = .beforeCopy(extend.a)
        }

        return {id, index}
    }

    // A turn reads the preceding cell and adds one or two nonnegative terms.
    mtd prefixStep(store: *const IrInst, cell: PrefixCell, block: u32)->Wide
    {
        let result = .definitionOf(.beforeCopy(store.b))
        if not result or result.op != .Add
        {
            return limitOf(.I32, true, false)
        }

        var sum: *IrInst = result
        var added = NoValue
        let further = .definitionOf(.beforeCopy(result.a))
        if further and further.op == .Add
        {
            sum   = further
            added = result.b
        }

        let read = .definitionOf(.beforeCopy(sum.a))
        if not read or read.op != .Load
        {
            return limitOf(.I32, true, false)
        }

        let previous = .prefixCell(read)
        let index = .definitionOf(previous.index)
        if previous.place != cell.place or not index or index.op != .Add or .beforeCopy(index.a) != cell.index
        {
            return limitOf(.I32, true, false)
        }

        let back = .constantOf(index.b)
        if not back.isKnown or back.bits != maskOf(index.type)
        {
            return limitOf(.I32, true, false)
        }

        var top: Wide
        for name in [sum.b, added] where name != NoValue
        {
            let least = .rangeOf(name, true, true, {block}, MaxRange)
            if least.isNegative()
            {
                return limitOf(.I32, true, false)
            }

            top = top.plus(.rangeOf(name, true, false, {block}, MaxRange))
        }

        return top
    }

    // Every successful turn keeps its new value in the prefix. The only other
    // write resets the first cell before a loop with a counter seeded at one.
    mtd readsPrefix(place: u32)->PrefixProof
    {
        let graph = unwrap .graph
        graph.findLoops()
        var reset = NoValue
        var update = NoValue
        var source = NoValue
        for ref write in .writes where write.target.object == .Variable and write.target.number == place
        {
            let store = ref .code[write.at]
            if store.op != .Store or store.type != .I32
            {
                return {}
            }

            if write.target.isFixed
            {
                let zero = .constantOf(store.b)
                if reset != NoValue or not zero.isKnown or zero.bits != 0 or write.target.offset != .places[place].offset
                {
                    return {}
                }

                reset = write.block
            }
            else
            {
                if update != NoValue
                {
                    return {}
                }

                update = write.at
                source = write.block
            }
        }

        if reset == NoValue or update == NoValue
        {
            return {}
        }

        let store = ref .code[update]
        let cell  = .prefixCell(store)
        if cell.place != place
        {
            return {}
        }

        let index = .names[cell.index]
        let loop  = graph.loopOf[index.block]
        let paths = graph.predecessorsOf(index.block)
        if (index.type != .I32 and index.type != .I64) or loop == NoValue or
           graph.loops[loop].header != index.block or index.input == NoValue or paths.count != 2 or
           not graph.dominates(reset, index.block) or graph.isInLoop(reset, loop) or
           graph.isInLoop(paths[0], loop) == graph.isInLoop(paths[1], loop)
        {
            return {}
        }

        let repeat = graph.isInLoop(paths[0], loop) ? 0_u32 : 1
        let start = .constantOf(.beforeCopy(.inputs[index.input + 1 - repeat]))
        let step  = .definitionOf(.beforeCopy(.inputs[index.input + repeat]))
        if not start.isKnown or start.bits != 1 or not step or step.op != .Add or .beforeCopy(step.a) != cell.index or
           not graph.isInLoop(source, loop) or not graph.dominates(source, paths[repeat])
        {
            return {}
        }

        let one = .constantOf(step.b)
        let count = (.places[place].size - 1) / 4
        let edge = .rangeOf(cell.index, false, false, {source}, MaxRange)
        if not one.isKnown or one.bits != 1 or count == 0 or count >= Swag.S32.Max or edge.high != 0 or edge.low >= count
        {
            return {}
        }

        let delta = .prefixStep(store, cell, source)
        if delta.high != 0 or delta.low > Swag.S32.Max / count
        {
            return {}
        }

        return {place, loop, cell.index, source, delta.low * count, .beforeCopy(store.b)}
    }

    // A difference from the latest prefix total to an earlier one is exact
    // and nonnegative. Read only cells from the part written this time around.
    mtd prefixDifference(def: *const IrInst, moment: Moment)->u64
    {
        if def.type != .I32 or .checksPrefix or .loop != NoValue or .active.count != 0 or .assumed.count != 0 or .places.count == 0
        {
            return Swag.S32.Max
        }

        let read = .definitionOf(.beforeCopy(def.b))
        if not read or read.op != .Load
        {
            return Swag.S32.Max
        }

        let cell = .prefixCell(read)
        if cell.place == NoValue
        {
            return Swag.S32.Max
        }

        let limit = .prefixBound(read, cell.place, false, moment)
        let graph = unwrap .graph
        for ref prefix in .prefixes where prefix.place == cell.place and prefix.loop != NoValue
        {
            if prefix.value == .beforeCopy(def.a) and prefix.write != moment.block and graph.dominates(prefix.write, moment.block) and
               graph.isInLoop(moment.block, prefix.loop) and limit.low == prefix.limit
            {
                return prefix.limit
            }
        }

        return Swag.S32.Max
    }

    mtd prefixBound(load: *const IrInst, place: u32, isLeast: bool, moment: Moment)->Wide
    {
        let limit = limitOf(.I32, true, isLeast)
        if .checksPrefix or .loop != NoValue or .active.count != 0 or .assumed.count != 0 or .code.count > MaxTableCode
        {
            return limit
        }

        let cell = .prefixCell(load)
        if cell.place != place
        {
            return limit
        }

        .checksPrefix = true
        defer .checksPrefix = false
        var known = NoValue
        for ref prefix, i in .prefixes where prefix.place == place
        {
            known = cast(u32, i)
        }

        if known == NoValue
        {
            if .prefixes.count >= MaxTables or not .findTableWrites()
            {
                return limit
            }

            let steps = .steps
            let entries = .entries
            .steps = 8 * MaxSteps
            .entries = 8 * MaxSteps
            let prefix = .readsPrefix(place)
            .steps = steps
            .entries = entries
            known   = cast(u32, .prefixes.count)
            .prefixes.add(PrefixProof{place, prefix.loop, prefix.index, prefix.write, prefix.limit, prefix.value})
        }

        let prefix = .prefixes[known]
        let block  = .names[load.dst].block
        let graph  = unwrap .graph
        if prefix.loop == NoValue or not graph.isInLoop(block, prefix.loop)
        {
            return limit
        }

        let beforeStore = block == prefix.write or not graph.dominates(prefix.write, block)
        if not .prove(Question{cell.index, NoValue, true, false, true, {}}, moment, MaxDepth) or
           not .prove(Question{cell.index, prefix.index, true, true, false, Wide.of(beforeStore ? -1 : 0)}, moment, MaxDepth)
        {
            return limit
        }

        return isLeast ? Wide{} : Wide{prefix.limit, 0}
    }

    // A call, an unresolved destination or a synchronization invalidates every
    // mutable table. Scan the function once, on demand.
    mtd findTableWrites()->bool
    {
        if .missedWrite
        {
            return false
        }

        if .knowsWrites
        {
            return true
        }

        let function = unwrap .function
        .missedWrite = true
        .finder.prepare(function)
        for block in .graph!.order
        {
            // Terminal blocks cannot precede a load in a different block.
            let info = function.blocks[block]
            let last = .code[info.first + info.count - 1]
            if last.op == .Trap or last.op == .Return
            {
                continue
            }

            // A final jump to a return or trap cannot reach another
            // candidate either, unless this block itself reads a table.
            if last.op == .Jump
            {
                let end = function.terminatorOf(last.a).op
                if end == .Trap or end == .Return
                {
                    var reads = false
                    for at in info.first until info.first + info.count - 1
                    {
                        reads = reads or function.code[at].op == .Load
                    }

                    if not reads
                    {
                        continue
                    }
                }
            }

            for at in info.first until info.first + info.count - 1
            {
                let inst = ref function.code[at]
                if not (traitsOf(inst) & (.Effect | .ReadsList))
                {
                    continue
                }

                if inst.op != .Store and inst.op != .MemZero and inst.op != .MemCopy
                {
                    return false
                }

                let target = .finder.placeOf(function, .places, inst)
                if target.object == .Unknown
                {
                    return false
                }

                .writes.add(TableWrite{block, at, target})
            }
        }

        .missedWrite = false
        .knowsWrites = true
        return true
    }

    // A clear dominating the load gives zero. Every other possible last
    // write must be a complete word whose bounds hold at the store itself,
    // independently of the iteration that reads it.
    mtd readSlotBound(bound: *SlotBound)->bool
    {
        let size  = .function!.slots[bound.slot].size
        var value = NoValue
        var home  = NoValue
        for ref write in .writes where write.target.object == .Slot and write.target.number == bound.slot
        {
            let inst = ref .code[write.at]
            if inst.op == .MemZero
            {
                let start = .definitionOf(inst.a)
                if bound.clear != NoValue or
                   inst.imm != size or
                   not start or
                   start.op != .SlotAddress or
                   start.a != bound.slot or
                   start.imm != 0
                {
                    return false
                }

                bound.clear = write.block
                continue
            }

            if value != NoValue or
               inst.op != .Store or
               inst.b == NoValue or
               inst.type != .I32 or
               inst.imm & 3 != 0 or
               not .alignedSlot(inst.a, bound.slot)
            {
                return false
            }

            value = inst.b
            home  = write.block
        }

        if bound.clear == NoValue or value == NoValue
        {
            return false
        }

        // The producer may be a long chain of sums. Pay for that chain
        // once per slot, outside the budget for an individual test.
        const MaxStoreDepth = 18
        let steps   = .steps
        let entries = .entries
        defer .steps = steps
        defer .entries = entries
        .steps   = MaxSteps * 3
        .entries = MaxSteps * 4
        let least = .rangeOf(value, true, true, {home}, MaxStoreDepth)
        let most  = .rangeOf(value, true, false, {home}, MaxStoreDepth)
        bound.least = least.isNegative() ? least : Wide{}
        bound.most  = most.isNegative() ? Wide{} : most
        return true
    }

    mtd localBound(load, address, base: *const IrInst, isSigned, isLeast: bool)->Wide
    {
        let limit = limitOf(load.type, isSigned, isLeast)
        let block = .names[load.dst].block
        if not isSigned or
           load.type != .I32 or
           .readsOffset or
           .loop != NoValue or
           .active.count != 0 or
           .assumed.count != 0 or
           block == 0 or
           .code.count > MaxTableCode or
           base.imm != 0 or
           load.imm & 3 != 0 or
           not .alignedSlot(load.a, base.a)
        {
            return limit
        }

        const MaxSlotBytes = 1024
        let size = .function!.slots[base.a].size
        let last = .function.terminatorOf(block).op
        if size < 4 or size > MaxSlotBytes or load.imm > size - 4 or last == .Trap or last == .Return
        {
            return limit
        }

        .readsOffset = true
        let offset = .rangeOf(address.b, false, false, {block}, MaxRange)
        .readsOffset = false
        if offset.high != 0 or offset.low > size - 4 - load.imm
        {
            return limit
        }

        var index = NoValue
        for ref item, i in .slotBounds where item.slot == base.a
        {
            index = cast(u32, i)
        }

        if index == NoValue
        {
            if .slotBounds.count >= MaxTables or not .findTableWrites()
            {
                return limit
            }

            index = cast(u32, .slotBounds.count)

            // The producer can itself read another slot. A cycle reaches
            // this empty entry, which cannot prove any bound.
            var item = SlotBound{base.a}
            .slotBounds.add(item)
            if .readSlotBound(ref item)
            {
                .slotBounds[index] = item
            }
        }

        let info = ref .slotBounds[index]
        if info.clear == NoValue or info.clear == block or not .graph!.dominates(info.clear, block)
        {
            return limit
        }

        return isLeast ? info.least : info.most
    }

    // Evaluate a word that depends only on the counter and constants.
    mtd tableWord(value, index: u32, turn: u64, steps: *u32)->Folded
    {
        if value == index
        {
            return {true, turn}
        }

        let def = .definitionOf(value)
        if not def or deref steps == 0 or not isInteger(def.type)
        {
            return {}
        }

        deref steps -= 1
        switch def.op
        {
        case .Const:
            return .constantOf(value)

        case .Copy, .ExtendU, .ExtendS, .Truncate:
            let part = .tableWord(def.a, index, turn, steps)
            if part.isKnown
            {
                if def.op == .ExtendS and
                   def.detail != 0 and
                   signedOf(part.bits, .names[def.a].type) < 0
                {
                    return {}
                }

                return foldUnary(def.op, def.type, .names[def.a].type, part.bits)
            }

        case .Add, .Sub, .Mul, .And, .Or, .Xor, .Shl, .ShrU, .ShrS, .DivU, .RemU:
            let a = .tableWord(def.a, index, turn, steps)
            let b = .tableWord(def.b, index, turn, steps)
            if a.isKnown and b.isKnown
            {
                return foldBinary(def.op, def.type, a.bits, b.bits)
            }

        default:
            break
        }

        return {}
    }

    // A header test can also stop the initialization before its first store.
    // Its only normal exit then leaves one byte at every index.
    mtd readByteFill(table: *WrittenTable, write: *const TableWrite, header: u32)->bool
    {
        let function = unwrap .function
        let graph    = unwrap .graph
        let latch    = write.block
        let test     = function.terminatorOf(header)
        let paths    = graph.predecessorsOf(header)
        if test.op != .Branch or test.a == test.b or paths.count != 2 or (paths[0] != latch and paths[1] != latch) or
           graph.predecessorsOf(test.b).count != 1
        {
            return false
        }

        var current = latch
        for _ in 16
        {
            if current == test.a
            {
                break
            }

            let preds = graph.predecessorsOf(current)
            if preds.count != 1
            {
                return false
            }

            let end = function.terminatorOf(preds[0])
            if end.op != .Branch or not isStop(function, end.a == current ? end.b : end.a)
            {
                return false
            }

            current = preds[0]
        }

        if current != test.a or graph.predecessorsOf(current).count != 1
        {
            return false
        }

        let cmp = .definitionOf(test.dst)
        if not cmp or not isIntegerLess(cmp.op)
        {
            return false
        }

        let place = .places[table.place]
        let count = place.size - 1
        let last  = .constantOf(cmp.b)
        let phi   = .names[cmp.a]
        if not last.isKnown or last.bits != count or phi.block != header or phi.input == NoValue
        {
            return false
        }

        let back  = paths[0] == latch ? 0_u32 : 1
        let seed  = .constantOf(.beforeCopy(.inputs[phi.input + 1 - back]))
        let value = .beforeCopy(.inputs[phi.input + back])
        let step  = .definitionOf(value)
        if not seed.isKnown or seed.bits != 0 or not step or step.op != .Add or step.a != cmp.a or
           .names[value].block != latch
        {
            return false
        }

        let one     = .constantOf(step.b)
        let store   = ref .code[write.at]
        let address = .definitionOf(store.a)
        if not one.isKnown or one.bits != 1 or store.imm != 0 or not address or address.op != .Add
        {
            return false
        }

        let base = .definitionOf(address.a)
        if not base or base.op != .GlobalAddress or base.a == WholeData or base.imm != place.offset
        {
            return false
        }

        for i in count
        {
            var steps = 32_u32
            let offset = .tableWord(address.b, cmp.a, i, ref steps)
            let word   = .tableWord(store.b, cmp.a, i, ref steps)
            if not offset.isKnown or offset.bits != i or not word.isKnown
            {
                return false
            }

            table.known |= 1_u64 << i
            table.words[i] = word.bits
        }

        table.filled        = test.b
        table.filledOnEntry = true
        return true
    }

    // A turn must write one word and return until every word is set.
    // The checks on the way to the store may still end the program.
    mtd readTableLoop(table: *WrittenTable, write: *const TableWrite)->bool
    {
        let block    = write.block
        let function = unwrap .function
        let graph    = unwrap .graph
        let info     = function.blocks[block]
        var jump     = .code[info.first + info.count - 1]
        var latch    = block
        var mayWrite = NoValue
        let place    = .places[table.place]
        let count    = (place.size - 1) / sizeOf(table.type)
        if count > TableWords and jump.op == .Branch and jump.a != jump.b
        {
            // The first store can be followed by one conditional overwrite.
            // Both paths must reach the same latch without leaving the loop.
            for branch, side in [jump.a, jump.b]
            {
                let join = side == 0 ? jump.b : jump.a
                let before = graph.predecessorsOf(branch)
                let end = function.terminatorOf(branch)
                let repeat = function.terminatorOf(join)
                if end.op == .Jump and end.a == join and before.count == 1 and before[0] == block and
                   graph.predecessorsOf(join).count == 2 and repeat.op == .Branch and repeat.a == block
                {
                    latch    = join
                    mayWrite = branch
                    jump     = deref repeat
                    break
                }
            }
        }

        if .checksBytes and table.type == .I8 and jump.op == .Jump
        {
            return .readByteFill(table, write, jump.a)
        }

        if jump.op != .Branch or jump.a == jump.b
        {
            return false
        }

        let header = jump.a
        let paths  = graph.predecessorsOf(header)
        if paths.count != 2 or paths[0] != latch and paths[1] != latch
        {
            return false
        }

        var current = block
        const MaxChecks = 16
        for _ in MaxChecks
        {
            if current == header
            {
                break
            }

            let from = graph.predecessorsOf(current)
            if from.count != 1
            {
                return false
            }

            let end = function.terminatorOf(from[0])
            if end.op != .Branch or not isStop(function, end.a == current ? end.b : end.a)
            {
                return false
            }

            current = from[0]
        }

        if current != header
        {
            return false
        }

        let test = .definitionOf(jump.dst)
        if not test or test.op != .LtS and test.op != .LtU
        {
            return false
        }

        let limit = .constantOf(test.b)
        let next  = .beforeCopy(test.a)
        let step  = .definitionOf(next)
        if not limit.isKnown or limit.bits != count or not step or step.op != .Add or step.a == NoValue
        {
            return false
        }

        let index = .names[step.a]
        let one   = .constantOf(step.b)
        let back  = paths[0] == block ? 0_u32 : 1
        if index.block != header or
           index.input == NoValue or
           not one.isKnown or
           one.bits != 1 or
           .beforeCopy(.inputs[index.input + back]) != next
        {
            return false
        }

        let seed    = .constantOf(.beforeCopy(.inputs[index.input + 1 - back]))
        let store   = ref .code[write.at]
        let address = .definitionOf(store.a)
        if not seed.isKnown or seed.bits != 0 or store.imm != 0 or not address or address.op != .Add
        {
            return false
        }

        let base = .definitionOf(address.a)
        if not base or base.op != .GlobalAddress or base.imm != place.offset
        {
            return false
        }

        // A large array needs a bound on the stored expression, not a
        // copy of each entry. Require one aligned store at every index.
        if count > TableWords
        {
            let scale = .definitionOf(address.b)
            if table.type != .I32 or
               count > Swag.S32.Max or
               (step.type != .I32 and step.type != .I64) or
               not scale or
               scale.op != .Shl or
               scale.type != .I64
            {
                return false
            }

            let shift    = .constantOf(scale.b)
            var cursor   = scale.a
            let extended = .definitionOf(cursor)
            if extended and (extended.op == .ExtendS or extended.op == .ExtendU)
            {
                cursor = extended.a
            }

            if not shift.isKnown or shift.bits != 2 or cursor != step.a
            {
                return false
            }

            table.source = store.b
            table.primaryAddress = store.a
            table.overwriteBlock = mayWrite
            table.filled = latch
            return true
        }

        for i in count
        {
            const MaxWordSteps = 32_u32
            var steps  = MaxWordSteps
            let offset = .tableWord(address.b, step.a, i, ref steps)
            let word   = .tableWord(store.b, step.a, i, ref steps)
            if not offset.isKnown or offset.bits != i * sizeOf(table.type) or not word.isKnown
            {
                return false
            }

            table.known    |= 1_u64 << i
            table.words[i] = word.bits
        }

        table.filled = block
        return true
    }

    // Find every effect that can precede a byte read from this object.
    // Calls made after the last such read cannot change these values.
    mtd findByteWrites(place: u32)->bool
    {
        let function = unwrap .function
        let graph    = unwrap .graph
        .finder.prepare(function)
        .byteWrites.clear()
        .byteWork.clear()
        reset(ref .byteBlocks, function.blocks.count, false)
        for block in graph.order
        {
            let home = function.blocks[block]
            for at in home.first until home.first + home.count - 1
            {
                let inst = ref function.code[at]
                if inst.op == .Load and inst.type == .I8
                {
                    let source = .finder.placeOf(function, .places, inst)
                    if source.object == .Variable and source.number == place
                    {
                        .byteBlocks[block] = true
                        .byteWork.add(block)
                        break
                    }
                }
            }
        }

        for i in function.blocks.count
        {
            if i == .byteWork.count
            {
                break
            }

            for pred in graph.predecessorsOf(.byteWork[i]) where not .byteBlocks[pred]
            {
                .byteBlocks[pred] = true
                .byteWork.add(pred)
            }
        }

        for block in graph.order where .byteBlocks[block]
        {
            let home = function.blocks[block]
            for at in home.first until home.first + home.count - 1
            {
                let inst = ref function.code[at]
                if not (traitsOf(inst) & (.Effect | .ReadsList))
                {
                    continue
                }

                if inst.op != .Store and inst.op != .MemZero and inst.op != .MemCopy
                {
                    return false
                }

                let target = .finder.placeOf(function, .places, inst)
                if target.object == .Unknown
                {
                    return false
                }

                if target.object == .Variable and target.number == place
                {
                    .byteWrites.add(TableWrite{block, at, target})
                }
            }
        }

        return true
    }

    // A copy from a fully initialized object keeps its stored bytes
    // within the range established by initialization.
    mtd copiesByte(table: *const WrittenTable, write: *const TableWrite)->bool
    {
        if table.type != .I8 or not table.filled
        {
            return false
        }

        let value = .beforeCopy(.code[write.at].b)
        let load  = .definitionOf(value)
        let block = .names[value].block
        let graph = unwrap .graph
        if not load or load.op != .Load or load.type != .I8 or
           (block == table.filled and not table.filledOnEntry) or not graph.dominates(table.filled, block)
        {
            return false
        }

        let place = .places[table.place]
        let size  = place.size - 1
        let addr  = .definitionOf(load.a)
        if not addr or load.imm >= size
        {
            return false
        }

        if addr.op == .GlobalAddress
        {
            return addr.a != WholeData and addr.imm == place.offset
        }

        if addr.op != .Add
        {
            return false
        }

        let base = .definitionOf(addr.a)
        if not base or base.op != .GlobalAddress or base.a == WholeData or base.imm != place.offset
        {
            return false
        }

        let steps   = .steps
        let entries = .entries
        let reading = .readsOffset
        defer .steps = steps
        defer .entries = entries
        defer .readsOffset = reading
        .steps       = MaxSteps * 2
        .entries     = MaxSteps * 4
        .readsOffset = true
        let offset = .rangeOf(addr.b, false, false, {block}, MaxRange)
        return offset.high == 0 and offset.low < size - load.imm
    }

    // Accept fixed entry stores or one complete fill loop. The load
    // must come after the stores, in a different block they dominate.
    mtd readWrittenTable(table: *WrittenTable, writes: [..] const TableWrite)->bool
    {
        let place = .places[table.place]
        let width = sizeOf(table.type)
        for ref write in writes where write.target.object == .Variable and write.target.number == table.place
        {
            let inst   = ref .code[write.at]
            let target = write.target
            if inst.op != .Store or inst.type != table.type
            {
                return false
            }

            if table.filled != 0
            {
                if .checksBytes and .copiesByte(table, write)
                {
                    table.copied = true
                    continue
                }

                if write.block != table.overwriteBlock or table.overwrite != NoValue or
                   inst.a != table.primaryAddress or inst.imm != 0
                {
                    return false
                }

                table.overwrite = inst.b
                continue
            }

            if write.block != 0
            {
                if table.known != 0 or not .readTableLoop(table, write)
                {
                    return false
                }

                continue
            }

            let offset = target.offset - #wrap place.offset
            if place.size - 1 > TableWords * width or
               not target.isFixed or
               offset % width != 0 or
               offset >= place.size - 1
            {
                return false
            }

            let value = .constantOf(.beforeCopy(inst.b))
            if not value.isKnown
            {
                return false
            }

            let index = cast(u32, offset / width)
            table.known        |= 1_u64 << index
            table.words[index] = value.bits
        }

        return true
    }

    mtd isByteTableLoad(place, at: u32)->bool
    {
        let inst = ref .function!.code[at]
        if inst.op != .Load or inst.type != .I8
        {
            return false
        }

        let source = .finder.placeOf(.function, .places, inst)
        return source.object == .Variable and source.number == place
    }

    mtd writtenTable(place: u32, type: IrType, at: u32)->u32
    {
        for ref table, i in .written where table.place == place and table.type == type
        {
            return table.bytePaths and not .isByteTableLoad(place, at) ? NoValue : cast(u32, i)
        }

        if .written.count >= MaxTables or .checksBytes
        {
            return NoValue
        }

        let checksBytes = type == .I8 and .places[place].size - 1 <= TableWords and
                          not .readsOffset and .active.count == 0 and .assumed.count == 0
        if checksBytes ? not .findByteWrites(place) or not .isByteTableLoad(place, at) : not .findTableWrites()
        {
            return NoValue
        }

        .checksBytes = checksBytes
        defer .checksBytes = false
        let index = cast(u32, .written.count)
        .written.add(WrittenTable{place, type: type, bytePaths: checksBytes})
        var table = WrittenTable{place, type: type, bytePaths: checksBytes}
        if .readWrittenTable(ref table, checksBytes ? .byteWrites.toSlice() : .writes.toSlice())
        {
            .written[index] = table
        }

        return index
    }

    // Describes one field at the same offset in every record of an immutable table.
    mtd recordField(load: *const IrInst)->RecordField
    {
        if .places.count == 0 or not isInteger(load.type)
        {
            return {}
        }

        let address = .definitionOf(load.a)
        if not address or address.op != .Add
        {
            return {}
        }

        let base  = .definitionOf(address.a)
        let scale = .definitionOf(address.b)
        if not base or base.op != .GlobalAddress or base.detail != 1 or base.a == WholeData or
           not scale or scale.op != .Shl or scale.type != .I64
        {
            return {}
        }

        let bits  = .constantOf(scale.b)
        let place = KeptCode.findPlace(.places, base.imm)
        if not bits.isKnown or bits.bits >= 63 or place == NoValue or .places[place].offset != base.imm
        {
            return {}
        }

        let stride = 1_u64 << cast(u32, bits.bits)
        let width  = sizeOf(load.type)
        let bytes  = .places[place].size - 1
        if width > stride or load.imm > stride - width or bytes % stride != 0 or
           bytes > .data.count or base.imm > .data.count - bytes
        {
            return {}
        }

        let count = bytes / stride
        if count == 0 or count > TableWords
        {
            return {}
        }

        return {.beforeCopy(scale.a), base.imm + load.imm, base.imm, stride, count}
    }

    mtd readRecord(field: RecordField, index, width: u64)->u64
    {
        var bits = 0_u64
        Swag.memcpy(cast(*u8, ref bits), ref .data[field.first + index * field.stride], width)
        return bits
    }

    // Only the part of the index interval already established for this loop can
    // be narrowed by a test of a field. In particular, a load outside the table
    // cannot tell anything about the index.
    mtd recordSelectsIndex(name: u32, load: *const IrInst, question: Question, moment: Moment)->bool
    {
        if question.isLeast or question.base != NoValue or question.offset.high != 0 or .active.isEmpty()
        {
            return false
        }

        let field = .recordField(load)
        if field.count == 0 or field.index != question.value or .loop != NoValue
        {
            return false
        }

        for ref assumed in .active where assumed.value == field.index and
                                          assumed.base == NoValue and not assumed.isLeast and
                                          not assumed.isSigned and assumed.offset.high == 0 and
                                          assumed.offset.low < field.count
        {
            if assumed.offset.low <= question.offset.low
            {
                return true
            }

            var at = .names[name].facts
            while at != NoValue
            {
                let fact = ref .facts[at]
                at = fact.next
                if (fact.relation != .Equal and fact.relation != .Different) or not .holdsAt(fact, moment)
                {
                    continue
                }

                let target = fact.other == NoValue ? Folded{true, fact.bits} : .constantOf(fact.other)
                if not target.isKnown
                {
                    continue
                }

                var excluded = true
                for index in question.offset.low + 1 to assumed.offset.low
                {
                    let bits = .readRecord(field, index, sizeOf(load.type))
                    if (bits == target.bits) == (fact.relation == .Equal)
                    {
                        excluded = false
                        break
                    }
                }

                if excluded
                {
                    return true
                }
            }
        }

        return false
    }

    mtd provenRecordEnd(load: *const IrInst, moment: Moment, depth: u32)->Wide
    {
        let field = .recordField(load)
        if field.count == 0 or depth <= 1 or .loop != NoValue
        {
            return limitOf(.I64, false, false)
        }

        for ref active in .active where active.value == field.index and active.base == NoValue and
                                         not active.isLeast and not active.isSigned and
                                         active.offset.high == 0 and active.offset.low < field.count
        {
            return {active.offset.low * field.stride, 0}
        }

        if .readsOffset
        {
            return limitOf(.I64, false, false)
        }

        .readsOffset = true
        defer .readsOffset = false
        let question = Question{value: field.index, base: NoValue, offset: {field.count - 1, 0}}
        if .prove(question, moment, depth - 1)
        {
            return {(field.count - 1) * field.stride, 0}
        }

        return limitOf(.I64, false, false)
    }

    // A known test of one field can rule out records when loading another.
    mtd recordFilters(field: RecordField, moment: Moment, filters: [..] RecordFilter)->u32
    {
        if field.count == 0
        {
            return 0
        }

        var used = 0_u32
        var item = .names[field.index].maker
        while item != NoValue and used < filters.count
        {
            let name = .derived[item].name
            item = .derived[item].next
            let def = .definitionOf(name)
            if not def or def.op != .Load or .names[name].facts == NoValue or
               not .graph!.dominates(.names[name].block, moment.block)
            {
                continue
            }

            let other = .recordField(def)
            if other.base != field.base or other.count != field.count or other.stride != field.stride or other.index != field.index
            {
                continue
            }

            let first = used
            var at = .names[name].facts
            while at != NoValue
            {
                let fact = ref .facts[at]
                at = fact.next
                if (fact.relation != .Equal and fact.relation != .Different) or not .holdsAt(fact, moment)
                {
                    continue
                }

                let target = fact.other == NoValue ? Folded{true, fact.bits} : .constantOf(fact.other)
                if target.isKnown and fact.relation == .Equal
                {
                    filters[first] = {other, sizeOf(def.type), target.bits, true}
                    used = first + 1
                    break
                }

                if target.isKnown and used < filters.count
                {
                    filters[used] = {other, sizeOf(def.type), target.bits, false}
                    used += 1
                }
            }
        }

        return used
    }

    mtd recordReaches(index: u64, filters: [..] const RecordFilter)->bool
    {
        for ref filter in filters
        {
            if (.readRecord(filter.field, index, filter.width) == filter.bits) != filter.equal
            {
                return false
            }
        }

        return true
    }

    // On a selected arm, an immutable record can have only one value in a field.
    mtd foldRecords(function: *IrFunction, graph: *FlowGraph)->bool
    {
        if not .places.count or function.code.count > MaxTableCode
        {
            return false
        }

        var changed = false
        for block in graph.order
        {
            let home = function.blocks[block]
            for at in home.first until home.first + home.count where function.code[at].op == .Load and isInteger(function.code[at].type)
            {
                let load  = ref .code[at]
                let field = .recordField(load)
                if field.count == 0
                {
                    continue
                }

                var filters: [12] RecordFilter
                let used = .recordFilters(field, {block}, filters[until filters.count])
                if not used
                {
                    continue
                }

                .beginProof(MaxSteps)
                let end = .provenRecordEnd(load, {block}, MaxDepth)
                if end.high != 0 or end.low / field.stride >= field.count
                {
                    continue
                }

                var value: Folded
                for i in end.low / field.stride + 1 where .recordReaches(i, filters[until used])
                {
                    let bits = .readRecord(field, i, sizeOf(load.type))
                    if value.isKnown and bits != value.bits
                    {
                        value.isKnown = false
                        break
                    }

                    value = {true, bits}
                }

                if value.isKnown
                {
                    let inst = ref function.code[at]
                    deref inst = {op: .Const, dst: inst.dst, type: inst.type, imm: value.bits, position: inst.position}
                    changed = true
                }
            }
        }

        return changed
    }

    // A checked index can only fetch one of the known words in a table. Read all
    // possible entries, keeping a shifted index on the same field of every record.
    mtd tableBound(load: *const IrInst, isSigned, isLeast: bool, moment: Moment, depth: u32)->Wide
    {
        let limit   = limitOf(load.type, isSigned, isLeast)
        let address = .definitionOf(load.a)
        if not address or address.op != .Add
        {
            return limit
        }

        var base = .definitionOf(address.a)
        if base and base.op == .SlotAddress
        {
            return .localBound(load, address, base, isSigned, isLeast)
        }

        // A row at a fixed offset can be selected before the column.
        var displacement = load.imm
        if base and base.op == .Add
        {
            let row = .constantOf(base.b)
            if not row.isKnown or row.bits > Swag.U64.Max - displacement
            {
                return limit
            }

            displacement += row.bits
            base = .definitionOf(base.a)
        }

        // markConstants gives 1 only to data that has no addresses to fill in.
        if .places.count == 0 or
           not base or
           base.op != .GlobalAddress or
           base.detail > 1 or
           base.a == WholeData
        {
            return limit
        }

        let place = KeptCode.findPlace(.places, base.imm)
        if place == NoValue or base.detail == 1 and .places[place].offset != base.imm
        {
            return limit
        }

        let offset = base.imm - .places[place].offset
        let size   = .places[place].size - 1 - offset
        let width  = sizeOf(load.type)
        if size > .data.count or
           base.imm > .data.count - size or
           displacement >= size or
           width > size - displacement
        {
            return limit
        }

        var stride = 1_u64
        let scale  = .definitionOf(address.b)
        if scale and scale.op == .Shl
        {
            let bits = .constantOf(scale.b)
            if bits.isKnown and bits.bits < 64
            {
                stride <<= cast(u32, bits.bits)
            }
        }

        if base.detail == 0 and stride == 4 and load.type == .I32 and isSigned
        {
            let prefix = .prefixBound(load, place, isLeast, moment)
            if not isSame(limit, prefix)
            {
                return prefix
            }
        }

        var written = NoValue
        if base.detail == 0
        {
            // Bound the extra work per function. Require complete, aligned words
            // and keep the result local to the function, outside loop versioning.
            let bytes = .places[place].size - 1
            let block = .names[load.dst].block
            if .loop != NoValue or
               block == 0 or
               base.imm == 0 or
               not isInteger(load.type) or
               stride < width or
               (offset + displacement) % width != 0 or
               (bytes > TableWords * width and
                (load.type != .I32 or
                 not isSigned or
                 .readsOffset or
                 .assumed.count != 0 or
                 .active.count != 0)) or
               bytes % width != 0 or
               .code.count > MaxTableCode
            {
                return limit
            }

            let lastOp = .function!.terminatorOf(block).op
            if lastOp == .Trap or lastOp == .Return
            {
                return limit
            }

            written = .writtenTable(place, load.type, .names[load.dst].at)
            if written == NoValue or
               (.written[written].known == 0 and .written[written].source == NoValue) or
               .written[written].filled == block or
               not .graph!.dominates(.written[written].filled, block)
            {
                return limit
            }
        }

        var field: RecordField
        var last = .rangeOf(address.b, false, false, moment, depth - 1)
        if last.high != 0 or last.low > size - displacement - width
        {
            last = .provenRecordEnd(load, moment, MaxDepth)
            field = .recordField(load)
        }

        if last.high != 0 or last.low > size - displacement - width
        {
            return limit
        }

        if written != NoValue and .written[written].source != NoValue
        {
            let table = ref .written[written]
            .readsOffset = true
            defer .readsOffset = false
            let first = .rangeOf(table.source, true, isLeast, {table.filled}, MaxRange)
            if table.overwrite == NoValue
            {
                return first
            }

            let overwrite = .rangeOf(table.overwrite, true, isLeast, {table.overwriteBlock}, MaxRange)
            return nearest(first, overwrite, not isLeast)
        }

        if written != NoValue and .written[written].copied
        {
            let table = ref .written[written]
            let count = .places[place].size - 1
            let all = count == 64 ? Swag.U64.Max : (1_u64 << count) - 1
            if table.known != all or count > .entries
            {
                return limit
            }

            .entries -= cast(u32, count)
            var bound = limitOf(load.type, isSigned, not isLeast)
            for i in count
            {
                let value = numberOf(table.words[i], .I8, isSigned)
                if value.isBelow(bound) == isLeast
                {
                    bound = value
                }
            }

            return bound
        }

        let count = last.low / stride + 1
        if count > .entries
        {
            return limit
        }

        .entries -= cast(u32, count)
        var filters: [12] RecordFilter
        let used = .recordFilters(field, {.names[load.dst].block}, filters[until filters.count])
        if count * used > .entries
        {
            return limit
        }

        .entries -= cast(u32, count * used)
        var bound = limitOf(load.type, isSigned, not isLeast)
        var found = false
        for i in count where .recordReaches(i, filters[until used])
        {
            found = true
            var bits = 0_u64
            let at   = base.imm + displacement + i * stride
            if written != NoValue
            {
                let index = cast(u32, (at - .places[place].offset) / width)
                if not (.written[written].known & (1_u64 << index))
                {
                    return limit
                }

                bits = .written[written].words[index]
            }
            else
            {
                Swag.memcpy(cast(*u8, ref bits), ref .data[at], width)
            }

            let value = numberOf(bits, load.type, isSigned)
            if value.isBelow(bound) == isLeast
            {
                bound = value
            }
        }

        return found ? bound : limit
    }

    // Returns `c` when `def` is `x - x / c * c`, where `c` is positive, or zero.
    mtd divisorOfRest(def: *const IrInst)->u64
    {
        let product = def.op == .Sub ? .definitionOf(def.b) : null
        if not product or product.op != .Mul
        {
            return 0
        }

        let quotient = .definitionOf(product.a)
        let divisor  = .constantOf(product.b)
        if not quotient or
           (quotient.op != .DivS and quotient.op != .DivU) or
           quotient.a != def.a or
           not divisor.isKnown
        {
            return 0
        }

        let bits = .constantOf(quotient.b)
        return bits.isKnown and
               bits.bits == divisor.bits and
               not numberOf(bits.bits, def.type, true).isNegative() ? bits.bits : 0
    }

    // Returns the range of a sum that can wrap. One that takes a constant away never gets greater when it does not.
    mtd rangeOfDecrease(def: *const IrInst, bits: Folded, isSigned, isLeast: bool, moment: Moment, depth: u32)->Wide
    {
        let limit = limitOf(def.type, isSigned, isLeast)
        let added = def.op == .Add and bits.isKnown ? signedOf(bits.bits, def.type) : 0
        if added >= 0 or isSigned
        {
            return limit
        }

        let taken = Wide.of(added).negated()
        if .rangeOf(def.a, false, true, moment, depth - 1).isBelow(taken)
        {
            return limit
        }

        return .rangeOf(def.a, false, isLeast, moment, depth - 1).minus(taken)
    }

    // A nonzero integer divisor cannot increase the magnitude. If
    // both ends of its range have the same sign, use the smaller magnitude.
    mtd quotientBound(def: *const IrInst, isLeast: bool, moment: Moment)->Wide
    {
        .readsRatio = true
        defer .readsRatio = false
        const MaxDividendDepth = 10
        let first   = .rangeOf(def.a, true, true, moment, MaxDividendDepth)
        let last    = .rangeOf(def.a, true, false, moment, MaxDividendDepth)
        let size    = first.negated()
        let maximum = size.isBelow(last) ? last : size
        let limit   = limitOf(def.type, true, isLeast)
        if maximum.high != 0
        {
            return limit
        }

        var scale = .rangeOf(def.b, true, true, moment, MaxRange)
        if scale.isNegative()
        {
            scale = .rangeOf(def.b, true, false, moment, MaxRange).negated()
        }

        let by     = scale.high == 0 and scale.low != 0 ? scale.low : 1_u64
        let result = Wide{maximum.low / by, 0}

        // The signed minimum divided by -1 wraps to itself.
        return nearest(limit, isLeast ? result.negated() : result, isLeast)
    }

    mtd rangeOfSigned(def: *const IrInst, bits: Folded, isSigned, isLeast: bool, moment: Moment, depth: u32)->Wide
    {
        if not bits.isKnown and isSigned and def.op == .DivS and not .readsRatio
        {
            return .quotientBound(def, isLeast, moment)
        }

        let limit = limitOf(def.type, isSigned, isLeast)
        let least = .rangeOf(def.a, true, true, moment, depth - 1)
        let most  = .rangeOf(def.a, true, false, moment, depth - 1)
        let by    = signedOf(bits.bits, def.type)
        if not bits.isKnown or not isSigned and least.isNegative() or def.op != .ShrS and by <= 0
        {
            return limit
        }

        let end = cast #bit (s64, (isLeast ? least : most).low)
        switch def.op
        {
        case .ShrS:
            return Wide.of(end >> cast(u32, bits.bits))

        case .DivS:
            return Wide.of(end / by)

        default:
            if isLeast
            {
                return least.isNegative() ? nearest(Wide.of(1 - by), least, true) : Wide{}
            }

            return most.isNegative() ? Wide{} : nearest(Wide.of(by - 1), most, false)
        }
    }

    mtd rangeOfProduct(def: *const IrInst, isSigned: bool, moment: Moment, depth: u32)->ProductRange
    {
        // Ends of 31 bits, or of 63 bits with a small constant, cover what indices are made of.
        const Largest = 0x7FFF_FFFF_u64

        let a0 = .rangeOf(def.a, isSigned, true, moment, depth - 1)
        let a1 = .rangeOf(def.a, isSigned, false, moment, depth - 1)
        let b0 = .rangeOf(def.b, isSigned, true, moment, depth - 1)
        let b1 = .rangeOf(def.b, isSigned, false, moment, depth - 1)
        if not a0.isNegative() and not b0.isNegative() and a1.high == 0 and b1.high == 0
        {
            let most = Math.mulU64(a1.low, b1.low)
            let low  = Math.mulU64(a0.low, b0.low)
            return {most.hi <= Largest, Wide{low.lo, cast(s64, low.hi & Largest)}, Wide{most.lo, cast(s64, most.hi & Largest)}}
        }

        let bound = Wide.of(cast(s64, Largest) + 1)
        for end in [a0, a1, b0, b1] where bound.isBelow(end) or end.isBelow(bound.negated())
        {
            return {}
        }

        var result: #returntype
        for x in [a0, a1]
        {
            for y in [b0, b1]
            {
                let product = Wide.of(cast #bit (s64, x.low) * cast #bit (s64, y.low))
                result.least   = not result.isKnown or product.isBelow(result.least) ? product : result.least
                result.most    = not result.isKnown or result.most.isBelow(product) ? product : result.most
                result.isKnown = true
            }
        }

        // The opposite endpoints cannot occur together in a square.
        // Its mathematical lower bound is zero, even across a sign change.
        if def.a == def.b and result.least.isNegative()
        {
            result.least = {}
        }

        return result
    }

    mtd beforeCopy(value: u32)->u32
    {
        let def = .definitionOf(value)
        return def and def.op == .Copy ? def.a : value
    }

    // The value that must be nonzero to take this edge.
    mtd nonzeroInput(block, target: u32)->u32
    {
        let home = .function!.blocks[block]
        let jump = .code[home.first + home.count - 1]
        if jump.op != .Branch or jump.a == jump.b
        {
            return NoValue
        }

        let test = .definitionOf(jump.dst)
        if not test or test.op != (jump.a == target ? IrOp.Ne : IrOp.Eq)
        {
            return NoValue
        }

        let zero = .constantOf(test.b)
        return zero.isKnown and zero.bits == 0 ? .beforeCopy(test.a) : NoValue
    }

    // Returns the previous number when `step` clears one of its set bits.
    mtd clearsOne(step: *const IrInst)->u32
    {
        if step.op != .And
        {
            return NoValue
        }

        for operand in [step.a, step.b]
        {
            let other = operand == step.a ? step.b : step.a
            let minus = .definitionOf(other)
            if minus and
               (minus.op == .Add or minus.op == .Sub) and
               minus.a == operand and
               minus.type == step.type
            {
                let one = .constantOf(minus.b)
                if one.isKnown and (minus.op == .Add and one.bits == maskOf(step.type) or minus.op == .Sub and one.bits == 1)
                {
                    return operand
                }
            }
        }

        return NoValue
    }

    // Division, right shift, and clearing a set bit eventually reach zero.
    // Once the test sees zero, the loop cannot take another back edge.
    mtd dividedTurns(header, latch, back, at: u32)->u64
    {
        // A rotated loop may test the quotient at the latch itself.
        // At that point the current turn has not yet passed the test.
        let block = .function!.blocks[latch]
        let jump  = .code[block.first + block.count - 1]
        var next  = NoValue
        let live  = .nonzeroInput(latch, header)
        if let step = .definitionOf(live) where .clearsOne(step) != NoValue
        {
            next = live
        }
        if next == NoValue and
           jump.op == .Branch and
           jump.a != jump.b and
           (jump.a == header or jump.b == header)
        {
            let test = .definitionOf(jump.dst)
            if test and (test.op == .LtU or test.op == .LeU)
            {
                let bound  = .constantOf(jump.a == header ? test.a : test.b)
                let strict = jump.a == header ? test.op == .LtU : test.op == .LeU
                if bound.isKnown and (bound.bits != 0 or strict)
                {
                    next = .beforeCopy(jump.a == header ? test.b : test.a)
                }
            }
        }

        let testedAtLatch = next != NoValue
        if not testedAtLatch
        {
            let edges = .graph!.predecessorsOf(latch)
            if edges.count != 1
            {
                return Swag.U64.Max
            }

            next = .nonzeroInput(edges[0], latch)
        }

        let step = .definitionOf(next)
        if not step
        {
            return Swag.U64.Max
        }

        let clear = .clearsOne(step)
        if clear == NoValue and step.op != .DivU and step.op != .ShrU
        {
            return Swag.U64.Max
        }

        let input = clear == NoValue ? step.a : clear
        let value = .names[input]
        if value.block != header or
           value.input == NoValue or
           .beforeCopy(.inputs[value.input + back]) != next
        {
            return Swag.U64.Max
        }

        if clear != NoValue
        {
            // Zero cannot make another turn. Each preceding turn consumes one set bit.
            return sizeOf(step.type) * 8 - (not testedAtLatch and at == latch ? 2 : 1)
        }

        let bits = .constantOf(step.b)
        if not bits.isKnown or
           (step.op == .DivU ? bits.bits < 2 : bits.bits == 0 or bits.bits >= sizeOf(step.type) * 8)
        {
            return Swag.U64.Max
        }

        let radix = step.op == .ShrU ? 1_u64 << cast(u32, bits.bits) : bits.bits
        var count = 0_u64
        var left  = maskOf(step.type)
        while left >= radix
        {
            left  /= radix
            count += 1
        }

        // Only a test before the latch already excludes a zero quotient there.
        return not testedAtLatch and at == latch and count != 0 ? count - 1 : count
    }

    // A counter with a positive stride can test the last element of a group.
    // Count only completed turns, even when the first turn was unconditional.
    mtd backEdges(header, latch, back: u32, divisor: *u32)->u64
    {
        let block = .function!.blocks[latch]
        let jump  = .code[block.first + block.count - 1]
        if jump.op != .Branch or jump.a != header or jump.b == header
        {
            return Swag.U64.Max
        }

        let test = .definitionOf(jump.dst)
        if not test or test.b == NoValue or test.op != .LtS and test.op != .LtU
        {
            return Swag.U64.Max
        }

        var next   = .beforeCopy(test.a)
        let tested = .definitionOf(next)
        if not tested or tested.op != .Add or tested.a == NoValue
        {
            return Swag.U64.Max
        }

        var offset = 0_u64
        if .names[tested.a].input == NoValue
        {
            let extra = .constantOf(tested.b)
            if not extra.isKnown
            {
                return Swag.U64.Max
            }

            offset = extra.bits
            next   = .beforeCopy(tested.a)
        }

        let step = .definitionOf(next)
        if not step or step.op != .Add or step.type != tested.type or step.a == NoValue
        {
            return Swag.U64.Max
        }

        let index = .names[step.a]
        if index.block != header or index.input == NoValue or .beforeCopy(.inputs[index.input + back]) != next
        {
            return Swag.U64.Max
        }

        // Every turn must advance. Use the smallest stride to count turns
        // and the largest to rule out wrapping, even on the last turn.
        let max      = limitOf(step.type, test.op == .LtS, false).low
        let stride   = .constantOf(step.b)
        var least    = stride.bits
        var greatest = stride.bits
        if not stride.isKnown
        {
            let point = Moment{.names[next].block}
            let lower = .rangeOf(step.b, false, true, point, MaxRange)
            let upper = .rangeOf(step.b, false, false, point, MaxRange)
            if lower.high != 0 or upper.high != 0 or lower.low > upper.low
            {
                return Swag.U64.Max
            }

            least    = lower.low
            greatest = upper.low
        }

        if least == 0 or greatest > max or offset > max - greatest
        {
            return Swag.U64.Max
        }

        let initial = .constantOf(.beforeCopy(.inputs[index.input + (1 - back)]))
        if not initial.isKnown or initial.bits > max - greatest - offset
        {
            return Swag.U64.Max
        }

        let home = .names[test.b].block
        if home != header and .graph!.dominates(home, header)
        {
            deref divisor = test.b
        }

        let edge  = Moment{latch, header}
        let limit = .rangeOf(test.b, test.op == .LtS, false, edge, MaxRange)
        if limit.isNegative() or limit.low <= initial.bits + offset
        {
            return 0
        }

        // After a successful test, adding the stride to the tested value
        // must still fit. Otherwise wraparound could keep the loop running.
        if limit.low - 1 > max - greatest
        {
            return Swag.U64.Max
        }

        // A successful bound check on the counter can also cap completed
        // turns. The current turn can be the first to fail that check.
        let count = (limit.low - 1 - initial.bits - offset) / least
        let last  = .rangeOfInput(step.a, false, false, false, edge, MaxRange)
        return last.high == 0 and last.low < count ? last.low + 1 : count
    }

    // If different paths add nonnegative constants, the largest one
    // bounds the increase on any path. It cannot lower the initial sum.
    mtd constantStep(update, value: u32)->u64
    {
        let inst = .definitionOf(update)
        if not inst or inst.op != .Add or inst.a != value
        {
            return Swag.U64.Max
        }

        let part = .constantOf(inst.b)
        return part.isKnown and part.bits <= (maskOf(inst.type) >> 1) ? part.bits : Swag.U64.Max
    }

    // A branch can leave the accumulator alone or restore its starting value.
    // Either leaves at most the same number of updates since the last reset.
    mtd updateOnBackEdge(value, input, latch: u32, initial: Folded)->u32
    {
        if input == NoValue
        {
            return NoValue
        }

        let name = .names[input]
        if name.input == NoValue
        {
            return input
        }

        let header = .names[value].block
        if name.block == header or
           not .graph!.dominates(header, name.block) or
           not .graph!.dominates(name.block, latch)
        {
            return NoValue
        }

        var update = NoValue
        for i in .graph!.predecessorsOf(name.block).count
        {
            if .steps == 0
            {
                return NoValue
            }

            .steps -= 1
            let part = .beforeCopy(.inputs[name.input + i])
            if part == value
            {
                continue
            }

            if initial.isKnown
            {
                let reset = .constantOf(part)
                if reset.isKnown and reset.bits == initial.bits
                {
                    continue
                }
            }

            if part == NoValue
            {
                return NoValue
            }

            if update != NoValue and update != part
            {
                let left  = .constantStep(update, value)
                let right = .constantStep(part, value)
                if left == Swag.U64.Max or right == Swag.U64.Max
                {
                    return NoValue
                }

                if left >= right
                {
                    continue
                }
            }

            update = part
        }

        return update
    }

    // A rectangular traversal can carry one total through several loops.
    // Every enclosing latch must follow the end of the inner loop and carry
    // that same total. Other work before or after a row need not touch it.
    mtd countRows(seed, entry, input, latch: u32, initial: *Folded, count: *u64)->bool
    {
        const MaxOuterLoops = 4
        let graph = unwrap .graph
        var start = seed
        var from  = entry
        var last  = latch
        for _ in MaxOuterLoops
        {
            if start == NoValue or .names[start].input == NoValue
            {
                return false
            }

            let header = .names[start].block
            let paths  = graph.predecessorsOf(header)
            let end    = .function!.terminatorOf(last).b
            if paths.count != 2 or graph.predecessorsOf(end).count != 1 or
               not graph.dominates(header, from) or not graph.dominates(header, end)
            {
                return false
            }

            let back  = graph.dominates(end, paths[0]) ? 0_u32 : 1_u32
            let first = .names[start].input
            if not graph.dominates(end, paths[back]) or
               graph.dominates(header, paths[1 - back]) or
               .beforeCopy(.inputs[first + back]) != input
            {
                return false
            }

            var divisor = NoValue
            let rows    = .backEdges(header, paths[back], back, ref divisor)
            if rows == Swag.U64.Max
            {
                return false
            }

            // Only the last turn of the current row is still to be checked.
            let turns = Math.mulU64(rows + 1, deref count + 1)
            if turns.hi != 0
            {
                return false
            }

            deref count   = turns.lo - 1
            start         = .beforeCopy(.inputs[first + (1 - back)])
            deref initial = .constantOf(start)
            if initial.isKnown
            {
                return true
            }

            from = paths[1 - back]
            last = paths[back]
        }

        return false
    }

    // Recognize x / 2^k after lowering the correction for negative x.
    mtd feedbackShift(value, quotient: u32)->u32
    {
        let shift = .definitionOf(quotient)
        if not shift or shift.op != .ShrS
        {
            return 0
        }

        let width  = sizeOf(shift.type) * 8
        let bits   = .constantOf(shift.b)
        let biased = .definitionOf(shift.a)
        if not bits.isKnown or
           bits.bits == 0 or
           bits.bits >= width or
           not biased or
           biased.op != .Add or
           biased.a != value
        {
            return 0
        }

        let correction = .definitionOf(biased.b)
        if not correction or
           correction.op != .ShrU or
           .constantOf(correction.b).bits != width - bits.bits
        {
            return 0
        }

        let sign = .definitionOf(correction.a)
        return sign and sign.op == .ShrS and sign.a == value and .constantOf(sign.b).bits == width - 1 ? cast(u32, bits.bits) : 0
    }

    // From zero, x += sample - x / d stays in [-m*d, m*d] when |sample| <= m.
    // The function x - trunc(x / d) is nondecreasing. At both ends it
    // leaves exactly m units for the sample.
    mtd feedbackBound(value, change: u32, moment: Moment, isLeast: bool)->Wide
    {
        let limit = limitOf(.names[value].type, true, isLeast)
        let delta = .definitionOf(change)
        if not delta or delta.op != .Sub
        {
            return limit
        }

        let shift = .feedbackShift(value, delta.b)
        if shift == 0
        {
            return limit
        }

        return .feedbackLimit(delta.a, shift, moment, isLeast, isDamped: false)
    }

    // When the sample is added before damping, keep m * (d - 1) at the
    // loop header. Adding a sample reaches at most m * d and subtracting
    // the truncated quotient brings both ends back into that interval.
    mtd feedbackLimit(sample, shift: u32, moment: Moment, isLeast, isDamped: bool)->Wide
    {
        let type      = .names[sample].type
        let limit     = limitOf(type, true, isLeast)
        let lower     = .rangeOf(sample, true, true, moment, MaxRange)
        let upper     = .rangeOf(sample, true, false, moment, MaxRange)
        let magnitude = nearest(lower.negated(), upper, true)
        if magnitude.high != 0 or magnitude.low > (maskOf(type) >> 1) >> shift
        {
            return limit
        }

        let bound = Wide{(magnitude.low << shift) - (isDamped ? magnitude.low : 0), 0}
        return isLeast ? bound.negated() : bound
    }

    // A sum at a loop header consists of its initial value and at most one addition per
    // completed turn. Check both ends of a signed sum: wrapping below its
    // smallest value would also invalidate the upper bound.
    mtd sumBound(value: u32, isSigned, isLeast: bool, result = NoValue, at = NoValue)->Wide
    {
        let name  = .names[value]
        let limit = limitOf(name.type, isSigned, isLeast)
        let graph = unwrap .graph
        let paths = graph.predecessorsOf(name.block)
        if paths.count != 2 or .findsSum or .active.count != 0 or .loop != NoValue
        {
            return limit
        }

        let back  = graph.dominates(name.block, paths[0]) ? 0_u32 : 1_u32
        let latch = paths[back]
        if not graph.dominates(name.block, latch) or graph.dominates(name.block, paths[1 - back])
        {
            return limit
        }

        let seed    = .beforeCopy(.inputs[name.input + (1 - back)])
        var initial = .constantOf(seed)
        let input   = .beforeCopy(.inputs[name.input + back])
        let update  = .updateOnBackEdge(value, input, latch, initial)
        let sum     = .definitionOf(update)
        if not sum or sum.op != .Add and sum.op != .Sub
        {
            return limit
        }

        // A nonnegative count tested before each turn stays positive
        // inside the loop when every turn subtracts one.
        if sum.op == .Add and
           sum.a == value and
           update == input and
           result == NoValue and
           seed != NoValue and
           not .readsChoice and
           .assumed.count == 0 and
           .constantOf(sum.b).bits == maskOf(sum.type) and
           .nonzeroInput(latch, name.block) == input and
           .nonzeroInput(paths[1 - back], name.block) == seed
        {
            .readsChoice = true
            defer .readsChoice = false
            let home = Moment{paths[1 - back]}
            if not .rangeOf(seed, true, true, home, MaxRange).isNegative()
            {
                return isLeast ? Wide{1, 0} : .rangeOf(seed, true, false, home, MaxRange)
            }
        }

        .findsSum = true
        defer .findsSum = false
        if sum.op == .Sub and isSigned and initial.isKnown and initial.bits == 0 and update == input
        {
            let added = .definitionOf(sum.a)
            let shift = .feedbackShift(sum.a, sum.b)
            if shift and
               added and
               added.op == .Add and
               added.a == value and
               (result == NoValue or result == sum.a or result == update)
            {
                return .feedbackLimit(added.b, shift, Moment{.names[sum.a].block}, isLeast, isDamped: result != sum.a)
            }
        }

        if sum.op != .Add or sum.a != value and sum.b != value
        {
            return limit
        }

        if isSigned and
           initial.isKnown and
           initial.bits == 0 and
           update == input and
           sum.a == value and
           (result == NoValue or result == update)
        {
            let bound = .feedbackBound(value, sum.b, Moment{.names[update].block}, isLeast)
            if not isSame(bound, limit)
            {
                return bound
            }
        }

        if result != NoValue
        {
            return limit
        }

        var divisor = NoValue
        var count   = .backEdges(name.block, latch, back, ref divisor)
        if count == Swag.U64.Max and initial.isKnown
        {
            divisor = NoValue
            count   = .dividedTurns(name.block, latch, back, at)
        }

        if count == Swag.U64.Max
        {
            return limit
        }

        let nested = not initial.isKnown
        if nested
        {
            if not .countRows(seed, paths[1 - back], input, latch, ref initial, ref count)
            {
                return limit
            }

            // A division can scale one row without bounding all rows.
            divisor = NoValue
        }

        // An optional update need not dominate the latch, and the end
        // of a row does not take the inner back edge. Use the update site.
        let moment = update == input and not nested ? Moment{latch, name.block} : Moment{.names[update].block}
        let part   = sum.a == value ? sum.b : sum.a
        let start  = numberOf(initial.bits, name.type, isSigned)

        // Each of at most n - 1 completed turns adds floor(k / n).
        // The divisor must be the same throughout the loop.
        let step  = .definitionOf(part)
        let scale = divisor != NoValue and step and step.op == .DivU and step.b == divisor ? .constantOf(step.a) : Folded{}

        var answer = limit
        for lower in [false, true] where isSigned or not lower
        {
            // Only a turn that takes this edge contributes. Never assume that the
            // accumulator grows, even when its range points in one direction.
            let each      = .rangeOf(part, isSigned, lower, moment, MaxRange)
            let magnitude = lower ? each.negated() : each
            var product   = Math.mulU64(count, magnitude.isNegative() ? 0 : magnitude.low)
            if not lower and
               scale.isKnown and
               scale.bits > 0 and
               (product.hi != 0 or product.lo >= scale.bits)
            {
                product.hi = 0
                product.lo = scale.bits - 1
            }

            if product.hi != 0 or magnitude.high > 0
            {
                return limit
            }

            let delta = Wide{product.lo, 0}
            let end   = lower ? start.minus(delta) : start.plus(delta)
            let edge  = limitOf(name.type, isSigned, lower)
            if lower ? end.isBelow(edge) : edge.isBelow(end)
            {
                return limit
            }

            if lower == isLeast
            {
                answer = end
            }
        }

        return answer
    }

    // Finds the range of a merge from what is known on each way to it.
    //
    // A way that tells nothing, such as the end of a turn, can still give a number that the merge has to be compared with:
    // the first value of the counter, or the one that ends the loop.
    mtd rangeOfMerge(value: u32, isSigned, isLeast: bool, depth: u32)->Wide
    {
        // Choices made now need not hold on a previous turn.
        let first = .firstNow
        .firstNow = cast(u32, .assumed.count)
        defer .firstNow = first

        let name  = .names[value]
        let limit = limitOf(name.type, isSigned, isLeast)
        if not isLeast or isSigned
        {
            let bound = .sumBound(value, isSigned, isLeast)
            if not isSame(bound, limit)
            {
                return bound
            }
        }

        var end    = limit
        var isSure = true
        var isAny  = false
        for source, i in .graph!.predecessorsOf(name.block)
        {
            let input = .inputs[name.input + i]
            if input == NoValue
            {
                return limit
            }

            let moment = Moment{source, name.block}
            var found  = .rangeOfInput(input, isSigned, isLeast, false, moment, depth - 1)

            // Follow a sum or difference on the incoming edge of a choice.
            // Skip back edges and limit the search to one choice at a time.
            if isSigned and
               depth > 1 and
               not .readsChoice and
               not .graph.dominates(name.block, source)
            {
                let part = .beforeCopy(input)
                let def  = .definitionOf(part)
                if def and (def.op == .Add or def.op == .Sub)
                {
                    .readsChoice = true
                    found = nearest(found, .rangeOf(part, true, isLeast, moment, depth - 1), isLeast)
                    .readsChoice = false
                }
            }

            if isSame(found, limit)
            {
                isSure = false
                found  = .rangeOfInput(input, isSigned, isLeast, true, moment, depth - 1)
                if isSame(found, limit)
                {
                    continue
                }
            }

            end   = not isAny or end.isBelow(found) != isLeast ? found : end
            isAny = true
        }

        if isSure or not isAny
        {
            return end
        }

        let isProven = .withoutNeeds(.prove(Question{value, NoValue, isSigned, false, isLeast, end}, Moment{name.block}, MaxDepth))
        return isProven ? end : limit
    }

    // Returns the range of a value on the way to a merge, from its facts, constants and unsigned high words.
    //
    // With `isGuess`, it returns instead the number before the one that the value is not, which has to be proven.
    mtd rangeOfInput(value: u32, isSigned, isLeast, isGuess: bool, moment: Moment, depth: u32)->Wide
    {
        let type = .names[value].type
        let bits = .constantOf(value)
        if bits.isKnown
        {
            return numberOf(bits.bits, type, isSigned)
        }

        var best = limitOf(type, isSigned, isLeast)
        var at   = .names[value].facts
        while at != NoValue
        {
            let fact  = ref .facts[at]
            var bound = boundOf(fact.relation)
            at = fact.next
            if isGuess and fact.relation == .Different
            {
                bound = {true, isSigned, isLeast, isLeast ? 1 : -1}
            }

            if not bound.isOrder or
               bound.isLeast != isLeast or
               bound.isSigned != isSigned and
               isLeast == isSigned or
               not .holdsAt(fact, moment)
            {
                continue
            }

            let number = fact.other == NoValue
                         ? numberOf(fact.bits, type, bound.isSigned)
                         : .rangeOf(fact.other, bound.isSigned, isLeast, moment, Swag.min(depth, 2))
            best = nearest(best, number.plus(Wide.of(bound.offset)), isLeast)
        }

        let def = .definitionOf(value)

        // A remainder can feed the high word on the next turn. Evaluate
        // it at the incoming edge, before the next low word is combined.
        if def and not isSigned and not isLeast and (def.op == .RemU or def.op == .Shl)
        {
            best = nearest(best, .rangeOf(value, false, false, moment, depth), false)
        }

        return def and def.op == .Copy and def.a != NoValue
               ? nearest(best, .rangeOfInput(def.a, isSigned, isLeast, isGuess, moment, depth), isLeast)
               : best
    }
}

// Returns the end that says more: the smallest one, or the greatest one for `isLeast`.
#[Swag.Inline]
private func nearest(a, b: Wide, isLeast: bool)->Wide => a.isBelow(b) == isLeast ? b : a

private func isSame(a, b: Wide)->bool => a.low == b.low and a.high == b.high
