#global #[Swag.StrictSafety]
#global internal

using Core

// Finds the total that [[Compiler.RecursionRemover]] adds to a function, when all its calls add to it.
//
// Such a function starts with an empty total, merges something with it, and returns it merged with a
// last value. A copy of the function put in place of a call can then use the total of its caller,
// instead of filling its own and merging both.
struct RecursionTotal
{
    value: u32 = NoValue     // Variable that holds the total, or `NoValue`

    private
    {
        merge:  IrOp
        writes: Array!{u32}
        reads:  Array!{u32}
    }
}

impl RecursionTotal
{
    // Looks for the total of function `index`.
    mtd find(function: *IrFunction, index: u32)
        where ends .reads
        where ends .writes
    {
        .value = .candidateOf(function)
        if .value == NoValue
        {
            return
        }

        reset(ref .writes, function.values.count, 0)
        reset(ref .reads, function.values.count, 0)
        for ref inst in function.code
        {
            visitReads(function, inst)
            {
                .reads[deref operand] += 1
            }

            if writesValue(inst)
            {
                .writes[inst.dst] += 1
            }
        }

        for ref block, i in function.blocks
        {
            if not .isValidBlock(function, block, index, i == 0)
            {
                .value = NoValue
                return
            }
        }
    }

    // Prepares the calls to be replaced: their result will already hold the total.
    mtd absorbCalls(function: *IrFunction, index: u32)
    {
        for ref block in function.blocks
        {
            var result = NoValue
            for at in block.first until block.first + block.count
            {
                let inst = ref function.code[at]
                if inst.op == .Call and inst.a == index
                {
                    result = inst.dst
                }
                else if result != NoValue and .mergesTotal(inst) and .otherOf(inst) == result
                {
                    deref inst = IrInst{op: .Copy, type: inst.type, dst: .value, a: result, b: NoValue, position: inst.position}
                    result     = NoValue
                }
            }
        }
    }
}

private impl RecursionTotal
{
    // Reads the total in the first value returned.
    mtd candidateOf(function: *IrFunction)->u32
    {
        for ref block in function.blocks where block.count >= 2
        {
            let last  = ref function.code[block.first + block.count - 1]
            let inner = ref function.code[block.first + block.count - 2]
            if last.op != .Return
            {
                continue
            }

            if last.type == .Void or inner.dst != last.a or not canMerge(inner.op)
            {
                return NoValue
            }

            .merge = inner.op
            let start = function.blocks[0]
            for at in start.first until start.first + start.count
            {
                let inst = ref function.code[at]
                if inst.op == .Const and
                   inst.imm == (identityOf(.merge) & maskOf(inst.type)) and
                   (inst.dst == inner.a) != (inst.dst == inner.b)
                {
                    return inst.dst
                }
            }

            return NoValue
        }

        return NoValue
    }

    mtd mergesTotal(inst: *const IrInst)->bool
    {
        return inst.op == .merge and (inst.a == .value) != (inst.b == .value)
    }

    // Returns what `inst` merges with the total.
    mtd otherOf(inst: *const IrInst)->u32 => inst.a == .value ? inst.b : inst.a

    // Tells whether `block` only uses the total as expected.
    mtd isValidBlock(function: *IrFunction, block: IrBlock, index: u32, isEntry: bool)->bool
    {
        var result = NoValue     // Result of a call that the total still has to receive
        for at in block.first until block.first + block.count
        {
            let inst = ref function.code[at]
            if writesValue(inst) and inst.dst == .value
            {
                // The entry has no predecessor, so the total starts empty and is never emptied again.
                let isStart = isEntry and inst.op == .Const and inst.imm == (identityOf(.merge) & maskOf(inst.type))
                if isStart
                {
                    continue
                }

                if not .mergesTotal(inst) or result != NoValue and .otherOf(inst) != result
                {
                    return false
                }

                result = NoValue
                continue
            }

            if inst.op == .Call and inst.a == index
            {
                let isOnce = inst.dst != NoValue and .writes[inst.dst] == 1 and .reads[inst.dst] == 1
                if result != NoValue or not isOnce
                {
                    return false
                }

                result = inst.dst
            }

            if inst.op == .Return
            {
                let inner = ref function.code[at - 1]
                return result == NoValue and
                       at != block.first and
                       .mergesTotal(inner) and
                       inner.dst == inst.a and
                       .writes[inst.a] == 1 and
                       .reads[inst.a] == 1
            }

            // Only the value returned can read the total otherwise.
            let next     = at + 1 < block.first + block.count ? ref function.code[at + 1] : inst
            let isResult = .mergesTotal(inst) and next.op == .Return and next.a == inst.dst
            var isUsed   = false
            visitReads(function, inst)
            {
                isUsed = isUsed or deref operand == .value
            }

            if isUsed and not isResult
            {
                return false
            }
        }

        return result == NoValue
    }
}
