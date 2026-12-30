#global public

using Core

// Tells the optimizer which addresses lead to bytes that never change, such as the default value of a structure or a table
// of strings: it can read them before the program runs.
//
// A name of a constant without addresses has 1 as its `detail`, and one of a constant with some has 2.
//
// The values must be known, so call it before [[Compiler.placeData]], which forgets them.
//
// At most `workers` threads take part, or one per processor when it is zero.
func markConstants(module: *IrModule, workers = 0_u32)
{
    var names: ModuleNames
    names.read(module, workers)
    markConstants(module, ref names)
}

// Does it for a module whose names are known.
internal func markConstants(module: *IrModule, names: *ModuleNames)
{
    if module.variables.isEmpty()
    {
        return
    }

    // The code that a module keeps names everything that such a constant leads to.
    const MaxAddresses = 64

    var isFixed: Array!{bool}
    var counts:  Array!{u32}     // Addresses that each one holds
    var owners:  Array!{u32}     // Value that holds each address
    isFixed.reserve(module.variables.count)
    counts.resize(module.variables.count)
    owners.reserve(module.relocations.count)
    for ref it in module.variables
    {
        isFixed.add(it.isConstant)
    }

    for ref it in module.relocations
    {
        let owner = findVariable(module, it.offset)
        owners.add(owner)
        if owner != NoValue
        {
            counts[owner] += 1
        }
    }

    for offset in module.distances
    {
        refuse(module, ref isFixed, offset)
    }

    for place in [module.interpreted, module.sources] where place != 0
    {
        refuse(module, ref isFixed, place - 1)
    }

    for count, i in counts where count > MaxAddresses
    {
        isFixed[i] = false
    }

    for ref it, i in module.relocations
    {
        let target = it.isFunction ? NoValue : findVariable(module, it.target)
        it.isKnown    = owners[i] != NoValue and isFixed[owners[i]]
        it.leadsToFix = target != NoValue and isFixed[target] and counts[target] == 0
    }

    forEachGroup(names.lists.count, names.workers, func|names, ref isFixed, ref counts|(start, end: u64)
    {
        for i in start until end
        {
            for ref it in names.lists[i].names where it.op == .GlobalAddress and it.index != NoValue and isFixed[it.index]
            {
                it.inst.detail = counts[it.index] ? 2 : 1
            }
        }
    })
}

private func refuse(module: *const IrModule, isFixed: *Array!{bool}, offset: u64)
{
    let owner = findVariable(module, offset)
    if owner != NoValue
    {
        isFixed[owner] = false
    }
}

// The addresses that the constants of a module hold, in the order of their places.
internal struct ConstantAddresses
{
    items:        Array!{IrRelocation}
    hasFunctions: bool
    first:        Array!{u32}     // First target of each function, then the end
    targets:      Array!{ConstantTarget}
}

// A function that a caller can read at a constant address, for scheduling and code reuse.
internal struct ConstantTarget
{
    offset: u64
    index:  u32
}

internal impl ConstantTarget
{
    mtd const opCompare(other: ConstantTarget)->s32 => .offset <=> other.offset
    mtd const opCompare(other: u64)->s32 => .offset <=> other
}

internal impl ConstantAddresses
{
    mtd read(module: *const IrModule)
    {
        .first.clear()
        .targets.clear()
        .items.clear()
        .hasFunctions = false
        for ref it in module.relocations where it.isKnown
        {
            .items.add(it)
            .hasFunctions = .hasFunctions or it.isFunction
        }

        .items.sort(func(a, b) => a.offset <=> b.offset)
    }

    // A closure starts with its function. The methods of an interface follow the type
    // descriptor in the same table. Only complete words with a single relocation count.
    mtd addTargets(places: [..] const KeptPlace, offset: u64)
    {
        let owner = KeptCode.findPlace(places, offset)
        if owner == NoValue
        {
            return
        }

        let data  = ref places[owner]
        let end   = data.offset + data.size
        let links = .within(offset, end - offset)
        for ref link, i in links where link.isFunction and link.parts == 0xFF
        {
            if link.offset < offset or link.offset + 8 > end or i != 0 and links[i - 1].offset + 8 > link.offset or i + 1 < links.count and links[i + 1].offset < link.offset + 8
            {
                continue
            }

            .targets.add({link.offset, cast(u32, link.target)})
        }
    }

    mtd const targetsOf(index: u64)->[..] const ConstantTarget
    {
        if .first.isEmpty()
        {
            return []
        }

        return .targets.toSlice()[.first[index] until .first[index + 1]]
    }

    // Returns the addresses that have a byte among the `size` ones from `offset`.
    mtd const within(offset, size: u64)->[..] const IrRelocation
    {
        var first = 0_u64
        var end   = .items.count
        while first < end
        {
            let middle = (first + end) / 2
            if .items[middle].offset + 8 <= offset
            {
                first = middle + 1
            }
            else
            {
                end = middle
            }
        }

        while end < .items.count and .items[end].offset < offset + size
        {
            end += 1
        }

        return .items.toSlice()[first until end]
    }
}
