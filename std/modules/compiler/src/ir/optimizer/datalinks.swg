#global internal

using Core

// Tells which value of the module data holds each address and each distance of the data, and which one it leads to.
//
// The first ones are those of [[Compiler.IrModule.relocations]], then come those of [[Compiler.IrModule.distances]].
struct LinkOwners
{
    places:  Array!{u32}     // Index of the value that holds it, or [[Compiler.NoValue]] when it is in none
    targets: Array!{u32}     // The same for where it leads, or [[Compiler.NoValue]] for a function
    ends:    Array!{u64}     // Offset that each distance leads to
}

impl LinkOwners
{
    mtd read(module: *const IrModule, workers = 0_u32)
        where ends .places
        where ends .targets
    {
        .ends = readDistances(module)
        let count = module.relocations.count
        let total = count + .ends.count
        .places.resize(total)
        .targets.resize(total)
        forEachGroup(total, total < MinSharedReads ? 1_u32 : workers, func|me, module, count|(start, end: u64)
        {
            for i in start until end
            {
                if i < count
                {
                    let it = ref module.relocations[i]
                    me.places[i]  = findVariable(module, it.offset)
                    me.targets[i] = it.isFunction ? NoValue : findVariable(module, it.target)
                }
                else
                {
                    me.places[i]  = findVariable(module, module.distances[i - count])
                    me.targets[i] = findVariable(module, me.ends[i - count])
                }
            }
        })
    }

    // Gives their new indices to the values. One that became several has [[Compiler.NoValue]], and nothing leads to it.
    mtd moveValues(module: *const IrModule, values: [..] const u32)
    {
        for ref it, i in .places where deref it != NoValue
        {
            let value = values[deref it]
            deref it = value == NoValue ? findVariable(module, module.relocations[i].offset) : value
        }

        for ref it in .targets where deref it != NoValue
        {
            deref it = values[deref it]
        }
    }

    // Tells whether each address and each distance is in a value, and leads to a value or to a function.
    mtd const isWhole(module: *const IrModule)->bool
    {
        for i in .places.count
        {
            let isFunction = i < module.relocations.count and module.relocations[i].isFunction
            if .places[i] == NoValue or .targets[i] == NoValue and not isFunction
            {
                return false
            }
        }

        return true
    }
}

// Threads take longer to start than so many values to find.
private const MinSharedReads = 10_000_u64

// Finds which values of the module data the program can reach.
//
// The values are those of [[Compiler.IrModule.variables]]. An address or a distance that a value holds leads to
// another one.
struct DataLinks
{
    isReached: Array!{bool}     // For each value
    isWhole:   bool             // An address belongs to no value, so that each one counts as reached

    private
    {
        first:   Array!{u32}     // For each value, its first link, or [[Compiler.NoValue]]
        next:    Array!{u32}     // For each link, the next one of the same value
        owners:  LinkOwners
        waiting: Array!{u32}     // Reached values whose links are not followed yet
    }
}

impl DataLinks
{
    // Reads the links of all the values, and forgets which ones were reached.
    mtd build(module: *const IrModule, workers = 0_u32)
    {
        let count = module.variables.count
        .isReached.clear()
        .isReached.resize(count)
        .waiting.clear()
        .owners.read(module, workers)
        .next.resize(.owners.places.count)
        .first.resize(count)
        .first.fill(NoValue)
        .isWhole = false
        for owner, link in .owners.places
        {
            if owner == NoValue
            {
                .isWhole = true
                continue
            }

            .next[link]   = .first[owner]
            .first[owner] = cast(u32, link)
        }

        if .isWhole
        {
            .reachAll()
        }
    }

    // Counts the value that byte `offset` belongs to as reached.
    mtd reach(module: *const IrModule, offset: u64)
        where ends .waiting
    {
        if not .isWhole
        {
            .reachValue(findVariable(module, offset))
        }
    }

    // Counts a value as reached, or all of them for [[Compiler.NoValue]].
    mtd reachValue(index: u32)
        where ends .waiting
    {
        if .isWhole
        {
            return
        }

        if index == NoValue
        {
            .isWhole = true
            .reachAll()
        }
        else if not .isReached[index]
        {
            .isReached[index] = true
            .waiting.add(index)
        }
    }

    private mtd reachAll()
    {
        for i in cast(u32, .isReached.count) where not .isReached[i]
        {
            .isReached[i] = true
            .waiting.add(i)
        }
    }

    // Follows the links of what was reached, and adds the functions that they lead to.
    mtd follow(module: *const IrModule, functions: *Array!{u32})
        where ends .waiting
        where ends functions
    {
        while not .waiting.isEmpty()
        {
            var link = .first[.waiting.popBack()]
            while link != NoValue
            {
                if link < module.relocations.count and module.relocations[link].isFunction
                {
                    functions.add(cast(u32, module.relocations[link].target))
                }
                else
                {
                    .reachValue(.owners.targets[link])
                }

                link = .next[link]
            }
        }
    }

    // Removes from the module the values that were not reached, with their links. Their bytes stay.
    //
    // Returns the new index of each value, or nothing when all of them stay.
    mtd dropOthers(module: *IrModule)->Array!{u32}
        where ends module.distances
        where ends module.relocations
        where ends module.variables
    {
        var moved: #returntype
        if .isWhole
        {
            return moved
        }

        var count     = 0_u64
        let distances = module.relocations.count
        for i in module.relocations.count where .isReached[.owners.places[i]]
        {
            let kept = module.relocations[i]
            module.relocations[count] = kept
            count += 1
        }

        module.relocations.resize(count)
        count = 0
        for i in module.distances.count where .isReached[.owners.places[distances + i]]
        {
            let kept = module.distances[i]
            module.distances[count] = kept
            count += 1
        }

        module.distances.resize(count)
        count = 0
        moved.resize(module.variables.count)
        moved.fill(NoValue)
        for i in module.variables.count where .isReached[i]
        {
            let kept = module.variables[i]
            module.variables[count] = kept
            moved[i] = cast(u32, count)
            count    += 1
        }

        module.variables.resize(count)
        return moved
    }
}

// Returns the offsets that the distances of the module data lead to.
func readDistances(module: *const IrModule)->Array!{u64}
{
    var result: Array!{u64}
    for offset in module.distances
    {
        var distance = 0_u32
        for i in 4_u32
        {
            distance |= cast(u32, module.data[offset + i]) << cast(u32, i * 8)
        }

        result.add(offset + 4 + #wrap cast #wrap (u64, cast #bit (s32, distance)))
    }

    return result
}

// Writes the distances again, once their own places and what they lead to have moved.
func writeDistances(module: *IrModule, targets: [..] const u64)
{
    for offset, i in module.distances
    {
        let distance = targets[i] - #wrap (offset + 4)
        for k in 4_u32
        {
            module.data[offset + k] = cast(u8, distance >> cast(u32, k * 8) & 0xFF)
        }
    }
}

// Returns a number that is not zero and tells which value byte `offset` belongs to, even after [[Compiler.placeData]].
//
// Two of them that differ are in different values. The result is zero when the values are not known.
func valueAt(module: *const IrModule, offset: u64)->u32
{
    if module.starts.isEmpty()
    {
        let owner = findVariable(module, offset)
        return owner == NoValue ? 0 : owner + 1
    }

    var first = 0_u32
    var end   = cast(u32, module.starts.count)
    while first < end
    {
        let middle = (first + end) / 2
        if module.starts[middle] <= offset
        {
            first = middle + 1
        }
        else
        {
            end = middle
        }
    }

    return first
}

// Returns the value that byte `offset` belongs to, or [[Compiler.NoValue]].
func findVariable(module: *const IrModule, offset: u64)->u32
{
    var first = 0_u32
    var end   = cast(u32, module.variables.count)
    while first < end
    {
        let middle = (first + end) / 2
        if module.variables[middle].offset <= offset
        {
            first = middle + 1
        }
        else
        {
            end = middle
        }
    }

    if first == 0
    {
        return NoValue
    }

    let variable = ref module.variables[first - 1]
    return offset - variable.offset < variable.size ? first - 1 : NoValue
}
