#global internal

using Core

// Holds the bytes of the data that belong to one variable of the module.
struct VariableRange
{
    first, last: u64
}

// Holds a place of a variable that a function writes by its name.
private struct NamedStore
{
    function: u32
    offset:   u64
}

// Tells which functions can write a variable of the module whose address nothing keeps.
//
// Such a variable is only written by the functions that name it. A function whose other effects are unknown leaves it as
// it is when none of the calls that it leads to reaches one of them.
struct VariableUses
{
    variables: Array!{VariableRange}
    watchers:  Array!{bool}     // Functions that check the program, and keep nothing of what they receive

    private
    {
        stores:   Array!{NamedStore}
        kept:     Array!{u64}     // Addresses in the data that something does more with than to read or write there
        links:    Array!{CallLink}
        isOpen:   Array!{bool}             // Functions that call something that their code does not name
        isLent:   Array!{bool}             // Functions whose address something has
        offsets:  Array!{u64}              // Places already asked for
        reached:  Array!{Array!{bool}}     // For each one, the functions that can write there, or none when any can
        isFilled: bool
        asking:   Swag.Mutex     // Several threads can ask
    }
}

// Tells that a function calls another one.
private struct CallLink
{
    caller, callee: u32
}

impl VariableUses
{
    // Returns whether a call to `function` leaves the 8 bytes of the data at `offset` as they are. `NoValue` is for a
    // function that is not known.
    mtd isLeftBy(module: *IrModule, function: u32, offset: u64)->bool
    {
        .asking.lock()
        defer .asking.unlock()
        if not .isFilled
        {
            .fill(module)
            .isFilled = true
        }

        for known, i in .offsets where known == offset
        {
            return .leaves(ref .reached[i], function)
        }

        .offsets.add(offset)
        .reached.add(.writersOf(module, offset))
        return .leaves(.reached.backPtr(), function)
    }

    private mtd const leaves(reached: *const Array!{bool}, function: u32)->bool
    {
        if reached.isEmpty()
        {
            return false
        }

        if function < reached.count
        {
            return not reached[function]
        }

        for isWriter, i in deref reached where isWriter and .isLent[i]
        {
            return false
        }

        return true
    }

    // Finds the stores, the calls, and the addresses that something keeps.
    private mtd fill(module: *IrModule)
    {
        let count = module.functions.count
        .isOpen.resize(count)
        .isLent.resize(count)
        for ref item in module.relocations
        {
            if item.isFunction
            {
                .isLent[item.target] = true
            }
            else
            {
                .kept.add(item.target)
            }
        }

        var named: Array!{u64}     // Place of the data plus one that each value is
        for i in count
        {
            let function = ref module.functions[i]
            reset(ref named, function.values.count, 0_u64)
            for ref inst in function.code where inst.op == .GlobalAddress
            {
                if named[inst.dst] != 0
                {
                    .kept.add(named[inst.dst] - 1)
                    .kept.add(inst.imm)
                }

                named[inst.dst] = inst.imm + 1
            }

            for ref inst in function.code
            {
                switch inst.op
                {
                case .Load:
                    continue

                case .Store:
                    if named[inst.b] != 0
                    {
                        .kept.add(named[inst.b] - 1)
                    }

                    if named[inst.a] != 0
                    {
                        .stores.add(NamedStore{cast(u32, i), named[inst.a] - 1 + #wrap inst.imm})
                    }

                    continue

                case .Call:
                    if .watchers[inst.a]
                    {
                        continue
                    }

                    .links.add(CallLink{cast(u32, i), inst.a})

                case .FuncAddress:
                    .isLent[inst.a] = true

                case .CallIndirect, .CallHost:
                    .isOpen[i] = true

                default:
                    break
                }

                visitReads(function, inst)
                {
                    if named[deref operand] != 0
                    {
                        .kept.add(named[deref operand] - 1)
                    }
                }
            }
        }
    }

    // Returns the functions that can write 8 bytes of the data, or nothing when any function can.
    private mtd const writersOf(module: *IrModule, offset: u64)->Array!{bool}
    {
        var result: Array!{bool}
        var range:  VariableRange
        for ref item in .variables where item.first <= offset and offset < item.last
        {
            range = item
        }

        if range.last == 0
        {
            return result
        }

        for address in .kept where address >= range.first and address < range.last
        {
            return result
        }

        result.resize(module.functions.count)
        for ref item in .stores where item.offset + #wrap 8 > offset and item.offset < offset + 8
        {
            result[item.function] = true
        }

        var isChanged = true
        while isChanged
        {
            isChanged = false
            for ref link in .links where result[link.callee] and not result[link.caller]
            {
                result[link.caller] = true
                isChanged = true
            }

            var isLent = false
            for isWriter, i in result
            {
                isLent = isLent or isWriter and .isLent[i]
            }

            for i in result.count where isLent and .isOpen[i] and not result[i]
            {
                result[i] = true
                isChanged = true
            }
        }

        return result
    }
}
