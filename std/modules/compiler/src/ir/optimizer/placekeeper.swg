#global internal

using Core

// Keeps in a value what a loop reads again and again at one place, even when it also writes there.
//
// ```text
// while text[at] != 0:                    a = at
//     sum += text[at]                     while text[a] != 0:
//     at  += 1                                sum += text[a]
//                                             a   = a + 1, at = a
// ```
//
// A load waits for the store before it, several cycles, and so does each turn for the one before when the loop counts
// in memory. Every store stays where it is: what another function or another thread finds there does not change, and
// nothing is written that was not. Only the loads go away, with one before the loop.
//
// The place is a variable of the module or of the stack, which can always be read. The other stores of the loop must
// be known to miss it, so a loop that calls a function is left alone. [[Compiler.LoopInvariantMover]] already took what
// the loop does not write as far as it knows, and [[Compiler.LoadForwarder]] takes the places that move at each turn.
struct PlaceKeeper
{
    private
    {
        homes:    Array!{u32}     // Only instruction that writes each value, or `NoValue`
        accesses: Array!{PlaceAccess}
        isClosed: Array!{bool}     // The loop does something else than loads and stores in memory, or is long
        sizes:    Array!{u32}      // Instructions of each loop
        loopAt:   Array!{u32}      // Loop each block is the header of, or `NoValue`
        kept:     Array!{HeldPlace}
        landing:  Array!{u32}     // First kept place of each loop, or `NoValue`
        change:   Array!{u32}     // Kept place that each instruction accesses, or `NoValue`
        newIndex: Array!{u32}
        code:     Array!{IrInst}
        blocks:   Array!{IrBlock}
    }
}

private enum PlaceObject: u8
{
    Unknown
    Slot         // The variable of the stack `number`
    Variable     // The one of the module `number`
}

private struct PlaceAccess
{
    at:      u32
    loop:    u32     // The innermost one
    isStore: bool
    isTaken: bool
    isFixed: bool     // At `offset`, or somewhere in the object
    type:    IrType
    object:  PlaceObject
    number:  u32
    base:    u32     // Value of the address of the object, then the kept place
    offset:  u64
}

private struct HeldPlace
{
    loop:   u32
    load:   u32     // One of the loads
    base:   u32     // Instruction that gives the address of the object
    offset: u64     // Place in the object
    value:  u32
    next:   u32     // Another place of the loop, or `NoValue`
}

private const MaxAccesses = 256_u64
private const MaxSize     = 200_u32     // Instructions of a loop
private const MaxPlaces   = 4_u32       // For one loop

impl PlaceKeeper
{
    // Changes the loops, and tells whether there was one. `graph` must know them, and
    // `places` tells where the variables of the module are.
    mtd run(function: *IrFunction, places: [..] const KeptPlace, graph: *FlowGraph)->bool
    {
        if graph.loops.isEmpty() or not .findAccesses(function, places, graph)
        {
            return false
        }

        // A loop comes after the ones it contains: the outer ones are first here.
        .kept.clear()
        reset(ref .landing, graph.loops.count, NoValue)
        var loop = cast(u32, graph.loops.count)
        while loop > 0
        {
            loop -= 1
            if not .isClosed[loop]
            {
                .findPlaces(function, graph, loop)
            }
        }

        if .kept.isEmpty()
        {
            return false
        }

        .rebuild(function, graph)
        return true
    }
}

// Analysis.
private impl PlaceKeeper
{
    // Finds what the loops do in memory. Returns false when nothing can be kept.
    mtd findAccesses(function: *IrFunction, places: [..] const KeptPlace, graph: *const FlowGraph)->bool
    {
        .accesses.clear()
        reset(ref .isClosed, graph.loops.count, false)
        reset(ref .sizes, graph.loops.count, 0_u32)
        var hasLoad, hasStore: bool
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
                    .accesses.add(PlaceAccess{at: at, loop: loop, isStore: inst.op == .Store, type: inst.type})
                    hasLoad  = hasLoad or inst.op == .Load
                    hasStore = hasStore or inst.op == .Store
                }
                else if traits & .Effect and not (traits & .Ends) and inst.op != .Prefetch
                {
                    .close(graph, loop)
                }
            }
        }

        if not hasLoad or not hasStore or .accesses.count > MaxAccesses
        {
            return false
        }

        // In a long loop, a store is over before the next load, and the registers are needed elsewhere.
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

        .findHomes(function)
        for ref access in .accesses
        {
            .resolve(function, places, access)
        }

        return true
    }

    mtd close(graph: *const FlowGraph, loop: u32)
    {
        var at = loop
        while at != NoValue and not .isClosed[at]
        {
            .isClosed[at] = true
            at = graph.loops[at].parent
        }
    }

    mtd findHomes(function: *IrFunction)
    {
        reset(ref .homes, function.values.count, NoValue)
        for ref inst, at in function.code where writesValue(inst)
        {
            .homes[inst.dst] = .homes[inst.dst] == NoValue ? cast(u32, at) : NoValue - 1
        }

        for i in function.values.count where .homes[i] == NoValue - 1 or i < function.paramCount
        {
            .homes[i] = NoValue
        }
    }

    // Finds the object of an access, and its place when the address does not change.
    //
    // What a program adds to the address of a variable stays in this variable, as [[Compiler.placeData]] can put any
    // other one next to it. Only the address tells which one it is, and never the offset: [[Compiler.KeptCode]] can
    // give the result to a program where the variable has another size. The start of the data can stand for all of
    // them, once [[Compiler.LoadForwarder]] has worked.
    mtd resolve(function: *IrFunction, places: [..] const KeptPlace, access: *PlaceAccess)
    {
        const MaxSteps = 6
        let inst    = ref function.code[access.at]
        var value   = inst.a
        var offset  = inst.imm
        var isFixed = true
        for MaxSteps
        {
            let home = .homes[value]
            if home == NoValue
            {
                return
            }

            let def = ref function.code[home]
            if def.op == .SlotAddress
            {
                access.object = .Slot
                access.number = def.a
            }
            else if def.op == .GlobalAddress
            {
                access.number = KeptCode.findPlace(places, def.imm)
                if access.number == NoValue or def.a == WholeData or def.imm == 0
                {
                    return
                }

                access.object = .Variable
            }

            if access.object != .Unknown
            {
                access.isFixed = isFixed
                access.base    = value
                access.offset  = offset + #wrap def.imm
                return
            }

            if def.op != .Add
            {
                return
            }

            // The address is the first operand, or the only one that comes from an object.
            let other = .homes[def.b]
            if other != NoValue and function.code[other].op == .Const
            {
                offset = offset + #wrap function.code[other].imm
                value  = def.a
                continue
            }

            isFixed = false
            value   = .isObject(function, def.b) ? def.b : def.a
        }
    }

    // Tells whether `value` is the address of a variable.
    mtd isObject(function: *IrFunction, value: u32)->bool
    {
        let home = .homes[value]
        return home != NoValue and (function.code[home].op == .SlotAddress or function.code[home].op == .GlobalAddress)
    }

    // Finds the places that `loop` reads.
    mtd findPlaces(function: *IrFunction, graph: *const FlowGraph, loop: u32)
    {
        var count = 0_u32
        for i in cast(u32, .accesses.count)
        {
            let access = .accesses[i]
            if access.isStore or
               access.isTaken or
               not access.isFixed or
               isVector(access.type) or
               not isInside(graph, access.loop, loop) or
               not .isKept(graph, access, loop)
            {
                continue
            }

            .kept.add(HeldPlace{loop, access.at, .homes[access.base], access.offset, function.addValue(access.type), .landing[loop]})
            .landing[loop] = cast(u32, .kept.count) - 1
            for ref other in .accesses where isInside(graph, other.loop, loop) and isSamePlace(access, other)
            {
                other.isTaken = true
                other.base    = .landing[loop]
            }

            count += 1
            if count == MaxPlaces
            {
                return
            }
        }
    }

    // Tells whether every store of `loop` writes the place of `access` or misses it.
    mtd isKept(graph: *const FlowGraph, access: PlaceAccess, loop: u32)->bool
    {
        for ref store in .accesses where store.isStore and isInside(graph, store.loop, loop)
        {
            if store.object == .Unknown
            {
                return false
            }

            if isSamePlace(access, store)
            {
                continue
            }

            if store.object != access.object or store.number != access.number
            {
                continue
            }

            if not store.isFixed or not areFar(store.offset, sizeOf(store.type), access.offset, sizeOf(access.type))
            {
                return false
            }
        }

        return true
    }
}

// Tells whether two ranges of bytes have none in common.
private func areFar(a: u64, sizeA: u64, b: u64, sizeB: u64)->bool => b - #wrap a >= sizeA and a - #wrap b >= sizeB

private func isSamePlace(a: PlaceAccess, b: *const PlaceAccess)->bool
{
    return a.isFixed and
           b.isFixed and
           a.object == b.object and
           a.number == b.number and
           a.offset == b.offset and
           a.type == b.type
}

// The new code.
private impl PlaceKeeper
{
    mtd rebuild(function: *IrFunction, graph: *const FlowGraph)
    {
        reset(ref .change, function.code.count, NoValue)
        for ref access in .accesses where access.isTaken
        {
            .change[access.at] = access.base
        }

        reset(ref .loopAt, function.blocks.count, NoValue)
        for loop, i in graph.loops where .landing[i] != NoValue
        {
            .loopAt[loop.header] = cast(u32, i)
        }

        reset(ref .newIndex, function.blocks.count, 0)
        var count = 0_u32
        for i in function.blocks.count
        {
            count        += .loopAt[i] != NoValue ? 1 : 0
            .newIndex[i] = count
            count        += 1
        }

        .code.clear()
        .code.reserve(function.code.count + 64)
        .blocks.clear()
        for block, i in function.blocks
        {
            if .loopAt[i] != NoValue
            {
                .writeLanding(function, .landing[.loopAt[i]], .newIndex[i])
            }

            let first = cast(u32, .code.count)
            for at in block.first until block.first + block.count
            {
                .code.add(function.code[at])
                if .change[at] != NoValue
                {
                    .replace(.kept[.change[at]].value)
                }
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
        }

        swap(ref function.code, ref .code)
        swap(ref function.blocks, ref .blocks)
    }

    // Loads the places of a loop, then goes to its first block, `header`.
    mtd writeLanding(function: *IrFunction, places, header: u32)
    {
        let first    = cast(u32, .code.count)
        let position = function.code[.kept[places].load].position
        var place    = places
        while place != NoValue
        {
            let kept = .kept[place]
            let load = function.code[kept.load]

            // The address can be computed in the loop.
            var base = function.code[kept.base]
            base.dst = function.addValue(.I64)
            .code.add(base)
            .code.add(IrInst{.Load, load.type, kept.value, base.dst, NoValue, position, imm: kept.offset - #wrap base.imm})
            place = kept.next
        }

        .code.add(IrInst{.Jump, .Void, NoValue, header, NoValue, position})
        .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
    }

    // Changes the access just copied: a load reads `value`, and a store also writes it.
    mtd replace(value: u32)
    {
        let inst = .code.backPtr()
        if inst.op == .Store
        {
            let stored = inst.b
            .code.add(IrInst{.Copy, inst.type, value, stored, NoValue, inst.position})
            return
        }

        deref inst = IrInst{.Copy, inst.type, inst.dst, value, NoValue, inst.position}
    }

    // Returns the new index of `target`, or the block before its loop when `from` enters that loop.
    mtd targetOf(graph: *const FlowGraph, from, target: u32)->u32
    {
        return .loopAt[target] != NoValue and not graph.dominates(target, from) ? .newIndex[target] - 1 : .newIndex[target]
    }
}
