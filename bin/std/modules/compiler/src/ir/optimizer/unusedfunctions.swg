#global public

using Core

// Removes the functions of `module` that nothing can reach from the ones in `kept`, and returns the
// new index of each function, or [[Compiler.NoValue]] for a removed one.
//
// A function is reached by a call, by an instruction that takes its address, or by an address in the
// data of the module. The functions that stay keep their order. Those that only direct calls reach get
// [[Compiler.IrFunction.isLocal]], so nothing else can run them afterwards.
//
// Call it before [[Compiler.optimizeModule]], to spare the work, and again after it: a function copied
// in all its callers is no longer reached.
//
// ```swag
// let moved = removeUnusedFunctions(ref module, [entry])
// entry = moved[entry]
// ```
func removeUnusedFunctions(module: *IrModule, kept: [..] const u32)->Array!{u32}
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

    for ref it in module.relocations where it.isFunction
    {
        reach(ref moved, ref pending, cast(u32, it.target))
    }

    while pending.count != 0
    {
        let function = pending.popBack()
        for ref inst in module.functions[function].code where namesFunction(inst.op)
        {
            reach(ref moved, ref pending, inst.a)
        }
    }

    markLocal(module, kept)
    var count = 0_u32
    for i in cast(u32, module.functions.count) where moved[i] != NoValue
    {
        moved[i] = count
        if count != i
        {
            module.functions[count] = #move module.functions[i]
        }

        count += 1
    }

    if count == module.functions.count
    {
        return moved
    }

    module.functions.resize(count)
    module.trapped = module.trapped == NoValue ? NoValue : moved[module.trapped]
    for ref function in module.functions
    {
        for ref inst in function.code where namesFunction(inst.op)
        {
            inst.a = moved[inst.a]
        }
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

// Finds the functions whose address is never taken, and that are not in `kept`.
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

    for ref function in module.functions
    {
        for ref inst in function.code where inst.op == .FuncAddress
        {
            module.functions[inst.a].isLocal = false
        }
    }
}

private func namesFunction(op: IrOp)->bool => op == .Call or op == .FuncAddress
