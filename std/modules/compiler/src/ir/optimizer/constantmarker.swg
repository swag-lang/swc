#global public

using Core

// Tells the optimizer which addresses lead to bytes that never change and hold no address, such as the default value of
// a structure: it can read them before the program runs.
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

    var isFixed: Array!{bool}
    isFixed.reserve(module.variables.count)
    for ref it in module.variables
    {
        isFixed.add(it.isConstant)
    }

    for ref it in module.relocations
    {
        refuse(module, ref isFixed, it.offset)
    }

    for offset in module.distances
    {
        refuse(module, ref isFixed, offset)
    }

    for place in [module.interpreted, module.sources] where place != 0
    {
        refuse(module, ref isFixed, place - 1)
    }

    forEachGroup(names.lists.count, names.workers, func|names, ref isFixed|(start, end: u64)
    {
        for i in start until end
        {
            for ref it in names.lists[i].names where it.op == .GlobalAddress and it.index != NoValue and isFixed[it.index]
            {
                it.inst.detail = 1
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
