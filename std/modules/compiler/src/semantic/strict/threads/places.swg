#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

using Core

// Tells what an address of a function starts from.
enum ThreadRoot: u8
{
    Unknown     // A variable that takes several values, or nothing that the function shows
    Slot        // A variable of the stack
    Value       // What one instruction or a parameter gives, which stays the same until it runs again
    Global      // The variables of the program
    Capture     // What a closure received, by its place there
}

// Holds an address that can be compared with another one of the same function.
struct ThreadPlace
{
    root:   ThreadRoot
    index:  u32     // Number of the slot or of the value
    offset: u64
}

impl ThreadPlace
{
    // Returns whether two places are the same one, whenever the function reaches them.
    mtd const isSame(other: ThreadPlace)->bool
    {
        return .root != .Unknown and
               .root == other.root and
               .index == other.index and
               .offset == other.offset
    }

    // Returns whether two places are in the same variable, or come from the same value.
    mtd const sharesRoot(other: ThreadPlace)->bool => .root == other.root and .index == other.index

    // Returns the place that is `offset` bytes further.
    mtd const at(offset: u64)->ThreadPlace => {.root, .index, .offset + #wrap offset}
}

// Finds what the addresses of a function show.
//
// A variable that receives its value once is this value. One that is assigned again shows nothing known, since what it showed
// before can still be in use.
struct ThreadPlaces
{
    private
    {
        #[Swag.View]
        code:     maybe *const IrFunction
        #[Swag.View]
        program:  maybe *const Program
        #[Swag.View]
        info:     maybe *const FunctionInfo     // Of a closure, or null
        defined:  Array!{u32}                   // For each value, the instruction that gives it plus one, `Many`, or zero for a parameter
        contents: Array!{SlotValue}             // Values written in the variables of the stack, by slot
        firsts:   Array!{u32}                   // For each slot, its first one plus one, or `Many` when something else can write there
    }
}

// Holds what a store puts in a variable of the stack.
private struct SlotValue
{
    offset: u64
    size:   u32
    value:  IrValue     // What is there, or `NoValue` after a second store
    next:   u32         // Next one of the same slot plus one, or zero
}

// Tells that more than one instruction gives a value.
private const Many = Swag.U32.Max

impl ThreadPlaces
{
    // Reads a function and what it captured.
    mtd readClosure(program: *const Program, code: *const IrFunction, info: *const FunctionInfo, tests: [..] const u32)
        where .code keeps code
        where .info keeps info
        where .program keeps program
        where ends .contents
        where ends .defined
        where ends .firsts
    {
        .read(code, tests)
        if info.isClosure and code.paramCount != 0
        {
            .program = program
            .info    = info
        }
    }

    // Reads a function, forgetting the previous one. `tests` are the functions that a configuration calls to test the code.
    mtd read(code: *const IrFunction, tests: [..] const u32)
        where .code keeps code
        where ends .contents
        where ends .defined
        where ends .firsts
    {
        .code = code
        .info = null
        .defined.clear()
        .defined.resize(code.values.count)
        .contents.clear()
        .firsts.clear()
        .firsts.resize(code.slots.count)
        for ref inst, i in code.code where inst.dst != NoValue and inst.op != .Branch
        {
            // A condition that gives a structure names the same variable in both its branches.
            let known = .defined.opIndexPtr(inst.dst)
            if inst.op == .SlotAddress and deref known != 0 and deref known != Many
            {
                let other = ref code.code[deref known - 1]
                if other.op == .SlotAddress and other.a == inst.a and other.imm == inst.imm
                {
                    continue
                }
            }

            deref known = deref known != 0 or inst.dst < code.paramCount ? Many : cast(u32, i) + 1
        }

        for ref inst in code.code where inst.op != .Call or not Slice.contains(tests, inst.a)
        {
            .readUse(inst)
        }
    }

    // Leaves the function, which belongs to who calls.
    mtd forget()
    {
        .code    = null
        .info    = null
        .program = null
    }

    // Returns the place that a value is the address of.
    mtd const placeOf(value: IrValue)->ThreadPlace
    {
        // Nothing useful is further than that from its start.
        const MaxSteps = 64
        let code   = unwrap .code
        var at     = value
        var offset = 0_u64
        for _ in MaxSteps
        {
            if at >= .defined.count or .defined[at] == Many
            {
                return {}
            }

            if .defined[at] == 0
            {
                return {.Value, at, offset}
            }

            let inst = code.code.opIndexPtr(.defined[at] - 1)
            switch inst.op
            {
            case .SlotAddress:
                return {.Slot, inst.a, offset + #wrap inst.imm}

            case .GlobalAddress:
                return {.Global, 0, offset + #wrap inst.imm}

            case .Copy:
                at = inst.a

            case .Add:
                var step = 0_u64
                if not .isConstant(inst.b, ref step)
                {
                    return {.Value, at, offset}
                }

                offset = offset + #wrap step
                at     = inst.a

            case .Load where inst.type == .I64:
                let from   = .placeOf(inst.a).at(inst.imm)
                let stored = from.root == .Slot ? .contentOf(from) : NoValue
                if from.root == .Value and .isFixed(from)
                {
                    return {.Capture, cast(u32, from.offset), offset}
                }

                if stored == NoValue
                {
                    return {.Value, at, offset}
                }

                at = stored

            default:
                return {.Value, at, offset}
            }
        }

        return {}
    }

    // Returns the place that a value was read from, when one instruction gives it.
    mtd const loadedFrom(value: IrValue)->ThreadPlace
    {
        if value >= .defined.count or .defined[value] == 0 or .defined[value] == Many
        {
            return {}
        }

        let inst = .code!.code.opIndexPtr(.defined[value] - 1)
        return inst.op == .Load ? .placeOf(inst.a).at(inst.imm) : ThreadPlace{}
    }

    // Returns whether the code only reads a place of the stack back, once it is written.
    mtd const isRead(place: ThreadPlace)->bool => place.root == .Slot and .contentOf(place) != NoValue

    // Returns an argument of a call.
    mtd const argumentOf(inst: *const IrInst, index: u32)->IrValue => index < inst.imm ? .code!.arguments[inst.b + index] : NoValue

    // Returns whether a store, or a copy of memory, writes a place of the stack.
    private mtd const fills(inst: *const IrInst, place: ThreadPlace)->bool
    {
        let target  = .placeOf(inst.a)
        let isThere = inst.op == .Store
                      ? target.at(inst.imm).isSame(place)
                      : target.offset <= place.offset and place.offset < target.offset + inst.imm
        return target.root == .Slot and target.index == place.index and isThere
    }

    // Returns the function whose address is at a place of the stack, or `NoValue` when the code writes something else there.
    mtd const functionIn(place: ThreadPlace)->u32
    {
        let code   = unwrap .code
        var result = NoValue
        for ref inst in code.code where inst.op == .Store or inst.op == .MemCopy
        {
            if not .fills(inst, place)
            {
                continue
            }

            let known = inst.op == .Store and
                        inst.b < .defined.count and
                        .defined[inst.b] != 0 and
                        .defined[inst.b] != Many
            if not known or code.code[.defined[inst.b] - 1].op != .FuncAddress or result != NoValue
            {
                return NoValue
            }

            result = code.code[.defined[inst.b] - 1].a
        }

        return result
    }

    // Returns the place that a value comes from, through the elements and the pointers that lead to it. `isExact` becomes false
    // when this is not the place itself.
    mtd const originOf(value: IrValue, isExact: *bool)->ThreadPlace
    {
        var at = value
        for
        {
            let place = .placeOf(at)
            if place.root != .Value or .defined[place.index] == 0
            {
                return place
            }

            let inst = .code!.code.opIndexPtr(.defined[place.index] - 1)
            if inst.op != .Add and inst.op != .Sub and inst.op != .Load
            {
                return place
            }

            deref isExact = false
            at = inst.a
        }
    }

    // Returns the value that a condition tests, through the negations that change `isTrue`.
    mtd const conditionOf(value: IrValue, isTrue: *bool)->IrValue
    {
        var at = value
        while at < .defined.count and .defined[at] != 0 and .defined[at] != Many
        {
            let inst   = .code!.code.opIndexPtr(.defined[at] - 1)
            var number = 0_u64
            if (inst.op == .Eq or inst.op == .Ne) and .isConstant(inst.b, ref number) and number <= 1
            {
                deref isTrue = deref isTrue == ((inst.op == .Eq) == (number == 1))
            }
            else if inst.op != .Copy
            {
                break
            }

            at = inst.a
        }

        return at
    }

    // Returns whether a value is a constant, or is made of constants. `result` receives it.
    mtd const isConstant(value: IrValue, result: *u64, depth = 0_u32)->bool
    {
        const MaxDepth = 8
        if value >= .defined.count or
           .defined[value] == 0 or
           .defined[value] == Many or
           depth > MaxDepth
        {
            return false
        }

        let inst = .code!.code.opIndexPtr(.defined[value] - 1)
        if inst.op == .Const
        {
            deref result = inst.imm
            return true
        }

        var left, right, test: u64
        switch inst.op
        {
        case .Copy:
            return .isConstant(inst.a, result, depth + 1)

        case .Add, .Sub, .Mul, .LtU where inst.type == .I64:
            if not .isConstant(inst.a, ref left, depth + 1) or not .isConstant(inst.b, ref right, depth + 1)
            {
                return false
            }

            deref result = inst.op == .Add
                           ? left + #wrap right
                           : inst.op == .Sub
                           ? left - #wrap right
                           : inst.op == .Mul
                           ? left * #wrap right
                           : left < right
                           ? 1_u64
                           : 0
            return true

        case .Select:
            return .isConstant(cast(u32, inst.imm), ref test, depth + 1) and
                   .isConstant(test ? inst.a : inst.b, result, depth + 1)

        default:
            return false
        }
    }

    // Returns whether an address that the closure captured stays the same.
    private mtd const isFixed(place: ThreadPlace)->bool
    {
        // What it captured is at its last parameter.
        let info = .info
        if info == null or place.index + 1 != .code!.paramCount
        {
            return false
        }

        let program = unwrap .program
        for i in info.firstCapture until info.firstCapture + info.captureCount where program.closureCaptures[i].offset == place.offset
        {
            let capture = ref program.closureCaptures[i]
            return capture.isAddress or capture.isFixed and TypeTable.isAddress(program.types.kindOf(capture.type))
        }

        return false
    }

    // Returns the only value that a place of the stack receives once it was cleared, or `NoValue`.
    mtd const valueIn(place: ThreadPlace)->IrValue
    {
        var result = NoValue
        for ref inst in .code!.code where inst.op == .Store or inst.op == .MemCopy
        {
            if not .fills(inst, place)
            {
                continue
            }

            if inst.op == .MemCopy or result != NoValue
            {
                return NoValue
            }

            result = inst.b
        }

        return result
    }

    // Returns the only value that a place of the stack receives, or `NoValue`.
    private mtd const contentOf(place: ThreadPlace)->IrValue
    {
        var item = .firsts[place.index]
        if item == Many
        {
            return NoValue
        }

        while item != 0
        {
            let known = .contents.opIndexPtr(item - 1)
            if known.offset == place.offset
            {
                return known.value
            }

            item = known.next
        }

        return NoValue
    }
}

private impl ThreadPlaces
{
    // Notes what an instruction does with the addresses of the variables of the stack.
    mtd readUse(inst: *const IrInst)
    {
        var offset  = 0_u64
        var isExact = true
        switch inst.op
        {
        case .SlotAddress where .defined[inst.dst] == Many:
            .firsts[inst.a] = Many

        case .Nop, .Const, .SlotAddress, .GlobalAddress, .FuncAddress,
             .HostAddress, .Jump, .Trap, .Breakpoint, .Load, .Eq, .Ne, .Branch:
            break

        case .Copy, .Add, .Sub:

            // The address of a variable that several instructions give is lost.
            if .defined[inst.dst] == Many
            {
                .lose(inst.a)
                .lose(inst.b)
            }

        case .Store:
            .lose(inst.b)
            let slot = .slotOf(inst.a, ref offset, ref isExact)
            if slot != NoValue and isExact
            {
                .keep(slot, offset + #wrap inst.imm, inst.type, inst.b)
            }
            else if slot != NoValue
            {
                .firsts[slot] = Many
            }

        case .Call, .CallHost, .CallIndirect:
            for i in cast(u32, inst.imm)
            {
                .lose(.code!.arguments[inst.b + i])
            }

        case .MemCopy:
            .lose(inst.a)

        default:
            .lose(inst.a)
            .lose(inst.b)
            if inst.op == .Vector or
               inst.op == .Packed or
               inst.op == .AtomicCompare or
               inst.op == .Select
            {
                .lose(cast(u32, inst.imm & 0xFFFF_FFFF))
            }
        }
    }

    // Returns the variable of the stack that a value is an address in, or `NoValue`. `isExact` tells whether `offset` is known.
    mtd const slotOf(value: IrValue, offset: *u64, isExact: *bool)->u32
    {
        var at = value
        while at < .defined.count and .defined[at] != 0 and .defined[at] != Many
        {
            let inst = .code!.code.opIndexPtr(.defined[at] - 1)
            var step = 0_u64
            switch inst.op
            {
            case .SlotAddress:
                deref offset = deref offset + #wrap inst.imm
                return inst.a

            case .Copy:
                at = inst.a

            case .Add where .isConstant(inst.b, ref step):
                deref offset = deref offset + #wrap step
                at = inst.a

            case .Add, .Sub:
                deref isExact = false
                let other = .slotOf(inst.b, offset, isExact)
                if other != NoValue
                {
                    return other
                }

                at = inst.a

            default:
                return NoValue
            }
        }

        return NoValue
    }

    // Tells that something else can write a variable of the stack.
    mtd lose(value: IrValue)
    {
        var offset  = 0_u64
        var isExact = true
        let slot    = .slotOf(value, ref offset, ref isExact)
        if slot != NoValue
        {
            .firsts[slot] = Many
        }
    }

    // Notes a value written in a variable of the stack.
    mtd keep(slot: u32, offset: u64, type: IrType, value: IrValue)
    {
        // A variable with more fields than that is not one that holds an address.
        const MaxFields = 32
        let size  = widthOf(type)
        var item  = .firsts[slot]
        var count = 0_u32
        var isNew = true
        while item != 0 and item != Many
        {
            let known = .contents.opIndexPtr(item - 1)
            if offset < known.offset + known.size and known.offset < offset + size
            {
                known.value = NoValue
                isNew       = false
            }

            item  = known.next
            count += 1
        }

        if item == Many or count > MaxFields
        {
            .firsts[slot] = Many
            return
        }

        .contents.add(SlotValue{offset, size, isNew and type == .I64 ? value : NoValue, .firsts[slot]})
        .firsts[slot] = cast(u32, .contents.count)
    }
}

// Returns the number of bytes that a store of a type writes.
func widthOf(type: IrType)->u32
{
    switch type
    {
    case .I8:        return 1
    case .I16:       return 2
    case .I32, .F32: return 4
    case .V128:      return 16
    case .V256:      return 32
    default:         return 8
    }
}

// Lists the blocks that hold code, in the order of their code.
func listBlocks(code: *const IrFunction, order: *Array!{u32})
    where ends order.buffer
{
    order.clear()
    for i in cast(u32, code.blocks.count) where code.blocks[i].count != 0
    {
        order.add(i)
    }

    order.sort(func|code|(a, b) => code.blocks[a].first <=> code.blocks[b].first)
}
