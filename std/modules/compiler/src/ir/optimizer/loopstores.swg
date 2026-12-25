#global internal

using Core

// Tells which loads give the same result at each turn of a loop that writes memory.
//
// ```text
// while room >= weight[item]:             the store cannot reach `weight`, so
//     best[room] = ...                    one load of `weight[item]` is enough
//     room -= 1
// ```
//
// Each store must be in a known variable, and the load in another one. A loop that calls a function, or that writes
// memory in another way, can change everything.
struct LoopStores
{
    private
    {
        finder: PlaceFinder
        stores: Array!{LoopStore}
        first:  Array!{u32}           // First store of each loop, or `NoValue`
        isOpen: Array!{bool}          // Loops that can write anywhere
        loads:  Array!{LoopStore}     // Variables that the loads of the loops read
        loadOf: Array!{u32}           // Index of the one of each instruction, or `NoValue`
    }
}

private struct LoopStore
{
    object: PlaceObject
    number: u32
    next:   u32     // Another store of the loop, or `NoValue`
}

impl LoopStores
{
    // Finds what the loops of `function` read and write. `graph` must know the loops, and `places` tells where the
    // variables of the module are.
    mtd prepare(function: *IrFunction, places: [..] const KeptPlace, graph: *const FlowGraph)
    {
        .stores.clear()
        .loads.clear()
        reset(ref .first, graph.loops.count, NoValue)
        reset(ref .isOpen, graph.loops.count, false)
        .findStores(function, places, graph)

        // The loops come after the ones they contain.
        var hasStore: bool
        for ref loop, i in graph.loops
        {
            hasStore = hasStore or not .isOpen[i] and .first[i] != NoValue
            if loop.parent != NoValue
            {
                .addAll(cast(u32, i), loop.parent)
            }
        }

        if hasStore
        {
            .findLoads(function, places, graph)
        }
    }

    // Tells whether `loop` can change what the load at `at` reads, when its address stays the same.
    mtd const canChange(loop, at: u32)->bool
    {
        if .isOpen[loop]
        {
            return true
        }

        var next = .first[loop]
        if next == NoValue
        {
            return false
        }

        if .loadOf[at] == NoValue
        {
            return true
        }

        let load = .loads[.loadOf[at]]
        while next != NoValue
        {
            let store = ref .stores[next]
            if load.object == store.object and load.number == store.number
            {
                return true
            }

            next = store.next
        }

        return false
    }
}

private impl LoopStores
{
    mtd findStores(function: *IrFunction, places: [..] const KeptPlace, graph: *const FlowGraph)
    {
        var isPrepared: bool
        for ref block, i in function.blocks where graph.loopOf[i] != NoValue
        {
            let loop = graph.loopOf[i]
            for at in block.first until block.first + block.count where not .isOpen[loop]
            {
                let inst   = ref function.code[at]
                let traits = traitsOf(inst.op)
                if inst.op == .Store
                {
                    if not isPrepared
                    {
                        isPrepared = true
                        .finder.prepare(function)
                    }

                    let place = .finder.placeOf(function, places, inst)
                    .add(loop, place.object, place.number)
                }
                else if traits & .Effect and
                        not (traits & .Ends) and
                        inst.op != .Prefetch and
                        not onlyFollowsRay(inst)
                {
                    .isOpen[loop] = true
                }
            }
        }
    }

    mtd findLoads(function: *IrFunction, places: [..] const KeptPlace, graph: *const FlowGraph)
    {
        reset(ref .loadOf, function.code.count, NoValue)
        for ref block, i in function.blocks where graph.loopOf[i] != NoValue
        {
            for at in block.first until block.first + block.count where function.code[at].op == .Load
            {
                let place = .finder.placeOf(function, places, ref function.code[at])
                if place.object != .Unknown
                {
                    .loadOf[at] = cast(u32, .loads.count)
                    .loads.add(LoopStore{place.object, place.number, NoValue})
                }
            }
        }
    }

    // Adds what loop `inner` writes to what `outer` does.
    mtd addAll(inner, outer: u32)
    {
        .isOpen[outer] = .isOpen[outer] or .isOpen[inner]
        var at = .first[inner]
        while at != NoValue and not .isOpen[outer]
        {
            let store = .stores[at]
            .add(outer, store.object, store.number)
            at = store.next
        }
    }

    mtd add(loop: u32, object: PlaceObject, number: u32)
    {
        const MaxObjects = 8

        var at    = .first[loop]
        var count = 0
        while at != NoValue
        {
            let store = ref .stores[at]
            if store.object == object and store.number == number
            {
                return
            }

            count += 1
            at    = store.next
        }

        if object == .Unknown or count == MaxObjects
        {
            .isOpen[loop] = true
            return
        }

        .stores.add(LoopStore{object, number, .first[loop]})
        .first[loop] = cast(u32, .stores.count - 1)
    }
}
