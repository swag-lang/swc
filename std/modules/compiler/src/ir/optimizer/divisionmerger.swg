#global internal

using Core

// Computes a quotient and a remainder of the same numbers with one division.
//
// `r = a % b` and `q = a / b` become `q = a / b` and `r = a - q * b`, in the order they came in. This is
// exact for every pair of numbers, the result of the lowest one over -1 wrapping back to zero, and the
// first of the two still stops on a zero divisor. A division takes many times longer than a product, and
// one by a constant is already made of products.
struct DivisionMerger
{
    private
    {
        open:   Array!{OpenDivision}     // Divisions of the block whose operands did not change
        parts:  Array!{DivisionPart}
        code:   Array!{IrInst}
        blocks: Array!{IrBlock}
    }
}

private struct OpenDivision
{
    at:         u32
    isQuotient: bool
}

// Holds one of the two instructions of a pair.
private struct DivisionPart
{
    at:       u32
    quotient: u32     // Value that both share
    isFirst:  bool
}

private const MaxOpen = 8_u64

impl DivisionMerger
{
    // Merges the divisions of `function`, block by block, and tells whether there were some.
    mtd run(function: *IrFunction)->bool
        where .blocks keeps function
        where .code keeps function
        where function.blocks keeps me
        where function.code keeps me
        where ends .blocks
        where ends .code
        where ends .open
        where ends .parts
        where ends function.values
    {
        .parts.clear()
        for ref block in function.blocks
        {
            .open.clear()
            for at in block.first until block.first + block.count
            {
                let inst     = ref function.code[at]
                let isMerged = isDivision(inst) and .pair(function, at)
                if .open.count and writesValue(inst)
                {
                    .forget(function, inst.dst)
                }

                let isKept = inst.dst == inst.a or inst.dst == inst.b
                if isDivision(inst) and not isMerged and not isKept and .open.count < MaxOpen
                {
                    .open.add(OpenDivision{at, inst.op == .DivS or inst.op == .DivU})
                }
            }
        }

        if not .parts.count
        {
            return false
        }

        // A pair is found at its second part, so the first ones are out of order.
        .parts.sort(func(a, b) => a.at <=> b.at)
        .rewrite(function)
        return true
    }
}

private func isDivision(inst: *const IrInst)->bool
{
    return (traitsOf(inst.op) & .Divides) and (inst.type == .I32 or inst.type == .I64)
}

private func isSigned(op: IrOp)->bool => op == .DivS or op == .RemS

private impl DivisionMerger
{
    // Finds the other half of the division at `at`.
    mtd pair(function: *IrFunction, at: u32)->bool
    {
        let inst       = ref function.code[at]
        let isQuotient = inst.op == .DivS or inst.op == .DivU
        for i in .open.count
        {
            let entry = .open[i]
            let other = ref function.code[entry.at]
            if entry.isQuotient == isQuotient or
               isSigned(other.op) != isSigned(inst.op) or
               other.type != inst.type or
               other.a != inst.a or
               other.b != inst.b
            {
                continue
            }

            let quotient = function.addValue(inst.type)
            .parts.add(DivisionPart{entry.at, quotient, true})
            .parts.add(DivisionPart{at, quotient, false})
            .open[i] = .open.back()
            discard .open.popBack()
            return true
        }

        return false
    }

    // Leaves out the divisions that read `value`, which is written.
    mtd forget(function: *IrFunction, value: u32)
    {
        var i = .open.count
        while i
        {
            i -= 1
            let inst = ref function.code[.open[i].at]
            if inst.a == value or inst.b == value
            {
                .open[i] = .open.back()
                discard .open.popBack()
            }
        }
    }

    mtd rewrite(function: *IrFunction)
    {
        .code.clear()
        .blocks.clear()
        for ref block in function.blocks
        {
            let first = cast(u32, .code.count)
            for at in block.first until block.first + block.count
            {
                let inst = function.code[at]
                let part = .partAt(at)
                if not part
                {
                    .code.add(inst)
                    continue
                }

                if part.isFirst
                {
                    var division = inst
                    division.op  = isSigned(inst.op) ? .DivS : .DivU
                    division.dst = part.quotient
                    .code.add(division)
                }

                let type     = inst.type
                let position = inst.position
                if inst.op == .DivS or inst.op == .DivU
                {
                    .code.add(IrInst{op: .Copy, type: type, dst: inst.dst, a: part.quotient, position: position})
                    continue
                }

                let product = function.addValue(type)
                .code.add(IrInst{op: .Mul, type: type, dst: product, a: part.quotient, b: inst.b, position: position})
                .code.add(IrInst{op: .Sub, type: type, dst: inst.dst, a: inst.a, b: product, position: position})
            }

            .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
        }

        swap(ref function.code, ref .code)
        swap(ref function.blocks, ref .blocks)
    }

    mtd const partAt(at: u32)->maybe *const DivisionPart
    {
        var low  = 0_u64
        var high = .parts.count
        while low < high
        {
            let middle = (low + high) / 2
            if .parts[middle].at < at
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return low < .parts.count and .parts[low].at == at ? ref .parts[low] : null
    }
}
