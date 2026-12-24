#global internal

using Core

// Removes the computations whose result is never used, even when they use each other.
//
// Everything that acts on the outside is kept, then what it reads, and so on. Loads can go, and so can the search
// for the context of the thread; a division stays unless its divisor is known not to trap.
struct DeadCodeEliminator
{
    private
    {
        useless:        Array!{u32}     // Definitions of each value that nothing needs so far, as linked lists, or `Needed`
        nextUseless:    Array!{u32}
        isLive:         Array!{bool}
        definitions:    Array!{u32}     // Number of definitions of each value, for the divisions
        lastDefinition: Array!{u32}
        work:           Array!{u32}
        newValue:       Array!{u32}
        newSlot:        Array!{u32}
        values:         Array!{IrType}
        slots:          Array!{IrSlot}
        arguments:      Array!{IrValue}
    }
}

private const Needed = Swag.U32.Max - 1

impl DeadCodeEliminator
{
    // Removes the useless instructions of `function`, a function of `module`. The blocks and their number do not
    // change.
    mtd run(module: *const IrModule, function: *IrFunction)
        where ends function.code
    {
        if .markLive(module, function)
        {
            .removeDead(function)
        }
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

        // A variable whose place nothing writes was never there.
        var count = 0_u64
        for i in function.shown.count
        {
            let slot = .newSlot[function.shown[i].slot]
            if slot != NoValue
            {
                function.shown[count]      = function.shown[i]
                function.shown[count].slot = slot
                count += 1
            }
        }

        function.shown.resize(count)
        swap(ref function.values, ref .values)
        swap(ref function.slots, ref .slots)
        swap(ref function.arguments, ref .arguments)
    }
}

private impl DeadCodeEliminator
{
    #[Swag.Inline]
    mtd valueOf(function: *IrFunction, value: u32)->u32
    {
        let known = .newValue[value]
        return known != NoValue ? known : .addValue(function, value)
    }

    mtd addValue(function: *IrFunction, value: u32)->u32
    {
        let result = cast(u32, .values.count)
        .newValue[value] = result
        deref append(ref .values) = function.values[value]
        return result
    }

    // Finds what is live, and tells whether there is something to remove.
    //
    // Going backward meets most reads before what they need. The definitions that come later, in a
    // loop, are found from the lists of the useless ones.
    mtd markLive(module: *const IrModule, function: *IrFunction)->bool
    {
        reset(ref .useless, function.values.count, NoValue)
        let useless     = .useless.storage()
        let nextUseless = emplace(ref .nextUseless, function.code.count)
        let isLive      = emplace(ref .isLive, function.code.count)
        let code        = function.code.storage()
        var hasDivisors = false
        var hasSelfCopy = false
        var kept        = 0_u64
        .work.clear()
        var at = cast(u32, function.code.count)
        while at != 0
        {
            at -= 1
            var inst   = code + at
            let traits = traitsOf(inst.op)
            if not (traits & .Effect) or inst.op == .Call and module.functions[inst.a].findsContext
            {
                let writes = traits & .Writes and inst.dst != NoValue
                var needed = writes and useless[inst.dst] == Needed
                if not needed and traits & .Divides
                {
                    if not hasDivisors
                    {
                        .findDivisors(function)
                        hasDivisors = true
                    }

                    needed = .canTrap(function, inst)
                }

                if not needed
                {
                    isLive[at] = false
                    if writes
                    {
                        nextUseless[at]   = useless[inst.dst]
                        useless[inst.dst] = at
                    }

                    continue
                }
            }

            isLive[at] = true
            for
            {
                kept += 1
                if inst.op == .Copy and inst.dst == inst.a
                {
                    hasSelfCopy = true
                }

                visitReads(function, inst)
                {
                    var definition = useless[deref operand]
                    if definition != Needed
                    {
                        useless[deref operand] = Needed
                        while definition != NoValue
                        {
                            isLive[definition] = true
                            .work.add(definition)
                            definition = nextUseless[definition]
                        }
                    }
                }

                if .work.count == 0
                {
                    break
                }

                inst = code + .work.popBack()
            }
        }

        return kept != function.code.count or hasSelfCopy or not isPacked(function)
    }

    // Tells whether each block starts where the previous one ends, and no code is left after them.
    func isPacked(function: *IrFunction)->bool
    {
        var next = 0_u32
        for block in function.blocks
        {
            if block.first != next
            {
                return false
            }

            next += block.count
        }

        return next == function.code.count
    }

    mtd findDivisors(function: *IrFunction)
    {
        reset(ref .definitions, function.values.count, 0)
        discard emplace(ref .lastDefinition, function.values.count)
        for ref inst, i in function.code where writesValue(inst)
        {
            .definitions[inst.dst]    += 1
            .lastDefinition[inst.dst] = cast(u32, i)
        }
    }

    mtd canTrap(function: *IrFunction, inst: *const IrInst)->bool
    {
        return .definitions[inst.b] != 1 or
               inst.b < function.paramCount or
               trapsWithDivisor(inst, ref function.code[.lastDefinition[inst.b]])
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
