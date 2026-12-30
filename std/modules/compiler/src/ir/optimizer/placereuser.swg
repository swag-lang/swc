#global internal

using Core

// Reads in a value what the memory is known to have, when every way to a load has just written or read the place.
//
// ```text
// while text[at] == ' ':                  a = at, c = text[a]
//     at += 1                             while c == ' ':
// if text[at] == '{': ...                     a = a + 1, at = a, c = text[a]
//                                         if c == '{': ...
// ```
//
// [[Compiler.ValueNumbering]] does it when one access comes before the load on every way. Here several of them can, one
// for each way, such as the turns of a loop and what comes before it. Each access of a place also writes a value of
// this place, and the loads that come after them read the value. No store goes away, so another function or
// another thread finds the same thing in memory. The only load that is added comes before a loop that always starts by it.
//
// A place is a variable, or what a value that did not change since is the address or the index of. A store at an index
// without a sign leaves what comes before it in the variable alone.
struct PlaceReuser
{
    private
    {
        shared:    Array!{u8}     // Loads here (1) and elsewhere (2), separately at offset zero and at other offsets
        finder:    PlaceFinder
        keys:      Array!{PlaceKey}
        events:    Array!{PlaceEvent}
        flows:     Array!{PlaceFlow}
        indexed:   Array!{u64}     // Keys whose index is each value
        same:      Array!{u32}     // Name of each value in the block: a variable that has the same content, or `NoValue`
        written:   Array!{u32}     // Last instruction that writes each value in the block, plus one
        touched:   Array!{u32}     // Values that `same` or `written` know
        copies:    Array!{SameValue}
        change:    Array!{u32}     // Event of each instruction, or `NoValue`
        code:      Array!{IrInst}
        loads:     Array!{EarlyLoad}
        loopSizes: Array!{u32}
    }
}

private struct PlaceKey
{
    object:  PlaceObject
    type:    IrType
    number:  u32
    index:   u32      // Value added to the address of the object, or `NoValue`
    isWhole: bool     // `index` is the whole address, which can still be known to be in the object
    scale:   u8       // The index is shifted left by this
    offset:  u64
    value:   u32     // What holds the content, or `NoValue`
    count:   u32     // Accesses
    place:   MemoryPlace
}

private enum PlaceEventKind: u8
{
    Load
    Store
    Write       // Of a value that is the index of some keys
    Clobber     // Of the whole memory
}

private struct PlaceEvent
{
    kind:    PlaceEventKind
    isKnown: bool     // For a load: every way there knows the place
    at:      u32
    key:     u32     // Or `NoValue`
    value:   u32     // Written, for `Write`
    copied:  u32 = NoValue     // Earlier read at the index being copied
    size:    u32
    place:   MemoryPlace
}

// Keys whose value is known, as bits.
private struct PlaceFlow
{
    first: u32     // First event of the block
    end:   u32
    kept:  u64     // Keys that the block leaves as they were
    made:  u64     // Keys known at the end whatever was before
    known: u64     // Keys known at the start
    asked: u64     // Keys that the loop which starts there accesses, or all of them
    early: u64     // Keys that a load at the end makes known, for the loop that comes next
}

// Names the load that a loop always starts by, which can come before the loop.
private struct EarlyLoad
{
    before: u32     // Block that goes to the loop
    header: u32
    key:    u32
    at:     u32
}

private struct SameValue
{
    value:    u32
    variable: u32
}

private const MaxKeys   = 64_u32
private const MaxEvents = 4096_u64
private const MaxBytes  = 1_u64 << 20     // Of a copy whose place matters

impl PlaceReuser
{
    // Changes the loads, and tells whether there was one. `places` tells where the variables of the module are, and
    // `graph` must know the loops.
    mtd run(function: *IrFunction, places: [..] const KeptPlace, graph: *const FlowGraph)->bool
        where .code keeps function
        where function.code keeps me
        where ends .change
        where ends .code
        where ends function.values
        where ends .loads
        where ends .loopSizes
    {
        if function.blocks.count < 3 or not .findEvents(function, places)
        {
            return false
        }

        .propagate(function, graph)
        if .findEarly(function, graph)
        {
            const MaxRounds = 8_u32
            var round = 0_u32
            .spread(function, graph)
            while .dropEarly(round == MaxRounds)
            {
                round += 1
                .spread(function, graph)
            }
        }

        if .leaveCrowds(graph)
        {
            // What a loop does not keep any more needs no load before it.
            .spread(function, graph)
            while .dropEarly(false)
            {
                .spread(function, graph)
            }
        }

        if not .findKnown(function)
        {
            return false
        }

        .rewrite(function)
        return true
    }
}

// Analysis.
private impl PlaceReuser
{
    // Lists what each block does to the places. Returns false when nothing can be reused.
    mtd findEvents(function: *IrFunction, places: [..] const KeptPlace)->bool
    {
        var loads = 0_u32
        for ref inst in function.code where inst.op == .Load and not isVector(inst.type)
        {
            loads += 1
        }

        if loads < 2
        {
            return false
        }

        .keys.clear()
        .events.clear()
        .flows.clear()
        .finder.prepare(function)
        reset(ref .shared, function.values.count, 0)
        for block in function.blocks
        {
            for at in block.first until block.first + block.count where function.code[at].op == .Load
            {
                let address = function.code[at].a
                let home    = .finder.homes[address]
                if home != NoValue and function.code[home].op == .Add
                {
                    let bit = home < block.first or home >= block.first + block.count ? 2_u8 : 1
                    .shared[address] |= function.code[at].imm ? bit << 2 : bit
                }
            }
        }

        reset(ref .indexed, function.values.count, 0_u64)
        reset(ref .same, function.values.count, NoValue)
        reset(ref .written, function.values.count, 0_u32)
        for block in function.blocks
        {
            let first = cast(u32, .events.count)
            .visitBlock(function, places, block)
            .flows.add(PlaceFlow{first: first, end: cast(u32, .events.count)})
            if .events.count > MaxEvents
            {
                return false
            }
        }

        for ref key in .keys where key.count > 1
        {
            return true
        }

        return false
    }

    mtd visitBlock(function: *IrFunction, places: [..] const KeptPlace, block: IrBlock)
    {
        .touched.clear()
        .copies.clear()
        for at in block.first until block.first + block.count
        {
            let inst   = ref function.code[at]
            let traits = traitsOf(inst.op)
            if inst.op == .Load or inst.op == .Store
            {
                let isStore = inst.op == .Store
                var event   = PlaceEvent{kind: isStore ? .Store : .Load, at: at, key: NoValue, value: NoValue, size: sizeOf(inst.type)}
                event.place = .finder.placeOf(function, places, inst)
                event.key   = isVector(inst.type) ? NoValue : .keyOf(function, inst, event.place, block.first)
                if isStore or event.key != NoValue
                {
                    .events.add(event)
                }
            }
            else if (inst.op == .MemCopy or inst.op == .MemZero) and inst.imm <= MaxBytes
            {
                // It only writes to its variable, as a store does.
                let start = IrInst{op: .Store, a: inst.a}
                var event = PlaceEvent{kind: .Store, at: at, key: NoValue, value: NoValue, size: cast(u32, inst.imm)}
                event.place = .finder.placeOf(function, places, ref start)
                .events.add(event)
            }
            else if traits & .Effect and not (traits & .Ends) and inst.op != .Prefetch
            {
                .events.add(PlaceEvent{kind: .Clobber, at: at, key: NoValue, value: NoValue})
            }

            if writesValue(inst)
            {
                .events.add(PlaceEvent{kind: .Write, at: at, key: NoValue, value: inst.dst})
                .noteWrite(inst, at)
            }
        }

        for value in .touched
        {
            .same[value]    = NoValue
            .written[value] = 0
        }
    }

    // Keeps up to date which values have the same number in the block.
    mtd noteWrite(inst: *const IrInst, at: u32)
    {
        let dst = inst.dst
        .same[dst]    = NoValue
        .written[dst] = at + 1
        .touched.add(dst)
        for it in .copies where it.variable == dst and .same[it.value] == dst
        {
            .same[it.value] = NoValue
        }

        if inst.op != .Copy or inst.a == dst
        {
            return
        }

        // Of two variables, the last one is the name: most often one of [[rewrite]]. A value that is written once
        // has the name of a variable, if there is one.
        let source = .same[inst.a] != NoValue ? .same[inst.a] : inst.a
        if .isVariable(dst) and (not .isVariable(source) or dst > source)
        {
            for ref it in .copies where .same[it.value] == source
            {
                .same[it.value] = dst
                it.variable     = dst
            }

            .setName(source, dst)
        }
        else if .isVariable(source)
        {
            .setName(dst, source)
        }
    }

    mtd isVariable(value: u32)->bool => .finder.homes[value] == NoValue

    mtd setName(value, variable: u32)
    {
        .same[value] = variable
        .touched.add(value)
        .copies.add(SameValue{value, variable})
    }

    // Returns the number of the place that `inst` accesses, or `NoValue`.
    mtd keyOf(function: *IrFunction, inst: *const IrInst, place: MemoryPlace, first: u32)->u32
    {
        var key = PlaceKey{object: place.object, type: inst.type, number: place.number, index: NoValue, offset: place.offset, value: NoValue, place: place}
        if not place.isFixed or place.object == .Unknown
        {
            .findIndex(function, inst, first, ref key)
        }

        for ref known, i in .keys
        {
            if known.index == key.index and sameField(known, ref key)
            {
                known.count += 1
                return cast(u32, i)
            }
        }

        if .keys.count == MaxKeys
        {
            return NoValue
        }

        key.count = 1
        if key.index != NoValue
        {
            .indexed[key.index] |= 1_u64 << cast(u32, .keys.count)
        }

        .keys.add(key)
        return cast(u32, .keys.count) - 1
    }

    // Splits an address in the address of a variable, if there is one, a value and a constant.
    //
    // An addition is only looked at in the same block, as long as its operands did not change.
    mtd findIndex(function: *IrFunction, inst: *const IrInst, first: u32, key: *PlaceKey)
    {
        const MaxSteps = 4
        var value  = inst.a
        var offset = inst.imm
        key.isWhole = true

        // A later block cannot split the address because the index might
        // have changed. Use the complete address at both reads.
        // Reading a different field through the same address does not
        // require keeping this field under the whole address.
        if (inst.imm ? .shared[value] >> 2 : .shared[value] & 3) == 3
        {
            key.index  = value
            key.offset = offset
            return
        }

        for _ in MaxSteps
        {
            let home = .finder.homes[value]
            if home == NoValue or home < first or not .written[value]
            {
                break
            }

            let def = ref function.code[home]
            if def.op != .Add or .written[def.a] > home or .written[def.b] > home
            {
                break
            }

            let other = .finder.homes[def.b]
            if other != NoValue and function.code[other].op == .Const
            {
                offset = offset + #wrap function.code[other].imm
                value  = def.a
                continue
            }

            // The index alone tells the place, once the variable is known.
            for isSecond in [false, true]
            {
                let from = .finder.homes[isSecond ? def.b : def.a]
                if from == NoValue
                {
                    continue
                }

                let object = ref function.code[from]
                if object.op == .SlotAddress or (object.op == .GlobalAddress and object.a != WholeData)
                {
                    key.isWhole = false
                    offset      = offset + #wrap object.imm
                    value       = isSecond ? def.a : def.b
                    break
                }
            }

            break
        }

        if not key.isWhole
        {
            // The index of an array is often what a program keeps, not its product.
            let home = .finder.homes[value]
            if home != NoValue and home >= first and .written[value]
            {
                let def   = ref function.code[home]
                let count = def.op == .Shl and def.type == .I64 ? .finder.homes[def.b] : NoValue
                if count != NoValue and function.code[count].op == .Const and .written[def.a] <= home
                {
                    key.scale = cast(u8, function.code[count].imm & 63)
                    value     = def.a
                }
            }
        }

        key.index  = .same[value] != NoValue ? .same[value] : value
        key.offset = offset
    }

    // Two indexed accesses that agree when their indices do.
    #[Swag.Inline]
    func sameField(one, other: *const PlaceKey)->bool
    {
        return one.object == other.object and
               one.number == other.number and
               one.type == other.type and
               one.isWhole == other.isWhole and
               one.scale == other.scale and
               one.offset == other.offset
    }

    // A search can read the first element before copying the index to
    // the cursor. Carry the read along with that copy. Stop at a join,
    // a write to the index or anything that might write in memory.
    mtd copyIndex(function: *IrFunction, graph: *const FlowGraph, event: *PlaceEvent, start, at: u32)
    {
        let source = function.code[event.at].a
        if not .indexed[source] or source == event.value
        {
            return
        }

        var block = start
        var end   = at
        var left  = 16_u32
        for _ in 3
        {
            while end > .flows[block].first
            {
                if not left
                {
                    return
                }

                left -= 1
                end  -= 1
                let prior = ref .events[end]
                if prior.kind == .Store or prior.kind == .Clobber or prior.kind == .Write and prior.value == source
                {
                    return
                }

                if prior.kind != .Load or prior.key == NoValue or .keys[prior.key].index != source
                {
                    continue
                }

                let read = function.code[prior.at].dst
                if .finder.homes[read] != prior.at
                {
                    continue
                }

                let from = ref .keys[prior.key]
                for ref into, i in .keys where into.index == event.value
                {
                    if sameField(from, into)
                    {
                        event.key    = cast(u32, i)
                        event.copied = read
                        return
                    }
                }
            }

            let before = graph.predecessorsOf(block)
            if block == 0 or before.count != 1
            {
                return
            }

            block = before[0]
            end   = .flows[block].end
        }
    }

    // Finds the keys that every way knows at the start of each block.
    mtd propagate(function: *IrFunction, graph: *const FlowGraph)
    {
        for ref flow, block in .flows
        {
            flow.kept = Swag.U64.Max
            for i in flow.first until flow.end
            {
                let event = ref .events[i]
                if event.kind == .Write and
                   .indexed[event.value] and
                   function.code[event.at].op == .Copy
                {
                    .copyIndex(function, graph, event, cast(u32, block), i)
                }

                let lost = .lostBy(event)
                flow.kept &= ~lost
                flow.made = (flow.made & ~lost) | .madeBy(event)
            }
        }

        .findAsked(function, graph)
        .spread(function, graph)
    }

    // Finds the keys known at the start of each block, from what the blocks do.
    mtd spread(function: *IrFunction, graph: *const FlowGraph)
    {
        for ref flow, b in .flows
        {
            flow.known = b ? Swag.U64.Max : 0
        }

        var isChanged = true
        while isChanged
        {
            isChanged = false
            for b in 1 until cast(u32, function.blocks.count)
            {
                var known = Swag.U64.Max
                for from in graph.predecessorsOf(b)
                {
                    let flow = ref .flows[from]
                    known &= knownAfter(flow)
                }

                known &= .flows[b].asked
                if known != .flows[b].known
                {
                    .flows[b].known = known
                    isChanged       = true
                }
            }
        }
    }

    func knownAfter(flow: *const PlaceFlow)->u64 => (flow.known & flow.kept) | flow.made | flow.early

    // Finds the variables that a loop always loads first, and that nothing knows before it. Loading them before the
    // loop instead leaves the value of the turn before to all the other ones.
    mtd findEarly(function: *IrFunction, graph: *const FlowGraph)->bool
    {
        var result: bool
        .loads.clear()
        for ref loop in graph.loops
        {
            let before = .entryOf(function, graph, loop.header)
            if before == NoValue
            {
                continue
            }

            let flow  = ref .flows[loop.header]
            let block = function.blocks[loop.header]
            var seen  = 0_u64
            for i in flow.first until flow.end
            {
                let event = ref .events[i]
                let key   = .madeBy(event)
                if event.kind == .Load and
                   key & ~seen & ~flow.known and
                   event.place.isFixed and
                   event.place.object == .Variable
                {
                    let home = .finder.homes[function.code[event.at].a]
                    if home != NoValue and (home < block.first or home >= block.first + block.count)
                    {
                        .flows[before].early |= key
                        .loads.add(EarlyLoad{before, loop.header, event.key, event.at})
                        result = true
                    }
                }

                seen |= key | .lostBy(event)
            }
        }

        return result
    }

    // Returns the only block outside of a loop that goes to its header, when it goes nowhere else, or `NoValue`.
    mtd entryOf(function: *IrFunction, graph: *const FlowGraph, header: u32)->u32
    {
        var result = NoValue
        for from in graph.predecessorsOf(header) where not graph.dominates(header, from)
        {
            if result != NoValue
            {
                return NoValue
            }

            result = from
        }

        let block = function.blocks[result]
        return function.code[block.first + block.count - 1].op == .Jump ? result : NoValue
    }

    // Leaves out the early loads whose value some turn does not know at its end, or all of them. Tells whether there was
    // one.
    mtd dropEarly(isAll: bool)->bool
    {
        var result: bool
        for load in .loads
        {
            let key   = 1_u64 << load.key
            let early = ref .flows[load.before].early
            if (deref early & key) and (isAll or not (.flows[load.header].known & key))
            {
                deref early &= ~key
                result      = true
            }
        }

        return result
    }

    // Finds the keys that each loop accesses. A register would be taken for nothing during the other ones, where it is the
    // most useful. A very short loop, such as the search of a free place, leaves enough of them.
    mtd findAsked(function: *const IrFunction, graph: *const FlowGraph)
    {
        const MaxShort = 24_u32
        for ref flow in .flows
        {
            flow.asked = Swag.U64.Max
        }

        for ref loop in graph.loops
        {
            .flows[loop.header].asked = 0
        }

        .loopSizes.clear()
        .loopSizes.resize(graph.loops.count)
        for flow, b in .flows
        {
            var keys = 0_u64
            for i in flow.first until flow.end
            {
                keys |= .madeBy(ref .events[i])
            }

            var loop = graph.loopOf[b]
            while loop != NoValue
            {
                .loopSizes[loop] += function.blocks[b].count
                .flows[graph.loops[loop].header].asked |= keys
                loop = graph.loops[loop].parent
            }
        }

        for ref loop, i in graph.loops where .loopSizes[i] <= MaxShort
        {
            .flows[loop.header].asked = Swag.U64.Max
        }
    }

    // Forgets, where a loop starts, the values that its turns would give to each other when there are more of them than
    // registers: they would go through the stack, next to the variables that have them already. Tells whether there was one.
    mtd leaveCrowds(graph: *const FlowGraph)->bool
    {
        const MaxKept = 14_u32
        var floats = 0_u64
        for ref key, i in .keys where isFloat(key.type)
        {
            floats |= 1_u64 << cast(u32, i)
        }

        var result: bool
        for ref loop in graph.loops
        {
            let flow = ref .flows[loop.header]
            for mask in [floats, ~floats] where Swag.countOnes(flow.known & mask) > MaxKept
            {
                flow.asked &= ~mask
                result     = true
            }
        }

        return result
    }

    // Returns the keys that `event` makes unknown.
    mtd lostBy(event: *const PlaceEvent)->u64
    {
        switch event.kind
        {
        case .Load:    return 0
        case .Clobber: return Swag.U64.Max
        case .Write:   return .indexed[event.value]
        case .Store:   break
        }

        var result = 0_u64
        for ref key, i in .keys
        {
            if not .isMissed(event, key, event.key == NoValue ? null : ref .keys[event.key])
            {
                result |= 1_u64 << cast(u32, i)
            }
        }

        return result
    }

    // Returns the key that `event` makes known.
    mtd madeBy(event: *const PlaceEvent)->u64
    {
        if event.key == NoValue
        {
            return 0
        }

        return 1_u64 << cast(u32, event.key)
    }

    // Tells whether a store is known to leave the place of `key` alone. `written` is its own one, if any.
    mtd isMissed(event: *const PlaceEvent, key: *const PlaceKey, written: maybe *const PlaceKey)->bool
    {
        if written and
           written.object == key.object and
           written.number == key.number and
           written.index == key.index and
           written.scale == key.scale and
           written.isWhole == key.isWhole
        {
            return areFar(written.offset, event.size, key.offset, sizeOf(key.type))
        }

        return areApart(ref event.place, event.size, ref key.place, sizeOf(key.type))
    }

    // Finds the loads whose place is known. Returns false when there are none.
    mtd findKnown(function: *IrFunction)->bool
    {
        var result: bool
        for ref flow in .flows
        {
            var known = flow.known
            for i in flow.first until flow.end
            {
                let event = ref .events[i]
                let made  = .madeBy(event)
                if event.kind == .Load and known & made
                {
                    event.isKnown = true
                    result        = true
                    let key = ref .keys[event.key]
                    if key.value == NoValue
                    {
                        key.value = function.addValue(key.type)
                    }
                }

                known = (known & ~.lostBy(event)) | made
            }
        }

        return result
    }
}

// The new code.
private impl PlaceReuser
{
    mtd rewrite(function: *IrFunction)
    {
        reset(ref .change, function.code.count, NoValue)
        for ref event, i in .events where event.key != NoValue and .keys[event.key].value != NoValue
        {
            .change[event.at] = cast(u32, i)
        }

        .code.clear()
        .code.reserve(function.code.count + 64)
        for ref block, b in function.blocks
        {
            let first = cast(u32, .code.count)
            for at in block.first until block.first + block.count
            {
                let inst = function.code[at]
                if at == block.first + block.count - 1
                {
                    .loadEarly(function, cast(u32, b))
                }

                .code.add(inst)
                if .change[at] == NoValue
                {
                    continue
                }

                let event = ref .events[.change[at]]
                let value = .keys[event.key].value
                if event.isKnown
                {
                    deref .code.backPtr() = IrInst{.Copy, inst.type, inst.dst, value, NoValue, inst.position}
                }
                else
                {
                    let from = event.kind == .Write ? event.copied : inst.op == .Store ? inst.b : inst.dst
                    .code.add(IrInst{.Copy, .keys[event.key].type, value, from, NoValue, inst.position})
                }
            }

            deref block = IrBlock{first, cast(u32, .code.count) - first}
        }

        swap(ref function.code, ref .code)
    }

    // Loads at the end of `block` the variables that the loop which comes next loaded first.
    mtd loadEarly(function: *const IrFunction, block: u32)
    {
        for load in .loads where load.before == block and .flows[block].early & (1_u64 << load.key)
        {
            var inst = function.code[load.at]
            inst.dst = .keys[load.key].value
            .code.add(inst)
        }
    }
}
