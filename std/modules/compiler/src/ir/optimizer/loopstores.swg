#global #[Swag.StrictSafety]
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
// A store can change a load in the same variable unless their bytes are disjoint even modulo 64.
// A loop that calls a function, or that writes memory in another way, can change everything.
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
    mask:   u64     // Bytes touched, modulo 64
    next:   u32     // Another store of the loop, or `NoValue`
}

impl LoopStores
{
    // Finds what the loops of `function` read and write. `graph` must know the loops, and `places` tells where the
    // variables of the module are.
    mtd prepare(function: *IrFunction, places: [..] const KeptPlace, graph: *const FlowGraph)
        where ends .loadOf
        where ends .finder
        where ends .isOpen
        where ends .first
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
            if load.object == store.object and
               load.number == store.number and
               load.mask & store.mask != 0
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
    // A stride divisible by 16, for example, leaves the four low bits of the address unchanged.
    // Repeat the mask every 16 bits to cover every possible index, even when the address wraps.
    mtd byteMask(function: *IrFunction, inst: *const IrInst, place: MemoryPlace)->u64
    {
        let size = sizeOf(inst.type)
        if place.object == .Unknown or size == 0 or size >= 64
        {
            return Swag.U64.Max
        }

        var stride = 64_u64
        if not place.isFixed
        {
            let at  = .finder.homes[inst.a]
            let add = ref function.code[at]
            if add.op != .Add or add.a != place.base and add.b != place.base
            {
                return Swag.U64.Max
            }

            let scaled = .finder.homes[add.a == place.base ? add.b : add.a]
            if scaled == NoValue
            {
                return Swag.U64.Max
            }

            let product = ref function.code[scaled]
            if product.type != .I64 or product.op != .Shl and product.op != .Mul
            {
                return Swag.U64.Max
            }

            let by = .finder.homes[product.b]
            if by == NoValue or function.code[by].op != .Const
            {
                return Swag.U64.Max
            }

            let bits  = function.code[by].imm
            let zeros = product.op == .Shl ? bits & 63 : bits == 0 ? 0_u64 : cast(u64, Swag.trailingZeros(bits))
            stride = 1_u64 << cast(u32, Math.min(zeros, 6_u64))
        }

        if stride <= size
        {
            return Swag.U64.Max
        }

        var mask = (1_u64 << cast(u32, size)) - 1
        while stride < 64
        {
            mask   |= mask << cast(u32, stride)
            stride *= 2
        }

        return Swag.rol(mask, cast(u32, place.offset & 63))
    }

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
                    .add(loop, place.object, place.number, .byteMask(function, inst, place))
                }
                else if traits & .Effect and
                        not (traits & .Ends) and
                        inst.op != .Prefetch and
                        not onlyFollowsRay(inst) and
                        not onlyChecks(inst)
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
                    .loads.add(LoopStore{place.object, place.number, .byteMask(function, ref function.code[at], place), NoValue})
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
            .add(outer, store.object, store.number, store.mask)
            at = store.next
        }
    }

    mtd add(loop: u32, object: PlaceObject, number: u32, mask: u64)
    {
        const MaxObjects = 8

        var at    = .first[loop]
        var count = 0
        while at != NoValue
        {
            let store = ref .stores[at]
            if store.object == object and store.number == number
            {
                store.mask |= mask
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

        .stores.add(LoopStore{object, number, mask, .first[loop]})
        .first[loop] = cast(u32, .stores.count - 1)
    }
}
