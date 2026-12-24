#global internal
#global namespace Vulkan.Shader.Glsl

using Core

// Scalars, vectors and matrices a variable can be split in. A larger one stays in memory.
private const MaxLeaves = 64_u32

// A local variable of the function.
struct Variable
{
    id:          Ref
    type:        TypeId
    pointerType: TypeId
    initializer: Ref
    firstLeaf:   u32
    leafCount:   u32
    inMemory:    bool     // Something needs its address, or an index that is not constant.
    read:        bool
    wantsWhole:  bool     // Its value is needed as a whole, as an argument for example.
    inParts:     bool     // Some of its parts are written on their own.
    isWhole:     bool     // One leaf holds all of it.
}

// A scalar, vector or matrix of a variable that needs no memory, or a composite that stays in one piece.
struct Leaf
{
    variable:   u32
    type:       TypeId
    value:      Ref     // What the leaf holds at the current instruction, or [[NoRef]].
    firstEvent: u32
    eventCount: u32
}

enum LeafAccess: u8
{
    Read
    Write
    Update     // A write of some components, which keeps the others.
}

// An access to a leaf, in the order of the words.
struct LeafEvent
{
    leaf:   u32
    block:  u32
    access: LeafAccess
}

// The value of a leaf where several paths meet.
struct LeafPhi
{
    leaf:          u32
    next:          u32     // Next phi of the block in [[Optimizer.phis]], or zero.
    firstArgument: u32     // In [[Optimizer.phiArguments]], one per predecessor.
    written:       u32     // Place in `output`, once written.
}

// The leaf that last marked a block, plus one.
struct BlockMarks
{
    writes: u32     // The leaf is written in the block.
    live:   u32     // The leaf is read before any write, in the block or after it.
    phi:    u32
}

// The part of a variable an access chain reaches.
struct LeafPath
{
    variable: u32
    first:    u32
    count:    u32
    type:     TypeId
    rest:     u32     // Word of the chain with the first index inside of the leaf, or its word count.
}

impl Optimizer
{
    // Decides which variables become values and places a phi where the paths that write one meet
    // and it is still needed.
    mtd placeVariables()
        where ends .blockMarks
        where ends .events
        where ends .phis
        where ends .sorted
    {
        .leaves.clear()
        .phis.clear()
        .phis.add({})
        .phiArguments.clear()
        .declareVariables()
        .collectAccesses()
        if not .leaves.count
        {
            return
        }

        .sortEvents()
        .blockMarks.clear()
        .blockMarks.resize(.blocks.count)
        for leaf in cast(u32, .leaves.count) where .leaves[leaf].eventCount
        {
            .placePhis(leaf)
        }
    }

    // Returns the number of leaves of a type, or zero when it cannot be split.
    mtd leafCount(type: TypeId)->u32
        where ends .leafCounts
    {
        let kind = .types.get(type)
        switch kind.kind
        {
        case .Scalar, .Vector, .Matrix, .Pointer: return 1
        case .Struct, .Array: break
        default: return 0
        }

        let index = refIndex(type)
        if index >= .leafCounts.count
        {
            .leafCounts.resize(.types.types.count)
        }

        if .leafCounts[index]
        {
            return .leafCounts[index] - 1
        }

        var result = 0_u32
        if kind.kind == .Array
        {
            let each = kind.lengthRef ? 0_u32 : .leafCount(kind.element)
            result = kind.length <= MaxLeaves ? each * kind.length : 0
        }
        else
        {
            for member in kind.length
            {
                let each = .leafCount(.types.member(type, member).type)
                result += each
                if not each or result > MaxLeaves
                {
                    result = 0
                    break
                }
            }
        }

        if result > MaxLeaves
        {
            result = 0
        }

        .leafCounts[index] = result + 1
        return result
    }

    private mtd declareVariables()
    {
        .variables.clear()
        let words = .code.variables.words.storage()
        for var at = 0_u32; at < .code.variables.words.count; at += words[at] >> 16
        {
            let id   = words[at + 2]
            let type = .types.get(words[at + 1]).element
            .flags[id] |= .Variable
            .info[id]  = cast(u32, .variables.count)

            let count = .leafCount(type)
            .variables.add({
                id: id,
                type: type,
                pointerType: words[at + 1],
                initializer: words[at] >> 16 > 4 ? words[at + 4] : NoRef,
                firstLeaf: cast(u32, .leaves.count),
                leafCount: count,
                inMemory: count == 0})
            .addLeaves(type, cast(u32, .variables.count) - 1)
        }

        for parameter, index in .code.parameters
        {
            .flags[parameter] |= .Parameter
            .info[parameter]  = .types.parameter(.code.type, cast(u32, index))
        }
    }

    private mtd addLeaves(type: TypeId, variable: u32)
    {
        if not .leafCount(type)
        {
            return
        }

        let kind = .types.get(type)
        switch kind.kind
        {
        case .Struct:
            for member in kind.length
            {
                .addLeaves(.types.member(type, member).type, variable)
            }

        case .Array:
            for kind.length
            {
                .addLeaves(kind.element, variable)
            }

        default:
            .leaves.add({variable: variable, type: type})
        }
    }

    // Returns the value of a constant index, or `U32.Max` for another one.
    mtd const constantIndex(id: Ref)->u32
    {
        if not isConstant(id)
        {
            return Swag.U32.Max
        }

        let constant = .constants.get(id)
        switch constant.kind
        {
        case .Scalar: return constant.low
        case .Null:   return 0
        default:      return Swag.U32.Max
        }
    }

    // Finds what the access chain at `place` of the input reaches in the variable it starts from.
    // Returns false when that is not known.
    private mtd followChain(place: u32, path: *LeafPath)->bool
    {
        let words    = .input.storage() + place
        let count    = words[0] >> 16
        let variable = ref .variables[path.variable]
        path.first = variable.firstLeaf
        path.type  = variable.type
        if variable.isWhole
        {
            const FirstIndex = 4_u32
            path.count = 1
            path.rest  = FirstIndex
            return true
        }

        for at in 4_u32 until count
        {
            let type = .types.get(path.type)
            if type.kind != .Struct and type.kind != .Array
            {
                path.count = 1
                path.rest  = at

                // A column that is not constant needs memory; a component does not.
                return type.kind == .Vector or
                       (type.kind == .Matrix and .constantIndex(.mapped(words[at])) < type.columns)
            }

            let index = .constantIndex(.mapped(words[at]))
            if index >= type.length
            {
                return false
            }

            if type.kind == .Array
            {
                path.first += index * .leafCount(type.element)
                path.type  = type.element
            }
            else
            {
                for member in index
                {
                    path.first += .leafCount(.types.member(path.type, member).type)
                }

                path.type = .types.member(path.type, index).type
            }
        }

        path.count = .leafCount(path.type)
        path.rest  = count
        return true
    }

    // Returns whether a pointer reaches a variable that is not in memory, and what part of it.
    mtd reachLeaves(pointer: Ref, path: *LeafPath)->bool
        where ends .leafCounts
    {
        if not isLocal(pointer)
        {
            return false
        }

        let flags = .flags[pointer]
        if flags & .Variable
        {
            let variable = ref .variables[.info[pointer]]
            deref path = {
                variable: .info[pointer],
                first: variable.firstLeaf,
                count: variable.leafCount,
                type: variable.type}
            return not variable.inMemory
        }

        if not (flags & .Chain)
        {
            return false
        }

        let place = .info[pointer]
        path.variable = .info[.mapped(.input[place + 3])]
        return not .variables[path.variable].inMemory and .followChain(place, path)
    }

    // Lists the accesses to the leaves and finds the variables that must stay in memory.
    private mtd collectAccesses()
    {
        .events.clear()
        .targets.clear()
        for variable in .variables where variable.initializer != NoRef
        {
            .addEvents(variable.firstLeaf, variable.leafCount, 0, .Write)
        }

        let words = .input.storage()
        for index in cast(u32, .blocks.count) where .blocks[index].reached
        {
            let block = ref .blocks[index]
            for var at = block.first; at < block.terminator; at += words[at] >> 16
            {
                .collectAccess(words + at, at, index)
            }

            if words[block.terminator] & 0xFFFF == cast(u32, SpvOp.ReturnValue)
            {
                .markWhole(words[block.terminator + 1])
            }
        }

        .followCopies()
        for ref variable in .variables
        {
            .keepWhole(variable)
        }
    }

    // A copy needs of its source what is needed of it. The last ones come first.
    private mtd followCopies()
    {
        var link = cast(u32, .targets.count)
        while link
        {
            link -= 3
            let result   = .targets[link]
            let variable = .targets[link + 1]
            let source   = .targets[link + 2]
            let isWhole  = result ? .flags[result] & .Whole != 0 :
                           .variables[variable].inMemory or .variables[variable].wantsWhole
            if isWhole and source == NoRef
            {
                .variables[variable].wantsWhole = true
            }
            else if isWhole
            {
                .markWhole(source)
            }
        }
    }

    // Holds a composite in one leaf when it is always written and sometimes needed as a whole: parts
    // would only be put together again.
    private mtd keepWhole(variable: *Variable)
    {
        if not variable.wantsWhole or variable.inParts or variable.inMemory or variable.leafCount < 2
        {
            return
        }

        variable.isWhole = true
        .leaves[variable.firstLeaf].type = variable.type
    }

    // Records that `source` is copied to the value `result`, or stored in `variable` without one. The
    // value `result` is loaded from `variable` when there is no source.
    private mtd addCopy(result: Ref, variable: u32, source: Ref)
    {
        let link = .targets.emplaceAddress(3)
        link[0] = result
        link[1] = variable
        link[2] = source
    }

    private mtd addEvents(first, count, block: u32, access: LeafAccess)
    {
        let events = .events.emplaceAddress(count)
        for index in count
        {
            events[index] = {leaf: first + index, block: block, access: access}
        }
    }

    // Records that a composite is needed as a whole.
    #[Swag.Inline]
    private mtd markWhole(id: Ref)
    {
        let value = .mapped(id)
        if isLocal(value)
        {
            .flags[value] |= .Whole
        }
    }

    private mtd collectAccess(words: [*] const u32, place, block: u32)
    {
        var path: LeafPath
        switch cast(SpvOp, words[0] & 0xFFFF)
        {
        case .Load:
            let pointer = .mapped(words[3])
            if .reachLeaves(pointer, ref path)
            {
                .variables[path.variable].read = true
                .addEvents(path.first, path.count, block, .Read)
                if not (.flags[pointer] & .Chain)
                {
                    .addCopy(words[2], path.variable, NoRef)
                }
            }
            else
            {
                .keepVariable(pointer)
            }

        case .Store:
            let pointer = .mapped(words[1])
            if .reachLeaves(pointer, ref path)
            {
                let isPart  = .flags[pointer] & .Chain != 0
                let partial = isPart and path.rest < .input[.info[pointer]] >> 16
                .addEvents(path.first, path.count, block, partial ? .Update : .Write)
                if isPart
                {
                    .variables[path.variable].inParts = true
                }

                if .types.get(path.type).kind == .Struct
                {
                    .addCopy(NoRef, path.variable, words[2])
                }
            }
            else
            {
                .keepVariable(pointer)
                .markWhole(words[2])
            }

        case .AccessChain, .InBoundsAccessChain:
            let base = .mapped(words[3])
            if not isLocal(base)
            {
                break
            }

            if .flags[base] & .Variable
            {
                .flags[words[2]] |= .Chain
                .info[words[2]]  = place
                path.variable    = .info[base]
                if not .followChain(place, ref path)
                {
                    .keepVariable(base)
                }
            }
            else
            {
                .keepVariable(base)
            }

        case .CopyLogical:
            .addCopy(words[2], 0, words[3])

        case .CompositeExtract:
            break

        case .Phi, .Select, .CopyObject, .CompositeConstruct, .CompositeInsert:
            visitOperands(words, #code(operand) { .markWhole(words[operand]); })

        default:
            if traitsOf(words) & .Pure
            {
                break
            }

            visitOperands(words, #code(operand) {
                .keepVariable(.mapped(words[operand]))
                .markWhole(words[operand])
            })
        }
    }

    // Leaves in memory the variable that a pointer reaches.
    private mtd keepVariable(pointer: Ref)
    {
        if not isLocal(pointer)
        {
            return
        }

        if .flags[pointer] & .Chain
        {
            .keepVariable(.mapped(.input[.info[pointer] + 3]))
        }
        else if .flags[pointer] & .Variable
        {
            let variable = ref .variables[.info[pointer]]
            variable.inMemory = true
            variable.read     = true
        }
    }

    // Groups the events by leaf, in the order of the words, without those of the variables in memory.
    private mtd sortEvents()
    {
        var kept = 0_u64
        for index in .events.count
        {
            var event    = .events[index]
            let variable = ref .variables[.leaves[event.leaf].variable]
            if variable.inMemory or not variable.read
            {
                continue
            }

            if variable.isWhole
            {
                // Every write covers the variable: the one of its first part says it all.
                if event.leaf != variable.firstLeaf and event.access == .Write
                {
                    continue
                }

                event.leaf = variable.firstLeaf
            }

            .leaves[event.leaf].eventCount += 1
            .events[kept] = event
            kept += 1
        }

        .events.resize(kept)
        var total = 0_u32
        for ref leaf in .leaves
        {
            leaf.firstEvent = total
            total += leaf.eventCount
            leaf.eventCount = 0
        }

        .sorted.clear()
        .sorted.resize(total)
        for event in .events
        {
            let leaf = ref .leaves[event.leaf]
            .sorted[leaf.firstEvent + leaf.eventCount] = event
            leaf.eventCount += 1
        }
    }

    // Places the phis of a leaf: in the iterated dominance frontier of the blocks that write it, where
    // it is read later.
    private mtd placePhis(leaf: u32)
    {
        let mark   = leaf + 1
        let events = .sorted.storage() + .leaves[leaf].firstEvent
        let count  = .leaves[leaf].eventCount
        .worklist.clear()
        .stack.clear()
        for index in count
        {
            let marks = ref .blockMarks[events[index].block]
            if marks.writes == mark
            {
                continue
            }

            if events[index].access != .Write and marks.live != mark
            {
                marks.live = mark
                .worklist.add(events[index].block)
            }

            if events[index].access != .Read
            {
                marks.writes = mark
                .stack.add(events[index].block)
            }
        }

        if not .worklist.count or not .stack.count
        {
            return
        }

        // Walk back from the reads to the writes.
        while .worklist.count
        {
            let block = ref .blocks[.worklist.popBack()]
            for place in block.firstPred until block.firstPred + block.predCount
            {
                let marks = ref .blockMarks[.preds[place]]
                if marks.writes != mark and marks.live != mark
                {
                    marks.live = mark
                    .worklist.add(.preds[place])
                }
            }
        }

        while .stack.count
        {
            var link = .blocks[.stack.popBack()].frontier
            while link
            {
                let block = .frontier[link].block
                link = .frontier[link].next

                let marks = ref .blockMarks[block]
                if marks.live == mark and marks.phi != mark
                {
                    marks.phi = mark
                    .addPhi(leaf, block)
                    .stack.add(block)
                }
            }
        }
    }

    private mtd addPhi(leaf, block: u32)
    {
        let target = ref .blocks[block]
        .phis.add({leaf: leaf, next: target.firstPhi, firstArgument: cast(u32, .phiArguments.count)})
        target.firstPhi = cast(u32, .phis.count) - 1
        .phiArguments.resize(.phiArguments.count + target.predCount)
    }
}
