#global internal

using Core

// Writes the module of one entry point.
//
// A value of the IR can be written several times. SPIR-V only has values written once, so the writer follows the
// structure of the function with the id that each variable has at that point, and joins them by an `OpPhi` where several
// ways meet.
struct SpirvWriter
{
    private
    {
        module:      maybe *IrModule
        function:    maybe *IrFunction
        words:       SpirvWords
        memory:      SpirvMemory
        images:      SpirvImages
        rays:        SpirvRays
        stage:       SpirvStage
        graph:       FlowGraph
        definitions: Definitions
        needs:       ValueNeeds
        structure:   FlowStructure
        liveness:    BlockLiveness

        whole:   Array!{u32}            // Id of each value, or zero
        low:     Array!{u32}            // Id of its low 32 bits
        mask:    Array!{u32}            // Id of its truth values
        places:  Array!{SpirvPlace}     // What each value adds up to, by `placeOf`
        placeOf: Array!{u32}

        resources:     Array!{SpirvResource}
        hasIndirect:   bool     // A descriptor index does not come directly from the push constants.
        hasUnlisted:   bool     // A resource access cannot be described by a table entry.

        variables:  Array!{u32}     // Values that need merges
        variableOf: Array!{u32}     // Index of each one, or `NoValue`
        current:    Array!{u32}     // Id that each variable has here, or zero
        states:     Array!{u32}     // Copies of `current` for the ways that meet elsewhere
        incoming:   Array!{Incoming}
        breaks:     Array!{Meeting}     // Where each part of the structure ends
        turns:      Array!{Meeting}     // Where each loop starts its next turn
        label:      u32     // Block being written
        position:   u32
        isEnded:    bool     // The code has just written what ends the invocation
    }
}

// Describes a way to a block: where it comes from, and the variables there.
private struct Incoming
{
    next:  u32     // Next one of the same block, or `NoValue`
    from:  u32
    state: u32     // Place in `states`
}

// Holds a block that several ways lead to.
private struct Meeting
{
    label: u32
    first: u32 = NoValue
}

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

// Tells whether an instruction gives the address of a variable, which no other value changes.
private func isFixedAddress(inst: *const IrInst)->bool => inst.op == .SlotAddress or inst.op == .GlobalAddress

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
// Variables
private impl SpirvWriter
{
    // Makes variables of the values that are read after an exit crossed a loop: another way leads there, where they
    // have no value.
    mtd markDetours()
    {
        let isVariable = ref .definitions.isVariable
        for ref node, i in .structure.nodes where node.detour != NoValue
        {
            var at = node.detour
            while at != NoValue
            {
                isVariable[.structure.detours[at].flag] = true
                at = .structure.detours[at].next
            }

            for value in cast(u32, isVariable.count) where not isVariable[value] and .isLiveAfter(cast(u32, i), value)
            {
                // What is written before the part, or by its first block, is there on every way out of it.
                let inst = .definitions.at[value]
                isVariable[value] = inst != NoValue and
                                    .function!.code[inst].op != .Const and
                                    not .graph.dominates(.definitions.block[value], node.block)
            }
        }
    }

    // Gives up the variables that always hold one address.
    //
    // A pass that copies a block into two ways writes the address of a slot in each of them, for one value that the code after
    // them reads. A place needs no instruction, so that the last one written stands for all.
    mtd keepAddresses()
    {
        let isVariable = ref .definitions.isVariable
        let code       = .function!.code.toSlice()
        for value in isVariable.count where isVariable[value]
        {
            let last = .definitions.at[value]
            isVariable[value] = last == NoValue or not isFixedAddress(ref code[last])
        }

        for ref inst in code where inst.dst != NoValue and writesValue(inst)
        {
            let last = ref code[.definitions.at[inst.dst]]
            if isFixedAddress(last) and (inst.op != last.op or inst.a != last.a or inst.imm != last.imm)
            {
                isVariable[inst.dst] = true
            }
        }
    }

    // Tells whether something reads `value` after a part of the structure.
    mtd isLiveAfter(node, value: u32)->bool
    {
        let part = .structure.nodes[node]
        if part.target != NoValue and .liveness.isLive(part.target, value)
        {
            return true
        }

        var at = part.detour
        while at != NoValue
        {
            let detour = .structure.detours[at]
            if detour.flag == value or .liveness.isLive(detour.target, value)
            {
                return true
            }

            at = detour.next
        }

        return false
    }

    mtd startValues(shader: *const IrShader)
    {
        let count = .function!.values.count
        reset(ref .whole, count, 0)
        reset(ref .low, count, 0)
        reset(ref .mask, count, 0)
        reset(ref .placeOf, count, NoValue)
        reset(ref .variableOf, count, NoValue)
        reset(ref .breaks, .structure.nodes.count, Meeting{})
        reset(ref .turns, .structure.nodes.count, Meeting{})
        .variables.clear()
        .places.clear()
        .states.clear()
        .incoming.clear()
        for isVariable, i in .definitions.isVariable where isVariable
        {
            .variableOf[i] = cast(u32, .variables.count)
            .variables.add(cast(u32, i))
        }

        reset(ref .current, .variables.count, 0)

        // Each parameter is the address of a memory that the device gives.
        for i in .function.paramCount
        {
            let memory = shader.parameters[i].memory
            .placeOf[i] = i
            .places.add(SpirvPlace{root: rootOf(memory), index: i})
        }
    }

    // Tells whether a variable only has its low bits.
    mtd isLowVariable(value: u32)->bool => .function!.values[value] == .I64 and not (.needs.forms[value] & .Whole)

    mtd typeOfVariable(value: u32)->u32
    {
        return .needs.isBoolean[value] ? .words.boolType() : .memory.typeOfIr(.isLowVariable(value) ? .I32 : .function!.values[value])
    }

    mtd startLabel(label: u32)
    {
        .words.emit(.Label, [label])
        .label = label
        .memory.startBlock()
        .images.startBlock()
    }

    // Adds a way from here to a block.
    mtd addWay(meeting: *Meeting)
    {
        if meeting.label == 0
        {
            meeting.label = .words.newId()
        }

        .incoming.add(Incoming{meeting.first, .label, cast(u32, .states.count)})
        .states.add(.current.toSlice())
        meeting.first = cast(u32, .incoming.count - 1)
    }

    // Goes to a block from here.
    mtd goTo(meeting: *Meeting)
    {
        .addWay(meeting)
        .words.emit(.Branch, [meeting.label])
    }

    // Starts a block with what its ways give to the variables that are read after `node`, or in the next turn of this
    // loop with `isTurn`. Tells whether there is a way to it.
    mtd meet(meeting: Meeting, node: u32, isTurn = false)->bool
    {
        .startLabel(meeting.label)
        if meeting.first == NoValue
        {
            return false
        }

        let block = isTurn ? .structure.nodes[node].block : NoValue
        for value, i in .variables
        {
            let first  = .states[.incoming[meeting.first].state + i]
            var isSame = true
            var at     = meeting.first
            while at != NoValue
            {
                isSame = isSame and .states[.incoming[at].state + i] == first
                at     = .incoming[at].next
            }

            .current[i] = isSame ? first : 0_u32
            if isSame or not (isTurn ? .liveness.isLive(block, value) : .isLiveAfter(node, value))
            {
                continue
            }

            let type = .typeOfVariable(value)
            var ways: Array!{u32}
            at = meeting.first
            while at != NoValue
            {
                let way = .incoming[at]
                let id  = .states[way.state + i]
                ways.add([id != 0 ? id : .undefined(type), way.from])
                at = way.next
            }

            .current[i] = .words.compute(.Phi, type, ways.toSlice())
        }

        return true
    }

    mtd undefined(type: u32)->u32 => .words.constantOf(.Undef, type)
}

// ------------------------------------------------------------------------------------------------
// Structure
private impl SpirvWriter
{
    // Writes a list of parts, and tells whether its end is reached.
    mtd writeList(first: u32)->bool
    {
        var at = first
        while at != NoValue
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

            at = node.next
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
    mtd exitOf(list: u32)->maybe *Meeting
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
            var rest: Meeting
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

// ------------------------------------------------------------------------------------------------
// Values
private impl SpirvWriter
{
    // Returns the id of a value of the IR, whose type is that of [[Compiler.SpirvMemory.typeOfIr]], or `bool` for a
    // truth value.
    mtd wholeOf(value: u32)->u32
    {
        let variable = .variableOf[value]
        let id       = variable != NoValue ? .current[variable] : .whole[value]
        if id != 0
        {
            return id
        }

        // Only a variable can be read before it is written. A refused shader has blocks that are left empty.
        Swag.assert(variable != NoValue or .memory.failure.count != 0, "a value is read before it is written")
        return .undefined(variable != NoValue ? .typeOfVariable(value) : .needs.isBoolean[value] ? .words.boolType() : .memory.typeOfIr(.function!.values[value]))
    }

    // Returns the id of a number, even for a truth value.
    mtd numberOf(value: u32)->u32
    {
        let id = .wholeOf(value)
        return .needs.isBoolean[value] ? .words.compute(.Select, .words.uintType(), [id, .words.uint(1), .words.uint(0)]) : id
    }

    // Returns the id of a truth value, even for a number.
    mtd conditionOf(value: u32)->u32
    {
        let id = .wholeOf(value)
        return .needs.isBoolean[value] ? id : .words.compute(.INotEqual, .words.boolType(), [id, .words.uint(0)])
    }

    // Returns the id of the low 32 bits of an integer.
    mtd lowOf(value: u32)->u32
    {
        if .function!.values[value] != .I64
        {
            return .numberOf(value)
        }

        if .low[value] != 0
        {
            return .low[value]
        }

        let id = .wholeOf(value)
        return .variableOf[value] != NoValue and .isLowVariable(value) ? id : .words.compute(.UConvert, .words.uintType(), [id])
    }

    // Returns the id of the truth values of a mask.
    mtd maskOf(value: u32)->u32
    {
        if .mask[value] != 0
        {
            return .mask[value]
        }

        let count = laneCount(.function!.values[value])
        let type  = .words.vectorType(.words.boolType(), count)
        let inst  = .needs.definitionOf(value)
        if inst and inst.op == .Const
        {
            return .words.repeated(type, .words.truth(inst.imm != 0), count)
        }

        let zero = .words.repeated(.memory.typeOfIr(vectorTypeOf(.I32, count)), .words.uint(0), count)
        return .words.compute(.INotEqual, type, [.wholeOf(value), zero])
    }

    // Returns what a value adds up to.
    mtd sumOf(value: u32)->SpirvPlace
    {
        if .placeOf[value] != NoValue
        {
            return .places[.placeOf[value]]
        }

        var result: SpirvPlace
        result.addTerm(.lowOf(value), 1)
        return result
    }
}

// ------------------------------------------------------------------------------------------------
// Instructions
private impl SpirvWriter
{
    mtd writeBlock(index: u32)
    {
        let block = .function!.blocks[index]
        for at in block.first until block.first + block.count - 1
        {
            let inst = ref .function.code[at]
            if .memory.failure.count == 0
            {
                .position = inst.position
                if inst.op == .Load and inst.dst != NoValue and .needs.forms[inst.dst] != 0
                {
                    .shareReads(at, block.first + block.count)
                }

                .write(inst)
                if traitsOf(inst.op) & .Effect and not onlyFollowsRay(inst)
                {
                    .memory.forgetReads()
                }
            }
        }
    }

    // Reads a whole element at once when the block reads several of its members.
    mtd shareReads(first, last: u32)
    {
        let function = unwrap .function
        let load     = ref function.code[first]
        var size     = 0_u64
        var count    = 0_u32
        for at in first until last
        {
            let inst   = ref function.code[at]
            let traits = traitsOf(inst.op)
            if traits & .Effect
            {
                break
            }

            if inst.op == .Load and inst.a == load.a and .needs.forms[inst.dst] != 0
            {
                size  += sizeOf(inst.type)
                count += 1
            }
        }

        if count > 1 and .variableOf[load.a] == NoValue
        {
            .memory.loadRecord(.accessed(.sumOf(load.a).moved(load.imm), .Read), size)
        }
    }

    // Gives its id to the value of an instruction.
    mtd define(inst: *const IrInst, id: u32)
    {
        let variable = .variableOf[inst.dst]
        if variable != NoValue
        {
            .current[variable] = id
        }
        else
        {
            .whole[inst.dst] = id
        }
    }

    mtd write(inst: *IrInst)
    {
        switch inst.op
        {
        case .Nop, .Prefetch, .Breakpoint:
            return

        case .Store:
            let id = .needs.isBoolean[inst.b] ? .numberOf(inst.b) : .wholeOf(inst.b)
            .memory.store(.accessed(.sumOf(inst.a).moved(inst.imm), .Write), inst.type, id)
            return

        case .MemZero:
            .memory.clear(.accessed(.sumOf(inst.a), .Write), inst.imm)
            return

        case .MemCopy:
            .memory.copy(.accessed(.sumOf(inst.a), .Write), .accessed(.sumOf(inst.b), .Read), inst.imm)
            return

        case .Device:
            .writeDevice(inst)
            return

        default:
            break
        }

        let form = inst.dst != NoValue ? .needs.forms[inst.dst] : cast(ValueForm, 0)
        if form == 0
        {
            return
        }

        let product = .needs.productIn(inst)
        if product
        {
            .writeProductSum(inst, product)
        }
        else if .function!.values[inst.dst] == .I64
        {
            .writeWide(inst, form)
        }
        else if inst.op == .Each
        {
            .writeEach(inst, form)
        }
        else if .needs.isBoolean[inst.dst] or traitsOf(inst.op) & .Compares
        {
            .writeBoolean(inst)
        }
        else
        {
            .define(inst, .resultOf(inst))
        }
    }

    // Writes an instruction that gives 64 bits, in the forms that are read.
    mtd writeWide(inst: *IrInst, form: ValueForm)
    {
        let isVariable = .variableOf[inst.dst] != NoValue
        if form & .Place and not isVariable
        {
            .placeOf[inst.dst] = cast(u32, .places.count)
            .places.add(.placeAt(inst))
        }

        if form & .Whole
        {
            .define(inst, .wideOf(inst))
            if not isVariable and form & .Low
            {
                .low[inst.dst] = .words.compute(.UConvert, .words.uintType(), [.whole[inst.dst]])
            }
        }
        else if form & (.Low | .Place) and (isVariable or form & .Low)
        {
            let id = .lowResultOf(inst)
            if isVariable
            {
                .define(inst, id)
            }
            else
            {
                .low[inst.dst] = id
            }
        }
    }

    // A computed index, a merge or a load through a variable needs conservative synchronization.
    mtd descriptorOffset(value: u32)->u32
    {
        let load = .needs.definitionOf(value)
        if not load or load.op != .Load or load.type != .I32 or .placeOf[load.a] == NoValue
        {
            return NoValue
        }

        let address = .places[.placeOf[load.a]].moved(load.imm)
        if address.root != .Constants or address.isUnknown or address.termCount != 0 or address.offset < 0 or address.offset >= Swag.U32.Max
        {
            return NoValue
        }

        return cast(u32, address.offset)
    }

    // Collect accesses where the writer emits them, after optimization has removed unused paths.
    mtd accessed(place: SpirvPlace, access: SpirvAccess)->SpirvPlace
    {
        if place.root != .Resource
        {
            return place
        }

        let table = .module!.device.resources[place.index]
        let stride = table.layout == NoValue ? 0_u32 : .module.device.layouts[table.layout].size
        let format = cast(u32, table.format)
        var dimension: SpirvImageDimension
        if table.kind == .Image
        {
            switch table.shape
            {
            case .Plane:  dimension = .Image2D
            case .Planes: dimension = .Image2DArray
            case .Volume: dimension = .Image3D
            default:      dimension = .Unknown
            }
        }

        .hasUnlisted = .hasUnlisted or place.isUnknown
        .hasIndirect = .hasIndirect or place.descriptorOffset == NoValue
        for ref used in .resources where used.set == table.set and used.binding == table.binding and
                                          used.kind == table.kind and used.descriptorOffset == place.descriptorOffset and
                                          used.stride == stride and used.format == format and used.dimension == dimension
        {
            used.access |= access
            return place
        }

        .resources.add({table.set, table.binding, place.descriptorOffset, stride, format, table.kind, access, dimension})
        return place
    }

    // Returns what the address that `inst` gives adds up to.
    mtd placeAt(inst: *IrInst)->SpirvPlace
    {
        var result: SpirvPlace
        switch inst.op
        {
        case .Const:
            result.offset = cast #bit(s64, inst.imm)

        case .Add, .Sub:
            result = .sumOf(inst.a)
            result.addPlace(.sumOf(inst.b), inst.op == .Add ? 1_s64 : -1)

        case .Mul, .Shl:
            let factor = .needs.definitionOf(inst.b)
            if factor and factor.op == .Const
            {
                result.addPlace(.sumOf(inst.a), inst.op == .Mul ? cast #bit(s64, factor.imm) : 1_s64 << cast(u32, factor.imm & 63))
            }
            else
            {
                result.addTerm(.lowResultOf(inst), 1)
            }

        case .ExtendU, .ExtendS:
            result.addTerm(.numberOf(inst.a), 1)

        case .ResourceAddress:
            result.root       = .module!.device.resources[inst.detail].kind == .Workgroup ? .Workgroup : .Resource
            result.index      = inst.detail
            result.descriptor = .numberOf(inst.a)
            result.descriptorOffset = .descriptorOffset(inst.a)
            result.isUniform  = .needs.sameness[inst.a] == .Always

        case .SlotAddress:
            result.root   = .Slot
            result.index  = inst.a
            result.offset = cast #bit(s64, inst.imm)

        case .GlobalAddress:
            result.root   = .Data
            result.offset = cast #bit(s64, inst.imm)

        default:
            result.addTerm(.lowResultOf(inst), 1)
        }

        return result
    }

    // Returns the id of the low 32 bits of what an instruction gives.
    mtd lowResultOf(inst: *IrInst)->u32
    {
        let type = .words.uintType()
        switch inst.op
        {
        case .Const:  return .words.uint(cast #wrap(u32, inst.imm))
        case .Copy:   return .lowOf(inst.a)
        case .ExtendU, .ExtendS: return .numberOf(inst.a)
        case .Neg:    return .words.compute(.SNegate, type, [.lowOf(inst.a)])
        case .Not:    return .words.compute(.Not, type, [.lowOf(inst.a)])
        case .Select: return .words.compute(.Select, type, [.conditionOf(cast(u32, inst.imm)), .lowOf(inst.a), .lowOf(inst.b)])
        case .Add, .Sub, .Mul, .And, .Or, .Xor, .Shl: return .words.compute(opcodeOf(inst.op), type, [.lowOf(inst.a), .lowOf(inst.b)])
        default:      return .words.compute(.UConvert, type, [.wideOf(inst)])
        }
    }

    // Returns the id of the 64 bits that an instruction gives.
    mtd wideOf(inst: *IrInst)->u32
    {
        let type = .memory.typeOfIr(.I64)
        switch inst.op
        {
        case .Const:
            return .words.constantOf(.Constant, type, [cast #wrap(u32, inst.imm), cast(u32, inst.imm >> 32)])

        case .ExtendU:
            return .words.compute(.UConvert, type, [.numberOf(inst.a)])

        case .ExtendS:
            return .words.compute(.SConvert, type, [.numberOf(inst.a)])

        case .ResourceAddress, .SlotAddress, .GlobalAddress:
            .memory.refuse("an address that is used as a number")
            return .words.constantOf(.ConstantNull, type)

        default:
            return .resultOf(inst)
        }
    }

    // Writes an instruction whose value is one truth value.
    mtd writeBoolean(inst: *IrInst)
    {
        let truth = .words.boolType()
        let type  = .function!.values[inst.a < .function.values.count and inst.op != .Const ? inst.a : inst.dst]
        var id    = 0_u32
        switch inst.op
        {
        case .Const:
            id = .words.truth(inst.imm != 0)

        case .Copy:
            id = .wholeOf(inst.a)

        case .And:
            id = .words.compute(.LogicalAnd, truth, [.wholeOf(inst.a), .wholeOf(inst.b)])

        case .Or:
            id = .words.compute(.LogicalOr, truth, [.wholeOf(inst.a), .wholeOf(inst.b)])

        case .Xor:
            id = .words.compute(.LogicalNotEqual, truth, [.wholeOf(inst.a), .wholeOf(inst.b)])

        case .Select:
            id = .words.compute(.Select, truth, [.conditionOf(cast(u32, inst.imm)), .wholeOf(inst.a), .wholeOf(inst.b)])

        case .Compute:
            id = .deviceResultOf(inst, truth)

        case .Eq, .Ne where .needs.isBoolean[inst.a] and .needs.isBoolean[inst.b]:
            let other = .needs.definitionOf(inst.b)
            if other and other.op == .Const
            {
                let isSame = (inst.op == .Eq) == (other.imm != 0)
                id = isSame ? .wholeOf(inst.a) : .words.compute(.LogicalNot, truth, [.wholeOf(inst.a)])
            }
            else
            {
                id = .words.compute(inst.op == .Eq ? .LogicalEqual : .LogicalNotEqual, truth, [.wholeOf(inst.a), .wholeOf(inst.b)])
            }

        default:
            id = .words.compute(opcodeOf(inst.op), truth, [.signed(inst.a, inst.op, type), .signed(inst.b, inst.op, type)])
        }

        .define(inst, id)
    }

    // Returns the id of an operand, whose sign is where the operation looks for it.
    mtd signed(value: u32, op: IrOp, type: IrType)->u32
    {
        let id = .numberOf(value)
        if type != .I8 and type != .I16 or op != .LtS and op != .LeS and op != .ShrS and op != .DivS and op != .RemS and op != .ExtendS and op != .IntToFloatS
        {
            return id
        }

        let shift = .words.uint(type == .I8 ? 24_u32 : 16)
        let uint  = .words.uintType()
        return .words.compute(.ShiftRightArithmetic, uint, [.words.compute(.ShiftLeftLogical, uint, [id, shift]), shift])
    }

    // Returns the id of what an instruction gives, for one that is neither a truth value nor an operation on lanes.
    mtd resultOf(inst: *IrInst)->u32
    {
        let function = unwrap .function
        let type     = .memory.typeOfIr(function.values[inst.dst])
        switch inst.op
        {
        case .Const:
            let bits = cast(u32, inst.imm & 0xFFFF_FFFF)
            return .memory.constant(inst.type, [bits, bits, bits, bits])

        case .Copy:
            return .needs.isBoolean[inst.a] ? .numberOf(inst.a) : .wholeOf(inst.a)

        case .Load:
            return .memory.load(.accessed(.sumOf(inst.a).moved(inst.imm), .Read), inst.type)

        case .Extract:
            let source = .needs.sourceOf(inst.a, inst.detail)
            return .laneOfValue(source.value, source.lane)

        case .Insert, .Shuffle:
            return .assemble(inst, type)

        case .Spread:
            let id = .wholeOf(inst.a)
            return .words.spread(type, id, laneCount(inst.type))

        case .Compute:
            return .deviceResultOf(inst, type)

        case .Truncate:
            let id = .lowOf(inst.a)
            return inst.type == .I32 ? id : .narrow(id, inst.type)

        case .Select:
            return .words.compute(.Select, type, [.conditionOf(cast(u32, inst.imm)), .numberOf(inst.a), .numberOf(inst.b)])

        default:
            let from = function.values[inst.a]
            let last = traitsOf(inst.op) & .ReadsImm ? .wholeOf(cast(u32, inst.imm)) : 0_u32
            let b    = traitsOf(inst.op) & .ReadsB ? .signed(inst.b, inst.op, from) : 0_u32
            let id   = .apply(inst.op, inst.type, from, .signed(inst.a, inst.op, from), b, last)
            .keepRounding(inst, id)
            return inst.type == .I8 or inst.type == .I16 ? .narrow(id, inst.type) : id
        }
    }

    // Keeps the low bits of a number that is narrower than 32 bits.
    mtd narrow(id: u32, type: IrType)->u32 => .words.compute(.BitwiseAnd, .words.uintType(), [id, .words.uint(type == .I8 ? 0xFF_u32 : 0xFFFF)])

    // Returns the id of a lane of a value.
    mtd laneOfValue(value, lane: u32)->u32
    {
        let type = .function!.values[value]
        if not hasLanes(type)
        {
            return .numberOf(value)
        }

        let inst = .needs.definitionOf(value)
        let part = .memory.typeOfIr(laneOf(type))
        if inst and inst.op == .Const
        {
            return .words.constantOf(.Constant, part, [cast(u32, inst.imm & 0xFFFF_FFFF)])
        }

        return .words.compute(.CompositeExtract, part, [.wholeOf(value), lane])
    }

    // Returns the id of a vector whose lanes come from others.
    mtd assemble(inst: *IrInst, type: u32)->u32
    {
        let count = laneCount(inst.type)
        var from: [4] struct {value: u32, lane: u32}
        for i in count
        {
            let next = .needs.laneIn(inst, i)
            from[i] = .needs.sourceOf(next.value, next.lane)
        }

        // The lanes of one or of two vectors.
        var vectors: [2] u32 = [NoValue, NoValue]
        var isShuffle        = true
        for i in count
        {
            let value = from[i].value
            if not hasLanes(.function!.values[value])
            {
                isShuffle = false
            }
            else if value != vectors[0] and value != vectors[1]
            {
                let place = vectors[0] == NoValue ? 0_u32 : 1
                isShuffle      = isShuffle and vectors[place] == NoValue
                vectors[place] = value
            }
        }

        if isShuffle
        {
            let first = vectors[0]
            let next  = vectors[1] != NoValue ? vectors[1] : first
            let left  = laneCount(.function!.values[first])
            var given: Array!{u32} = [.wholeOf(first), .wholeOf(next)]
            var isAll = left == count
            for i in count
            {
                given.add(from[i].value == first ? from[i].lane : left + from[i].lane)
                isAll = isAll and from[i].value == first and from[i].lane == i
            }

            return isAll ? given[0] : .words.compute(.VectorShuffle, type, given.toSlice())
        }

        // A vector whose lanes follow each other is given as it is.
        var parts: Array!{u32}
        var at = 0_u32
        while at < count
        {
            let lanes = laneCount(.function!.values[from[at].value])
            var isAll = lanes > 1 and at + lanes <= count
            for i in lanes where isAll
            {
                isAll = from[at + i].value == from[at].value and from[at + i].lane == i
            }

            parts.add(isAll ? .wholeOf(from[at].value) : .laneOfValue(from[at].value, from[at].lane))
            at += isAll ? lanes : 1_u32
        }

        return .words.compute(.CompositeConstruct, type, parts.toSlice())
    }

    // Writes an operation on each lane, as a mask, as a vector or both.
    mtd writeEach(inst: *IrInst, form: ValueForm)
    {
        let op    = eachOpOf(inst.detail)
        let count = laneCount(inst.type)
        let bools = .words.vectorType(.words.boolType(), count)
        let from  = .function!.values[inst.a]
        if traitsOf(op) & .Compares
        {
            let id = .words.compute(opcodeOf(op), bools, [.wholeOf(inst.a), .wholeOf(inst.b)])
            if .variableOf[inst.dst] == NoValue
            {
                .mask[inst.dst] = id
            }

            if form & .Whole
            {
                let type = .memory.typeOfIr(inst.type)
                let ones = .words.repeated(type, .words.uint(Swag.U32.Max), count)
                .define(inst, .words.compute(.Select, type, [id, ones, .words.repeated(type, .words.uint(0), count)]))
            }

            return
        }

        if not (form & .Whole)
        {
            let opcode: SpvOp = op == .And ? .LogicalAnd : op == .Or ? .LogicalOr : op == .Xor ? .LogicalNotEqual : .LogicalNot
            let given         = [.maskOf(inst.a), op != .Not ? .maskOf(inst.b) : 0_u32]
            .mask[inst.dst] = .words.compute(opcode, bools, given[0 until op == .Not ? 1_u64 : 2])
            return
        }

        if op == .Select
        {
            .define(inst, .words.compute(.Select, .memory.typeOfIr(inst.type), [.maskOf(cast(u32, inst.imm)), .wholeOf(inst.a), .wholeOf(inst.b)]))
            return
        }

        // A device multiplies by one number at once.
        if op == .MulF
        {
            let sides = .needs.factorOf(inst)
            if sides.lane != NoValue
            {
                let id = .words.compute(.VectorTimesScalar, .memory.typeOfIr(inst.type), [.wholeOf(sides.vector), .wholeOf(sides.lane)])
                .keepRounding(inst, id)
                .define(inst, id)
                return
            }
        }

        let b    = traitsOf(op) & .ReadsB ? .wholeOf(inst.b) : 0_u32
        let last = traitsOf(op) & .ReadsImm ? .wholeOf(cast(u32, inst.imm)) : 0_u32
        let id   = .apply(op, inst.type, from, .wholeOf(inst.a), b, last)
        .keepRounding(inst, id)
        .define(inst, id)
    }

    // Forbids to merge an operation with another one when it must round by itself.
    mtd keepRounding(inst: *const IrInst, id: u32)
    {
        if isRounded(inst)
        {
            .words.decorate(id, .NoContraction)
        }
    }

    // Writes a product and the sum that it is a part of as one operation.
    mtd writeProductSum(inst, product: *const IrInst)
    {
        let type = .memory.typeOfIr(inst.type)
        let sum  = .wholeOf(product.dst == inst.b ? inst.a : inst.b)
        if product.op != .Each
        {
            .define(inst, .words.extend(.Fma, type, [.wholeOf(product.a), .wholeOf(product.b), sum]))
            return
        }

        let sides  = .needs.factorOf(product)
        let factor = sides.lane != NoValue ? .words.spread(type, .wholeOf(sides.lane), laneCount(inst.type)) : .wholeOf(product.b)
        .define(inst, .words.extend(.Fma, type, [.wholeOf(sides.vector), factor, sum]))
    }

    // Writes an operation on numbers or on each lane of vectors, and returns its id.
    mtd apply(op: IrOp, type, from: IrType, a, b, c: u32)->u32
    {
        let words  = ref .words
        let result = .memory.typeOfIr(type)
        let count  = laneCount(type)
        let direct = opcodeOf(op)
        if direct != .Undef
        {
            let given = [a, b]
            return words.compute(direct, result, given[0 until traitsOf(op) & .ReadsB ? 2_u64 : 1])
        }

        switch op
        {
        case .SqrtF:
            return words.extend(.Sqrt, result, [a])

        case .FloorF:
            return words.extend(.Floor, result, [a])

        case .CeilF:
            return words.extend(.Ceil, result, [a])

        case .TruncF:
            return words.extend(.Trunc, result, [a])

        case .MulAddF:
            return words.extend(.Fma, result, [a, b, c])

        case .Copy:
            return a

        case .RoundF:

            // The one of the library can go to the even number.
            let half = words.repeated(result, words.constantOf(.Constant, words.floatType(), [cast #bit(u32, 0.5_f32)]), count)
            let size = words.extend(.Floor, result, [words.compute(.FAdd, result, [words.extend(.FAbs, result, [a]), half])])
            return words.compute(.FMul, result, [size, words.extend(.FSign, result, [a])])

        case .ExtendS, .ExtendU, .Truncate, .BitCast:
            return typeOfLanes(from) == typeOfLanes(type) ? a : words.compute(.Bitcast, result, [a])

        case .CountOnes where from != .I64:
            return words.compute(.BitCount, result, [a])

        case .TrailingZeros where from != .I64:

            // The library gives all the bits set for zero.
            return words.extend(.UMin, result, [words.extend(.FindILsb, result, [a]), words.repeated(result, words.uint(32), count)])

        case .LeadingZeros where from != .I64:
            return words.compute(.ISub, result, [words.repeated(result, words.uint(31), count), words.extend(.FindUMsb, result, [a])])

        case .SwapBytes where from != .I64:
            var sum = 0_u32
            for i in 4_u32
            {
                let moved = words.compute(.ShiftRightLogical, result, [a, words.repeated(result, words.uint(8 * i), count)])
                let byte  = words.compute(.BitwiseAnd, result, [moved, words.repeated(result, words.uint(0xFF), count)])
                let part  = words.compute(.ShiftLeftLogical, result, [byte, words.repeated(result, words.uint(24 - 8 * i), count)])
                sum = i == 0 ? part : words.compute(.BitwiseOr, result, [sum, part])
            }

            return sum

        default:
            .memory.refuse(Format.toString("the operation '%' on this type", nameOf(op)))
            return a
        }
    }

    // Writes a function that only depends on its arguments, and returns its id.
    mtd deviceResultOf(inst: *const IrInst, type: u32)->u32
    {
        let call = deviceCallOf(inst.detail)
        if not .isAvailable(call)
        {
            return .words.constantOf(.ConstantNull, type)
        }

        if call >= FirstDeviceInput
        {
            return .stage.read(call, ref .memory)
        }

        if readsTexture(call)
        {
            return .textureResultOf(inst, call, type)
        }

        var given: Array!{u32}
        for i in inst.imm
        {
            let argument = .argumentOf(inst, i)
            given.add(call == .Any or call == .All ? .maskOf(argument) : .wholeOf(argument))
        }

        switch call
        {
        case .Dot:             return .words.compute(.Dot, type, given.toSlice())
        case .ReverseBits:     return .words.compute(.BitReverse, type, given.toSlice())
        case .Any:             return .words.compute(.Any, type, given.toSlice())
        case .All:             return .words.compute(.All, type, given.toSlice())
        case .DerivativeX:     return .words.compute(.DPdx, type, given.toSlice())
        case .DerivativeY:     return .words.compute(.DPdy, type, given.toSlice())
        case .DerivativeWidth: return .words.compute(.Fwidth, type, given.toSlice())
        default:               return .words.extend(functionOf(call), type, given.toSlice())
        }
    }

    mtd argumentOf(inst: *const IrInst, index: u64)->u32 => .function!.arguments[inst.b + index]

    // Reads a texture, or what is known of it.
    mtd textureResultOf(inst: *const IrInst, call: IrDeviceCall, type: u32)->u32
    {
        let texture = .accessed(.sumOf(.argumentOf(inst, 0)), .Read)
        if not .isDescriptor(texture)
        {
            return .words.constantOf(.ConstantNull, type)
        }

        switch call
        {
        case .Fetch:       return .images.fetch(texture, .wholeOf(.argumentOf(inst, 1)), .wholeOf(.argumentOf(inst, 2)))
        case .Extent:      return .images.extent(texture, inst.imm > 1 ? .wholeOf(.argumentOf(inst, 1)) : 0_u32, type)
        case .LevelCount:  return .images.count(.ImageQueryLevels, texture)
        case .SampleCount: return .images.count(.ImageQuerySamples, texture)
        default:           break
        }

        let sampler = .accessed(.sumOf(.argumentOf(inst, 1)), .Read)
        let at      = .wholeOf(.argumentOf(inst, 2))
        if not .isDescriptor(sampler)
        {
            return .words.constantOf(.ConstantNull, type)
        }

        let last = .argumentOf(inst, 3)
        if call == .Sample
        {
            let bias     = .needs.definitionOf(last)
            let isAbsent = bias and bias.op == .Const and bias.imm == 0
            return .images.sample(texture, sampler, at, isAbsent ? 0_u32 : .wholeOf(last))
        }

        switch call
        {
        case .SampleLevel:    return .images.sampleLevel(texture, sampler, at, .wholeOf(last))
        case .SampleGradient: return .images.sampleGradient(texture, sampler, at, .wholeOf(last), .wholeOf(.argumentOf(inst, 4)))
        case .SampleCompare:  return .images.sampleCompare(texture, sampler, at, .wholeOf(last), .wholeOf(.argumentOf(inst, 4)))
        default: break
        }

        let channel = .needs.definitionOf(last)
        if not channel or channel.op != .Const
        {
            .memory.refuse("a channel that is not a constant")
        }

        return .images.gather(texture, sampler, at, .wholeOf(last))
    }

    // Tells whether an address is the one of a descriptor, and refuses the shader otherwise.
    mtd isDescriptor(place: SpirvPlace)->bool
    {
        let isKnown = place.root == .Resource and not place.isUnknown
        if not isKnown
        {
            .memory.refuse("an image that is only known when it runs")
        }

        return isKnown
    }

    // Tells whether the stage of the shader has a function of the device, and refuses it otherwise.
    mtd isAvailable(call: IrDeviceCall)->bool
    {
        let isKnown = .stage.has(call)
        if not isKnown
        {
            .memory.refuse("a function of 'Swag.Shader' that its stage does not have")
        }

        return isKnown
    }

    // Writes a function that other invocations can see.
    mtd writeDevice(inst: *const IrInst)
    {
        let call = deviceCallOf(inst.detail)
        var id   = 0_u32
        if not .isAvailable(call)
        {
            return
        }

        if followsRay(call)
        {
            id = .writeRay(inst, call)
            if inst.dst != NoValue
            {
                .define(inst, id != 0 ? id : .undefined(.memory.typeOfIr(inst.type)))
            }

            return
        }

        switch call
        {
        case .Discard:
            .words.emit(.TerminateInvocation)
            .isEnded = true

        case .EmitTasks:
            let payload = .memory.payloadId()
            var given: Array!{u32}
            for axis in 3_u32
            {
                given.add(.laneOfValue(.argumentOf(inst, 0), axis))
            }

            if payload != 0
            {
                given.add(payload)
            }

            .words.emit(.EmitMeshTasks, given.toSlice())
            .isEnded = true

        case .SetMeshCounts:
            .words.emit(.SetMeshOutputs, [.wholeOf(.argumentOf(inst, 0)), .wholeOf(.argumentOf(inst, 1))])

        case .Demote:
            .words.use(.DemoteToHelperInvocation)
            .words.emit(.DemoteToHelper)

        case .ControlBarrier:
            let group = .words.uint(SpvWorkgroupScope)
            .words.emit(.ControlBarrier, [group, group, .words.uint(SpvAcquireRelease | SpvWorkgroupMemory)])

        case .MemoryBarrier:
            .writeMemoryBarrier(inst)

        case .ImageLoad, .ImageStore:
            let image = .sumOf(.argumentOf(inst, 0))
            let at    = .wholeOf(.argumentOf(inst, 1))
            if not .isDescriptor(image)
            {
                return
            }

            if call == .ImageLoad
            {
                id = .images.read(.accessed(image, .Read), at)
            }
            else
            {
                .images.write(.accessed(image, .Write), at, .wholeOf(.argumentOf(inst, 2)))
            }

        default:
            let isCompared = call == .AtomicCompare
            let last       = .wholeOf(.argumentOf(inst, inst.imm - 1))
            let given      = [last, isCompared ? .wholeOf(.argumentOf(inst, 1)) : 0_u32]
            let target = .accessed(.sumOf(.argumentOf(inst, 0)), .Read | .Write | .Atomic)
            id = .memory.change(atomicOf(call), target, inst.type, isCompared, given[0 until isCompared ? 2_u64 : 1])
        }

        if inst.dst != NoValue and id != 0
        {
            .define(inst, id)
        }
    }

    // Writes a function that follows a ray, and returns its id when it gives something.
    mtd writeRay(inst: *const IrInst, call: IrDeviceCall)->u32
    {
        let ray = .memory.rayOf(.sumOf(.argumentOf(inst, 0)))
        if ray == 0
        {
            return 0
        }

        if call == .RayStart
        {
            var given: Array!{u32}
            for i in 1 until inst.imm
            {
                given.add(.wholeOf(.argumentOf(inst, i)))
            }

            .hasUnlisted = true     // Acceleration structures use their own table.
            .rays.begin(ray, given.toSlice())
            return 0
        }

        if call < .HitKind
        {
            return .rays.move(call, ray, call == .RayAcceptBox ? .wholeOf(.argumentOf(inst, 1)) : 0_u32)
        }

        let hit = .needs.definitionOf(.argumentOf(inst, 1))
        if not hit or hit.op != .Const
        {
            .memory.refuse("a hit that is not a constant")
            return 0
        }

        return .rays.read(call, ray, cast(u32, hit.imm), ref .memory)
    }

    mtd writeMemoryBarrier(inst: *const IrInst)
    {
        let kinds = .needs.definitionOf(.argumentOf(inst, 0))
        if not kinds or kinds.op != .Const
        {
            .memory.refuse("a barrier whose memories are not a constant")
            return
        }

        // The bits are those of `Swag.Shader.MemoryKind`.
        const Memories = [SpvBufferMemory, SpvWorkgroupMemory, SpvImageMemory]
        var semantics = SpvAcquireRelease
        for memory, i in Memories where kinds.imm & (1_u64 << cast(u32, i)) != 0
        {
            semantics |= memory
        }

        .words.emit(.MemoryBarrier, [.words.uint(SpvDeviceScope), .words.uint(semantics)])
    }
}

// Returns the type that the lanes of a value have in a module, where there is no number narrower than 32 bits.
private func typeOfLanes(type: IrType)->IrType
{
    let lane = laneOf(type)
    return lane == .I8 or lane == .I16 ? .I32 : lane
}

// Returns the instruction that does the same as an operation of the IR, or `Undef`.
private func opcodeOf(op: IrOp)->SpvOp
{
    switch op
    {
    case .Add:         return .IAdd
    case .Sub:         return .ISub
    case .Mul:         return .IMul
    case .DivS:        return .SDiv
    case .DivU:        return .UDiv
    case .RemS:        return .SRem
    case .RemU:        return .UMod
    case .And:         return .BitwiseAnd
    case .Or:          return .BitwiseOr
    case .Xor:         return .BitwiseXor
    case .Shl:         return .ShiftLeftLogical
    case .ShrS:        return .ShiftRightArithmetic
    case .ShrU:        return .ShiftRightLogical
    case .Neg:         return .SNegate
    case .Not:         return .Not
    case .AddF:        return .FAdd
    case .SubF:        return .FSub
    case .MulF:        return .FMul
    case .DivF:        return .FDiv
    case .NegF:        return .FNegate
    case .Eq:          return .IEqual
    case .Ne:          return .INotEqual
    case .LtS:         return .SLessThan
    case .LeS:         return .SLessThanEqual
    case .LtU:         return .ULessThan
    case .LeU:         return .ULessThanEqual
    case .EqF:         return .FOrdEqual
    case .NeF:         return .FUnordNotEqual
    case .LtF:         return .FOrdLessThan
    case .LeF:         return .FOrdLessThanEqual
    case .IntToFloatS: return .ConvertSToF
    case .IntToFloatU: return .ConvertUToF
    case .FloatToIntS: return .ConvertFToS
    case .FloatToIntU: return .ConvertFToU
    default:           return .Undef
    }
}

// Returns the function of the library that a device call names.
private func functionOf(call: IrDeviceCall)->SpvExt
{
    switch call
    {
    case .Cross:        return .Cross
    case .Length:       return .Length
    case .Normalize:    return .Normalize
    case .MinF:         return .FMin
    case .MaxF:         return .FMax
    case .MinS:         return .SMin
    case .MaxS:         return .SMax
    case .MinU:         return .UMin
    case .MaxU:         return .UMax
    case .AbsF:         return .FAbs
    case .AbsS:         return .SAbs
    case .Sin:          return .Sin
    case .Cos:          return .Cos
    case .Tan:          return .Tan
    case .ASin:         return .Asin
    case .ACos:         return .Acos
    case .ATan:         return .Atan
    case .ATan2:        return .Atan2
    case .SinH:         return .Sinh
    case .CosH:         return .Cosh
    case .TanH:         return .Tanh
    case .Pow:          return .Pow
    case .Exp:          return .Exp
    case .Exp2:         return .Exp2
    case .Log:          return .Log
    case .Log2:         return .Log2
    case .RoundEven:    return .RoundEven
    case .PackHalf2:    return .PackHalf2x16
    case .PackUnorm2:   return .PackUnorm2x16
    case .PackSnorm2:   return .PackSnorm2x16
    case .PackUnorm4:   return .PackUnorm4x8
    case .PackSnorm4:   return .PackSnorm4x8
    case .UnpackHalf2:  return .UnpackHalf2x16
    case .UnpackUnorm2: return .UnpackUnorm2x16
    case .UnpackSnorm2: return .UnpackSnorm2x16
    case .UnpackUnorm4: return .UnpackUnorm4x8
    case .UnpackSnorm4: return .UnpackSnorm4x8
    default:            return .None
    }
}

// Returns the instruction of an atomic.
private func atomicOf(call: IrDeviceCall)->SpvOp
{
    switch call
    {
    case .AtomicAdd:      return .AtomicIAdd
    case .AtomicAnd:      return .AtomicAnd
    case .AtomicOr:       return .AtomicOr
    case .AtomicXor:      return .AtomicXor
    case .AtomicMinS:     return .AtomicSMin
    case .AtomicMinU:     return .AtomicUMin
    case .AtomicMaxS:     return .AtomicSMax
    case .AtomicMaxU:     return .AtomicUMax
    case .AtomicExchange: return .AtomicExchange
    default:              return .AtomicCompareExchange
    }
}

// Returns what an address starts from in a memory that the device gives.
private func rootOf(memory: IrShaderMemory)->PlaceRoot
{
    switch memory
    {
    case .Constants:      return .Constants
    case .Specialization: return .Specialization
    case .Inputs:         return .Input
    case .Payload:        return .Payload
    default:              return .Output
    }
}
