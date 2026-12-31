#global #[Swag.StrictSafety]
#global public

using Core

// Lets the arguments that a recursion never changes stay where they are.
//
// ```text
// func walk(node, visitor)
// {
//     if node.left  { walk(node.left, visitor) }
//     if node.right { walk(node.right, visitor) }
//     visitor.see(node)
// }
// ```
//
// Each call would save a register, move `visitor` to it, move it back for the next call, and read the register again at the end.
// When every function that takes part in the recursion passes a parameter as it is, this one rather arrives in a register that calls
// keep, and nobody writes it: only the calls from outside do.
//
// This only chooses the registers, in [[Compiler.IrFunction.carried]]. The processor back ends decide what a function saves from what its
// code does, so the choice cannot make it wrong. Call it last, on a module where [[Compiler.IrFunction.isLocal]] is known.
//
// At most `workers` threads take part, or one per processor when it is zero, and the result does not depend on their number.
func keepArguments(module: *IrModule, workers = 0_u32)
{
    var names: ModuleNames
    var calls: CallOrder
    names.read(module, workers)
    calls.build(module, ref names)
    var keeper: ArgumentKeeper
    for cycle in cast(u32, calls.cycles.count) - 1
    {
        let members = calls.order.toSlice()[calls.cycles[cycle] until calls.cycles[cycle + 1]]
        if calls.isRecursive[members[0]]
        {
            keeper.run(module, ref names, ref calls, cycle, members)
        }
    }
}

private const MaxKept    = 3_u32      // Parameters of one recursion that stay in registers. The other values need some too
private const MaxMembers = 32_u64     // Functions of one recursion

// A call from a function of the recursion to another one, or to itself.
private struct CycleCall
{
    source, target: u32     // Places in the list of the functions
    first: u32     // First of its arguments in `ArgumentKeeper.passed`
}

private struct ArgumentKeeper
{
    calls:   Array!{CycleCall}
    passed:  Array!{u32}      // For each argument of these calls, the parameter of the caller that it is, or `NoValue`
    origins: Array!{u32}      // For each value of a function, the parameter that it always is, or `NoValue`
    writes:  Array!{u32}      // Number of its definitions
    isTaken: Array!{bool}     // Parameters of the functions that already have a register
    firsts:  Array!{u32}      // First of the parameters of each function in `isTaken`
    places:  Array!{u32}      // For each function, the parameter that is being followed
}

private impl ArgumentKeeper
{
    mtd run(module: *IrModule, names: *const ModuleNames, order: *const CallOrder, cycle: u32, members: [..] const u32)
    {
        if members.count > MaxMembers
        {
            return
        }

        // A register that a function called from here receives something in would have to be saved again.
        var free = Swag.U32.Max
        .firsts.clear()
        var count = 0_u32
        for member in members
        {
            let function = ref module.functions[member]
            if not function.isLocal or
               function.isKept or
               function.isReplaced or
               function.isWindows or
               function.words[0] != .Void or
               function.blocks.isEmpty()
            {
                return
            }

            .firsts.add(count)
            count += function.paramCount
            for callee in order.callsOf(member) where order.cycleOf[callee] != cycle
            {
                for parameter, k in module.functions[callee].carried where parameter != 0
                {
                    free &= ~(1_u32 << k)
                }
            }
        }

        reset(ref .isTaken, count, false)
        .calls.clear()
        .passed.clear()
        for i in cast(u32, members.count)
        {
            .readCalls(module, names, order, cycle, members, i)
        }

        var kept = 0_u32
        for parameter in module.functions[members[0]].paramCount
        {
            let register = cast(u32, Math.trailingZeros(free))
            if kept == MaxKept or register >= MaxCarried
            {
                break
            }

            if not .follow(module, members, parameter)
            {
                continue
            }

            for member, i in members
            {
                module.functions[member].carried[register] = cast(u8, .places[i] + 1)
                .isTaken[.firsts[i] + .places[i]] = true
            }

            free &= free - 1
            kept += 1
        }
    }

    // Reads what the calls of one function to the others are given.
    mtd readCalls(module: *const IrModule, names: *const ModuleNames, order: *const CallOrder, cycle: u32, members: [..] const u32, at: u32)
    {
        let function = ref module.functions[members[at]]
        .findOrigins(function)
        for ref name in names.lists[members[at]].names where name.op == .Call and order.cycleOf[name.index] == cycle
        {
            let target = placeOf(members, name.index)
            .calls.add(CycleCall{at, target, cast(u32, .passed.count)})
            for i in module.functions[name.index].paramCount
            {
                .passed.add(.origins[function.arguments[name.inst.b + i]])
            }
        }
    }

    // Finds the values that only hold a parameter that nothing writes.
    mtd findOrigins(function: *const IrFunction)
    {
        reset(ref .origins, function.values.count, NoValue)
        reset(ref .writes, function.values.count, 0)
        for ref inst in function.code where writesValue(inst)
        {
            .writes[inst.dst] += 1
        }

        for i in function.paramCount where .writes[i] == 0 and not isFloat(function.values[i]) and i < 255
        {
            .origins[i] = i
        }

        for ref inst in function.code where inst.op == .Copy and .writes[inst.dst] == 1 and .origins[inst.a] != NoValue
        {
            .origins[inst.dst] = .origins[inst.a]
        }
    }

    // Finds the parameter of each function that is always `parameter` of the first one. Tells whether there is one in all of them.
    mtd follow(module: *const IrModule, members: [..] const u32, parameter: u32)->bool
    {
        if isFloat(module.functions[members[0]].values[parameter]) or
           .isTaken[parameter] or
           parameter >= 255
        {
            return false
        }

        reset(ref .places, members.count, NoValue)
        .places[0] = parameter
        for _ in members.count
        {
            var isDone = true
            for call in .calls where .places[call.source] != NoValue and .places[call.target] == NoValue
            {
                let count = module.functions[members[call.target]].paramCount
                for i in count where .passed[call.first + i] == .places[call.source] and not .isTaken[.firsts[call.target] + i]
                {
                    .places[call.target] = i
                    isDone = false
                    break
                }

                if .places[call.target] == NoValue
                {
                    return false
                }
            }

            if isDone
            {
                break
            }
        }

        for call in .calls where .places[call.source] == NoValue or .passed[call.first + .places[call.target]] != .places[call.source]
        {
            return false
        }

        return .calls.count != 0
    }
}

private func placeOf(members: [..] const u32, function: u32)->u32
{
    for member, i in members where member == function
    {
        return cast(u32, i)
    }

    return NoValue
}
