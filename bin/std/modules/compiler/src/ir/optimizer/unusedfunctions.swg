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
func removeUnusedFunctions(module: *IrModule, kept: [..] const u32, dropsData = false)->Array!{u32}
{
    var moved: #returntype
    moved.reserve(module.functions.count)
    for module.functions.count
    {
        moved.add(NoValue)
    }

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
        links.build(module)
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

    // All the code is read once: this is most of the work.
    var names: Array!{*IrInst}     // Instructions that name a function
    markLocal(module, kept)
    while true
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

        let function = ref module.functions[pending.popBack()]
        for ref inst in function.code where inst.op == .Call or inst.op == .FuncAddress or inst.op == .GlobalAddress
        {
            if inst.op == .GlobalAddress
            {
                if hasLinks
                {
                    links.reach(module, inst.imm)
                }

                continue
            }

            names.add(inst)
            reach(ref moved, ref pending, inst.a)
            if inst.op == .FuncAddress
            {
                module.functions[inst.a].isLocal = false
            }
        }
    }

    for ref function, i in module.functions where moved[i] == NoValue
    {
        for ref inst in function.code where inst.op == .FuncAddress
        {
            module.functions[inst.a].isLocal = false
        }
    }

    if hasLinks
    {
        links.dropOthers(module)
        markLocal(module, kept)
        for inst in names where inst.op == .FuncAddress
        {
            module.functions[inst.a].isLocal = false
        }
    }

    var count = 0_u32
    for i in cast(u32, module.functions.count) where moved[i] != NoValue
    {
        moved[i] = count
        if count != i
        {
            deref ref module.functions[count] = #move deref ref module.functions[i]
        }

        count += 1
    }

    if count == module.functions.count
    {
        return moved
    }

    module.functions.resize(count)
    module.trapped = module.trapped == NoValue ? NoValue : moved[module.trapped]
    for inst in names
    {
        inst.a = moved[inst.a]
    }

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
private func markLocal(module: *IrModule, kept: [..] const u32)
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
