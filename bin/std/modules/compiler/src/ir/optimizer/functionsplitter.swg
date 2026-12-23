#global internal

using Core

// Separates the short part of a function from the long one, so that the callers can hold the short one.
//
// Many functions return at once in most calls: an array that has room only writes its element, and
// clearing what is empty does nothing. Their code is too long to be copied in each caller because of the
// other calls. What only these run becomes a function of its own, which the short part calls, then
// returns: a path never makes more calls than before.
//
// The long part must hold every block that only it reaches, and leave by returning. It receives the
// values it reads. A stack variable goes with it when nothing else uses its address.
struct FunctionSplitter
{
    private
    {
        depth:    Array!{u32}      // Depth of each block in the dominator tree
        size:     Array!{u32}      // Instructions of each block and of the ones it dominates
        returns:  Array!{u32}      // Blocks that return among them
        limit:    Array!{u32}      // The deepest block that dominates all their successors
        blocks:   Array!{u32}      // Blocks of the long part, in order
        newBlock: Array!{u32}      // Index of each one there, or `NoValue`
        isShared: Array!{bool}     // Returns that both parts have
        isBefore: Array!{bool}     // Blocks that lead to the long part
        pending:  Array!{u32}

        isRead:     Array!{bool}     // Values that the long part reads
        isReadOut:  Array!{bool}     // Values that the short one reads
        isDefined:  Array!{bool}     // Values that the long part writes
        definition: Array!{u32}      // The one instruction before the long part that writes each value, `NoValue` or `Several`
        newValue:   Array!{u32}
        given:      Array!{u32}      // Values that the long part receives
        stays:      Array!{bool}     // Stack variables of the short part
        newSlot:    Array!{u32}
    }
}

private const Several     = NoValue - 1
private const MaxTailSize = 4_u32      // Instructions of a return that both parts have
private const MinPartSize = 8_u32      // Instructions
private const MaxGiven    = 6_u64      // Values given in registers

impl FunctionSplitter
{
    // Splits function `index`, and tells whether it did. The long part becomes function `place` of
    // `module`. `graph` must be built. The short part can keep blocks that nothing reaches, and both can
    // keep values without a use.
    mtd run(module: *IrModule, index, place: u32, graph: *const FlowGraph)->bool
    {
        let function = ref module.functions[index]
        if not canSplit(function) or function.code.count <= MaxCalleeSize or function.blocks.count < 3
        {
            return false
        }

        let head = .choose(function, graph)
        if head == NoValue
        {
            return false
        }

        .findBlocks(function, graph, head)
        .findValues(function)
        if not .placeSlots(function) or not .chooseGiven(function)
        {
            return false
        }

        var part = .buildPart(function, head)
        let first = cast(u32, function.arguments.count)
        function.arguments.add(.given.toSlice())

        // The call takes the place of the first block of the long part. The others are no longer reached.
        let position = function.code[function.blocks[head].first].position
        let result   = function.returnType == .Void ? NoValue : function.addValue(function.returnType)
        function.blocks[head] = {cast(u32, function.code.count), 2}
        function.code.add(IrInst{op: .Call, type: function.returnType, dst: result, a: place, b: first, position: position, imm: .given.count})
        function.code.add(IrInst{op: .Return, type: function.returnType, dst: NoValue, a: result, b: NoValue, position: position})
        module.functions[place] = #move part
        return true
    }
}

private impl FunctionSplitter
{
    // Finds the first block of the long part: the shortest one that leaves little enough.
    mtd choose(function: *IrFunction, graph: *const FlowGraph)->u32
    {
        let count = function.blocks.count
        reset(ref .depth, count, 0)
        reset(ref .size, count, 0)
        reset(ref .returns, count, 0)
        reset(ref .limit, count, NoValue)
        for block in graph.order where block != 0
        {
            .depth[block] = .depth[graph.dominator[block]] + 1
        }

        for i in reversed(graph.order.count)
        {
            let block = graph.order[i]
            let last  = function.terminatorOf(block)
            let next  = successorsOf(last)
            for j in next.count
            {
                let target = j == 0 ? next.first : next.second
                if isTail(function, target)
                {
                    continue
                }

                // What this block dominates does not hold the target, unless the target goes back.
                let top = graph.dominates(target, block) ? target : graph.dominator[target]
                .limit[block] = Swag.min(.limit[block], .depth[top])
            }

            .size[block]    += function.blocks[block].count
            .returns[block] += last.op == .Return ? 1_u32 : 0
            if block != 0
            {
                let parent = graph.dominator[block]
                .size[parent]    += .size[block]
                .returns[parent] += .returns[block]

                // A target that `parent` dominates directly is not a way out of it.
                .limit[parent] = Swag.min(.limit[parent], .limit[block])
            }
        }

        var head = NoValue
        for block in graph.order where block != 0 and .size[block] >= MinPartSize
        {
            let isClosed = .limit[block] >= .depth[block]
            let left     = .size[0] - .size[block] + 2
            if isClosed and left <= MaxCalleeSize and .returns[block] != .returns[0] and (head == NoValue or .size[block] < .size[head])
            {
                head = block
            }
        }

        return head
    }

    mtd findBlocks(function: *IrFunction, graph: *const FlowGraph, head: u32)
    {
        .blocks.clear()
        reset(ref .newBlock, function.blocks.count, NoValue)
        reset(ref .isShared, function.blocks.count, false)
        for i in cast(u32, function.blocks.count) where graph.dominates(head, i)
        {
            .addBlock(i, false)
        }

        // The returns that both parts go to are copied.
        for i in .blocks.count
        {
            let next = successorsOf(function.terminatorOf(.blocks[i]))
            for j in next.count
            {
                .addBlock(j == 0 ? next.first : next.second, true)
            }
        }

        // A return that both parts go to can write the same values as the long part.
        reset(ref .isBefore, function.blocks.count, false)
        .pending.clear()
        .pending.add(head)
        while .pending.count != 0
        {
            for block in graph.predecessorsOf(.pending.popBack()) where not .isBefore[block] and not graph.dominates(head, block)
            {
                .isBefore[block] = true
                .pending.add(block)
            }
        }
    }

    // The first block of the long part is a new one.
    mtd addBlock(block: u32, isShared: bool)
    {
        if .newBlock[block] == NoValue
        {
            .isShared[block] = isShared
            .blocks.add(block)
            .newBlock[block] = cast(u32, .blocks.count)
        }
    }
}

private impl FunctionSplitter
{
    // Finds what each part reads and writes.
    mtd findValues(function: *IrFunction)
    {
        let count = function.values.count
        reset(ref .isRead, count, false)
        reset(ref .isReadOut, count, false)
        reset(ref .isDefined, count, false)
        reset(ref .definition, count, NoValue)
        for i in function.paramCount
        {
            .definition[i] = Several
        }

        for block in .blocks
        {
            let it = function.blocks[block]
            for at in it.first until it.first + it.count
            {
                let inst = ref function.code[at]
                visitReads(function, inst)
                {
                    .isRead[deref operand] = true
                }
                if writesValue(inst)
                {
                    .isDefined[inst.dst] = true
                }
            }
        }

        for block in cast(u32, function.blocks.count) where .isOutside(block)
        {
            let it = function.blocks[block]
            for at in it.first until it.first + it.count
            {
                let inst = ref function.code[at]
                visitReads(function, inst)
                {
                    .isReadOut[deref operand] = true
                }
                if writesValue(inst) and .isBefore[block]
                {
                    .definition[inst.dst] = .definition[inst.dst] == NoValue ? at : Several
                }
            }
        }
    }

    // Tells whether `block` stays in the short part. Only a return can be in both.
    mtd const isOutside(block: u32)->bool => .newBlock[block] == NoValue or .isShared[block]

    // Chooses the part of each stack variable. Returns false when both parts name one.
    mtd placeSlots(function: *IrFunction)->bool
    {
        reset(ref .stays, function.slots.count, false)
        for block in cast(u32, function.blocks.count) where .isOutside(block)
        {
            let it = function.blocks[block]
            for at in it.first until it.first + it.count where function.code[at].op == .SlotAddress
            {
                let inst = ref function.code[at]
                if .isReadOut[inst.dst] or .isRead[inst.dst] and (.isDefined[inst.dst] or .definition[inst.dst] == Several)
                {
                    .stays[inst.a] = true
                }
            }
        }

        var size = 0_u64
        for ref slot, i in function.slots where .stays[i]
        {
            size += slot.size
        }

        if size > MaxCalleeSlots
        {
            return false
        }

        for block in .blocks
        {
            let it = function.blocks[block]
            for at in it.first until it.first + it.count where function.code[at].op == .SlotAddress and .stays[function.code[at].a]
            {
                return false
            }
        }

        return true
    }

    // Finds the values to give to the long part. The addresses and the constants are computed again there.
    mtd chooseGiven(function: *IrFunction)->bool
    {
        .given.clear()
        for value in cast(u32, function.values.count) where .isRead[value] and .definition[value] != NoValue
        {
            if .isRepeated(function, value)
            {
                continue
            }

            if .given.count == MaxGiven or sizeOf(function.values[value]) > 8
            {
                return false
            }

            .given.add(value)
        }

        return true
    }

    mtd const isRepeated(function: *const IrFunction, value: u32)->bool
    {
        let at = .definition[value]
        if at >= Several or .isDefined[value]
        {
            return false
        }

        let inst = ref function.code[at]
        switch inst.op
        {
        case .Const, .GlobalAddress, .FuncAddress, .HostAddress: return true
        case .SlotAddress: return not .stays[inst.a]
        default:           return false
        }
    }

    // Returns the long part, whose first block computes the addresses and goes to `head`.
    mtd buildPart(function: *IrFunction, head: u32)->IrFunction
    {
        var part: IrFunction
        part.name          = #copy function.name
        part.returnType    = function.returnType
        part.paramCount    = cast(u32, .given.count)
        part.isLocal       = true
        part.isStrictFloat = function.isStrictFloat
        part.hasNewResult  = function.hasNewResult and .given.count != 0 and .given[0] == 0
        reset(ref .newValue, function.values.count, NoValue)
        reset(ref .newSlot, function.slots.count, NoValue)
        for value in .given
        {
            // An address computed from the one of the result is one more way to reach it.
            part.hasNewResult = part.hasNewResult and value < function.paramCount
            discard .rename(function, ref part, value)
        }

        let entry = part.addBlock()
        for .blocks.count
        {
            discard part.addBlock()
        }

        part.beginBlock(entry)
        for value in cast(u32, function.values.count) where .isRead[value] and .definition[value] < Several
        {
            if .isRepeated(function, value)
            {
                .copyInst(function, ref part, entry, function.code[.definition[value]])
            }
        }

        part.emit(entry, {op: .Jump, dst: NoValue, a: .newBlock[head], b: NoValue, position: function.code[function.blocks[head].first].position})
        for block in .blocks
        {
            let it    = function.blocks[block]
            let place = .newBlock[block]
            part.beginBlock(place)
            for at in it.first until it.first + it.count
            {
                .copyInst(function, ref part, place, function.code[at])
            }
        }

        return part
    }

    mtd copyInst(function, part: *IrFunction, block: u32, source: IrInst)
    {
        var inst   = source
        let traits = traitsOf(inst)
        if traits & .ReadsList
        {
            let first = cast(u32, part.arguments.count)
            for i in inst.imm
            {
                let argument = function.arguments[inst.b + i]
                part.arguments.add(.rename(function, part, argument))
            }

            inst.b = first
            if inst.op == .CallIndirect
            {
                inst.a = .rename(function, part, inst.a)
            }
        }
        else
        {
            visitReads(function, ref inst)
            {
                deref operand = .rename(function, part, deref operand)
            }
        }

        if writesValue(ref inst)
        {
            inst.dst = .rename(function, part, inst.dst)
        }

        switch inst.op
        {
        case .SlotAddress:
            if .newSlot[inst.a] == NoValue
            {
                let slot = function.slots[inst.a]
                .newSlot[inst.a] = part.addSlot(slot.size, slot.align)
            }

            inst.a = .newSlot[inst.a]

        case .Jump:
            inst.a = .newBlock[inst.a]

        case .Branch:
            inst.a = .newBlock[inst.a]
            inst.b = .newBlock[inst.b]

        default:
            break
        }

        part.emit(block, inst)
    }

    mtd rename(function, part: *IrFunction, value: u32)->u32
    {
        if .newValue[value] == NoValue
        {
            .newValue[value] = part.addValue(function.values[value])
        }

        return .newValue[value]
    }
}

// Tells whether `block` only returns, so that a copy of it costs little.
private func isTail(function: *IrFunction, block: u32)->bool
{
    return block != 0 and function.blocks[block].count <= MaxTailSize and function.terminatorOf(block).op == .Return
}

// Tells whether a part of `function` can become another one.
func canSplit(function: *const IrFunction)->bool => not function.isKept and not function.isInlined and not function.isOpening
