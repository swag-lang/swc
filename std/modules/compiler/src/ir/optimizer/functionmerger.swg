#global public

using Core

// Makes the calls to equal functions of `module` run the same one, and returns the number of functions that have
// another one run in their place. [[Compiler.removeUnusedFunctions]] then removes those that nothing else reaches.
//
// Two functions are equal when they have the same code, up to calls of equal functions. An address never leads to
// another function than before. The places in the sources have to be the same where they show: for what can stop
// the program, and for every instruction with `comparesPlaces`, which debug information needs.
//
// ```swag
// if mergeFunctions(ref module)
// {
//     let moved = removeUnusedFunctions(ref module, [entry])
//     entry = moved[entry]
// }
// ```
//
// At most `workers` threads take part, or one per processor when it is zero.
func mergeFunctions(module: *IrModule, comparesPlaces = false, workers = 0_u32)->u32
{
    var names: ModuleNames
    names.read(module, workers)
    return mergeFunctions(module, ref names, comparesPlaces)
}

// Does it for a module whose names are known, and leaves them up to date.
internal func mergeFunctions(module: *IrModule, names: *ModuleNames, comparesPlaces = false)->u32
{
    // A function that calls a merged one can become equal to another in the next round.
    const MaxRounds = 4

    var search = FunctionMerger{module: module, comparesPlaces: comparesPlaces}
    search.read(names)
    var count = 0_u32
    for MaxRounds
    {
        let merged = search.merge()
        if merged == 0
        {
            break
        }

        count += merged
    }

    if count
    {
        names.moveCalls(search.others.toSlice())
    }

    return count
}

// Tells whether an instruction can stop the program, which then reports its place.
internal func canStop(op: IrOp)->bool => op == .Trap or op == .Breakpoint or traitsOf(op) & .Divides

private struct FunctionMerger
{
    module:         *IrModule
    comparesPlaces: bool
    others:         Array!{u32}     // Function that runs in the place of each one, or its own index
    hashes:         Array!{u64}     // Number made from each function without the functions that it calls
    same:           Array!{u32}     // First function with the same code as each one, but for the functions that it calls
    twins:          Array!{u32}     // Functions whose number another one has, in order: only these can be merged
    calls:          Array!{u32}     // Functions that they call
    first:          Array!{u32}     // Index of the first call of each one, then their number
}

#[Swag.Inline]
private func mix(hash, value: u64)->u64
{
    let product = (hash ^ value) * #wrap 0x9E37_79B9_7F4A_7C15
    return product ^ (product >> 29)
}

private impl FunctionMerger
{
    // All the code is read once.
    mtd read(names: *const ModuleNames)
    {
        let count = .module.functions.count
        .hashes.resize(count)
        forEachGroup(count, names.workers, func|me|(start, end: u64)
        {
            for i in start until end
            {
                me.hashes[i] = hashOf(ref me.module.functions[i])
            }
        })

        // The functions with the same number follow each other from the first one, by `next`.
        var known:      HashTable!{u64, u32}
        var next, last: Array!{u32}
        known.reserve(count)
        next.resize(count)
        next.fill(NoValue)
        last.resize(count)
        .others.reserve(count)
        .same.reserve(count)
        for i in cast(u32, count)
        {
            .others.add(i)
            .same.add(i)
            let entry = known.tryFind(.hashes[i])
            if not entry
            {
                known.add(.hashes[i], i)
                last[i] = i
                continue
            }

            next[last[entry.value]] = i
            last[entry.value]       = i
            last[i] = NoValue
        }

        forEachGroup(count, names.workers, func|me, ref next, ref last|(start, end: u64)
        {
            for i in cast(u32, start) until cast(u32, end) where last[i] != NoValue
            {
                me.compareTwins(i, ref next)
            }
        })

        for i in cast(u32, count) where last[i] != i
        {
            .twins.add(i)
            .first.add(cast(u32, .calls.count))
            for ref it in names.lists[i].names where it.op == .Call
            {
                .calls.add(it.index)
            }
        }

        .first.add(cast(u32, .calls.count))
    }

    // Finds which functions have the same code among those that follow `first` in `next`.
    mtd compareTwins(first: u32, next: *const Array!{u32})
    {
        var i = next[first]
        while i != NoValue
        {
            var other = first
            while other != i and (.same[other] != other or not .areEqual(i, other))
            {
                other = next[other]
            }

            .same[i] = other
            i        = next[i]
        }
    }

    func hashOf(function: *const IrFunction)->u64
    {
        var hash = mix(function.code.count, function.values.count | function.blocks.count << 32)
        for ref inst in function.code
        {
            hash = mix(hash, cast(u64, cast(u8, inst.op)) | cast(u64, inst.dst) << 32)
            hash = mix(hash, (cast(u64, inst.op == .Call ? 0_u32 : inst.a) << 32 | inst.b) ^ (inst.imm * #wrap 31))
        }

        return hash
    }

    // Returns the function that a call runs, or `NoValue` for the one that makes the call.
    mtd const target(call: u32, function: u32)->u32
    {
        let target = .others[.calls[call]]
        return target == function ? NoValue : target
    }

    // Finds functions that are equal to an earlier one, and returns their number.
    mtd merge()->u32
    {
        var known: HashTable!{u64, u32}     // Places in `twins`
        known.reserve(.twins.count)
        var count = 0_u32
        for i, place in .twins where .others[i] == i
        {
            var hash = .hashes[i]
            for call in .first[place] until .first[place + 1]
            {
                hash = mix(hash, .target(call, i))
            }

            let entry = known.tryFind(hash)
            if not entry
            {
                known.add(hash, cast(u32, place))
                continue
            }

            // The numbers of different functions can be the same. The later one then stays.
            let other = .twins[entry.value]
            if .same[i] == .same[other] and .callAlike(cast(u32, place), entry.value)
            {
                .others[i] = other
                count      += 1
            }
        }

        // A function that ran in the place of another one can now have one in its own.
        for i in .twins
        {
            let other = .others[i]
            .others[i] = .others[other]
        }

        return count
    }

    // Tells whether two functions with the same code call the same ones. The arguments are places in `twins`.
    mtd const callAlike(a, b: u32)->bool
    {
        let from = .first[b]
        for i in .first[a + 1] - .first[a] where .target(.first[a] + i, .twins[a]) != .target(from + i, .twins[b])
        {
            return false
        }

        return true
    }

    // Tells whether two functions are equal, whatever they call.
    mtd const areEqual(a, b: u32)->bool
    {
        let x = ref .module.functions[a]
        let y = ref .module.functions[b]
        if x.returnType != y.returnType or
           x.paramCount != y.paramCount or
           x.isKept != y.isKept or
           x.isInlined != y.isInlined or
           x.isOpening != y.isOpening or
           x.findsContext != y.findsContext or
           x.hasNewResult != y.hasNewResult or
           x.isStrictFloat != y.isStrictFloat or
           x.code.count != y.code.count or
           x.blocks.count != y.blocks.count or
           x.slots.count != y.slots.count or
           not isShownAlike(x, y) or
           x.values.toSlice() != y.values.toSlice() or
           x.arguments.toSlice() != y.arguments.toSlice()
        {
            return false
        }

        for ref slot, i in x.slots where slot.size != y.slots[i].size or slot.align != y.slots[i].align
        {
            return false
        }

        for ref block, i in x.blocks where block.first != y.blocks[i].first or block.count != y.blocks[i].count
        {
            return false
        }

        for ref inst, i in x.code
        {
            let other = ref y.code[i]
            if inst.op != other.op or
               inst.type != other.type or
               inst.dst != other.dst or
               inst.b != other.b or
               inst.imm != other.imm or
               inst.detail != other.detail or
               (inst.op != .Call and inst.a != other.a) or
               (inst.position != other.position and (.comparesPlaces or canStop(inst.op)))
            {
                return false
            }
        }

        return true
    }
}

// Tells whether a debugger shows two functions in the same way: two instances of a generic one can only differ by the
// types of their variables.
private func isShownAlike(x, y: *const IrFunction)->bool
{
    if x.shown.count != y.shown.count or x.shownResult != y.shownResult
    {
        return false
    }

    for ref it, i in x.shown where it.type != y.shown[i].type or it.position != y.shown[i].position
    {
        return false
    }

    return true
}
