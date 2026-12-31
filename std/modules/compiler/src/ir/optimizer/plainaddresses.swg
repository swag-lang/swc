#global #[Swag.StrictSafety]
#global internal

using Core

// Reads the memory at an address as it is, without a test for null.
//
// ```text
// base = cells ? cells : 4          (what an empty array gives, since a pointer is never null)
// x    = [base + index * 4]    =>   x = [cells + index * 4]
// ```
//
// An array without storage gives the alignment of its elements as its address. Once its functions are in their caller, most of
// these addresses only serve accesses, which cannot happen when there is no storage: both numbers are then wrong, and the
// choice tells nothing. It stays when anything else reads the address, such as a comparison or a call.
struct PlainAddresses
{
    private
    {
        isRead: Array!{bool}     // Something else than an access can read the value, as is or in a sum
    }
}

private const MaxPlace = 4096_u64     // The first bytes of the memory, that no program has

impl PlainAddresses
{
    // Changes `function`, and tells whether it did. `graph` must be built.
    mtd run(function: *IrFunction, graph: *FlowGraph)->bool
        where ends .isRead
    {
        if not hasChoice(function)
        {
            return false
        }

        let definitions = graph.describeValues(function)
        if not hasSource(function, definitions)
        {
            return false
        }

        .findReads(function, definitions)
        var hasChanged = false
        for ref inst in function.code where inst.op == .Select and inst.type == .I64 and not .isRead[inst.dst]
        {
            let source = sourceOf(function, definitions, inst)
            if source != NoValue
            {
                deref inst = IrInst{op: .Copy, type: .I64, dst: inst.dst, a: source, position: inst.position}
                hasChanged = true
            }
        }

        return hasChanged
    }
}

private func hasChoice(function: *const IrFunction)->bool
{
    for ref inst in function.code where inst.op == .Select and inst.type == .I64
    {
        return true
    }

    return false
}

// Tells whether a selection only gives a pointer when it is not null.
private func hasSource(function: *IrFunction, definitions: *const Definitions)->bool
{
    for ref inst in function.code where inst.op == .Select and inst.type == .I64
    {
        if sourceOf(function, definitions, inst) != NoValue
        {
            return true
        }
    }

    return false
}

// Returns the pointer that `inst`, a selection, gives when it is not null, or `NoValue` when it does something else.
private func sourceOf(function: *IrFunction, definitions: *const Definitions, inst: *const IrInst)->u32
{
    let test = definitions.instructionOf(function, cast(u32, inst.imm))
    if test == null or
       test.op != .Ne and
       test.op != .Eq or
       test.type != .I64 or
       definitions.numberOf(function, test.b, 1) != 0
    {
        return NoValue
    }

    let isFirst = test.op == .Ne
    let source  = isFirst ? inst.a : inst.b
    let other   = isFirst ? inst.b : inst.a
    let isPlain = source == test.a and
                  not definitions.isVariable[source] and
                  definitions.numberOf(function, other, MaxPlace) < MaxPlace
    return isPlain ? source : NoValue
}

private impl PlainAddresses
{
    // Finds the values that are not only addresses of accesses, or parts of them.
    mtd findReads(function: *IrFunction, definitions: *const Definitions)
        where ends .isRead
    {
        // A sum comes after its operands, unless a loop gives it back.
        reset(ref .isRead, function.values.count, false)
        var hasChanged = true
        while hasChanged
        {
            hasChanged = false
            for k in function.code.count
            {
                let inst  = ref function.code[function.code.count - 1 - k]
                let isSum = inst.op == .Add and
                            inst.type == .I64 and
                            not definitions.isVariable[inst.dst] and
                            not .isRead[inst.dst]
                if isSum
                {
                    continue
                }

                let isAccess = inst.op == .Load or inst.op == .Store
                visitReads(function, inst)
                {
                    if not .isRead[deref operand] and not (isAccess and operand == ref inst.a)
                    {
                        .isRead[deref operand] = true
                        hasChanged = true
                    }
                }
            }
        }
    }
}
