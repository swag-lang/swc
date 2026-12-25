#global internal

using Core

// Puts the products of a sum of floats after its other terms, for a device.
//
// ```text
// a = x * y                 a = x * y
// b = z * w                 b = z * w
// s = a + b                 s = c + a
// t = s + c                 t = s + b
// ```
//
// A device has one operation for a product and the sum that follows it. On the left, `a` is computed alone and `c` is
// added alone. On the right, each product goes with a sum. A driver only finds some of these orders.
//
// The result can differ by a rounding, as when a product and a sum are fused. `#[Swag.StrictFloat]` keeps the order.
struct SumOrderer
{
    private
    {
        reads:    Array!{u32}      // Number of times that the code reads each value
        writes:   Array!{u32}      // Number of instructions that write each value
        places:   Array!{u32}      // Instruction that writes each value, or `NoValue`
        isPart:   Array!{bool}     // Sums that another one holds
        sums:     Array!{u32}      // Instructions of the current sum, in ascending order
        terms:    Array!{Term}     // What it adds
        ordered:  Array!{Term}
        products: u32     // Number of its products
        fused:    u32     // Number of its instructions that add one
    }
}

private struct Term
{
    value:     u32
    isTaken:   bool     // Taken from the sum
    isProduct: bool     // A product that nothing else reads
}

private const MaxTerms = 32_u64

impl SumOrderer
{
    // Changes the sums of `function`, and tells whether there were some to change.
    mtd run(function: *IrFunction)->bool
    {
        .describe(function)
        var changed = false
        for block in function.blocks
        {
            var at = block.first + block.count
            while at != block.first
            {
                at -= 1
                let inst = ref function.code[at]
                if not isSum(inst) or .writes[inst.dst] != 1 or .isPart[inst.dst]
                {
                    continue
                }

                .sums.clear()
                .terms.clear()
                .products = 0
                .fused    = 0
                .gather(function, block.first, at, false)
                .sums.sort()

                // Without another term, one product has to be computed alone.
                if .products > .fused and .products < .terms.count and not .isChanged(function)
                {
                    .orderTerms()
                    .write(function, block.first)
                    changed = true
                }
            }
        }

        return changed
    }
}

private func isSum(inst: *const IrInst)->bool => (laneOpOf(inst) == .AddF or laneOpOf(inst) == .SubF) and not isRounded(inst)

private impl SumOrderer
{
    mtd describe(function: *IrFunction)
    {
        let count = function.values.count
        reset(ref .reads, count, 0)
        reset(ref .writes, count, 0)
        reset(ref .places, count, NoValue)
        reset(ref .isPart, count, false)
        for ref inst, i in function.code
        {
            if writesValue(inst)
            {
                .writes[inst.dst] += 1
                .places[inst.dst] = cast(u32, i)
            }

            visitReads(function, inst)
            {
                .reads[deref operand] += 1
            }

            // An operation on lanes that has no third operand reads its first one there.
            if inst.op == .Each and inst.imm == inst.a
            {
                .reads[inst.a] -= 1
            }
        }
    }

    // Finds the terms of the sum at `at`, in the block that starts at `first`.
    mtd gather(function: *IrFunction, first, at: u32, isTaken: bool)
    {
        let inst  = ref function.code[at]
        var fuses = false
        for value, side in [inst.a, inst.b]
        {
            let isLess = isTaken != (side == 1 and laneOpOf(inst) == .SubF)
            let place  = .places[value]
            var term   = Term{value, isLess}
            if place != NoValue and .writes[value] == 1 and .reads[value] == 1
            {
                let made = ref function.code[place]
                if isSum(made) and place >= first and place < at and .sums.count < MaxTerms
                {
                    .isPart[value] = true
                    .gather(function, first, place, isLess)
                    continue
                }

                term.isProduct = laneOpOf(made) == .MulF and not isRounded(made)
            }

            .terms.add(term)
            .products += term.isProduct ? 1 : 0
            fuses     = fuses or term.isProduct
        }

        .fused += fuses ? 1 : 0
        .sums.add(at)
    }

    // Tells whether a term is a variable that the code writes between the instructions of the sum.
    mtd isChanged(function: *IrFunction)->bool
    {
        for term in .terms where .writes[term.value] > 1
        {
            for ref inst in function.code[.sums[0] to .sums.back()]
            {
                if writesValue(inst) and inst.dst == term.value
                {
                    return true
                }
            }
        }

        return false
    }

    // Puts the products last. The first term is one that is added, a product only when the others are all taken.
    mtd orderTerms()
    {
        var head = NoValue
        for term, i in .terms where not term.isTaken and (head == NoValue or .terms[head].isProduct and not term.isProduct)
        {
            head = cast(u32, i)
        }

        .ordered.clear()
        .ordered.add(.terms[head])
        for isProduct in [false, true]
        {
            for term, i in .terms where term.isProduct == isProduct and i != head
            {
                .ordered.add(term)
            }
        }
    }

    // Writes the sum with its terms in their new order.
    //
    // Each instruction stays where it is when it can. It moves just before the next one when a term that it adds, or that
    // one before it adds, comes later.
    mtd write(function: *IrFunction, first: u32)
    {
        var i = cast(u32, .sums.count)
        while i != 0
        {
            i -= 1
            var after = first
            for term in .ordered[0 to i + 1] where .writes[term.value] == 1
            {
                let place = .places[term.value]
                after = place >= first ? Swag.max(after, place + 1) : after
            }

            if i + 1 < .sums.count and after > .sums[i]
            {
                .move(function, .sums[i], .sums[i + 1] - 1)
                .sums[i] = .sums[i + 1] - 1
            }
        }

        var sum = .ordered[0].value
        for at, step in .sums
        {
            let inst     = ref function.code[at]
            let term     = .ordered[step + 1]
            let op: IrOp = term.isTaken ? .SubF : .AddF
            if inst.op == .Each
            {
                inst.detail = cast(u32, op)
                inst.imm    = sum
            }
            else
            {
                inst.op = op
            }

            inst.a = sum
            inst.b = term.value
            sum    = inst.dst
        }
    }

    // Moves an instruction down to `last`.
    mtd move(function: *IrFunction, from, last: u32)
    {
        let moved = function.code[from]
        for at in from until last
        {
            let inst = function.code[at + 1]
            function.code[at] = inst
            if writesValue(ref inst)
            {
                .places[inst.dst] = at
            }
        }

        function.code[last] = moved
        .places[moved.dst]  = last
    }
}
