#global internal

using Core

// Gives a function the constants that all its calls pass, such as the length of the only array it reads.
//
// Every call must be known, so only the functions with [[Compiler.IrFunction.isLocal]] qualify, unless
// their order is not. The callers come first: what one of them always receives is a constant for the functions it calls too.
struct ParameterPropagator
{
    private
    {
        first:      Array!{u32}              // First of the parameters of each function in `known`
        known:      Array!{KnownArgument}
        definition: Array!{u32}              // Definition of each value of the caller, or `NoValue`
        code:       Array!{IrInst}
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

private const Rewritten = NoValue - 1     // Definition of a value that has several ones

impl ParameterPropagator
{
    mtd run(module: *IrModule, calls: *const CallOrder)
    {
        .first.clear()
        .known.clear()
        for ref function, i in module.functions
        {
            let isKnown = function.isLocal and not calls.isLate[i] and not calls.isRecursive[i]
            .first.add(cast(u32, .known.count))
            for function.paramCount
            {
                .known.add({state: isKnown ? ArgumentState.Unseen : .Different})
            }
        }

        for i in calls.order.count
        {
            let index    = calls.order[calls.order.count - 1 - i]
            let function = ref module.functions[index]
            .receive(function, index)
            .giveArguments(function, index)
        }
    }
}

private impl ParameterPropagator
{
    // Writes in the parameters of a function what its callers always give.
    mtd receive(function: *IrFunction, index: u32)
    {
        .code.clear()
        for i in function.paramCount
        {
            let argument = .known[.first[index] + i]
            if argument.state == .Same
            {
                .code.add(IrInst{op: argument.op, type: function.values[i], dst: i, imm: argument.imm})
            }
        }

        let added = cast(u32, .code.count)
        if added == 0
        {
            return
        }

        // The entry is the first block, whose code can be anywhere.
        let entry = function.blocks[0]
        .code.insertAt(0, rangeOf(ref function.code, 0, entry.first))
        .code.add(rangeOf(ref function.code, entry.first, function.code.count - entry.first))
        for ref block, i in function.blocks where i != 0 and block.first >= entry.first
        {
            block.first += added
        }

        function.blocks[0].count += added
        swap(ref function.code, ref .code)
    }

    mtd giveArguments(function: *IrFunction, index: u32)
    {
        // A parameter that received a constant is defined by it, unless something else writes it.
        reset(ref .definition, function.values.count, NoValue)
        for i in function.paramCount where .known[.first[index] + i].state != .Same
        {
            .definition[i] = Rewritten
        }

        for ref inst, i in function.code where writesValue(inst)
        {
            .definition[inst.dst] = .definition[inst.dst] == NoValue ? cast(u32, i) : Rewritten
        }

        for ref inst in function.code where inst.op == .Call
        {
            for value, i in rangeOf(ref function.arguments, inst.b, inst.imm)
            {
                .meet(function, ref .known[.first[inst.a] + i], value)
            }
        }
    }

    mtd meet(function: *IrFunction, argument: *KnownArgument, value: u32)
    {
        let definition = .definition[value]
        if definition >= Rewritten or argument.state == .Different
        {
            argument.state = .Different
            return
        }

        let inst = ref function.code[definition]
        let bits = inst.op == .Const ? inst.imm & maskOf(inst.type) : inst.imm
        if inst.op != .Const and inst.op != .GlobalAddress or
           argument.state == .Same and (argument.op != inst.op or argument.imm != bits)
        {
            argument.state = .Different
            return
        }

        deref argument = {.Same, inst.op, bits}
    }
}
