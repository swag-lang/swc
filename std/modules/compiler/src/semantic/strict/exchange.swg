#global internal
#global namespace Semantic

using Core

// Finds the functions that only exchange what their two parameters point to, as a swap does. When the checker of the memory cannot tell
// the two places of a call from each other, such a call changes nothing that it knows: nothing ends, and each value stays in the same
// place for it. Elsewhere the call is read as any other one.
//
// The code is followed on every way through it. Only copies of bytes between the two objects and variables of the function are accepted,
// each byte at the offset that it had, and at each return the two objects have the bytes of the two objects that they had. A value
// cannot be lost, made twice, kept elsewhere or released, since nothing else can be done: no other call than the guards of the runtime
// and the functions that exchange the same two places, no loop.

// Largest object that is followed, and largest number of ways through a function.
private const MaxExchanged = 4096_u64
private const MaxWays      = 16_u32

// Bytes of the objects that a variable or a value has: for each one, the number of its parameter plus one, or zero.
private struct ExchangeBytes
{
    bytes: Array!{u8}
}

private struct ExchangeValue
{
    place:  u32 = NoValue     // Object or variable that it is the address of
    offset: u64              // Where in it
    held:   Array!{u8}       // Bytes that it was read from
    start:  u64              // Offset of these
    left:   IrValue          // Addresses that it compares, when it is a comparison
    right:  IrValue
    test:   IrOp             // `Eq` or `Ne` then, else `Nop`
}

private struct ExchangeState
{
    places: Array!{ExchangeBytes}     // The two objects, then the variables
    values: Array!{ExchangeValue}
    isOne:  bool                      // The two parameters point to one object
}

private struct ExchangeWalk
{
    program:    *const Program
    signatures: *StrictSignatures
    code:       *const IrFunction
    function:   u32
    size:       u64
    ways:       u32
}

// Returns whether a function only exchanges what its two parameters point to. `states` has a zero for each function that was not asked
// yet, else one more than the answer, and one for a function that is being asked.
func exchanges(program: *const Program, signatures: *StrictSignatures, function: u32, states: *Array!{u8})->bool
{
    if states[function] != 0
    {
        return states[function] == 2
    }

    states[function] = 1
    let info = ref program.functions[function]
    if info.bodyState != .Done or
       info.isClosure or
       info.isFallible or
       info.paramCount != 2 or
       info.returnType != Native.Void or
       info.shared != 0 or
       info.target >= program.module.functions.count or
       program.rareOf(ref info.attributes).foreign != 0
    {
        return false
    }

    let types  = ref program.types
    let first  = types.plainOf(program.params[info.firstParam].type)
    let second = types.plainOf(program.params[info.firstParam + 1].type)
    if first != second or types.storageKind(first) != .Pointer
    {
        return false
    }

    let element = types.get(first).element
    let size    = types.sizeOf(element)
    if size == 0 or size > MaxExchanged or hasCases(program, element, 0)
    {
        return false
    }

    let code = ref program.module.functions[info.target]
    if code.paramCount != 2 or code.blocks.isEmpty()
    {
        return false
    }

    var walk = ExchangeWalk{program: program, signatures: signatures, code: code, function: function, size: size}
    var state: ExchangeState
    state.values.resize(code.values.count)
    state.places.resize(code.slots.count + 2)
    for i in 2_u64
    {
        let bytes = ref state.places[i].bytes
        bytes.resize(size)
        for k in size
        {
            bytes[k] = cast(u8, i + 1)
        }

        state.values[i].place = cast(u32, i)
    }

    for slot, i in code.slots
    {
        if slot.size > MaxExchanged
        {
            return false
        }

        state.places[i + 2].bytes.resize(slot.size)
    }

    if not walk.follow(state, 0, states)
    {
        return false
    }

    states[function] = 2
    return true
}

// Where an address or a number of a function that moves a value into place comes from.
private enum SelfOrigin: u8
{
    None      // Not written yet
    Itself    // An address in the object
    Read      // Read in the object
    Local     // A variable of the function
    Number    // A constant
    Other
}

// Returns whether a function of one object only writes in it, and only addresses of its own parts, what it read in it or constants. Such a
// hook leaves the value that moved as it was, except where it shows itself. `returns` tells whether what it returns is in the object.
private func adjustsItself(program: *const Program, signatures: *const StrictSignatures, function: u32, depth: u32, returns: *bool)->bool
{
    let info = ref program.functions[function]
    if depth > 16 or
       info.bodyState != .Done or
       info.shared != 0 or
       info.target >= program.module.functions.count or
       program.rareOf(ref info.attributes).foreign != 0
    {
        return false
    }

    let code = ref program.module.functions[info.target]
    // A generated hook has no declared parameter: its code tells.
    if code.paramCount != 1 or code.code.isEmpty()
    {
        return false
    }

    var origins: Array!{SelfOrigin}
    origins.resize(code.values.count)
    origins[0] = .Itself
    deref returns = true
    for ref block, b in code.blocks
    {
        for at in block.first until block.first + block.count
        {
            let inst = ref code.code[at]
            var origin = SelfOrigin.Other
            switch inst.op
            {
            case .Nop, .Eq, .Ne, .LtU, .LeU, .LtS, .LeS:
                if inst.op == .Nop
                {
                    continue
                }

            case .Jump:
                if inst.a <= b
                {
                    return false
                }

                continue

            case .Branch:
                if inst.a <= b or inst.b <= b
                {
                    return false
                }

                continue

            case .Return:
                if inst.type != .Void and origins[inst.a] != .Itself
                {
                    deref returns = false
                }

                continue

            case .Const:
                origin = .Number

            case .GlobalAddress:
                origin = .Other

            case .SlotAddress:
                origin = .Local

            case .Copy, .ExtendS, .ExtendU, .Truncate:
                origin = origins[inst.a]

            case .Add, .Sub, .And:
                if origins[inst.a] == .Itself and origins[inst.b] == .Number
                {
                    origin = .Itself
                }
                else if origins[inst.a] == .Number and origins[inst.b] == .Number
                {
                    origin = .Number
                }

            case .Load:
                origin = origins[inst.a] == .Itself ? SelfOrigin.Read : .Other

            case .Store:
                if origins[inst.a] != .Itself or origins[inst.b] == .Other or origins[inst.b] == .Local
                {
                    return false
                }

                continue

            case .Call:
                let callee = signatures.namedBy(inst)
                if callee == NoValue
                {
                    return false
                }

                let known = ref program.functions[callee]
                if signatures.of(callee).isRuntime
                {
                    if not Utf8.startsWith(program.names.get(program.symbols[known.symbol].name), "__guard")
                    {
                        return false
                    }

                    continue
                }

                var inside: bool
                if inst.imm != 1 or
                   origins[code.arguments[inst.b]] != .Itself or
                   not adjustsItself(program, signatures, callee, depth + 1, ref inside)
                {
                    return false
                }

                origin = inside ? SelfOrigin.Itself : .Other

            default:
                return false
            }

            if inst.dst != NoValue
            {
                origins[inst.dst] = origins[inst.dst] == .None or origins[inst.dst] == origin ? origin : .Other
            }
        }
    }

    return true
}

// Returns whether the clauses say that each of the two values keeps what the other shows, whole, and that values end.
func saysExchange(program: *const Program, clauses: [..] const Clause)->bool
{
    var kept: [2] bool
    var drops: bool
    for ref clause in clauses
    {
        drops = drops or clause.kind == .Drops
        if clause.kind != .Keeps or clause.subject.root != .Param or clause.subject.index > 1 or clause.subject.fieldCount != 0
        {
            continue
        }

        for ref written in rangeOf(ref program.clausePlaces, clause.firstPlace, clause.placeCount)
        {
            if written.root == .Param and written.index == 1 - clause.subject.index and written.fieldCount == 0
            {
                kept[clause.subject.index] = true
            }
        }
    }

    return kept[0] and kept[1] and drops
}

// Returns whether a value of a type has cases, whose views the exchange of two values would leave on another case.
private func hasCases(program: *const Program, type: TypeId, depth: u32)->bool
{
    let types  = ref program.types
    let record = deref types.get(types.plainOf(type))
    if depth > 8
    {
        return true
    }

    if record.kind == .Array
    {
        return hasCases(program, record.element, depth + 1)
    }

    if record.kind != .Struct and record.kind != .Record
    {
        return false
    }

    if record.flags & .Union
    {
        return true
    }

    let layout = types.structOf(types.plainOf(type))
    if layout.tag != Native.Invalid
    {
        return true
    }

    for i in layout.firstField until layout.firstField + layout.fieldCount
    {
        if hasCases(program, types.fields[i].type, depth + 1)
        {
            return true
        }
    }

    return false
}

impl ExchangeWalk
{
    // Follows the code from the start of a block to each return that it leads to.
    private mtd follow(state: ExchangeState, block: u32, states: *Array!{u8})->bool
    {
        let code = .code
        var now  = state
        let range = code.blocks[block]
        for at in range.first until range.first + range.count
        {
            let inst = ref code.code[at]
            switch inst.op
            {
            case .Nop, .Const, .GlobalAddress:
                break

            case .Eq, .Ne:
                now.values[inst.dst] = {left: inst.a, right: inst.b, test: inst.op}

            case .SlotAddress:
                now.values[inst.dst] = {place: inst.a + 2, offset: inst.imm}

            case .Copy:
                now.values[inst.dst] = now.values[inst.a]

            case .Load:
                let size = cast(u64, IrTraits.sizeOf(inst.type))
                var value: ExchangeValue
                if not .read(ref now, inst.a, inst.imm, size, ref value.held, ref value.start)
                {
                    return false
                }

                now.values[inst.dst] = value

            case .Store:
                let value = ref now.values[inst.b]
                if value.held.isEmpty() or not .write(ref now, inst.a, inst.imm, value.held.toSlice(), value.start)
                {
                    return false
                }

            case .MemCopy:
                var held: Array!{u8}
                var start: u64
                if not .read(ref now, inst.b, 0, inst.imm, ref held, ref start) or
                   not .write(ref now, inst.a, 0, held.toSlice(), start)
                {
                    return false
                }

            case .Call:
                if not .call(ref now, inst, states)
                {
                    return false
                }

            case .Jump:
                return inst.a > block and .follow(now, inst.a, states)

            case .Branch:
                .ways += 1
                return .ways <= MaxWays and inst.a > block and inst.b > block and .branch(ref now, inst, states)

            case .Return:
                return .isExchanged(ref now)

            default:
                return false
            }
        }

        return false
    }

    // Follows the ways that a test can take. Two variables, or a variable and an object, are never at one address. The two parameters
    // can be, and what follows is then about one object only: it has to be unchanged until then.
    private mtd branch(state: *ExchangeState, inst: *const IrInst, states: *Array!{u8})->bool
    {
        let test  = ref state.values[inst.dst]
        let left  = ref state.values[test.left]
        let right = ref state.values[test.right]
        if test.test == .Nop or left.place == NoValue or right.place == NoValue
        {
            return .follow(deref state, inst.a, states) and .follow(deref state, inst.b, states)
        }

        let same      = test.test == .Eq ? inst.a : inst.b
        let different = test.test == .Eq ? inst.b : inst.a
        let first     = .objectOf(state, left.place)
        let second    = .objectOf(state, right.place)
        if first == second
        {
            return left.offset == right.offset ? .follow(deref state, same, states) : .follow(deref state, different, states)
        }

        if first > 1 or second > 1 or left.offset != 0 or right.offset != 0
        {
            return .follow(deref state, different, states)
        }

        var one = deref state
        one.isOne = true
        for i in 2_u64
        {
            let bytes = ref one.places[i].bytes
            for k in bytes.count where bytes[k] != cast(u8, i + 1)
            {
                return false
            }
        }

        return .follow(one, same, states) and .follow(deref state, different, states)
    }

    private mtd const objectOf(state: *const ExchangeState, place: u32)->u32 => state.isOne and place == 1 ? 0_u32 : place

    // Reads bytes of an object or of a variable, with the offset that they have there.
    private mtd const read(state: *ExchangeState, address: IrValue, offset, size: u64, held: *Array!{u8}, start: *u64)->bool
    {
        let from  = ref state.values[address]
        let first = from.offset + #wrap offset
        if from.place == NoValue or size == 0
        {
            return false
        }

        let bytes = ref state.places[.objectOf(state, from.place)].bytes
        if first > bytes.count or size > bytes.count - first
        {
            return false
        }

        for k in size
        {
            held.add(bytes[first + k])
        }

        deref start = first
        return true
    }

    // Writes bytes that were read at the same offset.
    private mtd const write(state: *ExchangeState, address: IrValue, offset: u64, held: [..] const u8, start: u64)->bool
    {
        let into = ref state.values[address]
        let first = into.offset + #wrap offset
        if into.place == NoValue or first != start
        {
            return false
        }

        let bytes = ref state.places[.objectOf(state, into.place)].bytes
        if first > bytes.count or held.count > bytes.count - first
        {
            return false
        }

        for value, k in held
        {
            bytes[first + k] = value
        }

        return true
    }

    // A guard of the runtime writes nothing of the program. A function that exchanges gets the two same places, in any order.
    private mtd call(state: *ExchangeState, inst: *const IrInst, states: *Array!{u8})->bool
    {
        let callee = .signatures.namedBy(inst)
        if callee == NoValue
        {
            return false
        }

        let info = ref .program.functions[callee]
        // The hook that the compiler makes has the flag, and the one of a source has the name.
        if info.hook & .PostMove or info.symbol != 0 and .program.names.get(.program.symbols[info.symbol].name) == "opPostMove"
        {
            // The value that moved gives its own address to the parts that show it.
            var returns: bool
            return inst.imm == 1 and
                   state.values[.code.arguments[inst.b]].place != NoValue and
                   adjustsItself(.program, .signatures, callee, 0, ref returns)
        }

        if .signatures.of(callee).isRuntime
        {
            return Utf8.startsWith(.program.names.get(.program.symbols[info.symbol].name), "__guard")
        }

        if inst.imm != 2 or not exchanges(.program, .signatures, callee, states)
        {
            return false
        }

        let left  = ref state.values[.code.arguments[inst.b]]
        let right = ref state.values[.code.arguments[inst.b + 1]]
        return left.offset == 0 and right.offset == 0 and (left.place == 0 and right.place == 1 or left.place == 1 and right.place == 0)
    }

    // Returns whether each object has all the bytes of one of the two, and not the same one.
    private mtd const isExchanged(state: *const ExchangeState)->bool
    {
        var found: [2] u8
        for i in 2_u64
        {
            let bytes = ref state.places[i].bytes
            found[i] = bytes[0]
            for k in .size where bytes[k] != found[i]
            {
                return false
            }
        }

        // One object has to keep its value. Two have each one of the two.
        return state.isOne ? found[0] == 1 : found[0] != 0 and found[1] != 0 and found[0] != found[1]
    }
}
