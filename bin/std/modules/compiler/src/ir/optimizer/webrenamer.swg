#global internal

using Core

// Gives a value of its own to each independent use of a variable.
//
// A variable that is written many times often holds unrelated values: a counter used by two loops, a
// result computed and consumed several times. Splitting it leaves most values with one definition,
// which every other pass handles best. The definitions that reach a common read keep one value.
struct WebRenamer
{
    definitions: Definitions     // Describes the function that `run` leaves

    private
    {
        placer: MergePlacer

        // A version is one definition of a variable, or one merge. An operand holds `values.count`
        // plus its version while the function is walked.
        versions: Array!{Version}
        current:  Array!{u32}       // Version of each variable at this point, or `NoValue`
        saved:    Array!{Merge}     // Versions to restore when the walk leaves a block
        inputs:   Array!{Merge}     // Versions that reach each merge, as linked lists
        mergeOf:  Array!{u32}       // Version of each merge of the placer
        work:     Array!{u32}
        touching: Array!{u32}     // Instructions that read or write a variable, in the order of the code
        touched:  Array!{u32}     // Where the ones of each block start in `touching`
        walk:     TreeWalk
    }
}

private struct Version
{
    variable: u32
    parent:   u32     // Union of the versions that must share a value
    inputs:   u32 = NoValue     // First entry in `inputs`, for a merge
    isRead:   bool
    value:    u32 = NoValue     // Value given to the union, at its root
}

impl WebRenamer
{
    mtd run(function: *IrFunction, graph: *FlowGraph)
    {
        .definitions.build(function, graph)
        if not .definitions.hasVariables or not .placeVariables(function, graph)
        {
            return
        }

        let base  = cast(u32, function.values.count)
        var count = 0_u64
        .walk.start()
        while .walk.next(graph)
        {
            if .walk.leaves
            {
                .restore(.walk.mark)
            }
            else
            {
                .walk.mark = cast(u32, .saved.count)
                .visitBlock(function, .walk.block, base)

                // Nothing reads what the walk would restore on its way back to the entry.
                count += 1
                if count == graph.order.count
                {
                    break
                }
            }
        }

        .joinInputs()
        if .rename(function, base)
        {
            .definitions.update(function, graph, ref .touching, ref .touched)
        }
    }

    // Returns the instructions of `block` that read or write a variable, for a function that has some.
    //
    // It can list others too: a use of a variable that `run` replaced by a value of its own.
    #[Swag.Inline]
    mtd const touchingOf(block: u32)->[..] const u32
    {
        let first = .touched[block]
        return Swag.makeSlice(.touching.storage() + first, .touched[block + 1] - first)
    }
}

private impl WebRenamer
{
    // Creates the merges, and returns false when the function has no variable.
    mtd placeVariables(function: *IrFunction, graph: *FlowGraph)->bool
    {
        .placer.start(function.blocks.count, function.values.count)
        reset(ref .current, function.values.count, NoValue)
        .touching.clear()
        let touched    = emplace(ref .touched, function.blocks.count + 1)
        let isVariable = .definitions.isVariable.storage()
        var found      = false
        for ref block, i in function.blocks
        {
            touched[i] = cast(u32, .touching.count)
            for at in block.first until block.first + block.count
            {
                let inst    = ref function.code[at]
                var touches = false
                visitReads(function, inst)
                {
                    // `current` holds the last block that writes each variable for now.
                    if isVariable[deref operand]
                    {
                        touches = true
                        if .current[deref operand] != i
                        {
                            .placer.addRead(deref operand, cast(u32, i))
                        }
                    }
                }

                if writesValue(inst) and isVariable[inst.dst]
                {
                    touches = true
                    .current[inst.dst] = cast(u32, i)
                    .placer.addDefinition(inst.dst, cast(u32, i))
                    found = true
                }

                if touches
                {
                    deref append(ref .touching) = at
                }
            }
        }

        touched[function.blocks.count] = cast(u32, .touching.count)
        if not found
        {
            return false
        }

        graph.findFrontiers()
        .placer.place(graph, onlyLive: true)

        reset(ref .current, function.values.count, NoValue)
        reset(ref .mergeOf, .placer.merges.count, NoValue)
        .versions.clear()
        .saved.clear()
        .inputs.clear()

        // A parameter that is written again starts with a version that keeps its value.
        for i in function.paramCount where .definitions.isVariable[i]
        {
            .current[i] = .addVersion(cast(u32, i))
            .versions[.current[i]].value = cast(u32, i)
        }

        for ref merge, i in .placer.merges
        {
            .mergeOf[i] = .addVersion(merge.value)
        }

        return true
    }

    mtd addVersion(variable: u32)->u32
    {
        let index = cast(u32, .versions.count)
        deref append(ref .versions) = Version{variable, index}
        return index
    }

    mtd define(variable, version: u32)
    {
        deref append(ref .saved) = Merge{variable, .current[variable]}
        .current[variable]       = version
    }

    mtd restore(mark: u32)
    {
        while .saved.count > mark
        {
            let it = .saved.popBack()
            .current[it.value] = it.next
        }
    }

    mtd visitBlock(function: *IrFunction, index, base: u32)
    {
        var merge = .placer.head[index]
        while merge != NoValue
        {
            .define(.placer.merges[merge].value, .mergeOf[merge])
            merge = .placer.merges[merge].next
        }

        for i in .touched[index] until .touched[index + 1]
        {
            let inst = ref function.code[.touching[i]]
            visitReads(function, inst)
            {
                let variable = deref operand
                if .definitions.isVariable[variable]
                {
                    // A read that no definition reaches keeps the variable, which holds anything.
                    let version = .current[variable]
                    if version != NoValue
                    {
                        deref operand = base + version
                        .markRead(version)
                    }
                }
            }

            if writesValue(inst) and .definitions.isVariable[inst.dst]
            {
                let version = .addVersion(inst.dst)
                .define(inst.dst, version)
                inst.dst = base + version
            }
        }

        // The branch at the end reads its condition from `dst`, already replaced above.
        let next = successorsOf(function.terminatorOf(index))
        if next.count > 0
        {
            .feed(next.first)
        }

        if next.count > 1
        {
            .feed(next.second)
        }
    }

    mtd markRead(version: u32)
    {
        let it = ref .versions[version]
        if not it.isRead
        {
            it.isRead = true
            .work.add(version)
        }
    }

    // Records the versions that leave a block for the merges of `target`.
    mtd feed(target: u32)
    {
        var merge = .placer.head[target]
        while merge != NoValue
        {
            let version = .current[.placer.merges[merge].value]
            if version != NoValue
            {
                let owner = ref .versions[.mergeOf[merge]]
                .inputs.add(Merge{version, owner.inputs})
                owner.inputs = cast(u32, .inputs.count - 1)
            }

            merge = .placer.merges[merge].next
        }
    }

    // Joins the versions that meet in a merge something reads. The other merges mean nothing.
    mtd joinInputs()
    {
        while .work.count != 0
        {
            let version = .work.popBack()
            var input   = .versions[version].inputs
            while input != NoValue
            {
                let source = .inputs[input].value
                .join(version, source)
                .markRead(source)
                input = .inputs[input].next
            }
        }
    }

    mtd rootOf(version: u32)->u32
    {
        var at = version
        while .versions[at].parent != at
        {
            .versions[at].parent = .versions[.versions[at].parent].parent
            at = .versions[at].parent
        }

        return at
    }

    mtd join(first, second: u32)
    {
        let a = .rootOf(first)
        let b = .rootOf(second)
        if a == b
        {
            return
        }

        // The version of a parameter stays the root, with the value it must keep.
        let keepsB = .versions[b].value != NoValue
        .versions[keepsB ? a : b].parent = keepsB ? b : a
    }

    // Replaces the versions by values, and tells whether a variable was split.
    mtd rename(function: *IrFunction, base: u32)->bool
    {
        let valueCount = function.values.count

        // The first union of a variable that is not a parameter keeps its value.
        reset(ref .current, base, NoValue)
        for i in function.paramCount
        {
            .current[i] = 0
        }

        for at in .touching
        {
            let inst = ref function.code[at]
            visitReads(function, inst)
            {
                if deref operand >= base
                {
                    deref operand = .valueOf(function, deref operand - base)
                }
            }

            if writesValue(inst) and inst.dst >= base
            {
                inst.dst = .valueOf(function, inst.dst - base)
            }
        }

        // Without a new value, every version went back to its variable.
        return function.values.count != valueCount
    }

    mtd valueOf(function: *IrFunction, version: u32)->u32
    {
        let root = ref .versions[.rootOf(version)]
        if root.value == NoValue
        {
            let variable = root.variable
            if .current[variable] == NoValue
            {
                .current[variable] = 0
                root.value         = variable
            }
            else
            {
                root.value = function.addValue(function.values[variable])
            }
        }

        return root.value
    }
}
