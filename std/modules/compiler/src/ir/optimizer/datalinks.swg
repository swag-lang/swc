#global internal

using Core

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
        next:    Array!{u32}     // For each link, the next one of the same value: the relocations, then the distances
        targets: Array!{u64}     // Where each distance leads
        waiting: Array!{u32}     // Reached values whose links are not followed yet
    }
}

impl DataLinks
{
    // Reads the links of all the values, and forgets which ones were reached.
    mtd build(module: *const IrModule)
    {
        let count = module.variables.count
        .isReached.clear()
        .isReached.resize(count)
        .waiting.clear()
        .next.clear()
        .next.reserve(module.relocations.count + module.distances.count)
        .first.resize(count)
        .first.fill(NoValue)
        .targets = readDistances(module)
        .isWhole = false
        for ref it in module.relocations
        {
            .addLink(module, it.offset)
        }

        for offset in module.distances
        {
            .addLink(module, offset)
        }

        if .isWhole
        {
            .reachAll()
        }
    }

    private mtd addLink(module: *const IrModule, offset: u64)
    {
        let owner = findVariable(module, offset)
        let link  = cast(u32, .next.count)
        .next.add(owner == NoValue ? NoValue : .first[owner])
        if owner == NoValue
        {
            .isWhole = true
        }
        else
        {
            .first[owner] = link
        }
    }

    // Counts the value that byte `offset` belongs to as reached.
    mtd reach(module: *const IrModule, offset: u64)
    {
        if .isWhole
        {
            return
        }

        let index = findVariable(module, offset)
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
    {
        while not .waiting.isEmpty()
        {
            var link = .first[.waiting.popBack()]
            while link != NoValue
            {
                if link >= module.relocations.count
                {
                    .reach(module, .targets[link - module.relocations.count])
                }
                else if module.relocations[link].isFunction
                {
                    functions.add(cast(u32, module.relocations[link].target))
                }
                else
                {
                    .reach(module, module.relocations[link].target)
                }

                link = .next[link]
            }
        }
    }

    // Removes from the module the values that were not reached, with their links. Their bytes stay.
    mtd dropOthers(module: *IrModule)
    {
        if .isWhole
        {
            return
        }

        var count = 0_u64
        for i in module.relocations.count where .isReached[findVariable(module, module.relocations[i].offset)]
        {
            let kept = module.relocations[i]
            module.relocations[count] = kept
            count += 1
        }

        module.relocations.resize(count)
        count = 0
        for i in module.distances.count where .isReached[findVariable(module, module.distances[i])]
        {
            let kept = module.distances[i]
            module.distances[count] = kept
            count += 1
        }

        module.distances.resize(count)
        count = 0
        for i in module.variables.count where .isReached[i]
        {
            let kept = module.variables[i]
            module.variables[count] = kept
            count += 1
        }

        module.variables.resize(count)
    }
}

// Returns the offsets that the distances of the module data lead to.
func readDistances(module: *const IrModule)->Array!{u64}
{
    var result: Array!{u64}
    for offset in module.distances
    {
        var distance = 0_u32
        for i in 4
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
        for k in 4
        {
            module.data[offset + k] = cast(u8, distance >> cast(u32, k * 8) & 0xFF)
        }
    }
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
