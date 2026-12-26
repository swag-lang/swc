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
//
// Nearly always, something keeps the address, and the functions that name a variable are few: the others are only read for
// a variable without any such use.
struct VariableUses
{
    watchers: Array!{bool}     // Functions that check the program, and keep nothing of what they receive
    namers:   Array!{u32}      // Functions whose code names a variable

    private
    {
        variables: Array!{VariableRange}     // In the order of their places
        isKept:    Array!{bool}     // For each one, whether something does more with its address than to read or write there
        stores:    Array!{NamedStore}
        links:     Array!{CallLink}
        isOpen:    Array!{bool}             // Functions that call something that their code does not name
        isLent:    Array!{bool}             // Functions whose address something has
        offsets:   Array!{u64}              // Places already asked for in the variables that nothing keeps
        reached:   Array!{Array!{bool}}     // For each one, the functions that can write there
        hasNames:  bool
        hasCalls:  bool
        asking:    Swag.Mutex     // Several threads can ask
    }
}

// Tells that a function calls another one.
private struct CallLink
{
    caller, callee: u32
}

impl VariableUses
{
    // Gives the variables of the module.
    mtd start(variables: #move Array!{VariableRange})
    {
        .variables = #move variables
        .variables.sort(func(a, b) => a.first <=> b.first)
    }

    // Returns whether a call to `function` leaves the 8 bytes of the data at `offset` as they are. `NoValue` is for a
    // function that is not known.
    mtd isLeftBy(module: *IrModule, function: u32, offset: u64)->bool
    {
        .asking.lock()
        defer .asking.unlock()
        if not .hasNames
        {
            .readNames(module)
            .hasNames = true
        }

        let index = .find(offset)
        if index == NoValue or .isKept[index]
        {
            return false
        }

        for known, i in .offsets where known == offset
        {
            return .leaves(ref .reached[i], function)
        }

        if not .hasCalls
        {
            .readCalls(module)
            .hasCalls = true
        }

        .offsets.add(offset)
        .reached.add(.writersOf(module, offset))
        return .leaves(.reached.backPtr(), function)
    }

    private mtd const leaves(reached: *const Array!{bool}, function: u32)->bool
    {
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

    // Returns the variable that a place belongs to, or `NoValue`.
    private mtd const find(offset: u64)->u32
    {
        var first = 0_u32
        var end   = cast(u32, .variables.count)
        while first < end
        {
            let middle = (first + end) / 2
            if .variables[middle].first <= offset
            {
                first = middle + 1
            }
            else
            {
                end = middle
            }
        }

        return first != 0 and offset < .variables[first - 1].last ? first - 1 : NoValue
    }

    private mtd keep(address: u64)
    {
        let index = .find(address)
        if index != NoValue
        {
            .isKept[index] = true
        }
    }

    // Finds the stores in the variables, and the addresses that something keeps.
    private mtd readNames(module: *IrModule)
    {
        .isKept.resize(.variables.count)
        for ref item in module.relocations where not item.isFunction
        {
            .keep(item.target)
        }

        var named: Array!{u64}     // Place of the data plus one that each value is
        for i in .namers
        {
            let function = ref module.functions[i]
            reset(ref named, function.values.count, 0_u64)
            for ref inst in function.code where inst.op == .GlobalAddress
            {
                if named[inst.dst] != 0
                {
                    .keep(named[inst.dst] - 1)
                    .keep(inst.imm)
                }

                named[inst.dst] = inst.imm + 1
            }

            for ref inst in function.code where inst.op != .Load
            {
                if inst.op == .Store
                {
                    if named[inst.b] != 0
                    {
                        .keep(named[inst.b] - 1)
                    }

                    if named[inst.a] != 0
                    {
                        .stores.add(NamedStore{i, named[inst.a] - 1 + #wrap inst.imm})
                    }

                    continue
                }

                if inst.op == .Call and .watchers[inst.a]
                {
                    continue
                }

                visitReads(function, inst)
                {
                    if named[deref operand] != 0
                    {
                        .keep(named[deref operand] - 1)
                    }
                }
            }
        }
    }

    // Finds the calls of all the functions.
    private mtd readCalls(module: *const IrModule)
    {
        let count = module.functions.count
        .isOpen.resize(count)
        .isLent.resize(count)
        for ref item in module.relocations where item.isFunction
        {
            .isLent[item.target] = true
        }

        for ref function, i in module.functions
        {
            for ref inst in function.code
            {
                switch inst.op
                {
                case .Call where not .watchers[inst.a]: .links.add(CallLink{cast(u32, i), inst.a})
                case .FuncAddress: .isLent[inst.a] = true
                case .CallIndirect, .CallHost: .isOpen[i] = true
                default: break
                }
            }
        }
    }

    // Returns the functions that can write 8 bytes of a variable that nothing keeps.
    private mtd const writersOf(module: *const IrModule, offset: u64)->Array!{bool}
    {
        var result: Array!{bool}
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
