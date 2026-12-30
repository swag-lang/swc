#global internal

using Core

impl SpirvWriter
{
    mtd run(module: *IrModule, index: u32, parameterBuffer = false)->SpirvShader
    {
        let shader   = ref module.device.shaders[index]
        let function = ref module.functions[shader.function]
        var result   = SpirvShader{name: function.name}
        var hasBarrier = false
        for ref inst in function.code
        {
            if isCall(inst.op)
            {
                result.failure  = "a call to a function that is not known when it is compiled, or that calls itself"
                result.position = inst.position
                return result
            }

            if inst.op == .Device and deviceCallOf(inst.detail) == .ControlBarrier
            {
                hasBarrier = true
            }
        }

        if hasBarrier and shader.stage == .Compute
        {
            checkBarriers(function, shader.workgroup, ref result)
            if result.failure.count != 0
            {
                return result
            }
        }

        .module   = module
        .function = function
        .isEnded  = false
        .resources.clear()
        .hasIndirect = false
        .hasUnlisted = false
        .words.clear()
        .stage.start(module, shader, ref .words)
        .memory.start(module, shader, function, ref .stage, ref .words, parameterBuffer)
        .images.start(module, ref .words)
        .rays.start(ref .words)
        .graph.forgetValues()
        .graph.build(function)
        .structure.build(function, ref .graph)
        .definitions.build(function, ref .graph)
        .liveness.build(function, ref .graph)
        .markDetours()
        .keepAddresses()
        .needs.build(module, shader, function, ref .definitions)
        .startValues(shader)

        let main = .words.newId()
        let none = .memory.typeOfIr(.Void)
        .words.computeAs(main, .Function, none, [0, .words.typeOf(.TypeFunction, [none])])
        .startLabel(.words.newId())
        .memory.declareSlots(.needs.slots.toSlice())
        if .writeList(.structure.root)
        {
            .words.emit(.Return)
        }

        .words.emit(.FunctionEnd)
        .memory.finish()
        .images.finish()
        .stage.finish(main)
        .module   = null
        .function = null
        if .memory.failure.count != 0
        {
            result.failure  = .memory.failure
            result.position = .position
            return result
        }

        result.resources            = #move .resources
        result.hasResourceTableInfo = not .hasUnlisted
        result.hasResourceInfo      = result.hasResourceTableInfo and not .hasIndirect
        result.words      = .words.finish()
        result.statistics = {
            instructions: countInstructions(result.words.toSlice()),
            wordAccesses: .memory.wordAccesses,
            splitVectors: .memory.splitVectors,
            exitFlags: .structure.flags}

        return result
    }
}

// Returns the number of instructions after the header of a module.
private func countInstructions(words: [..] const u32)->u32
{
    const HeaderSize = 5_u64
    var count = 0_u32
    var at    = HeaderSize
    while at < words.count
    {
        at    += words[at] >> 16
        count += 1
    }

    return count
}

// ------------------------------------------------------------------------------------------------
// Structure
private impl SpirvWriter
{
    // Writes a list of parts, and tells whether its end is reached.
    mtd writeList(first: u32)->bool
    {
        for at in chainOf(ref .structure.nodes, first)
        {
            let node      = .structure.nodes[at]
            var isReached = true
            switch node.kind
            {
            case .Scope:
                unreachable

            case .Code:
                .writeBlock(node.block)

            case .Assign:
                .current[.variableOf[node.value]] = .words.uint(node.constant)

            case .Choice:
                isReached = .writeChoice(at)

            case .Loop:
                isReached = .writeLoop(at)

            case .Break:
                .goTo(ref .breaks[node.owner])
                return false

            case .Continue:
                .goTo(ref .turns[node.owner])
                return false

            case .Return:
                .writeReturn(node.block)
                return false

            case .Stop:
                if not .isEnded
                {
                    .words.emit(.Unreachable)
                }

                .isEnded = false
                return false
            }

            if not isReached
            {
                return false
            }
        }

        return true
    }

    // Ends the function. A number that it returns is its only output.
    mtd writeReturn(block: u32)
    {
        let inst = .function!.terminatorOf(block)
        if .stage.isTask()
        {
            .memory.refuse("a task that can end without 'Swag.Shader.emitMeshTasks'")
        }

        if inst.type != .Void
        {
            .memory.store(SpirvPlace{root: .Output, index: .function.paramCount}, inst.type, .wholeOf(inst.a))
        }

        .words.emit(.Return)
    }

    // Returns the block that a list goes to at once, or null when it does something else.
    mtd exitOf(list: u32)->maybe *SpirvMeeting
    {
        if list == NoValue
        {
            return null
        }

        let node = .structure.nodes[list]
        return node.kind == .Break ? ref .breaks[node.owner] : node.kind == .Continue ? ref .turns[node.owner] : null
    }

    mtd writeChoice(index: u32)->bool
    {
        let node = .structure.nodes[index]
        if node.first == NoValue and node.second == NoValue
        {
            return true
        }

        var condition = 0_u32
        if node.isFlag
        {
            condition = .words.compute(.IEqual, .words.boolType(), [.wholeOf(node.value), .words.uint(node.constant)])
        }
        else
        {
            condition = .conditionOf(node.value)
        }

        // An exit has no place where both ways meet.
        let yes = .exitOf(node.first)
        let no  = .exitOf(node.second)
        if yes or no
        {
            var rest: SpirvMeeting
            .addWay(yes orelse ref rest)
            .addWay(no orelse ref rest)
            .words.emit(.BranchConditional, [condition, yes ? yes.label : rest.label, no ? no.label : rest.label])
            if yes and no
            {
                return false
            }

            .startLabel(rest.label)
            return .writeList(yes ? node.second : node.first)
        }

        let end   = ref .breaks[index]
        let state = .current
        end.label = .words.newId()
        .words.emit(.SelectionMerge, [end.label, 0])
        let first  = node.first != NoValue ? .words.newId() : end.label
        let second = node.second != NoValue ? .words.newId() : end.label
        if node.first == NoValue or node.second == NoValue
        {
            .addWay(end)
        }

        .words.emit(.BranchConditional, [condition, first, second])
        for list, i in [node.first, node.second] where list != NoValue
        {
            .current = state
            .startLabel(i == 0 ? first : second)
            if .writeList(list)
            {
                .goTo(ref .breaks[index])
            }
        }

        return .end(index)
    }

    // Starts the block after a part, and tells whether something leads there.
    mtd end(index: u32)->bool
    {
        if .meet(.breaks[index], index)
        {
            return true
        }

        .words.emit(.Unreachable)
        return false
    }

    mtd clearFlag(index: u32)
    {
        let node = .structure.nodes[index]
        if node.detour != NoValue
        {
            .current[.variableOf[.structure.detours[node.detour].flag]] = .words.uint(0)
        }
    }

    mtd writeLoop(index: u32)->bool
    {
        let node = .structure.nodes[index]
        .clearFlag(index)
        let from   = .label
        let before = .current
        let header = .words.newId()
        let body   = .words.newId()
        .breaks[index].label = .words.newId()
        .turns[index].label  = .words.newId()
        .words.emit(.Branch, [header])
        .startLabel(header)

        // The next turn is not written yet, so its part of each merge comes later.
        var merges: Array!{struct {variable: u64, place: u64}}
        for value, i in .variables where .liveness.isLive(node.block, value) and .isWrittenIn(node.block, value)
        {
            let type  = .typeOfVariable(value)
            let given = before[i] != 0 ? before[i] : .undefined(type)
            .current[i] = .words.compute(.Phi, type, [given, from, 0, .turns[index].label])
            merges.add({i, .words.code.count - 2})
        }

        .words.emit(.LoopMerge, [.breaks[index].label, .turns[index].label, 0])
        .words.emit(.Branch, [body])
        .startLabel(body)
        if .writeList(node.first)
        {
            .goTo(ref .turns[index])
        }

        discard .meet(.turns[index], index, isTurn: true)
        for merge in merges
        {
            let id = .current[merge.variable]
            .words.code[merge.place] = id != 0 ? id : .undefined(.typeOfVariable(.variables[merge.variable]))
        }

        .words.emit(.Branch, [header])
        return .end(index)
    }

    // Tells whether the loop that starts at `header` writes a variable.
    mtd isWrittenIn(header, value: u32)->bool
    {
        for loop, i in .graph.loops where loop.header == header
        {
            for ref block, index in .function!.blocks where .graph.isInLoop(cast(u32, index), cast(u32, i))
            {
                for at in block.first until block.first + block.count
                {
                    let inst = ref .function.code[at]
                    if writesValue(inst) and inst.dst == value
                    {
                        return true
                    }
                }
            }
        }

        return false
    }
}
