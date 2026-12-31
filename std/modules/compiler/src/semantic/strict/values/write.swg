#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

using Core

// Finds the stores that the caller of a function can see, for `never writes`.
//
// A function can write its variables, its result, its error, the values that it takes over, and what a value that it just made owns. Any address that does not
// surely start from one of these can be in the storage of the caller.
struct WriteReader
{
    private
    {
        #[Swag.View]
        code:       maybe *IrFunction
        #[Swag.View]
        program:    maybe *const Program
        #[Swag.View]
        signatures: maybe *const StrictSignatures
        addresses:  AddressReader
        error:      IrValue               // Parameter that shows where an error goes, or `NoValue`
        target:     u32                   // The function in the module
        captures:   IrValue               // Parameter that shows what a closure captured, or `NoValue`
        states:     Array!{WriteState}     // For each value
        pending:    Array!{u32}
        fresh:      HashTable!{u64, u8}     // What is known of the variables, by their root and their index
    }

    captured: Array!{u64}     // Places in what a closure captured of the addresses that it writes through
}

// Tells who sees what is at an address.
enum WriteState: u8
{
    Unknown
    Own          // Nobody but the function
    Captured     // Who called the closure, which gave it by reference
    Other
}

// Returns whether a function is what the end of a value runs. It can write this value, which nobody sees any more.
func endsReceiver(program: *const Program, target: u32)->bool
{
    if target >= program.owners.count
    {
        return false
    }

    let info = ref program.functions[program.owners[target]]
    return info.kind == .Hook and info.hook == .Drop or info.isMethod and info.symbol != 0 and program.simpleName(info.symbol) == "opDrop"
}

// Returns whether a function takes over the value that its argument `index` shows: the one that it ends, or one that a caller gives with
// `#move`. It can write this value, which its caller has no more.
func takesArgument(program: *const Program, target, index: u32)->bool
{
    if target >= program.owners.count
    {
        return false
    }

    if index == 0 and endsReceiver(program, target)
    {
        return true
    }

    let info = ref program.functions[program.owners[target]]
    for i in info.paramCount
    {
        let param = ref program.params[info.firstParam + i]
        if param.isMove and TypeTable.isAggregate(program.types.storageKind(param.type)) and argumentOf(program, info, i) == index
        {
            return true
        }
    }

    return false
}

// Returns the one of two states that more code sees.
func worst(first, second: WriteState)->WriteState => cast(u8, first) < cast(u8, second) ? second : first

impl WriteReader
{
    // Tells for each instruction of the function `target` that stores something who can see it. The others stay unknown.
    mtd read(program: *const Program, signatures: *const StrictSignatures, target: u32, code: *IrFunction, seen: *Array!{WriteState})
        where ends .captured
        where ends seen.buffer
        where .addresses.code keeps code
        where .signatures keeps signatures
        where ends .addresses.firsts
        where .program keeps program
        where .code keeps code
        where ends .addresses.nexts
    {
        let isClosure = target < program.owners.count and program.functions[program.owners[target]].isClosure and code.paramCount != 0
        .code       = code
        .program    = program
        .signatures = signatures
        .error      = program.marks[target].errorValue
        .captures   = isClosure and .error != code.paramCount - 1 ? code.paramCount - 1 : NoValue
        .target     = target
        .addresses.read(code)
        .captured.clear()
        .fresh.clear()
        seen.clear()
        seen.resize(code.code.count)
        .states.clear()
        .states.resize(code.values.count)
        for ref inst, i in code.code
        {
            switch inst.op
            {
            case .Store, .MemCopy, .MemZero, .Vector,
                 .AtomicStore, .AtomicAdd, .AtomicAnd, .AtomicOr, .AtomicXor, .AtomicExchange, .AtomicCompare:
                seen[i] = .stateOf(inst.a)

            case .Call:
                seen[i] = .stateOfTaken(inst, inst.a)

            default:
                break
            }
        }
    }

    // Returns who sees the values that a call of the function `target` takes over, or `Unknown` when nobody else does.
    mtd stateOfTaken(inst: *const IrInst, target: u32)->WriteState
        where ends .captured
        where ends .pending
    {
        var result: WriteState
        for i in cast(u32, inst.imm) where takesArgument(unwrap .program, target, i)
        {
            let state = .stateOf(.code!.arguments[inst.b + i])
            result = worst(result, state == .Own ? WriteState.Unknown : state)
        }

        return result
    }

    // Adds to `result` each address that a place of the variables can hold. Returns false when one is not known.
    mtd const valuesIn(place: AddressPlace, result: *Array!{IrValue})->bool
        where ends result => .addresses.valuesIn(place, result)

    // Returns who sees what is at the address that a value holds.
    mtd stateOf(value: IrValue)->WriteState
        where ends .captured
        where ends .pending
    {
        if value >= .states.count
        {
            return .Other
        }

        if .states[value] != .Unknown
        {
            return .states[value]
        }

        // Every value that leads to this one is own, or this one is not.
        var known  = HashSet!{u32}{}
        var result = WriteState.Own
        .pending.clear()
        .pending.add(value)
        while result != .Other and not .pending.isEmpty()
        {
            let at = .pending.popBack()
            if known.contains(at)
            {
                continue
            }

            known.add(at)
            result = worst(result, .states[at] == .Unknown ? .followDefinitions(at) : .states[at])
        }

        .states[value] = result
        return result
    }
}

private impl WriteReader
{
    // Adds the addresses that a value is made of to `pending`. Returns what the others are.
    mtd followDefinitions(value: IrValue)->WriteState
    {
        let code     = unwrap .code
        let isResult = value == 0 and code.hasNewResult or value == .error or takesArgument(unwrap .program, .target, value)
        if value < code.paramCount and not isResult or value >= code.paramCount and .addresses.firsts[value] == 0
        {
            return .Other
        }

        var result = WriteState.Own
        var next   = .addresses.firsts[value]
        while next != 0
        {
            let inst = ref code.code[next - 1]
            switch inst.op
            {
            case .SlotAddress:
                break

            // The address comes first, and the rest is a number.
            case .Copy, .Add, .Sub:
                .pending.add(inst.a)

            case .Select:
                .pending.add(inst.a)
                .pending.add(inst.b)

            // What a closure captured never changes, since a closure that writes there is refused.
            case .Load:
                let place = .addresses.placeOf(inst.a)
                if place.root != .Param or place.index != .captures
                {
                    return .Other
                }

                .captured.add(place.offset + #wrap inst.imm)
                result = .Captured

            case .Call:
                if not .showsFresh(inst)
                {
                    return .Other
                }

            default:
                return .Other
            }

            next = .addresses.nexts[next - 1]
        }

        return result
    }

    // Returns whether the result of a call shows only what values that the function just made own.
    mtd showsFresh(inst: *const IrInst)->bool
    {
        let program = unwrap .program
        if inst.a >= program.owners.count
        {
            return false
        }

        let callee = program.owners[inst.a]
        let info   = ref program.functions[callee]
        let result = ref program.types.records[program.types.plainOf(info.returnType)]
        if not TypeTable.isPointer(result.kind) or .signatures!.isView(program, result.element)
        {
            return false
        }

        var isSaid: bool
        for ref clause in .signatures!.of(callee).clauses where clause.kind == .Result
        {
            for ref place in program.placesOf(clause)
            {
                if clause.isNew or place.root != .Param or not .isOwnedField(callee, place)
                {
                    return false
                }

                let index = argumentOf(program, info, place.index)
                if index >= inst.imm or not .isFresh(.addresses.placeOf(.code!.arguments[inst.b + index]))
                {
                    return false
                }
            }

            isSaid = isSaid or clause.placeCount != 0
        }

        return isSaid
    }

    // Returns whether a place of a clause is a pointer that its struct owns, to something that shows nothing else.
    mtd const isOwnedField(function: u32, place: *const ClausePlace)->bool
    {
        let program = unwrap .program
        if place.fieldCount != 1
        {
            return false
        }

        // A receiver is behind a pointer.
        var holder = program.types.plainOf(program.params[program.functions[function].firstParam + place.index].type)
        if program.types.kindOf(holder) == .Pointer
        {
            holder = program.types.records[holder].element
        }

        let field = fieldNamed(program, holder, program.clauseFields[place.firstField])
        if not field or not hasOwner(program, field)
        {
            return false
        }

        let shown = ref program.types.records[program.types.plainOf(field.type)]
        return TypeTable.isPointer(shown.kind) and not .signatures!.isView(program, shown.element)
    }

    // Returns whether a variable only ever holds what calls made for it. What it owns is then new too.
    //
    // A callee that writes what it receives is already an error in a function that never writes.
    mtd isFresh(place: AddressPlace)->bool
    {
        let code = unwrap .code
        if place.root == .Unknown or place.offset != 0 or place.root == .Param and (place.index != 0 or not code.hasNewResult)
        {
            return false
        }

        let key   = cast(u64, place.root) << 32 | place.index
        let known = .fresh.tryFind(key)
        if known
        {
            return known.value != 0
        }

        // Two variables that are copied from each other hold nothing new.
        .fresh[key] = 0
        var isMade = false
        for ref inst in code.code
        {
            if not .addresses.isFollowed(inst, place)
            {
                return false
            }

            let target = inst.op == .Store or inst.op == .MemCopy or inst.op == .MemZero ? .addresses.placeOf(inst.a) : AddressPlace{}
            if target.sharesRoot(place)
            {
                if inst.op == .Store or inst.op == .MemCopy and (target.offset != 0 or not .isFresh(.addresses.placeOf(inst.b)))
                {
                    return false
                }

                isMade = isMade or inst.op == .MemCopy
            }

            if inst.op != .Call and inst.op != .CallIndirect
            {
                continue
            }

            for i in cast(u32, inst.imm)
            {
                let given = .addresses.placeOf(code.arguments[inst.b + i])
                if not given.sharesRoot(place)
                {
                    continue
                }

                if inst.op == .CallIndirect
                {
                    return false
                }

                if i == 0 and .program!.module.functions[inst.a].hasNewResult
                {
                    if given.offset != 0 or not .showsNothing(inst.a)
                    {
                        return false
                    }

                    isMade = true
                }
            }
        }

        .fresh[key] = cast(u8, isMade)
        return isMade
    }

    // Returns whether a function says that its result shows nothing that exists already.
    mtd const showsNothing(target: u32)->bool
    {
        let program = unwrap .program
        if target >= program.owners.count
        {
            return false
        }

        var isNothing: bool
        for ref clause in .signatures!.of(program.owners[target]).clauses where clause.kind == .Result
        {
            for ref place in program.placesOf(clause) where place.root != .Nothing
            {
                return false
            }

            isNothing = isNothing or clause.placeCount != 0
        }

        return isNothing
    }
}
