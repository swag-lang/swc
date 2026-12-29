#global internal

using Core, Swag

// Gives a function the constants that all its calls pass, such as the length of the only array it reads.
//
// Every call must be known, so only the functions with [[Compiler.IrFunction.isLocal]] qualify, unless
// their order is not. The callers come first: what one of them always receives is a constant for the functions it calls too.
struct ParameterPropagator
{
    changed: Array!{u32}     // Functions that now name another function

    private
    {
        first: Array!{u32}     // First of the parameters of each function in `known`
        known: Array!{KnownArgument}
        given: Array!{Array!{GivenArgument}}     // What the calls pass, for each group of functions
        ends:  Array!{u32}     // Where the arguments that each function gives end in the list of its group
    }
}

private struct KnownArgument
{
    state: ArgumentState
    op:    IrOp     // `Const` or the address of a byte of the module data
    imm:   u64
}

private enum ArgumentState: u8
{
    Unseen
    Same
    Different
}

// An argument of a call, for a parameter whose value is not known yet.
private struct GivenArgument
{
    into: u32      // Index of the parameter in [[ParameterPropagator.known]]
    from: u32 = NoValue     // The same for the parameter of the caller that it is, or `NoValue`
    op:   IrOp     // As in [[KnownArgument]], or `Nop` for a value that is neither a constant nor a parameter
    imm:  u64      // The constant, or the bits that the parameter has
}

private const Rewritten = NoValue - 1     // Definition of a value that has several ones

impl ParameterPropagator
{
    mtd run(module: *IrModule, names: *const ModuleNames, calls: *const CallOrder, addresses: maybe *const ConstantAddresses = null)
    {
        .changed.clear()
        .first.clear()
        .known.clear()
        .first.reserve(module.functions.count + 1)
        for ref function, i in module.functions
        {
            let cycle   = calls.cycleOf[i]
            let isKnown = function.isLocal and not calls.isLate[i] and calls.cycles[cycle + 1] == calls.cycles[cycle] + 1
            .first.add(cast(u32, .known.count))
            for _ in function.paramCount
            {
                .known.add({state: isKnown ? ArgumentState.Unseen : .Different})
            }
        }

        .first.add(cast(u32, .known.count))
        .readCalls(module, names)
        for i in reversed(calls.order.count)
        {
            let index = calls.order[i]
            let start = index % GroupSize ? .ends[index - 1] : 0
            let given = .given[index / GroupSize].toSlice()[start until .ends[index]]
            if calls.callsItself[index]
            {
                // Rule out every parameter a recursive call changes before forwarding any to other functions.
                for ref it in given where it.into >= .first[index] and it.into < .first[index + 1] and it.from != it.into
                {
                    .known[it.into].state = .Different
                }
            }

            for ref it in given
            {
                .meet(it)
            }
        }

        if addresses and addresses.items.count
        {
            .resolveTargets(module, addresses)
        }

        forEachGroup(module.functions.count, names.workers, func|me, module|(start, end: u64)
        {
            var code: Array!{IrInst}
            for i in start until end
            {
                me.receive(ref module.functions[i], i, ref code)
            }
        })
    }
}

private impl ParameterPropagator
{
    // Finds what each function passes to the parameters that can receive a constant.
    mtd readCalls(module: *const IrModule, names: *const ModuleNames)
    {
        let count = module.functions.count
        .ends.resize(count)
        .given.clear()
        .given.resize((count + GroupSize - 1) / GroupSize)
        forEachGroup(count, names.workers, func|me, module, names|(start, end: u64)
        {
            var definition: Array!{u32}
            let list = ref me.given[start / GroupSize]
            for i in start until end
            {
                me.readFunction(ref module.functions[i], i, names.lists[i].names, ref definition, list)
                me.ends[i] = cast(u32, list.count)
            }
        })
    }

    mtd readFunction(function: *const IrFunction, index: u64, names: [..] const ModuleName, definition: *Array!{u32}, list: *Array!{GivenArgument})
    {
        var isRead = false     // `definition` is that of this function
        for ref name in names where name.op == .Call
        {
            let first = .first[name.index]
            for place in first until .first[name.index + 1] where .known[place].state != .Different
            {
                if not isRead
                {
                    // Definition of each value, or `NoValue`.
                    reset(definition, function.values.count, NoValue)
                    for ref inst, at in function.code where writesValue(inst)
                    {
                        (deref definition)[inst.dst] = (deref definition)[inst.dst] == NoValue ? cast(u32, at) : Rewritten
                    }

                    isRead = true
                }

                let value = function.arguments[name.inst.b + place - first]
                let at    = (deref definition)[value]
                var given = GivenArgument{into: place}
                if value < function.paramCount
                {
                    // One that the function writes has several values.
                    given.from = at == NoValue ? .first[index] + value : NoValue
                    given.imm  = maskOf(function.values[value])
                }
                else if at < Rewritten
                {
                    let inst = ref function.code[at]
                    if inst.op == .Const or inst.op == .GlobalAddress
                    {
                        given.op  = inst.op
                        given.imm = inst.op == .Const ? inst.imm & maskOf(inst.type) : inst.imm
                    }
                }

                list.add(given)
            }
        }
    }

    mtd meet(given: *const GivenArgument)
    {
        let argument = ref .known[given.into]
        if argument.state == .Different
        {
            return
        }

        var next = KnownArgument{.Same, given.op, given.imm}
        if given.from != NoValue
        {
            // The callers of the caller come first.
            next     = .known[given.from]
            next.imm &= next.op == .Const ? given.imm : Swag.U64.Max
        }

        if next.state != .Same or
           next.op == .Nop or
           argument.state == .Same and
           (argument.op != next.op or argument.imm != next.imm)
        {
            argument.state = .Different
            return
        }

        deref argument = next
    }

    // A closure passed by address can hold the address of a function. Name it before the optimizer
    // schedules functions so it can finish that function before the one that calls it.
    mtd resolveTargets(module: *IrModule, addresses: *const ConstantAddresses)
    {
        for ref function, index in module.functions
        {
            var changed = false
            for i in function.paramCount
            {
                let argument = .known[.first[index] + i]
                if argument.state == .Same and argument.op == .GlobalAddress
                {
                    let links = addresses.within(argument.imm, 8)
                    if links.count == 1 and links[0].isFunction and links[0].offset == argument.imm and links[0].parts == 0xFF
                    {
                        changed = nameTarget(function, i, cast(u32, links[0].target)) or changed
                    }
                }
            }

            if changed
            {
                .changed.add(cast(u32, index))
            }
        }
    }

    func nameTarget(function: *IrFunction, parameter, target: u32)->bool
    {
        for ref inst in function.code where writesValue(inst) and inst.dst == parameter
        {
            return false
        }

        var changed = false
        for ref inst in function.code where inst.op == .Load and inst.type == .I64 and inst.a == parameter and inst.imm == 0
        {
            deref inst = IrInst{op: .FuncAddress, type: .I64, dst: inst.dst, a: target, b: NoValue, position: inst.position}
            changed = true
        }

        return changed
    }

    // Writes in the parameters of a function what its callers always give.
    mtd const receive(function: *IrFunction, index: u64, code: *Array!{IrInst})
    {
        code.clear()
        for i in function.paramCount
        {
            let argument = .known[.first[index] + i]
            if argument.state == .Same
            {
                code.add(IrInst{op: argument.op, type: function.values[i], dst: i, imm: argument.imm})
            }
        }

        let added = cast(u32, code.count)
        if added == 0
        {
            return
        }

        // The entry is the first block, whose code can be anywhere.
        let entry = function.blocks[0]
        code.insertAt(0, rangeOf(ref function.code, 0, entry.first))
        code.add(rangeOf(ref function.code, entry.first, function.code.count - entry.first))
        for ref block, i in function.blocks where i != 0 and block.first >= entry.first
        {
            block.first += added
        }

        function.blocks[0].count += added
        swap(ref function.code, code)
    }
}
