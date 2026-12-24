#global internal
#global namespace Semantic

using Core

// Finds the stores that the caller of a function can see, for `never writes`.
//
// A function can write its variables, its result and its error. Any address that does not surely start from one of these can
// be in the storage of the caller.
struct WriteReader
{
    private
    {
        code:    maybe *const IrFunction
        error:   IrValue            // Parameter that shows where an error goes, or `NoValue`
        firsts:  Array!{u32}        // For each value, the first instruction that gives it plus one, or zero
        nexts:   Array!{u32}        // For each instruction, the next one that gives the same value plus one, or zero
        states:  Array!{OwnState}     // For each value
        pending: Array!{u32}
    }
}

// Tells where the address that a value holds can start.
private enum OwnState: u8
{
    Unknown
    Own        // In what the function can write
    Other
}

impl WriteReader
{
    // Sets one entry of `seen` for each instruction of a function that stores what its caller can see.
    mtd read(code: *const IrFunction, marks: *const KeptMarks, seen: *Array!{bool})
    {
        .code  = code
        .error = marks.errorValue
        seen.clear()
        seen.resize(code.code.count)
        .firsts.clear()
        .states.clear()
        .nexts.clear()
        .firsts.resize(code.values.count)
        .states.resize(code.values.count)
        .nexts.resize(code.code.count)
        for ref inst, i in code.code where writesValue(inst)
        {
            .nexts[i]         = .firsts[inst.dst]
            .firsts[inst.dst] = cast(u32, i) + 1
        }

        for ref inst, i in code.code
        {
            switch inst.op
            {
            case .Store, .MemCopy, .MemZero, .Vector,
                 .AtomicStore, .AtomicAdd, .AtomicAnd, .AtomicOr, .AtomicXor, .AtomicExchange, .AtomicCompare:
                seen[i] = not .isOwn(inst.a)

            default:
                break
            }
        }
    }

    // Returns whether each address that a value can hold starts from what the function can write.
    private mtd isOwn(value: IrValue)->bool
    {
        if value >= .states.count
        {
            return false
        }

        if .states[value] != .Unknown
        {
            return .states[value] == .Own
        }

        // Every value that leads to this one is own, or this one is not.
        var known = HashSet!{u32}{}
        var isOwn = true
        .pending.clear()
        .pending.add(value)
        while isOwn and not .pending.isEmpty()
        {
            let at = .pending.popBack()
            if .states[at] == .Own or known.contains(at)
            {
                continue
            }

            known.add(at)
            isOwn = .states[at] != .Other and .followDefinitions(at)
        }

        .states[value] = isOwn ? .Own : .Other
        return isOwn
    }

    // Adds the addresses that a value is made of to `pending`. Returns false when one is not known.
    private mtd followDefinitions(value: IrValue)->bool
    {
        let code     = unwrap .code
        let isResult = value == 0 and code.hasNewResult or value == .error
        if value < code.paramCount and not isResult or value >= code.paramCount and .firsts[value] == 0
        {
            return false
        }

        var next = .firsts[value]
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

            default:
                return false
            }

            next = .nexts[next - 1]
        }

        return true
    }
}
