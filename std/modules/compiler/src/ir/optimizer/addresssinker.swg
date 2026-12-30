#global internal

using Core

// Computes an address again where it is used, when several blocks computed it the same way.
//
// `while a[i] < p` tests before its loop and at the end of it, so the address of `a[i]` has two
// definitions, that what follows the loop reads. No processor instruction can then hold the sum itself:
// each turn computes it in a register before it can read. The sum is cheap, so it goes back in each
// access, as long as nothing has changed `i` since.
struct AddressSinker
{
    private
    {
        writes:  Array!{u32}     // Number of definitions of each value
        at:      Array!{u32}     // Last definition of each one seen so far, plus one
        bit:     Array!{u32}     // Index in `sums` of each address, or `NoValue`
        changes: Array!{u64}     // Sums that each value is a part of, as bits
        sums:    Array!{AddressSum}
        current: Array!{u64}     // Sums that hold at the end of each block
        code:    Array!{IrInst}
    }
}

// Holds `base + (index << shift)`, or `base + index` when nothing shifts it.
private struct AddressSum
{
    value: u32     // The address
    base:  u32     // NoValue for just the scaled index
    index: u32
    shift: u32 = NoValue     // Value that holds the count
}

private const MaxSums = 64

impl AddressSinker
{
    // Rewrites `function`, and tells whether an address was computed again. `graph` must be built.
    mtd run(function: *IrFunction, graph: *const FlowGraph)->bool
    {
        if not .findSums(function)
        {
            return false
        }

        .solve(function, graph)
        let isKept = .findKept(function, graph)
        for i in .sums.count
        {
            if isKept & 1_u64 << cast(u32, i) != 0
            {
                .bit[.sums[i].value] = NoValue
            }
        }

        if cast(u32, Math.countOnes(isKept)) == .sums.count
        {
            return false
        }

        .rebuild(function)
        return true
    }
}

private impl AddressSinker
{
    // Finds the values that have several definitions, all of the same sum.
    mtd findSums(function: *IrFunction)->bool
    {
        reset(ref .writes, function.values.count, 0)
        for i in function.paramCount
        {
            .writes[i] = 1
        }

        for ref inst in function.code where writesValue(inst)
        {
            .writes[inst.dst] += 1
        }

        // Most functions have no such value.
        var found = false
        for ref inst in function.code where (inst.op == .Add or inst.op == .Shl) and inst.type == .I64 and .writes[inst.dst] > 1
        {
            found = true
            break
        }

        if not found
        {
            return false
        }

        reset(ref .bit, function.values.count, NoValue)
        reset(ref .at, function.values.count, 0)
        .sums.clear()
        var refused = 0_u64
        for ref block in function.blocks
        {
            for i in block.first until block.first + block.count
            {
                let inst = ref function.code[i]
                if not writesValue(inst)
                {
                    continue
                }

                if .writes[inst.dst] > 1 and inst.type == .I64
                {
                    var sum: AddressSum
                    let isSum = .readSum(function, inst, block.first, i, ref sum)
                    let known = .bit[inst.dst]
                    if known == NoValue
                    {
                        // Its first definition says what the other ones must be.
                        if isSum and .sums.count < MaxSums
                        {
                            .bit[inst.dst] = cast(u32, .sums.count)
                            .sums.add(sum)
                        }
                        else
                        {
                            .bit[inst.dst] = MaxSums
                        }
                    }
                    else if known < MaxSums and
                            not (isSum and
                                 sum.base == .sums[known].base and
                                 sum.index == .sums[known].index and
                                 sum.shift == .sums[known].shift)
                    {
                        refused |= 1_u64 << known
                    }
                }

                .at[inst.dst] = i + 1
            }
        }

        // A parameter has a value before any of its definitions.
        reset(ref .changes, function.values.count, 0)
        var kept = 0_u32
        for i in .sums.count
        {
            let sum = .sums[i]
            if refused & 1_u64 << cast(u32, i) != 0 or sum.value < function.paramCount
            {
                .bit[sum.value] = NoValue
                continue
            }

            let mask = 1_u64 << kept
            if sum.base != NoValue
            {
                .changes[sum.base] |= mask
            }

            .bit[sum.value]     = kept
            .changes[sum.index] |= mask
            .sums[kept]         = sum
            kept                += 1
        }

        .sums.resize(kept)
        for ref it in .bit where deref it == MaxSums
        {
            deref it = NoValue
        }

        return kept != 0
    }

    // A scaled index can serve several arrays. Each sum can include the shift.
    mtd readScale(function: *IrFunction, inst: *const IrInst, first, i: u32, sum: *AddressSum)->bool
    {
        var shift = inst
        var index = inst.a
        if inst.op == .Copy
        {
            // The loop can start with copies of both the index and its shift.
            // Consecutive definitions keep them in the same block, so they agree on every path.
            let at = .at[inst.a]
            if not at or .writes[inst.a] != 1 or i == first
            {
                return false
            }

            shift = ref function.code[at - 1]
            let copy = ref function.code[i - 1]
            if shift.op != .Shl or
               copy.op != .Copy or
               copy.a != shift.a or
               .writes[shift.a] != 1 or
               .at[shift.a] + 1 != at
            {
                return false
            }

            index = copy.dst
        }

        let at = .at[shift.b]
        if index != inst.dst and
           .writes[shift.b] == 1 and
           at and
           function.code[at - 1].op == .Const and
           function.code[at - 1].imm <= 3
        {
            deref sum = {value: inst.dst, base: NoValue, index: index, shift: shift.b}
            return true
        }

        return false
    }

    // Reads the sum that `inst`, in the block that starts at `first`, writes.
    mtd readSum(function: *IrFunction, inst: *const IrInst, first, i: u32, sum: *AddressSum)->bool
    {
        if inst.op == .Shl or inst.op == .Copy
        {
            return .readScale(function, inst, first, i, sum)
        }

        if inst.op != .Add or inst.a == inst.dst or inst.b == inst.dst
        {
            return false
        }

        deref sum = {value: inst.dst, base: inst.a, index: inst.b}
        let at = .at[inst.b]
        if .writes[inst.b] == 1 and at > first
        {
            // The index must not have changed since the shift, whose count is a constant.
            let shift = ref function.code[at - 1]
            if shift.op == .Shl and .writes[shift.b] == 1 and .at[shift.a] < at and shift.a != inst.dst
            {
                let count = .at[shift.b]
                if count != 0 and function.code[count - 1].op == .Const
                {
                    sum.index = shift.a
                    sum.shift = shift.b
                }
            }
        }

        // Anything else has nothing to fold.
        return sum.shift != NoValue or .writes[inst.b] > 1
    }

    // Follows the sums that hold through `block`, from its start.
    mtd follow(inst: *const IrInst, held: *u64)
    {
        if writesValue(inst)
        {
            deref held &= ~.changes[inst.dst]
            if .bit[inst.dst] != NoValue
            {
                deref held |= 1_u64 << .bit[inst.dst]
            }
        }
    }

    mtd heldAtStart(graph: *const FlowGraph, block: u32)->u64
    {
        var held = block == 0 ? 0 : Swag.U64.Max
        for before in graph.predecessorsOf(block)
        {
            held &= .current[before]
        }

        return held
    }

    mtd solve(function: *IrFunction, graph: *const FlowGraph)
    {
        reset(ref .current, function.blocks.count, Swag.U64.Max)
        var changed = true
        while changed
        {
            changed = false
            for block in graph.order
            {
                let range = function.blocks[block]
                var held  = .heldAtStart(graph, block)
                for ref inst in rangeOf(ref function.code, range.first, range.count)
                {
                    .follow(inst, ref held)
                }

                if held != .current[block]
                {
                    .current[block] = held
                    changed         = true
                }
            }
        }
    }

    // Finds the addresses that something else than an access reads, or reads once a part has changed.
    mtd findKept(function: *IrFunction, graph: *const FlowGraph)->u64
    {
        var kept = 0_u64
        for block in graph.order
        {
            let range = function.blocks[block]
            var held  = .heldAtStart(graph, block)
            for i in range.first until range.first + range.count
            {
                let inst     = ref function.code[i]
                let isAccess = inst.op == .Load or inst.op == .Store
                visitReads(function, inst)
                {
                    let bit = .bit[deref operand]
                    if bit != NoValue
                    {
                        let fits = .sums[bit].base == NoValue ? inst.op == .Add : isAccess and operand == ref inst.a
                        if not fits or held & 1_u64 << bit == 0
                        {
                            kept |= 1_u64 << bit
                        }
                    }
                }

                .follow(inst, ref held)
            }
        }

        return kept
    }

    mtd rebuild(function: *IrFunction)
    {
        .code.clear()
        for ref block in function.blocks
        {
            let first = cast(u32, .code.count)
            for i in block.first until block.first + block.count
            {
                var inst = function.code[i]
                if inst.op == .Add and inst.type == .I64
                {
                    visitReads(function, ref inst)
                    {
                        let bit = .bit[deref operand]
                        if bit != NoValue and .sums[bit].base == NoValue
                        {
                            let sum    = .sums[bit]
                            let scaled = function.addValue(.I64)
                            .code.add(IrInst{op: .Shl, type: .I64, dst: scaled, a: sum.index, b: sum.shift, position: inst.position})
                            deref operand = scaled
                        }
                    }
                }
                else if (inst.op == .Load or inst.op == .Store) and .bit[inst.a] != NoValue
                {
                    let sum   = .sums[.bit[inst.a]]
                    var index = sum.index
                    if sum.shift != NoValue
                    {
                        index = function.addValue(.I64)
                        .code.add(IrInst{op: .Shl, type: .I64, dst: index, a: sum.index, b: sum.shift, position: inst.position})
                    }

                    let address = function.addValue(.I64)
                    .code.add(IrInst{op: .Add, type: .I64, dst: address, a: sum.base, b: index, position: inst.position})
                    inst.a = address
                }

                // The dead definitions of the address go away with what they alone read.
                .code.add(inst)
            }

            deref block = IrBlock{first, cast(u32, .code.count) - first}
        }

        swap(ref function.code, ref .code)
    }
}
