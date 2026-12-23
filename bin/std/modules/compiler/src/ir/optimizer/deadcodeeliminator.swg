#global internal

using Core

// Removes the computations whose result is never used, even when they use each other.
//
// Everything that acts on the outside is kept, then what it reads, and so on. Loads can go; a
// division stays unless its divisor is known not to trap.
struct DeadCodeEliminator
{
    private
    {
        firstDefinition: Array!{u32}     // Definitions of each value, as linked lists
        nextDefinition:  Array!{u32}
        isLive:          Array!{bool}
        isRead:          Array!{bool}     // A live instruction reads the value
        work:            Array!{u32}
        newValue:        Array!{u32}
        newSlot:         Array!{u32}
        values:          Array!{IrType}
        slots:           Array!{IrSlot}
        arguments:       Array!{IrValue}
    }
}

impl DeadCodeEliminator
{
    // Removes the useless instructions of `function`. The blocks and their number do not change.
    mtd run(function: *IrFunction)
    {
        .findDefinitions(function)
        .markLive(function)
        .removeDead(function)
    }

    // Removes the values, the stack variables and the call arguments that no instruction mentions.
    mtd compact(function: *IrFunction)
    {
        reset(ref .newValue, function.values.count, NoValue)
        reset(ref .newSlot, function.slots.count, NoValue)
        .values.clear()
        .slots.clear()
        .arguments.clear()
        for i in function.paramCount
        {
            discard .valueOf(function, cast(u32, i))
        }

        for ref inst in function.code
        {
            visitReads(function, inst)
            {
                deref operand = .valueOf(function, deref operand)
            }

            if writesValue(inst)
            {
                inst.dst = .valueOf(function, inst.dst)
            }

            if traitsOf(inst.op) & .ReadsList
            {
                let first = cast(u32, .arguments.count)
                .arguments.add(rangeOf(ref function.arguments, inst.b, inst.imm))
                inst.b = first
            }
            else if inst.op == .SlotAddress
            {
                if .newSlot[inst.a] == NoValue
                {
                    .newSlot[inst.a] = cast(u32, .slots.count)
                    .slots.add(function.slots[inst.a])
                }

                inst.a = .newSlot[inst.a]
            }
        }

        swap(ref function.values, ref .values)
        swap(ref function.slots, ref .slots)
        swap(ref function.arguments, ref .arguments)
    }
}

private impl DeadCodeEliminator
{
    mtd valueOf(function: *IrFunction, value: u32)->u32
    {
        if .newValue[value] == NoValue
        {
            .newValue[value] = cast(u32, .values.count)
            .values.add(function.values[value])
        }

        return .newValue[value]
    }

    mtd findDefinitions(function: *IrFunction)
    {
        // Every entry of the last two arrays is written before it is read.
        let count = cast(u32, function.code.count)
        reset(ref .firstDefinition, function.values.count, NoValue)
        reset(ref .isRead, function.values.count, false)
        .nextDefinition.clear()
        .isLive.clear()
        discard .nextDefinition.emplaceAddress(count)
        discard .isLive.emplaceAddress(count)
        for ref inst, i in function.code
        {
            if writesValue(inst)
            {
                .nextDefinition[i]         = .firstDefinition[inst.dst]
                .firstDefinition[inst.dst] = cast(u32, i)
            }
        }
    }

    // Going backward meets most reads before what they need.
    mtd markLive(function: *IrFunction)
    {
        .work.clear()
        var at = cast(u32, function.code.count)
        while at != 0
        {
            at -= 1
            let inst   = ref function.code[at]
            let traits = traitsOf(inst.op)
            let isLive = traits & .Effect or
                         traits & .Writes and
                         inst.dst != NoValue and
                         .isRead[inst.dst] or
                         traits & .Divides and
                         .canTrap(function, inst)
            .isLive[at] = isLive
            if isLive
            {
                .markReads(function, inst, at)
                while .work.count != 0
                {
                    let later = .work.popBack()
                    .markReads(function, ref function.code[later], at)
                }
            }
        }
    }

    // Marks what `inst` reads. The definitions from `at` on were already met, and become live here.
    #[Swag.Inline]
    mtd markReads(function: *IrFunction, inst: *IrInst, at: u32)
    {
        visitReads(function, inst)
        {
            let value = deref operand
            if not .isRead[value]
            {
                .isRead[value] = true
                var definition = .firstDefinition[value]
                while definition != NoValue and definition >= at
                {
                    if not .isLive[definition]
                    {
                        .isLive[definition] = true
                        .work.add(definition)
                    }

                    definition = .nextDefinition[definition]
                }
            }
        }
    }

    mtd canTrap(function: *IrFunction, inst: *const IrInst)->bool
    {
        let definition = .firstDefinition[inst.b]
        return definition == NoValue or
               .nextDefinition[definition] != NoValue or
               inst.b < function.paramCount or
               trapsWithDivisor(inst, ref function.code[definition])
    }

    mtd removeDead(function: *IrFunction)
    {
        var count = 0_u32
        for ref block in function.blocks
        {
            let first = count
            for at in block.first until block.first + block.count
            {
                let inst = ref function.code[at]
                if .isLive[at] and not (inst.op == .Copy and inst.dst == inst.a)
                {
                    if at != count
                    {
                        function.code[count] = deref inst
                    }

                    count += 1
                }
            }

            deref block = IrBlock{first, count - first}
        }

        function.code.resize(count)
    }
}

// Tells whether the division `inst` can trap when `divisor` is the only definition of its divisor.
func trapsWithDivisor(inst, divisor: *const IrInst)->bool
{
    return divisor.op != .Const or (divisor.imm & maskOf(inst.type)) == 0
}
