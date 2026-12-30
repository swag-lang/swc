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
    writes:     Array!{u32}      // Number of definitions of each value, a parameter having one
    at:         Array!{u32}      // Index of the last definition in the code, `NoValue` for a parameter
    block:      Array!{u32}      // Block of that definition, meaningless for a value that is not in the code
    isConstant: Array!{bool}     // There is a definition, and each one writes the same constant

    private
    {
        early:  Array!{u32}      // Values read before any definition was seen
        isOpen: Array!{bool}     // The values that `update` classes again
    }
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
        reset(ref .block, count, NoValue)
        reset(ref .isConstant, count, false)
        .early.clear()

        // The entry block, which dominates every read, writes the parameters.
        for i in function.paramCount
        {
            .writes[i] = 1
            .block[i]  = 0
        }

        // A definition that dominates a read comes before it in this order.
        let homes  = .block.storage()
        let code   = function.code.storage()
        let enters = graph.enter.storage()
        let leaves = graph.leave.storage()
        for index in graph.order
        {
            let block = function.blocks[index]
            let enter = enters[index]
            let leave = leaves[index]
            for at in block.first until block.first + block.count
            {
                let inst = code + at
                visitReads(function, inst)
                {
                    // See [[Compiler.FlowGraph.dominates]].
                    let home = homes[deref operand]
                    if home != index and (home == NoValue or enters[home] > enter or leaves[home] < leave)
                    {
                        .readFar(deref operand, home)
                    }
                }

                if writesValue(inst)
                {
                    .define(function, inst, index, at)
                }
            }
        }

        .closeEarly()
    }

    // Classes again the variables of `function` that `build` found, once their uses are split between
    // them and new values.
    //
    // `touching` lists the instructions that mention one of them, the ones of a block from its place
    // in `touched` on. They are at the same place as for `build`.
    mtd update(function: *IrFunction, graph: *const FlowGraph, touching, touched: *const Array!{u32})
    {
        let known = .writes.count
        let added = function.values.count - known
        assign(ref .isOpen, ref .isVariable)
        for _ in added
        {
            .isOpen.add(true)
            .isVariable.add(false)
            .writes.add(0)
            .at.add(NoValue)
            .block.add(NoValue)
            .isConstant.add(false)
        }

        for value in known where .isOpen[value]
        {
            let isParameter = value < function.paramCount
            .isVariable[value] = false
            .writes[value]     = isParameter ? 1 : 0
            .at[value]         = NoValue
            .block[value]      = isParameter ? 0 : NoValue
            .isConstant[value] = false
        }

        .hasVariables = false
        .early.clear()
        for index in graph.order
        {
            for i in touched[index] until touched[index + 1]
            {
                let at   = touching[i]
                let inst = ref function.code[at]
                visitReads(function, inst)
                {
                    let home = .block[deref operand]
                    if home != index and
                       .isOpen[deref operand] and
                       (home == NoValue or not graph.dominates(home, index))
                    {
                        .readFar(deref operand, home)
                    }
                }

                if writesValue(inst) and .isOpen[inst.dst]
                {
                    .define(function, inst, index, at)
                }
            }
        }

        .closeEarly()
    }

    private mtd closeEarly()
    {
        // What nothing writes holds anything everywhere.
        for value in .early
        {
            if .writes[value] == 0
            {
                .isVariable[value] = false
                .block[value]      = 0
            }
            else
            {
                .hasVariables = true
            }
        }
    }

    // Returns the place in the code of the only instruction that writes `value`, or `NoValue`.
    #[Swag.Inline]
    mtd const homeOf(value: u32)->u32 => .isVariable[value] ? NoValue : .at[value]

    // Returns the only instruction that writes `value`, or null.
    #[Swag.Inline]
    mtd const instructionOf(function: *IrFunction, value: u32)->maybe *IrInst
        where result from function
    {
        let at = .homeOf(value)
        return at == NoValue ? null : ref function.code[at]
    }

    // Returns the only instruction that writes `value` when it is a constant, or null.
    #[Swag.Inline]
    mtd const constantOf(function: *IrFunction, value: u32)->maybe *IrInst
        where result from function
    {
        let inst = .instructionOf(function, value)
        return inst != null and inst.op == .Const ? inst : null
    }

    // Returns the number that `value` always is, or `unknown`.
    #[Swag.Inline]
    mtd const numberOf(function: *IrFunction, value: u32, unknown: u64)->u64
    {
        let inst = .constantOf(function, value)
        return inst != null ? inst.imm : unknown
    }

    // Returns the constant that `inst` adds at each turn of `loop` to the counter it writes, or zero.
    mtd const growthOf(function: *IrFunction, graph: *const FlowGraph, inst: *const IrInst, loop: u32)->u64
    {
        var sum = inst
        if inst.op == .Copy
        {
            // The sum can have a name, as long as the same turn computes it.
            let at = .homeOf(inst.a)
            if at == NoValue or not graph.isInLoop(.block[inst.a], loop)
            {
                return 0
            }

            sum = ref function.code[at]
        }

        return sum.op == .Add and sum.a == inst.dst ? .numberOf(function, sum.b, 0) : 0_u64
    }

    // Tells whether both class the values that something writes in the same way.
    mtd const isSame(other: *const Definitions)->bool
    {
        return .hasVariables == other.hasVariables and
               .isVariable == other.isVariable and
               .writes == other.writes and
               .at == other.at and
               .block == other.block and
               .isConstant == other.isConstant
    }

    private func assign!{T}(target: *Array!{T}, source: *const Array!{T})
    {
        target.clear()
        target.add(rangeOf(source, 0, source.count))
    }

    // Takes note of a read that the only definition seen so far, if any, does not always come before.
    private mtd readFar(value, home: u32)
    {
        if home != NoValue
        {
            .hasVariables = true
        }
        else if not .isVariable[value]
        {
            .early.add(value)
        }

        .isVariable[value] = true
    }

    #[Swag.Inline]
    private mtd define(function: *IrFunction, inst: *const IrInst, block, at: u32)
    {
        let value  = inst.dst
        let writes = .writes[value]
        .writes[value] = writes + 1
        if writes == 0
        {
            .at[value]    = at
            .block[value] = block
            if inst.op == .Const
            {
                .isConstant[value] = true
            }

            return
        }

        .isVariable[value] = true
        .hasVariables      = true
        let known = .at[value]
        if .isConstant[value] and (inst.op != .Const or function.code[known].imm != inst.imm)
        {
            .isConstant[value] = false
        }

        if known == NoValue or known < at
        {
            .at[value]    = at
            .block[value] = block
        }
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
        where ends .definitions
        where ends .variables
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

        .definitionHead[variable]      = cast(u32, .definitions.count)
        deref append(ref .definitions) = Merge{block, head}
    }

    // States that `block` reads the value that `variable` has when it starts.
    mtd addRead(variable, block: u32)
        where ends .reads
    {
        let head = .readHead[variable]
        if head == NoValue or .reads[head].value != block
        {
            .readHead[variable]      = cast(u32, .reads.count)
            deref append(ref .reads) = Merge{block, head}
        }
    }

    // Places a merge wherever two definitions meet. `graph` must know its frontiers.
    //
    // The entry block implicitly defines every variable, with the value of a parameter or with none.
    // `onlyLive` leaves out most of the blocks from which no read added before can be reached.
    mtd place(graph: *const FlowGraph, onlyLive: bool)
        where ends .merges
        where ends .work
    {
        for variable in .variables
        {
            .work.clear()
            var definition = .definitionHead[variable]
            while definition != NoValue
            {
                let block = .definitions[definition].value
                .queued[block] = variable
                deref append(ref .work) = block
                definition     = .definitions[definition].next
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
                        deref append(ref .merges) = Merge{variable, .head[target]}
                        .head[target]   = cast(u32, .merges.count - 1)
                        if .queued[target] != variable
                        {
                            .queued[target]         = variable
                            deref append(ref .work) = target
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
            deref append(ref .work)   = .reads[read].value
            read                      = .reads[read].next
            visits                    += VisitsForRead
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
                    deref append(ref .work) = block
                }
            }
        }

        return true
    }
}
