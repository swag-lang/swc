#global internal

using Core

// Tells the values that are written once, before every read, from the variables.
//
// A value of the first kind behaves as in SSA form: wherever it is read, it holds the result of its
// only definition, and the operands of that definition still have the value they had if they are of
// the first kind too. A variable needs merges, the places where its value depends on the path taken.
struct Definitions
{
    hasVariables: bool     // Tells whether a value is a variable

    isVariable: Array!{bool}
    writes:     Array!{u32}     // Number of definitions of each value, a parameter having one
    at:         Array!{u32}     // Index of the last definition in the code, `NoValue` for a parameter
    block:      Array!{u32}     // Block of that definition
    isConstant: Array!{bool}     // Every definition writes the same constant
}

impl Definitions
{
    // Classes every value of `function`. `graph` must be built.
    mtd build(function: *IrFunction, graph: *const FlowGraph)
    {
        .hasVariables = false
        let count = function.values.count
        reset(ref .isVariable, count, false)
        reset(ref .writes, count, 0)
        reset(ref .at, count, NoValue)
        reset(ref .block, count, 0)
        reset(ref .isConstant, count, true)
        for i in function.paramCount
        {
            .writes[i]     = 1
            .isConstant[i] = false
        }

        for ref block, i in function.blocks
        {
            for at in block.first until block.first + block.count
            {
                let inst = ref function.code[at]
                if writesValue(inst)
                {
                    if inst.op != .Const or .at[inst.dst] != NoValue and function.code[.at[inst.dst]].imm != inst.imm
                    {
                        .isConstant[inst.dst] = false
                    }

                    .writes[inst.dst] += 1
                    .at[inst.dst]     = at
                    .block[inst.dst]  = cast(u32, i)
                }
            }
        }

        for value in count where .writes[value] > 1
        {
            .isVariable[value] = true
            .hasVariables      = true
        }

        for ref block, i in function.blocks
        {
            for at in block.first until block.first + block.count
            {
                visitReads(function, ref function.code[at])
                {
                    if not .isAvailable(graph, deref operand, cast(u32, i), at)
                    {
                        .isVariable[deref operand] = true
                        .hasVariables = true
                    }
                }
            }
        }
    }

    // Tells whether the definition of `value` comes before instruction `at` of `block` on every path.
    #[Swag.Inline]
    private mtd const isAvailable(graph: *const FlowGraph, value, block, at: u32)->bool
    {
        let definition = .at[value]
        if definition == NoValue
        {
            return true
        }

        return .block[value] == block ? definition < at : graph.dominates(.block[value], block)
    }
}

// Finds the merges of the variables, from the blocks that define them.
struct MergePlacer
{
    head:   Array!{u32}     // First merge of each block, or `NoValue`
    merges: Array!{Merge}

    private
    {
        definitionHead: Array!{u32}     // Blocks that define each variable, as linked lists
        definitions:    Array!{Merge}
        variables:      Array!{u32}
        placed:         Array!{u32}     // Last variable that got a merge in each block
        queued:         Array!{u32}     // Last variable that visited each block
        readHead:       Array!{u32}     // Blocks that need each variable, as linked lists
        reads:          Array!{Merge}
        live:           Array!{u32}     // Last variable found to be needed by each block
        work:           Array!{u32}
    }
}

impl MergePlacer
{
    // Forgets everything, for a function with that many blocks and variables.
    mtd start(blockCount, variableCount: u64)
    {
        reset(ref .head, blockCount, NoValue)
        reset(ref .placed, blockCount, NoValue)
        reset(ref .queued, blockCount, NoValue)
        reset(ref .live, blockCount, NoValue)
        reset(ref .definitionHead, variableCount, NoValue)
        reset(ref .readHead, variableCount, NoValue)
        .reads.clear()
        .merges.clear()
        .definitions.clear()
        .variables.clear()
    }

    // States that `block` writes `variable`. The definitions of one block must be added together.
    mtd addDefinition(variable, block: u32)
    {
        let head = .definitionHead[variable]
        if head == NoValue
        {
            .variables.add(variable)
        }
        else if .definitions[head].value == block
        {
            return
        }

        .definitionHead[variable] = cast(u32, .definitions.count)
        .definitions.add(Merge{block, head})
    }

    // States that `block` reads the value that `variable` has when it starts.
    mtd addRead(variable, block: u32)
    {
        let head = .readHead[variable]
        if head == NoValue or .reads[head].value != block
        {
            .readHead[variable] = cast(u32, .reads.count)
            .reads.add(Merge{block, head})
        }
    }

    // Places a merge wherever two definitions meet. `graph` must know its frontiers.
    //
    // The entry block implicitly defines every variable, with the value of a parameter or with none.
    // `onlyLive` leaves out most of the blocks from which no read added before can be reached.
    mtd place(graph: *const FlowGraph, onlyLive: bool)
    {
        for variable in .variables
        {
            .work.clear()
            var definition = .definitionHead[variable]
            while definition != NoValue
            {
                let block = .definitions[definition].value
                .queued[block] = variable
                .work.add(block)
                definition = .definitions[definition].next
            }

            // A merge that nothing needs only takes some room, so the search can give up.
            let isPruned = onlyLive and .findLive(graph, variable)

            while .work.count != 0
            {
                graph.visitFrontier(.work.popBack())
                {
                    if .placed[target] != variable and (not isPruned or .live[target] == variable)
                    {
                        .placed[target] = variable
                        .merges.add(Merge{variable, .head[target]})
                        .head[target] = cast(u32, .merges.count - 1)
                        if .queued[target] != variable
                        {
                            .queued[target] = variable
                            .work.add(target)
                        }
                    }
                }
            }
        }
    }

    // Marks the blocks that need `variable` when they start. The ones that define it are queued.
    //
    // Returns false when there are too many of them to be worth finding.
    private mtd findLive(graph: *const FlowGraph, variable: u32)->bool
    {
        const MinVisits     = 256
        const VisitsForRead = 8

        let first  = .work.count
        var visits = MinVisits
        var read   = .readHead[variable]
        while read != NoValue
        {
            .live[.reads[read].value] = variable
            .work.add(.reads[read].value)
            read   = .reads[read].next
            visits += VisitsForRead
        }

        while .work.count > first
        {
            if visits == 0
            {
                .work.resize(first)
                return false
            }

            visits -= 1
            for block in graph.predecessorsOf(.work.popBack())
            {
                if .live[block] != variable and .queued[block] != variable
                {
                    .live[block] = variable
                    .work.add(block)
                }
            }
        }

        return true
    }
}
