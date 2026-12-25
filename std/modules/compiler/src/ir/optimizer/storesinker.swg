#global internal

using Core

// Writes once after a loop what the loop writes at one place at each turn.
//
// ```text
// while true:                             while true:
//     at += 1                                 at += 1
//     if text[at] == '"' { break }            if text[at] == '"' { break }
//     total += text[at]                       total += text[at]
//     g_At = at                           g_At = at
// ```
//
// The place is a variable of the module or of the stack that nothing reads in the loop, once [[Compiler.PlaceKeeper]] has
// removed the loads. A store must always run before the loop ends: the program then writes nothing that it did not. Only a
// thread that reads the variable without any order could tell, and it has no promise of what it finds.
struct StoreSinker
{
    private
    {
        finder:   PlaceFinder
        accesses: Array!{SunkAccess}
        isClosed: Array!{bool}     // The loop does something else than loads and stores in memory, or was changed
        sizes:    Array!{u32}      // Instructions of each loop
        exits:    Array!{LoopExit}
        sunk:     Array!{SunkPlace}
        change:   Array!{u32}     // Place that each store writes, or `NoValue`
        newIndex: Array!{u32}
        code:     Array!{IrInst}
        blocks:   Array!{IrBlock}
    }
}

private struct SunkAccess
{
    at:      u32
    block:   u32
    isStore: bool
    type:    IrType
    place:   MemoryPlace
}

// Holds a place that a loop only writes.
private struct SunkPlace
{
    loop:  u32
    store: u32     // One of the stores
    base:  u32     // Instruction that gives the address of the object
    place: MemoryPlace
    value: u32     // What the last store would have written
}

// Holds a block that comes after a loop, and the new one that writes before it. The backend wants a value to be written
// before the blocks that read it, so the new block follows the last one of the loop.
private struct LoopExit
{
    loop:   u32
    target: u32
    after:  u32
    block:  u32     // Its index
}

private const MaxAccesses = 256_u64
private const MaxSize     = 200_u32     // Instructions of a loop
private const MaxPlaces   = 4_u32       // For one loop
private const MaxExits    = 4_u32

impl StoreSinker
{
    // Changes the loops, and tells whether there was one. `graph` must know them, and
    // `places` tells where the variables of the module are.
    mtd run(function: *IrFunction, places: [..] const KeptPlace, graph: *const FlowGraph)->bool
        where ends .accesses
        where ends .blocks
        where ends .change
        where ends .code
        where ends .exits
        where ends function.blocks
        where ends function.code
        where ends function.values
        where ends .isClosed
        where ends .newIndex
        where ends .sizes
        where ends .sunk
    {
        if graph.loops.isEmpty() or not .findAccesses(function, places, graph)
        {
            return false
        }

        // A loop comes after the ones it contains: the outer ones are first here.
        .sunk.clear()
        .exits.clear()
        var loop = cast(u32, graph.loops.count)
        while loop > 0
        {
            loop -= 1
            if not .isClosed[loop]
            {
                .sinkIn(function, graph, loop)
            }
        }

        if .sunk.isEmpty()
        {
            return false
        }

        .rebuild(function, graph)
        return true
    }
}

// Analysis.
private impl StoreSinker
{
    // Finds what the loops do in memory. Returns false when no store can move.
    mtd findAccesses(function: *IrFunction, places: [..] const KeptPlace, graph: *const FlowGraph)->bool
    {
        .accesses.clear()
        reset(ref .isClosed, graph.loops.count, false)
        reset(ref .sizes, graph.loops.count, 0_u32)
        var hasStore: bool
        for block, b in function.blocks where graph.loopOf[b] != NoValue
        {
            let loop = graph.loopOf[b]
            .sizes[loop] += block.count
            for at in block.first until block.first + block.count
            {
                let inst   = ref function.code[at]
                let traits = traitsOf(inst.op)
                if inst.op == .Load or inst.op == .Store
                {
                    .accesses.add(SunkAccess{at: at, block: cast(u32, b), isStore: inst.op == .Store, type: inst.type})
                    hasStore = hasStore or inst.op == .Store
                }
                else if traits & (.Effect | .LoadsMemory) and not (traits & .Ends) and inst.op != .Prefetch
                {
                    .close(graph, loop)
                }
            }
        }

        if not hasStore or .accesses.count > MaxAccesses
        {
            return false
        }

        for i in cast(u32, graph.loops.count)
        {
            if .sizes[i] > MaxSize
            {
                .close(graph, i)
            }

            let parent = graph.loops[i].parent
            if parent != NoValue
            {
                .sizes[parent] += .sizes[i]
            }
        }

        .finder.prepare(function)
        for ref access in .accesses
        {
            access.place = .finder.placeOf(function, places, ref function.code[access.at])
        }

        return true
    }

    // States that `loop` and the ones around it stay as they are.
    mtd close(graph: *const FlowGraph, loop: u32)
    {
        var at = loop
        while at != NoValue and not .isClosed[at]
        {
            .isClosed[at] = true
            at = graph.loops[at].parent
        }
    }

    // Finds the places that `loop` only writes, and where it ends.
    mtd sinkIn(function: *IrFunction, graph: *const FlowGraph, loop: u32)
    {
        let firstPlace = .sunk.count
        let firstExit  = .exits.count
        for i in .accesses.count
        {
            let access = ref .accesses[i]
            if not access.isStore or
               not access.place.isFixed or
               isVector(access.type) or
               not graph.isInLoop(access.block, loop) or
               .isFound(ref access.place, firstPlace) or
               not .isOnlyWritten(graph, access, loop)
            {
                continue
            }

            if .exits.count == firstExit and not .findExits(function, graph, loop)
            {
                break
            }

            if .runsBefore(function, graph, access, loop)
            {
                .sunk.add(SunkPlace{loop, access.at, .finder.homes[access.place.base], access.place, function.addValue(access.type)})
                if .sunk.count == firstPlace + MaxPlaces
                {
                    break
                }
            }
        }

        if .sunk.count == firstPlace
        {
            .exits.resize(firstExit)
            return
        }

        // Each block is in one changed loop only.
        for i in cast(u32, graph.loops.count) where graph.isInLoop(graph.loops[i].header, loop)
        {
            .isClosed[i] = true
        }
    }

    // Tells whether this loop already sinks `place`.
    mtd isFound(place: *const MemoryPlace, first: u64)->bool
    {
        for i in first until .sunk.count
        {
            let other = ref .sunk[i].place
            if other.object == place.object and
               other.number == place.number and
               other.offset == place.offset
            {
                return true
            }
        }

        return false
    }

    // Tells whether `loop` never reads the place of `store`, and only writes all of it.
    mtd isOnlyWritten(graph: *const FlowGraph, store: *const SunkAccess, loop: u32)->bool
    {
        for ref other in .accesses where graph.isInLoop(other.block, loop)
        {
            if other.place.object == .Unknown
            {
                return false
            }

            if other.place.object != store.place.object or other.place.number != store.place.number
            {
                continue
            }

            if other.place.isFixed and areFar(other.place.offset, sizeOf(other.type), store.place.offset, sizeOf(store.type))
            {
                continue
            }

            if not other.isStore or
               not other.place.isFixed or
               other.place.offset != store.place.offset or
               other.type != store.type
            {
                return false
            }
        }

        return true
    }

    // Lists the blocks that come after `loop`. Returns false when there is none, or too many.
    mtd findExits(function: *IrFunction, graph: *const FlowGraph, loop: u32)->bool
    {
        let first = .exits.count
        var last  = 0_u32
        for block in graph.order where graph.isInLoop(block, loop)
        {
            last = Math.max(last, block)
            let end = function.terminatorOf(block)
            if end.op != .Jump and end.op != .Branch
            {
                return false
            }

            for target in [end.a, end.op == .Branch ? end.b : end.a] where not graph.isInLoop(target, loop)
            {
                if .isExit(first, target)
                {
                    continue
                }

                if .exits.count == first + MaxExits
                {
                    .exits.resize(first)
                    return false
                }

                .exits.add(LoopExit{loop: loop, target: target})
            }
        }

        for i in first until .exits.count
        {
            .exits[i].after = last
        }

        return .exits.count != first
    }

    // Tells whether `target` is in the exits from `first` on.
    mtd isExit(first: u64, target: u32)->bool
    {
        for i in first until .exits.count where .exits[i].target == target
        {
            return true
        }

        return false
    }

    // Tells whether `loop` always writes the place of `store` before it ends.
    mtd runsBefore(function: *IrFunction, graph: *const FlowGraph, store: *const SunkAccess, loop: u32)->bool
    {
        for block in graph.order where graph.isInLoop(block, loop)
        {
            let last = function.terminatorOf(block)
            if graph.isInLoop(last.a, loop) and (last.op != .Branch or graph.isInLoop(last.b, loop))
            {
                continue
            }

            var isWritten: bool
            for ref other in .accesses where other.isStore and other.place.isFixed
            {
                isWritten = isWritten or
                            other.place.object == store.place.object and
                            other.place.number == store.place.number and
                            other.place.offset == store.place.offset and
                            graph.isInLoop(other.block, loop) and
                            graph.dominates(other.block, block)
            }

            if not isWritten
            {
                return false
            }
        }

        return true
    }
}

// The new code.
private impl StoreSinker
{
    mtd rebuild(function: *IrFunction, graph: *const FlowGraph)
    {
        reset(ref .change, function.code.count, NoValue)
        for ref it, i in .sunk
        {
            for ref access in .accesses where access.isStore and graph.isInLoop(access.block, it.loop)
            {
                let place = ref access.place
                if place.isFixed and
                   place.object == it.place.object and
                   place.number == it.place.number and
                   place.offset == it.place.offset
                {
                    .change[access.at] = cast(u32, i)
                }
            }
        }

        .newIndex.clear()
        .newIndex.reserve(function.blocks.count)
        var count = 0_u32
        for i in cast(u32, function.blocks.count)
        {
            .newIndex.add(count)
            count += 1
            for ref exit in .exits where exit.after == i
            {
                exit.block = count
                count      += 1
            }
        }

        .code.clear()
        .code.reserve(function.code.count + 32)
        .blocks.clear()
        for block, i in function.blocks
        {
            let first = cast(u32, .code.count)
            for at in block.first until block.first + block.count
            {
                let inst = function.code[at]
                .code.add(.change[at] == NoValue ? inst : IrInst{.Copy, inst.type, .sunk[.change[at]].value, inst.b, NoValue, inst.position})
            }

            let last = .code.backPtr()
            if last.op == .Jump or last.op == .Branch
            {
                last.a = .targetOf(graph, cast(u32, i), last.a)
            }

            if last.op == .Branch
            {
                last.b = .targetOf(graph, cast(u32, i), last.b)
            }

            .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
            for ref exit in .exits where exit.after == i
            {
                .writeExit(function, exit)
            }
        }

        swap(ref function.code, ref .code)
        swap(ref function.blocks, ref .blocks)
    }

    // Returns the new index of `target`, or the block that writes before it when `from` leaves a changed loop.
    mtd targetOf(graph: *const FlowGraph, from, target: u32)->u32
    {
        for ref exit in .exits where exit.target == target and graph.isInLoop(from, exit.loop)
        {
            return exit.block
        }

        return .newIndex[target]
    }

    // Writes the places of a loop, then goes on.
    mtd writeExit(function: *IrFunction, exit: *const LoopExit)
    {
        let first    = cast(u32, .code.count)
        var position = 0_u32
        for ref it in .sunk where it.loop == exit.loop
        {
            // The address can be computed in the loop.
            let store = function.code[it.store]
            var base  = function.code[it.base]
            position = store.position
            base.dst = function.addValue(.I64)
            .code.add(base)
            .code.add(IrInst{op: .Store, type: store.type, dst: store.dst, a: base.dst, b: it.value, position: position, imm: it.place.offset - #wrap base.imm})
        }

        .code.add(IrInst{.Jump, .Void, NoValue, .newIndex[exit.target], NoValue, position})
        .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
    }
}
