#global #[Swag.StrictSafety]
#global public

using Core

// Removes the functions of `module` that nothing can reach from the ones in `kept`, and returns the
// new index of each function, or [[Compiler.NoValue]] for a removed one.
//
// A function is reached by a call, by an instruction that takes its address, or by an address in the
// data of the module. The functions that stay keep their order. Those that only direct calls reach get
// [[Compiler.IrFunction.isLocal]], so nothing else can run them afterwards.
//
// With `dropsData`, the values of [[Compiler.IrModule.variables]] that nothing reaches leave that list with the
// addresses that they hold, and keep no function. Do not ask for it when something else reads such a value, or once
// the module is optimized.
//
// Call it before [[Compiler.optimizeModule]], to spare the work, and again after it: a function copied
// in all its callers is no longer reached.
//
// ```swag
// let moved = removeUnusedFunctions(ref module, [entry])
// entry = moved[entry]
// ```
//
// At most `workers` threads take part, or one per processor when it is zero.
func removeUnusedFunctions(module: *IrModule, kept: [..] const u32, dropsData = false, workers = 0_u32)->Array!{u32}
    where ends module.distances
    where ends module.functions
    where ends module.relocations
    where ends module.variables
{
    var names: ModuleNames
    names.read(module, workers)
    return removeUnusedFunctions(module, ref names, kept, dropsData)
}

// Does it for a module whose names are known, and leaves them up to date.
internal func removeUnusedFunctions(module: *IrModule, names: *ModuleNames, kept: [..] const u32, dropsData = false)->Array!{u32}
    where ends module.functions
    where ends names.lists
    where ends module.distances
    where ends module.relocations
    where ends module.variables
{
    var moved: #returntype
    moved.resize(module.functions.count)
    moved.fill(NoValue)

    // Any index marks a function as reached until the new ones are known.
    var pending: Array!{u32}
    for function in kept
    {
        reach(ref moved, ref pending, function)
    }

    if module.trapped != NoValue
    {
        reach(ref moved, ref pending, module.trapped)
    }

    let hasLinks = dropsData and not module.variables.isEmpty()
    var links: DataLinks
    var found: Array!{u32}     // Functions that the data leads to
    if hasLinks
    {
        links.build(module, names.workers)
        for place in [module.interpreted, module.sources] where place != 0
        {
            links.reach(module, place - 1)
        }
    }
    else
    {
        for ref it in module.relocations where it.isFunction
        {
            reach(ref moved, ref pending, cast(u32, it.target))
        }
    }

    for
    {
        if hasLinks
        {
            links.follow(module, ref found)
            while not found.isEmpty()
            {
                reach(ref moved, ref pending, found.popBack())
            }
        }

        if pending.isEmpty()
        {
            break
        }

        for ref it in names.lists[pending.popBack()].names
        {
            if it.op == .Call or it.op == .FuncAddress
            {
                reach(ref moved, ref pending, it.index)
            }
            else if it.op == .GlobalAddress and hasLinks
            {
                links.reachValue(it.index)
            }
        }
    }

    var values: Array!{u32}
    if hasLinks
    {
        values = links.dropOthers(module)
    }

    markLocal(module, kept)
    for list, i in names.lists where moved[i] != NoValue or not hasLinks
    {
        for ref it in list.names where it.op == .FuncAddress
        {
            module.functions[it.index].isLocal = false
        }
    }

    var count = 0_u32
    for i in cast(u32, module.functions.count) where moved[i] != NoValue
    {
        moved[i] = count
        if count != i
        {
            deref ref module.functions[count] = #move deref ref module.functions[i]
            names.lists[count] = names.lists[i]
        }

        count += 1
    }

    names.lists.resize(count)
    if count == module.functions.count
    {
        names.move(values: values.toSlice())
        return moved
    }

    module.functions.resize(count)
    module.trapped = module.trapped == NoValue ? NoValue : moved[module.trapped]
    names.move(moved.toSlice(), values.toSlice())
    for ref it in module.relocations where it.isFunction
    {
        it.target = moved[cast(u32, it.target)]
    }

    return moved
}

private func reach(moved: *Array!{u32}, pending: *Array!{u32}, function: u32)
{
    if moved[function] == NoValue
    {
        moved[function] = 0
        pending.add(function)
    }
}

// Finds the functions that are not in `kept`, and whose address is not in the data.
//
// Those whose address the code takes must still lose their mark.
internal func markLocal(module: *IrModule, kept: [..] const u32)
{
    for ref function in module.functions
    {
        function.isLocal = true
    }

    for function in kept
    {
        module.functions[function].isLocal = false
    }

    if module.trapped != NoValue
    {
        module.functions[module.trapped].isLocal = false
    }

    for ref it in module.relocations where it.isFunction
    {
        module.functions[cast(u32, it.target)].isLocal = false
    }
}
