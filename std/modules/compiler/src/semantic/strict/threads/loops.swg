#global internal
#global namespace Semantic

using Core

// Checks what the turns of a parallel loop write.
//
// A turn writes the element of its own index, and everything that the body reaches in this storage has the same form: the index
// times a constant step, plus something below this step. The rule compares the forms, and proves nothing else.
//
// Some types of the runtime give more: a part of `Swag.Parts`, `Swag.Tiles`, `Swag.Rects` or `Swag.Lanes` is a storage of
// its own, and an index that a `Swag.Partition` gives stands for the index of the turn, since no other turn has it.

// Holds a number of the body as `index * step + rest`, where `rest` goes from `first` to `last`.
private struct TurnNumber
{
    step, first, last: s64
    order: u32     // Captured partition whose index it counts, plus one, or zero for the index of the turn
}

// Holds an address of the body.
private struct TurnForm
{
    using number: TurnNumber     // Bytes from the start of the storage
    capture:      u64            // Place of the captured value that leads there
    field:        u64            // Place of the slice in this value, when the storage is what one of its fields shows
    isStorage:    bool           // It leads to a captured storage, and not to something of the turn
    isKnown:      bool           // `number` is right
    isElement:    bool           // The storage is the elements of a collection, and not the collection
    isInside:     bool           // The element that `number` tells owns what is there
    isShown:      bool           // Something else can own what is there
}

private struct TurnAccess
{
    using form: TurnForm
    at:         u32
    end:        s64     // Bytes from the start to the end of what it reaches, in the first turn
    position:   u32
    isWrite:    bool
}

// Holds a variable of a loop in the body, which goes from `first` to `last` until its next value.
private struct InnerRange
{
    next:        u32
    first, last: s64
}

// Reuses its memory from one body to the next.
struct TurnChecker
{
    private
    {
        function: maybe *const StrictFunction
        origins:  ThreadOrigins
        index:    IrValue     // The index of the turn, or `NoValue`
        accesses: Array!{TurnAccess}
        found:    Array!{ThreadOrigin}
        holders:  Array!{u32}     // Variables of the turn that `addHeld` reads
        behind:   BehindReader
    }
}

impl TurnChecker
{
    // Adds to `findings` the mistakes of the body of a parallel loop.
    mtd check(function: *const StrictFunction, loans: *const Array!{Loan}, findings: *Array!{StrictFinding})
        where ends .accesses
        where ends .found
        where ends findings
    {
        .read(function, loans)
        for ref access, i in .accesses
        {
            if .isFirst(access, i) and .isWritten(access)
            {
                let wrong = .wrongIn(access)
                if wrong != NoValue and function.effects.isRunByMany(function.index)
                {
                    let item = ref .accesses[.firstWriteOf(access)]
                    addFinding(findings, function, .StrictErrUntrustedOperation, item.position, {"shared", String.from(nameOfCapture(function, item.capture))})
                }
                else if wrong != NoValue
                {
                    let item = ref .accesses[wrong]
                    addFinding(findings, function, .StrictErrSharedWrite, item.position, {"what", String.from(nameOfCapture(function, item.capture))})
                }
            }
        }

        .function = null
    }

    // Adds to `result` the first write that a body makes through each value that it captured.
    mtd readWrites(function: *const StrictFunction, loans: *const Array!{Loan}, result: *Array!{TaskWrite})
        where ends .accesses
        where ends .found
        where ends result
    {
        .read(function, loans)
        for ref access in .accesses where access.isWrite
        {
            var isKnown = false
            for ref item in deref result where item.capture == access.capture
            {
                isKnown = true
            }

            if not isKnown
            {
                result.add({access.capture, access.position})
            }
        }

        .function = null
    }
}

private impl TurnChecker
{
    mtd read(function: *const StrictFunction, loans: *const Array!{Loan})
    {
        .function = function
        .origins.read(function.code, function.info, function.effects.testCalls())
        .accesses.clear()

        // The numbers that several tasks give to one closure can be the same.
        .index = function.effects.isRunByMany(function.index) ? NoValue : .findIndex()
        for ref inst, i in function.code.code
        {
            .readInst(cast(u32, i), inst)
        }

        // What another loop or a task receives counts as a whole.
        for ref loan in loans where loan.value != NoValue
        {
            .add(loan.at, loan.value, 0, loan.size, loan.isWrite, loan.position)
        }
    }

    // ------------------------------------------------------------------------------------------------
    // Rule

    mtd const isFirst(access: *const TurnAccess, index: u64)->bool
    {
        for i in index where .accesses[i].capture == access.capture and .accesses[i].isElement == access.isElement
        {
            return false
        }

        return true
    }

    mtd const isWritten(access: *const TurnAccess)->bool
    {
        for ref item in .accesses where item.isWrite and item.capture == access.capture and item.isElement == access.isElement
        {
            return true
        }

        return false
    }

    // Returns the first write to the same storage as an access.
    mtd const firstWriteOf(access: *const TurnAccess)->u32
    {
        for ref item, i in .accesses where item.isWrite and item.capture == access.capture and item.isElement == access.isElement
        {
            return cast(u32, i)
        }

        return NoValue
    }

    // Returns the first access that does not have the form of the others, or `NoValue`.
    mtd const wrongIn(first: *const TurnAccess)->u32
    {
        var low  = first.first
        var high = first.end
        for ref item, i in .accesses where item.capture == first.capture and item.isElement == first.isElement
        {
            low  = Math.min(low, item.first)
            high = Math.max(high, item.end)
            if item.isShown and not item.isWrite
            {
                continue
            }

            // Two fields can show the same storage.
            let isRight = item.isKnown and
                          item.field == first.field and
                          not item.isShown and
                          item.step != 0 and
                          item.step == first.step and
                          item.order == first.order and
                          high - low <= Math.abs(item.step)
            if not isRight
            {
                return cast(u32, i)
            }
        }

        return NoValue
    }

    // ------------------------------------------------------------------------------------------------
    // Accesses

    mtd readInst(at: u32, inst: *const IrInst)
    {
        switch inst.op
        {
        case .Load:
            .add(at, inst.a, inst.imm, widthOf(inst.type), false)

        case .AtomicLoad:
            .add(at, inst.a, 0, widthOf(inst.type), false)

        case .Store:
            .add(at, inst.a, inst.imm, widthOf(inst.type), true)

        case .MemZero:
            .add(at, inst.a, 0, inst.imm, true)

        case .MemCopy:
            .add(at, inst.a, 0, inst.imm, true)
            .add(at, inst.b, 0, inst.imm, false)

        case .MemEqual:
            .add(at, inst.a, 0, Swag.U64.Max, false)
            .add(at, inst.b, 0, Swag.U64.Max, false)

        case .Vector:
            .add(at, inst.a, 0, Swag.U64.Max, true)
            .add(at, inst.b, 0, Swag.U64.Max, false)

        case .AtomicStore, .AtomicAdd, .AtomicAnd, .AtomicOr,
             .AtomicXor, .AtomicExchange, .AtomicCompare:
            .add(at, inst.a, 0, widthOf(inst.type), true)

        case .CallHost, .CallIndirect:
            let method = inst.op == .CallIndirect ? quietMethodAt(unwrap .function, at) : null
            for i in cast(u32, inst.imm)
            {
                let value   = .function!.code.arguments[inst.b + i]
                let isWrite = method == null or i == 0 and returnsInMemory(.function.program, method.returnType)
                .add(at, value, 0, Swag.U64.Max, isWrite)
                .addShown(at, value, isWrite)
                .addHeld(at, value, isWrite)
            }

        case .Call:
            .readCall(at, inst)

        default:
            break
        }
    }

    mtd readCall(at: u32, inst: *const IrInst)
    {
        let function = unwrap .function
        let program  = function.program
        let callee   = program.owners[inst.a]
        let info     = ref program.functions[callee]
        if function.effects.callOf(callee) == .Start or
           function.effects.callOf(callee) == .Test or
           isElementOf(program, info) or
           isMethodOf(program, info, "Parts") or
           isMethodOf(program, info, "Tiles") or
           isMethodOf(program, info, "Rects") or
           isMethodOf(program, info, "Tile") or
           isMethodOf(program, info, "TileRun") or
           isMethodOf(program, info, "RectRun") or
           (isLaneMethod(program, info) and not isTakeOf(program, info)) or
           isMethodOf(program, info, "Partition")
        {
            // A copy of a splitter gives no part that can be compared.
            let isPart = isPartOf(program, info)
            if isPart and .holderOf(.origins.places.argumentOf(inst, 1)) == NoValue
            {
                .addHeld(at, .origins.places.argumentOf(inst, 1), true)
            }

            return
        }

        let places = ref .origins.places
        if returnsInMemory(program, info.returnType)
        {
            .add(at, places.argumentOf(inst, 0), 0, program.types.sizeOf(info.returnType), true)
        }

        for i in info.paramCount
        {
            let type = program.params[info.firstParam + i].type
            let kind = program.types.kindOf(type)
            if not TypeTable.isAggregate(program.types.storageKind(type)) and not function.signatures.isView(program, type)
            {
                continue
            }

            if TypeTable.isAddress(kind) and function.effects.isShareable(program, program.types.get(type).element)
            {
                // Every turn can use an atomic.
                continue
            }

            let first = argumentOf(program, info, i)
            var size  = Swag.U64.Max
            if kind == .Pointer
            {
                size = program.types.sizeOf(program.types.get(type).element)
            }
            else if kind == .Slice and places.isConstant(places.argumentOf(inst, first + 1), ref size)
            {
                size *= program.types.sizeOf(program.types.get(type).element)
            }

            let isBehind = .behind.writes(function, callee, i)
            .add(at, places.argumentOf(inst, first), 0, size, canWrite(program, type) or isBehind)
            if isBehind or canWrite(program, type) and not (info.never & .Writes) and leadsToWrites(program, function.signatures, program.types.get(program.types.plainOf(type)).element)
            {
                .addBehind(at, places.argumentOf(inst, first))
            }

            .addShown(at, places.argumentOf(inst, first), true)
            .addHeld(at, places.argumentOf(inst, first), writesBelow(program, type, TypeTable.isAddress(kind) ? 1 : 0), kind == .Pointer ? program.types.get(type).element : 0)
        }
    }

    // Adds a write in what a captured storage shows.
    mtd addShownBy(at: u32, form: TurnForm)
    {
        let function = unwrap .function
        var shown    = form
        shown.isShown = true
        .accesses.add({form: shown, at: at, end: form.last + 1, position: positionShown(function, at, function.code.code[at].position), isWrite: true})
    }

    // Adds what an element of a captured storage shows, when a call that receives this element can write there. Two elements can show the
    // same thing.
    mtd addBehind(at: u32, address: IrValue)
    {
        let function = unwrap .function
        let form     = .formOf(address)
        if form.isStorage and not isSharedCapture(function, form.capture)
        {
            .addShownBy(at, form)
        }
    }

    // Adds what a value that the closure owns shows, when a call receives this value as a whole.
    mtd addShown(at: u32, address: IrValue, isWrite: bool)
    {
        let function = unwrap .function
        let place    = .origins.places.placeOf(address)
        if place.root != .Value or place.index + 1 != function.code.paramCount
        {
            return
        }

        let capture = captureAt(function, place.offset)
        if capture != null and
           not capture.isAddress and
           not function.effects.isManyCapture(function.index, capture.offset) and
           function.signatures.isView(function.program, capture.type)
        {
            .accesses.add({
                form: {capture: capture.offset, isStorage: true},
                at: at,
                position: positionShown(function, at, function.code.code[at].position),
                isWrite: isWrite and canWrite(function.program, capture.type)})
        }
    }

    // Adds what a variable of the turn shows, when a call receives this variable. A closure that is known tells what it writes. `type` is what
    // the call finds at the address, or zero: a field that only lets read stays so for the call.
    mtd addHeld(at: u32, address: IrValue, isWrite: bool, type: TypeId = 0)
        where ends .holders
    {
        let function = unwrap .function
        let program  = function.program
        let effects  = function.effects
        let place    = .origins.places.placeOf(address)
        .holders.clear()
        if place.root != .Slot
        {
            discard .addHolders(address)
        }
        else
        {
            .holders.add(place.index)
        }

        // The code of a closure receives the address of what it captured, which follows the one of the code.
        let isInner = place.offset >= #sizeof(u64) and function.code.code[at].op == .CallIndirect
        var closure = place
        closure.offset -= isInner ? #sizeof(u64) : 0_u64
        let body = place.root == .Slot ? effects.closureAt(program, ref .origins.places, closure) : NoValue

        var next = 0_u64
        while next < .holders.count
        {
            let holder = .holders[next]
            let start  = type == 0 ? NoValue : .startIn(holder, place, program.types.sizeOf(type))
            next += 1
            for ref inst in function.code.code where inst.op == .Store or inst.op == .MemCopy or inst.op == .Call
            {
                if inst.op == .Call
                {
                    // What a splitter gave shows a part.
                    let info    = ref program.functions[program.owners[inst.a]]
                    let isInner = isInnerPart(program, info)
                    let isPart  = isInner or isPartOf(program, info)
                    let given   = isPart ? .placeIn(.origins.places.argumentOf(inst, 0), holder) : ThreadPlace{}
                    if not isPart or given.root != .Slot or given.index != holder
                    {
                        continue
                    }

                    // Without the part that it is, it can be any one.
                    let receiver = .origins.places.argumentOf(inst, 1)
                    let splitter = .holderOf(receiver)
                    var form     = .partOf(.origins.places.argumentOf(inst, 0), given, 0)
                    if not form.isStorage and splitter != NoValue
                    {
                        form = {capture: splitter, isStorage: true}
                    }
                    else if not form.isStorage
                    {
                        // One of several splitters in an array or in a value, or a copy of one: any part of what it shows.
                        form = .guess(receiver, true)
                    }

                    // What a part gives leads where the part does.
                    if not isInner or form.isKnown or not .addHolders(receiver)
                    {
                        .addForm(at, form, isWrite)
                    }

                    continue
                }

                let target = .placeIn(inst.a, holder)
                if target.root != .Slot or target.index != holder
                {
                    continue
                }

                let offset   = target.offset + (inst.op == .Store ? inst.imm : 0)
                var canWrite = isWrite
                var size     = Swag.U64.Max
                if body != NoValue and holder == place.index and offset >= closure.offset + #sizeof(u64)
                {
                    let capture = captureIn(program, ref program.functions[body], offset - closure.offset - #sizeof(u64))
                    if capture != null
                    {
                        canWrite = canWriteCapture(program, capture) and effects.canWriteAt(body, capture.offset, capture.isAddress ? #sizeof(u64) : program.types.sizeOf(capture.type))
                        size     = capture.isAddress
                                   ? program.types.sizeOf(capture.type)
                                   : program.types.kindOf(capture.type) == .Pointer
                                   ? program.types.sizeOf(program.types.get(capture.type).element)
                                   : size
                    }
                }

                if inst.op == .Store
                {
                    // A number that has not the size of an address shows nothing.
                    if inst.type == .I64
                    {
                        let isRead = start != NoValue and
                                     offset >= start and
                                     onlyReadsAt(program, function.signatures, type, offset - start)
                        .add(at, inst.b, 0, size, canWrite and not isRead)
                    }

                    continue
                }

                discard .addHolders(inst.b)
                if .origins.places.placeOf(inst.b).root == .Slot
                {
                    continue
                }

                .addShown(at, inst.b, canWrite)
                let form = .formOf(inst.b)
                if canWrite and
                   form.isStorage and
                   not isSharedCapture(function, form.capture) and
                   not isConstCapture(function, form.capture)
                {
                    .addShownBy(at, form)
                }
            }
        }
    }

    // Returns where a variable of the turn has a value of `size` bytes that is at `place`, or that is copied there as a whole. It is `NoValue`
    // when nothing tells it.
    mtd const startIn(slot: u32, place: ThreadPlace, size: u64)->u32
    {
        if place.root != .Slot or slot == place.index
        {
            return place.root == .Slot ? cast(u32, place.offset) : NoValue
        }

        var result = NoValue
        for ref inst in .function!.code.code where inst.op == .MemCopy
        {
            let source = .origins.places.placeOf(inst.b)
            if source.root != .Slot or source.index != slot
            {
                continue
            }

            if result != NoValue or inst.imm != size or not .origins.places.placeOf(inst.a).isSame(place)
            {
                return NoValue
            }

            result = cast(u32, source.offset)
        }

        return result
    }

    // Returns the place that a value is the address of, or the start of the variable `slot` when it can be the address of several ones.
    mtd placeIn(address: IrValue, slot: u32)->ThreadPlace
    {
        let place = .origins.places.placeOf(address)
        if place.root != .Unknown
        {
            return place
        }

        let function = unwrap .function
        .found.clear()
        .origins.find(function.program, function.signatures, address, ref .found)
        for ref origin in .found where origin.root == .Slot and origin.index == slot
        {
            return {.Slot, slot, 0}
        }

        return place
    }

    // Adds the variables of the turn whose address a value is, for `addHeld`. The code can choose between several ones. Returns
    // whether there is one.
    mtd addHolders(address: IrValue)->bool
    {
        let place = .origins.places.placeOf(address)
        if place.root == .Slot
        {
            if not Slice.contains(.holders.toSlice(), place.index)
            {
                .holders.add(place.index)
            }

            return true
        }

        if place.root == .Value and .origins.definitionOf(place.index) == NoValue
        {
            return false
        }

        let function = unwrap .function
        .found.clear()
        .origins.find(function.program, function.signatures, address, ref .found)
        var result = false
        for ref origin in .found where origin.root == .Slot
        {
            result = true
            if not Slice.contains(.holders.toSlice(), origin.index)
            {
                .holders.add(origin.index)
            }
        }

        return result
    }

    // Adds an access to all that a form leads to.
    mtd addForm(at: u32, form: TurnForm, isWrite: bool)
    {
        let function = unwrap .function
        if form.isStorage and not isSharedCapture(function, form.capture)
        {
            .accesses.add({form: form, at: at, end: form.last + 1, position: positionShown(function, at, function.code.code[at].position), isWrite: isWrite})
        }
    }

    mtd add(at: u32, address: IrValue, offset, size: u64, isWrite: bool, position = NoValue)
    {
        let function = unwrap .function
        var form     = .formOf(address)
        if isWrite and function.effects.isRunByMany(function.index)
        {
            // Several tasks can have one closure, and with it its own copy of a value.
            let place = .origins.places.placeOf(address)
            let isOwn = place.root == .Value and
                        place.index + 1 == function.code.paramCount and
                        .origins.definitionOf(place.index) == NoValue
            let capture = isOwn ? captureAt(function, place.offset + offset) : null
            if capture
            {
                form = {capture: capture.offset, isStorage: true}
            }
        }

        if not form.isStorage or isSharedCapture(function, form.capture)
        {
            return
        }

        // What belongs to an element is all of the turn, whatever its size.
        let isLarge = size > cast(u64, Swag.S32.Max) or offset > cast(u64, Swag.S32.Max)
        form.isKnown = form.isKnown and (not isLarge or form.isInside)
        form.first   += isLarge or form.isInside ? 0 : cast(s64, offset)
        form.last    += isLarge or form.isInside ? 0 : cast(s64, offset)
        .accesses.add({
            form: form,
            at: at,
            end: form.last + (isLarge or form.isInside ? 1 : cast(s64, size)),
            position: position != NoValue ? position : positionShown(function, at, function.code.code[at].position),
            isWrite: isWrite})
    }

    // ------------------------------------------------------------------------------------------------
    // Forms

    // Finds the variable that goes over the indices that a call of the body receives.
    mtd const findIndex()->IrValue
    {
        let code = .function!.code
        for ref inst, i in code.code where inst.op == .Copy and inst.a == 0
        {
            // Only its next value is written there too.
            var range: InnerRange
            if .isCounter(inst.dst, cast(u32, i), ref range)
            {
                return inst.dst
            }
        }

        return NoValue
    }

    // Returns whether a value only grows by a constant from the one that instruction `start` gives. `range.next` receives the
    // place where it does.
    mtd const isCounter(value: IrValue, start: u32, range: *InnerRange)->bool
    {
        let code   = .function!.code
        var result = false
        for ref inst, i in code.code where inst.dst == value and inst.op != .Branch and i != start
        {
            var step = 0_u64
            let next = inst.op == .Copy ? .origins.definitionOf(inst.a) : NoValue
            if result or
               next == NoValue or
               code.code[next].op != .Add or
               code.code[next].a != value or
               not .origins.places.isConstant(code.code[next].b, ref step) or
               step == 0 or
               step > cast(u64, Swag.S32.Max)
            {
                return false
            }

            range.next = next
            result     = true
        }

        return result
    }

    // Finds what a variable of an inner loop can be at instruction `at`.
    mtd const isInRange(value: IrValue, at: u32, range: *InnerRange)->bool
    {
        let code = .function!.code
        for ref inst, i in code.code where inst.dst == value and inst.op == .Copy
        {
            var first = 0_u64
            if not .origins.places.isConstant(inst.a, ref first) or not .isCounter(value, cast(u32, i), range)
            {
                continue
            }

            for ref test, j in code.code where (test.op == .LtU or test.op == .LtS) and test.a == value
            {
                // The body is between the test and the next value.
                var last = 0_u64
                if j < at and
                   at < range.next and
                   .origins.places.isConstant(test.b, ref last) and
                   first < last and
                   last <= cast(u64, Swag.S32.Max) and
                   code.code[j + 1].op == .Branch and
                   code.code[j + 1].dst == test.dst
                {
                    range.first = cast(s64, first)
                    range.last  = cast(s64, last) - 1
                    return true
                }
            }

            return false
        }

        return false
    }

    // Finds what a number is in terms of the index.
    mtd const isNumber(value: IrValue, at: u32, result: *TurnNumber, depth = 0_u32)->bool
    {
        const MaxDepth = 32
        if depth > MaxDepth
        {
            return false
        }

        if value == .index and value != NoValue
        {
            deref result = {step: 1}
            return true
        }

        let place = .origins.places.placeOf(value)
        if place.root == .Value and place.index != value
        {
            if not .isNumber(place.index, at, result, depth + 1) or place.offset > cast(u64, Swag.S32.Max)
            {
                return false
            }

            result.first += cast(s64, place.offset)
            result.last  += cast(s64, place.offset)
            return true
        }

        let from = .origins.definitionOf(value)
        if from == NoValue
        {
            var range: InnerRange
            if not .isInRange(value, at, ref range)
            {
                return false
            }

            deref result = {first: range.first, last: range.last}
            return true
        }

        let inst = .function!.code.code.opIndexPtr(from)
        var other:    TurnNumber
        var constant: u64
        switch inst.op
        {
        case .Const where inst.imm <= cast(u64, Swag.S32.Max):
            deref result = {first: cast(s64, inst.imm), last: cast(s64, inst.imm)}
            return true

        case .Copy, .ExtendU:
            return .isNumber(inst.a, at, result, depth + 1)

        case .Add, .Sub:
            if not .isNumber(inst.a, at, result, depth + 1) or not .isNumber(inst.b, at, ref other, depth + 1)
            {
                return false
            }

            // The sum of two different indices is the one of no turn.
            if result.step != 0 and other.step != 0 and result.order != other.order
            {
                return false
            }

            let isLess = inst.op == .Sub
            result.order = result.step == 0 ? other.order : result.order
            result.step  += isLess ? -other.step : other.step
            result.first += isLess ? -other.last : other.first
            result.last  += isLess ? -other.first : other.last
            return isSmall(result)

        case .Mul, .Shl:
            var by = inst.b
            var on = inst.a
            if inst.op == .Mul and .origins.places.isConstant(on, ref constant)
            {
                by = inst.a
                on = inst.b
            }

            if not .origins.places.isConstant(by, ref constant) or
               constant > (inst.op == .Shl ? 30_u64 : cast(u64, Swag.S32.Max)) or
               not .isNumber(on, at, result, depth + 1)
            {
                return false
            }

            let times = inst.op == .Shl ? 1_s64 << cast(u32, constant) : cast(s64, constant)
            deref result = {result.step * times, result.first * times, result.last * times, result.order}
            return isSmall(result)

        case .Call:

            // An index of the turn in a partition gives one that no other turn has.
            let program = .function.program
            let info    = ref program.functions[program.owners[inst.a]]
            let holder  = isIndexOf(program, info, "Partition") ? .holderOf(.origins.places.argumentOf(inst, 0)) : NoValue
            if holder == NoValue or
               not .isNumber(.origins.places.argumentOf(inst, 1), at, ref other, depth + 1) or
               other.step == 0 or
               other.first != other.last or
               other.order != 0
            {
                return false
            }

            deref result = {step: 1, order: holder + 1}
            return true

        default:
            return false
        }
    }

    // Finds what an address leads to.
    mtd formOf(address: IrValue, depth = 0_u32)->TurnForm
    {
        const MaxDepth = 32
        let function = unwrap .function
        let program  = function.program
        let place    = .origins.places.placeOf(address)
        if place.root == .Slot or place.root == .Global
        {
            return {}
        }

        let from = place.root == .Value ? .origins.definitionOf(place.index) : .origins.definitionOf(address)
        if from == NoValue or depth > MaxDepth
        {
            let isParam = place.root == .Value and place.index < function.code.paramCount
            if place.root == .Unknown and depth <= MaxDepth and .origins.isAssigned(address)
            {
                return .advancingOf(address, depth)
            }

            return isParam ? TurnForm{} : .guess(address)
        }

        let inst = function.code.code.opIndexPtr(from)
        switch inst.op
        {
        case .Copy:

            // The value that is copied has several ones, as the part or nothing.
            return .formOf(inst.a, depth + 1)

        case .Load:

            // The captured values follow each other, and nobody writes them.
            let base = .origins.places.placeOf(inst.a)
            if base.root == .Value and
               base.index == function.code.paramCount - 1 and
               .origins.definitionOf(base.index) == NoValue
            {
                return moved({capture: base.offset + inst.imm, isStorage: true, isKnown: true}, place.offset)
            }

            if base.root == .Slot
            {
                return .partOf(address, base.at(inst.imm), depth)
            }

            var form = .formOf(inst.a, depth + 1)
            if not form.isStorage
            {
                return .guess(address)
            }

            // A slice that is only read shows the same elements in each turn.
            if form.isKnown and
               not form.isInside and
               not form.isElement and
               form.step == 0 and
               form.first == 0 and
               form.last == 0 and
               inst.imm == 0 and
               isLentView(function, form.capture)
            {
                form.isElement = true
                return moved(form, place.offset)
            }

            // The same for a slice in a variable that every turn has. A turn that writes the field is refused: another one reads it.
            if form.isKnown and
               not form.isInside and
               not form.isElement and
               form.step == 0 and
               form.first == form.last and
               form.first >= 0 and
               .isSliceAt(inst.a, inst.imm)
            {
                form.field     = cast(u64, form.first) + inst.imm
                form.first     = 0
                form.last      = 0
                form.isElement = true
                return moved(form, place.offset)
            }

            // A pointer in the storage leads where its owner says.
            form.isShown  = form.isShown or not .isOwnedAt(inst.a, inst.imm)
            form.isInside = true
            return form

        case .Add:
            var form = .formOf(inst.a, depth + 1)
            var number: TurnNumber
            if not form.isStorage or form.isInside
            {
                return form.isStorage ? form : .guess(address)
            }

            form.isKnown = form.isKnown and
                           .isNumber(inst.b, from, ref number) and
                           (form.step == 0 or number.step == 0 or form.order == number.order)
            form.order = form.step == 0 ? number.order : form.order
            form.step  += number.step
            form.first += number.first
            form.last  += number.last
            return moved(form, place.offset)

        case .Call:
            let info = ref program.functions[program.owners[inst.a]]
            var form = .formOf(.origins.places.argumentOf(inst, 0), depth + 1)
            if not form.isStorage or not info.isMethod or returnsInMemory(program, info.returnType)
            {
                return .guess(address)
            }

            // The elements of a collection of the turn belong to the turn.
            if not isElementOf(program, info) or form.isInside or form.step != 0
            {
                form.isInside = true
                return form
            }

            var number: TurnNumber
            let size = cast(s64, program.types.sizeOf(program.types.get(info.returnType).element))
            form.isKnown   = form.isKnown and .isNumber(.origins.places.argumentOf(inst, 1), from, ref number)
            form.isElement = true
            form.order     = number.order
            form.step      = number.step * size
            form.first     = number.first * size
            form.last      = number.last * size
            return moved(form, place.offset)

        default:
            return .guess(address)
        }
    }

    // Returns the captured value that a splitter is, by its place among the captured ones, or `NoValue`.
    mtd const holderOf(address: IrValue)->u32
    {
        // It is in the closure, or the closure has its address.
        let function = unwrap .function
        let place    = .origins.places.placeOf(address)
        let isOwn    = place.root == .Value and
                       place.index + 1 == function.code.paramCount and
                       .origins.definitionOf(place.index) == NoValue
        if isOwn
        {
            let capture = captureAt(function, place.offset)
            return capture != null and capture.offset == place.offset and not capture.isAddress ? cast(u32, place.offset) : NoValue
        }

        let from = place.root == .Value and place.offset == 0 ? .origins.definitionOf(place.index) : NoValue
        if from == NoValue or function.code.code[from].op != .Load
        {
            return NoValue
        }

        let base = .origins.places.placeOf(function.code.code[from].a).at(function.code.code[from].imm)
        let isIn = base.root == .Value and
                   base.index + 1 == function.code.paramCount and
                   .origins.definitionOf(base.index) == NoValue
        return isIn ? cast(u32, base.offset) : NoValue
    }

    // Finds what an address that a variable of the turn holds leads to: a part of a splitter, or anything.
    mtd partOf(address: IrValue, place: ThreadPlace, depth: u32)->TurnForm
    {
        const MaxPartDepth = 8
        let function = unwrap .function
        let program  = function.program
        let from     = .givenAt(place, depth)
        if from == NoValue
        {
            return .isLengthOfPart(place, depth) ? {} : .guess(address, depth != 0)
        }

        let inst = function.code.code.opIndexPtr(from)
        let info = ref program.functions[program.owners[inst.a]]
        if isInnerPart(program, info)
        {
            // A row of a tile and a tile of a run belong to the same turn.
            let tile = .origins.places.argumentOf(inst, 1)
            return depth > MaxPartDepth ? .guess(tile, true) : .partOf(tile, .origins.places.placeOf(tile), depth + 1)
        }

        let isPart = isPartOf(program, info)
        let holder = isPart ? .holderOf(.origins.places.argumentOf(inst, 1)) : NoValue
        if holder == NoValue
        {
            return .guess(address, depth != 0)
        }

        // Each part is one element of the splitter, which owns what is there.
        var number: TurnNumber
        let isKnown = .isNumber(.origins.places.argumentOf(inst, 2), from, ref number)

        // An index from the end is not compared with one from the start.
        let field = isIndexedPart(program, info) ? 0_u64 : 1
        return {number: number, capture: holder, field: field, isStorage: true, isKnown: isKnown, isElement: true, isInside: true}
    }

    // Returns whether a word of a variable of the turn is the number of elements of a part, which leads nowhere.
    mtd const isLengthOfPart(place: ThreadPlace, depth: u32)->bool
    {
        if place.offset < #sizeof(u64)
        {
            return false
        }

        var first = place
        first.offset -= #sizeof(u64)
        let program = .function!.program
        let from    = .givenAt(first, depth)
        let info    = from != NoValue ? ref program.functions[program.owners[.function.code.code[from].a]] : null
        return info != null and
               (isPartOf(program, info) or isIndexOf(program, info, "Tile")) and
               program.types.kindOf(info.returnType) == .Slice
    }

    // Returns whether a value is the number of elements of a part that a splitter gave.
    mtd isLoadOfLength(value: IrValue, depth: u32)->bool
    {
        let function = unwrap .function
        let from     = .origins.definitionOf(value)
        if from == NoValue or function.code.code[from].op != .Load
        {
            return false
        }

        let inst  = function.code.code.opIndexPtr(from)
        let place = .origins.places.placeOf(inst.a).at(inst.imm)
        return place.root == .Slot and .isLengthOfPart(place, depth)
    }

    // Returns whether a value leads to nothing that a turn can write: it is zero, or the address of a constant, as for an empty slice.
    mtd const isNothing(value: IrValue)->bool
    {
        let function = unwrap .function
        let place    = .origins.places.placeOf(value)
        var number   = 0_u64
        return place.root == .Global and
               function.effects.globalAt(place.offset) == null or
               .origins.places.isConstant(value, ref number) and
               number == 0
    }

    // Returns whether an instruction only writes what leads nowhere.
    mtd const writesNothing(inst: *const IrInst)->bool => inst.op == .MemZero or inst.op == .Store and .isNothing(inst.b)

    // Returns whether a variable only ever has what leads nowhere.
    mtd const isEmptyAt(place: ThreadPlace)->bool
    {
        let function = unwrap .function
        let code     = function.code
        var isEmpty  = false
        for ref inst in code.code where place.root == .Slot
        {
            switch inst.op
            {
            case .Store, .MemZero, .MemCopy, .AtomicStore, .AtomicExchange, .Vector where isInSlot(.origins.places.placeOf(inst.a), place):
                isEmpty = .writesNothing(inst)
                if not isEmpty
                {
                    return false
                }

            case .Store where isInSlot(.origins.places.placeOf(inst.b), place):
                return false

            case .Call, .CallIndirect, .CallHost:
                for k in cast(u32, inst.imm) where isInSlot(.origins.places.placeOf(code.arguments[inst.b + k]), place)
                {
                    return false
                }

            default:
                break
            }
        }

        return isEmpty
    }

    // Returns the only call that writes a variable of the turn whose first word is at `place`, or `NoValue`.
    mtd const givenAt(place: ThreadPlace, depth: u32)->u32
    {
        const MaxDepth = 8
        if place.root != .Slot
        {
            return NoValue
        }

        let function = unwrap .function
        let program  = function.program
        var result   = NoValue
        for ref inst, i in function.code.code
        {
            switch inst.op
            {
            case .Call where function.effects.callOf(program.owners[inst.a]) == .Test:
                continue

            case .Call:
                for k in cast(u32, inst.imm)
                {
                    let given = .origins.places.placeOf(function.code.arguments[inst.b + k])
                    if given.root != place.root or
                       given.index != place.index or
                       readsArgument(program, inst, k)
                    {
                        continue
                    }

                    if result != NoValue or k != 0 or not given.isSame(place)
                    {
                        return NoValue
                    }

                    result = cast(u32, i)
                }

            case .MemCopy where isInSlot(.origins.places.placeOf(inst.a), place):
                let source = .origins.places.placeOf(inst.b)
                if .isEmptyAt(source)
                {
                    continue
                }

                if result != NoValue or
                   depth > MaxDepth or
                   source.root != .Slot or
                   not .origins.places.placeOf(inst.a).isSame(place)
                {
                    return NoValue
                }

                result = .givenAt(source, depth + 1)
                if result == NoValue
                {
                    return NoValue
                }

            case .Store, .MemZero, .AtomicStore, .AtomicExchange, .Vector where isInSlot(.origins.places.placeOf(inst.a), place):

                // A part that is not there on every path is null, which leads nowhere.
                if .writesNothing(inst)
                {
                    continue
                }

                return NoValue

            case .Store, .CallIndirect, .CallHost:
                if inst.op == .Store and isInSlot(.origins.places.placeOf(inst.b), place)
                {
                    return NoValue
                }

                for k in cast(u32, inst.op == .Store ? 0 : inst.imm) where isInSlot(.origins.places.placeOf(function.code.arguments[inst.b + k]), place)
                {
                    return NoValue
                }

            default:
                break
            }
        }

        return result
    }

    // Finds what a pointer that the turn moves leads to. It stays in what belongs to the element of the turn.
    mtd advancingOf(value: IrValue, depth: u32)->TurnForm
    {
        let function = unwrap .function
        var result: TurnForm
        var isLength = false
        for var at = .origins.nextDefinition(value, NoValue); at != NoValue; at = .origins.nextDefinition(value, at)
        {
            let inst = function.code.code.opIndexPtr(at)
            if .isMoveOf(value, inst) or inst.op == .Copy and .isNothing(inst.a)
            {
                continue
            }

            if inst.op == .Copy and .isLoadOfLength(inst.a, depth)
            {
                isLength = true
                continue
            }

            let form   = inst.op == .Copy ? .formOf(inst.a, depth + 1) : {}
            let isSame = not result.isStorage or
                         (form.capture == result.capture and
                          form.isKnown == result.isKnown and
                          form.step == result.step and
                          form.order == result.order and
                          form.first == result.first and
                          form.last == result.last)
            if not form.isStorage or not form.isInside or not isSame
            {
                return .guess(value)
            }

            result = form
        }

        return result.isStorage or isLength ? result : .guess(value)
    }

    // Returns whether an instruction gives a pointer its own value, at another place.
    mtd const isMoveOf(value: IrValue, inst: *const IrInst)->bool
    {
        if inst.op == .Add or inst.op == .Sub
        {
            return .isCopyOf(value, inst.a)
        }

        if inst.op != .Copy
        {
            return false
        }

        let from = .origins.definitionOf(inst.a)
        if from == NoValue
        {
            return .isCopyOf(value, inst.a)
        }

        let moved = .function!.code.code.opIndexPtr(from)
        return .isCopyOf(value, inst.a) or
               ((moved.op == .Add or moved.op == .Sub) and .isCopyOf(value, moved.a))
    }

    // Returns whether a value is another one, or its copy.
    mtd const isCopyOf(value, copy: IrValue)->bool
    {
        let from = copy == value ? NoValue : .origins.definitionOf(copy)
        return copy == value or
               (from != NoValue and
                .function!.code.code[from].op == .Copy and
                .function!.code.code[from].a == value)
    }

    // Returns an unknown place of the captured storage that a value can lead to.
    mtd guess(address: IrValue, isShown = false)->TurnForm
    {
        let function = unwrap .function
        .found.clear()
        .origins.find(function.program, function.signatures, address, ref .found)
        if isShown
        {
            // It is the address of a tile or of a run, and what is written is what this shows.
            .origins.findShown(function.program, function.signatures, ref .found)
        }

        for ref origin in .found where origin.root == .Capture
        {
            return {capture: origin.index, isStorage: true}
        }

        // A call gave it from a value that the closure owns, which can show it.
        for ref origin in .found where function.info.isClosure and
                                       origin.root == .Value and
                                       origin.index + 1 == function.code.paramCount
        {
            let capture = captureAt(function, origin.offset)
            if capture != null
            {
                return {capture: capture.offset, isStorage: true}
            }
        }

        return {}
    }

    // Returns whether the code names a slice there, which another object owns.
    mtd const isSliceAt(address: IrValue, offset: u64)->bool
    {
        let function = unwrap .function
        let types    = ref function.program.types
        let place    = .origins.places.placeOf(address).at(offset)
        for ref mark in function.marks.fields where types.kindOf(mark.type) == .Slice and .origins.places.placeOf(mark.address).at(mark.offset).isSame(place)
        {
            return function.signatures.isView(function.program, mark.owner)
        }

        return false
    }

    // Returns whether the object that holds a pointer owns what it shows: the end of the object ends it.
    mtd const isOwnedAt(address: IrValue, offset: u64)->bool
    {
        let function = unwrap .function
        let place    = .origins.places.placeOf(address).at(offset)
        for ref mark in function.marks.fields where .origins.places.placeOf(mark.address).at(mark.offset).isSame(place)
        {
            return not function.signatures.isView(function.program, mark.owner)
        }

        return false
    }
}

func isInSlot(place, slot: ThreadPlace)->bool => place.root == slot.root and place.index == slot.index

private func isSmall(number: *const TurnNumber)->bool
{
    const Most = cast(s64, Swag.S32.Max)
    return Math.abs(number.step) <= Most and
           Math.abs(number.first) <= Most and
           Math.abs(number.last) <= Most
}

private func moved(form: TurnForm, offset: u64)->TurnForm
{
    var result = form
    if form.isInside
    {
        return result
    }

    result.isKnown = form.isKnown and offset <= cast(u64, Swag.S32.Max)
    result.first   += result.isKnown ? cast(s64, offset) : 0
    result.last    += result.isKnown ? cast(s64, offset) : 0
    return result
}

// Returns the namespace around a symbol, which can be an instance in a block of its own.
func spaceOf(program: *const Program, symbol: *const Symbol)->SymbolId
{
    var result = symbol.parent
    while program.symbols[result].kind == .Block
    {
        result = program.symbols[result].parent
    }

    return result
}

// Returns whether a function gives the address of the element that an index names, and of no other one.
func isElementOf(program: *const Program, info: *const FunctionInfo)->bool
{
    if info.symbol == 0 or
       info.paramCount != 2 or
       program.types.kindOf(info.receiver) != .Struct or
       program.names.get(program.symbols[info.symbol].name) != "opIndexPtr"
    {
        return false
    }

    let holder = ref program.symbols[program.types.structOf(info.receiver).symbol]
    let name   = program.names.get(holder.name)
    return program.names.get(program.symbols[spaceOf(program, holder)].name) == "Core" and (name == "Array" or name == "StaticArray")
}

// Returns whether a call receives something as an argument that it only reads.
func readsArgument(program: *const Program, inst: *const IrInst, index: u32)->bool
{
    let info = ref program.functions[program.owners[inst.a]]
    for i in info.paramCount where argumentOf(program, info, i) == index
    {
        let record = program.types.get(program.types.plainOf(program.params[info.firstParam + i].type))
        switch record.kind
        {
        case .Struct, .Record: return true
        case .Pointer:         return record.flags & .Const != .Zero
        default:               return false
        }
    }

    return false
}

// Returns whether a function is `opIndex` of a type of the runtime that gives each index a part of its own.
private func isIndexOf(program: *const Program, info: *const FunctionInfo, type: string)->bool
{
    return isMethodOf(program, info, type) and program.names.get(program.symbols[info.symbol].name) == "opIndex"
}

// Returns whether a function gives something of a part that a splitter gave: a row of a tile, or a tile of a run.
private func isInnerPart(program: *const Program, info: *const FunctionInfo)->bool
{
    return isIndexOf(program, info, "Tile") or
           isIndexOf(program, info, "TileRun") or
           isIndexOf(program, info, "RectRun")
}

// Returns whether a function gives the part of an index of a splitter, counted from the start.
private func isIndexedPart(program: *const Program, info: *const FunctionInfo)->bool
{
    return isIndexOf(program, info, "Parts") or
           isIndexOf(program, info, "Tiles") or
           isIndexOf(program, info, "Rects") or
           isIndexOf(program, info, "Lanes") or
           isIndexOf(program, info, "TileRuns") or
           isIndexOf(program, info, "RectRuns")
}

// Returns whether a function gives the part of an index, counted from the start or from the end.
private func isPartOf(program: *const Program, info: *const FunctionInfo)->bool
{
    return isIndexedPart(program, info) or
           (isMethodOf(program, info, "Parts") and program.names.get(program.symbols[info.symbol].name) == "fromEnd")
}

// Returns whether a function is a method of a type of the runtime.
func isMethodOf(program: *const Program, info: *const FunctionInfo, type: string)->bool
{
    if info.symbol == 0 or
       program.types.kindOf(info.receiver) != .Struct or
       moduleOf(program, info.unit) != RuntimeModule
    {
        return false
    }

    return program.names.get(program.symbols[program.types.structOf(info.receiver).symbol].name) == type
}

private func captureAt(function: *const StrictFunction, offset: u64)->maybe *const ClosureCapture => captureIn(function.program, function.info, offset)

// Returns the method of an interface that an instruction calls, when it promises to write nothing and lets nothing be written, or null.
private func quietMethodAt(function: *const StrictFunction, at: u32)->maybe *const FunctionInfo
    where result from function.program.functions
{
    let program = function.program
    for ref mark in program.marksOf(function.info.target).methods where mark.at == at
    {
        let method = ref program.functions[mark.function]
        // The type of the receiver of an interface does not tell whether the method is 'const'.
        // A method may take its receiver alone, and an array refuses an empty slice.
        for index in method.firstParam + 1 until method.firstParam + method.paramCount where canWrite(program, program.params[index].type)
        {
            return null
        }

        return method.never & .Writes != .Zero ? method : null
    }

    return null
}

// Returns whether the word at `offset` in a value belongs to a field that is a `const` view, which leads to nothing that can be written.
private func onlyReadsAt(program: *const Program, signatures: *const StrictSignatures, type: TypeId, offset: u64)->bool
{
    const MaxDepth = 8
    let types = ref program.types
    var inner = types.plainOf(type)
    var place = offset
    for _ in MaxDepth
    {
        if types.kindOf(inner) != .Struct and types.kindOf(inner) != .Record
        {
            return isConstView(program, inner) and not leadsToWrites(program, signatures, inner)
        }

        // Several fields are at one place in a union.
        let layout = types.structOf(inner)
        var found  = 0_u32
        var start  = 0_u64
        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            let field = ref types.fields[i]
            if place >= field.offset and place - field.offset < types.sizeOf(field.type)
            {
                if found != 0
                {
                    return false
                }

                found = field.type
                start = field.offset
            }
        }

        if found == 0
        {
            return false
        }

        inner  = isConstView(program, found) ? found : types.plainOf(found)
        place -= start
    }

    return false
}

// Returns whether a captured value is only read, and shows nothing that can be written.
private func isConstCapture(function: *const StrictFunction, offset: u64)->bool
{
    let program = function.program
    let capture = captureAt(function, offset)
    return capture != null and
           (capture.isAddress ? not (capture.flags & .Mutable) : isConstView(program, capture.type)) and
           not leadsToWrites(program, function.signatures, capture.type)
}

// Returns whether the type of a captured value lets the closure write what it shows.
private func canWriteCapture(program: *const Program, capture: *const ClosureCapture)->bool
{
    return capture.isAddress and capture.flags & .Mutable != .Zero or writesBelow(program, capture.type, 0)
}

// Returns the value that a closure captured at a place, or null.
func captureIn(program: *const Program, info: *const FunctionInfo, offset: u64)->maybe *const ClosureCapture
{
    for i in info.captureCount
    {
        let capture = program.closureCaptures.opIndexPtr(info.firstCapture + i)
        if offset >= capture.offset and
           offset < capture.offset + (capture.isAddress ? #sizeof(u64) : Math.max(program.types.sizeOf(capture.type), 1))
        {
            return capture
        }
    }

    return null
}

// Returns whether a closure only reads a variable, which shows a storage.
private func isLentView(function: *const StrictFunction, offset: u64)->bool
{
    let capture = captureAt(function, offset)
    let kind    = capture == null ? TypeKind.Void : function.program.types.kindOf(capture.type)
    return capture != null and
           capture.isLent and
           capture.offset == offset and
           (kind == .Slice or TypeTable.isAddress(kind))
}

func nameOfCapture(function: *const StrictFunction, offset: u64)->string
{
    let capture = captureAt(function, offset)
    return capture == null ? "" : function.program.names.get(capture.name)
}

// Returns whether every task can use a captured storage.
private func isSharedCapture(function: *const StrictFunction, offset: u64)->bool
{
    let capture = captureAt(function, offset)
    if capture == null
    {
        return false
    }

    let program = function.program
    if function.effects.isManyCapture(function.index, offset)
    {
        return true
    }

    let type = capture.isAddress ? capture.type : program.types.get(capture.type).element
    return capture.reduction != .Invalid or (capture.isAddress or TypeTable.isAddress(program.types.kindOf(capture.type))) and function.effects.isShareable(program, type)
}
