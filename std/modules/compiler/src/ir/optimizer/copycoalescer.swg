#global internal

using Core

// Computes results directly in the variable they are copied to.
//
// `t = i + 1` then `i = t` becomes `i = i + 1`, and what read `t` afterwards reads `i`. It applies
// when `t` lives in one block, and `i` is neither read nor written while both would be needed.
//
// Other blocks can also read `t` when nothing but a write that always came before gives `i` another value, like the
// start of a loop that counts with `i`.
struct CopyCoalescer
{
    private
    {
        definitions: maybe *Definitions
        reads:       Array!{u32}     // Number of reads of each value
        seen:        Array!{u32}     // Reads of each temporary found in its block
        lastRead:    Array!{u32}     // One plus the index of the last instruction that read or
        lastWrite:   Array!{u32}     // wrote each value, or zero
        targetOf:    Array!{u32}     // Variable each temporary could be replaced by
        candidateOf: Array!{u32}     // Temporary each variable could replace
        renamed:     Array!{u32}     // Variable each temporary is replaced by
        open:        Array!{u32}     // Variables with a candidate in this block
        firstBlock:  Array!{u32}     // First block that writes each value, or `NoValue`
        block:       u32
        paramCount:  u32
    }
}

impl CopyCoalescer
{
    // Rewrites `function`, and tells whether it did. `graph` must be built.
    mtd run(function: *IrFunction, graph: *FlowGraph)->bool
    {
        if not hasCopy(function)
        {
            return false
        }

        .definitions = graph.describeValues(function)
        if not .hasResultCopy(function)
        {
            return false
        }

        let count = function.values.count
        reset(ref .reads, count, 0)
        reset(ref .seen, count, 0)
        reset(ref .lastRead, count, 0)
        reset(ref .lastWrite, count, 0)
        reset(ref .targetOf, count, NoValue)
        reset(ref .candidateOf, count, NoValue)
        reset(ref .renamed, count, NoValue)
        reset(ref .firstBlock, count, NoValue)
        .paramCount = function.paramCount
        for ref block, i in function.blocks
        {
            for ref inst in function.code[block.first until block.first + block.count]
            {
                visitReads(function, inst)
                {
                    .reads[deref operand] += 1
                }

                if writesValue(inst) and .firstBlock[inst.dst] == NoValue
                {
                    .firstBlock[inst.dst] = cast(u32, i)
                }
            }
        }

        var found = false
        for ref block, i in function.blocks
        {
            .block = cast(u32, i)
            .open.clear()
            for at in block.first until block.first + block.count
            {
                found = .visit(function, graph, ref function.code[at], block.first, at) or found
            }

            for variable in .open
            {
                found = .close(graph, variable) or found
            }
        }

        if found
        {
            .rename(function)
        }

        return found
    }

    private func hasCopy(function: *const IrFunction)->bool
    {
        for ref inst in function.code where inst.op == .Copy
        {
            return true
        }

        return false
    }
}

private impl CopyCoalescer
{
    // Tells whether a variable receives what was computed in a value of its own.
    mtd hasResultCopy(function: *const IrFunction)->bool
    {
        let isVariable = ref .definitions!.isVariable
        for ref inst in function.code where inst.op == .Copy and isVariable[inst.dst] and not isVariable[inst.a]
        {
            return true
        }

        return false
    }

    mtd visit(function: *IrFunction, graph: *const FlowGraph, inst: *IrInst, first, at: u32)->bool
    {
        visitReads(function, inst)
        {
            let value = deref operand
            .seen[value]     += 1
            .lastRead[value] = at + 1
            if .targetOf[value] != NoValue
            {
                .lastRead[.targetOf[value]] = at + 1
            }
        }

        if not writesValue(inst)
        {
            return false
        }

        // A new value ends the time when the variable could replace a temporary.
        let target        = inst.dst
        let found         = .close(graph, target)
        let previousRead  = .lastRead[target]
        let previousWrite = .lastWrite[target]
        .lastWrite[target] = at + 1
        .seen[target]      = 0
        if inst.op != .Copy or not .definitions!.isVariable[target] or .definitions!.isVariable[inst.a]
        {
            return found
        }

        let source  = inst.a
        let written = .definitions!.at[source]
        if written == NoValue or written < first or written > at or .targetOf[source] != NoValue
        {
            return found
        }

        if previousRead <= written + 1 and previousWrite <= written + 1
        {
            .targetOf[source]    = target
            .candidateOf[target] = source
            .open.add(target)
        }

        return found
    }

    // Decides whether the temporary of `variable` can be replaced, now that it saw all it could.
    mtd close(graph: *const FlowGraph, variable: u32)->bool
    {
        let source = .candidateOf[variable]
        if source == NoValue
        {
            return false
        }

        .candidateOf[variable] = NoValue
        if .seen[source] != .reads[source] and not .isLasting(graph, variable)
        {
            return false
        }

        .renamed[source] = variable
        return true
    }

    // Tells whether `variable` keeps what the current block gives it wherever the source of this copy can be read.
    //
    // Every path to such a read goes through this block. The other write comes before on every path, so none leads
    // there from it without going through this block again.
    mtd const isLasting(graph: *const FlowGraph, variable: u32)->bool
    {
        let other = .firstBlock[variable]
        if .definitions!.writes[variable] != 2 or .definitions.block[variable] != .block
        {
            return false
        }

        return variable < .paramCount or (other != .block and graph.dominates(other, .block))
    }

    mtd rename(function: *IrFunction)
    {
        for ref inst in function.code
        {
            visitReads(function, inst)
            {
                if .renamed[deref operand] != NoValue
                {
                    deref operand = .renamed[deref operand]
                }
            }

            if writesValue(inst) and .renamed[inst.dst] != NoValue
            {
                inst.dst = .renamed[inst.dst]
            }
        }
    }
}
