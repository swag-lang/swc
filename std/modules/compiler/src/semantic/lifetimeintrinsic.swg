#global internal
#global namespace Semantic

using Core

// Holds the values an intrinsic such as `Swag.drop(place, count)` works on, one after the other.
private struct ValueRange
{
    first:   Operand     // First value
    count:   IrValue = NoValue     // Number of values, or `NoValue` for one
    isWrong: bool        // An argument was wrong
    isOpen:  bool        // No type says that so many values are there
}

// Finds the values that `what`, and `count` when there is one, name.
//
// A pointer names what it points to. With a count, `ref array` names the elements of the array.
private func rangeOf(body: *Body, what, count, node: NodeId, isWritten: bool)->ValueRange
{
    let tree  = body.tree()
    let isRef = tree.kindOf(what) == .UnaryExpr and body.operatorOf(what) == .KwdRef

    // `ref name` only says where the first value goes.
    let subject = isWritten and isRef ? tree.child(what, Slot.UnaryExpr.Value) : 0_u32
    let local   = tree.kindOf(subject) == .Identifier ? body.findLocal(body.nameOf(subject)) : 0_u32
    let isUnset = local != 0 and body.locals[local - 1].isUnset
    if isUnset
    {
        body.locals[local - 1].isUnset = false
    }

    let value = isWritten ? evaluateTarget(body, what) : evaluate(body, what)
    if isUnset
    {
        body.locals[local - 1].isUnset = true
    }

    let record = deref body.typeOf(value.type)
    if value.isError()
    {
        return {isWrong: true}
    }

    if not TypeTable.isAddress(record.kind) or record.kind == .Function
    {
        let place = count != 0 ? rejectArgument(body, value, node) : checkTarget(body, value, what)
        return {first: place, isWrong: place.isError()}
    }

    if record.flags & .Const
    {
        discard rejectArgument(body, value, node)
        return {isWrong: true}
    }

    var element = record.element
    if count == 0
    {
        completeType(body.program, element)
        return {first: Operand.place(element, body.scalar(value), 0, .Mutable), isOpen: record.kind != .Pointer}
    }

    var most = record.kind == .Pointer ? 1_u64 : 0_u64
    if isRef and body.kindOf(element) == .Array
    {
        most    = body.typeOf(element).count
        element = body.typeOf(element).element
    }

    completeType(body.program, element)
    let address = body.scalar(value)
    let number  = convert(body, evaluateValue(body, count, Native.U64), Native.U64, count)
    return number.isError()
           ? {isWrong: true}
           : {
               first: Operand.place(element, address, 0, .Mutable),
               count: number.kind == .Constant and number.bits == 1 ? NoValue : body.scalar(number),
               isOpen: number.kind != .Constant or number.bits > most}
}

// Starts a loop over the values, and returns the current one.
private struct RangeLoop
{
    value:    Operand     // Current value
    last:     IrValue     // Address that follows the last one
    next:     u32         // Block that handles a value
    after:    u32         // Block that follows
    isSingle: bool        // There is only one value
}

private impl RangeLoop
{
    func start(body: *Body, range: *const ValueRange)->RangeLoop
    {
        if range.count == NoValue
        {
            return {value: range.first, isSingle: true}
        }

        let builder = ref body.builder
        let address = builder.newValue(.I64)
        let start   = body.addressOf(range.first)
        let size    = builder.compute(.Mul, .I64, range.count, builder.constant(.I64, body.sizeOf(range.first.type)))
        let result  = RangeLoop{
            value: Operand.place(range.first.type, address, 0, .Mutable),
            last: builder.compute(.Add, .I64, start, size),
            next: builder.addBlock(),
            after: builder.addBlock()}
        builder.copyTo(address, start)
        builder.branch(builder.compare(.Ne, .I64, address, result.last), result.next, result.after)
        builder.begin(result.next)
        return result
    }

    mtd finish(body: *Body)
    {
        if .isSingle
        {
            return
        }

        let builder = ref body.builder
        let address = .value.first
        builder.copyTo(address, builder.addressAt(address, body.sizeOf(.value.type)))
        builder.branch(builder.compare(.Ne, .I64, address, .last), .next, .after)
        builder.begin(.after)
    }
}

// Writes the code of `Swag.drop`, `Swag.postCopy` or `Swag.postMove`.
func lowerHookCall(body: *Body, hook: LifetimeFlags, node: NodeId)
{
    // The three nodes have the same slots.
    let tree  = body.tree()
    let range = rangeOf(body, tree.slot(node, 0), tree.slot(node, 1), node, false)
    if range.isWrong
    {
        return
    }

    let type = range.first.type
    if body.kindOf(type) == .Struct
    {
        // Computing its default value cannot depend on what a value of the type does.
        let layout = deref body.program.types.structOf(type)
        if layout.state == .Running or layout.isUnset
        {
            let owner = deref ref body.program.symbols[layout.symbol]
            if not reportNeeds(body.program, layout.symbol)
            {
                body.program.reportToken(owner.unit,
                                         .SemaErrCyclicDependency,
                                         owner.token,
                                         {"sym", body.program.names.get(owner.name)})
            }

            return
        }
    }

    if not (lifetimeOf(body.program, type) & hook) or range.first.kind != .Place
    {
        if hook == .Drop and range.first.kind == .Place
        {
            guardValues(body, ref range, node)
        }

        return
    }

    // The compiler ends each object itself, and copies or moves the ones that it writes: only what has no owner is left to these calls.
    body.locate(node)
    markRaw(body, .Object, node)
    var loop = RangeLoop.start(body, ref range)
    emitHook(body, hook, loop.value)
    if hook == .Drop
    {
        markChange(body, .Drop, loop.value, "Swag.drop")
        spoil(body, loop.value)
    }

    loop.finish(body)
    if hook == .Drop
    {
        // What a value holds can use a part of it until it ends.
        guardValues(body, ref range, node)
    }
}

// Asks the runtime whether these values can be written.
private func guardValues(body: *Body, range: *const ValueRange, node: NodeId)
{
    if guardsBorrows(body)
    {
        guardRange(body, body.addressOf(range.first), range.count, body.sizeOf(range.first.type), node)
    }
}

// Writes the code of `Swag.init(place, count)(values)`.
func lowerInit(body: *Body, node: NodeId)
{
    let program = body.program
    let tree    = body.tree()
    let what    = tree.child(node, Slot.IntrinsicInit.What)
    let list    = tree.childList(node, Slot.IntrinsicInit.Arguments)
    var range   = rangeOf(body, what, tree.child(node, Slot.IntrinsicInit.Count), node, true)
    if range.isWrong
    {
        for child in list
        {
            discard evaluateQuietly(body, child)
        }

        return
    }

    body.locate(node)
    if range.isOpen
    {
        markRaw(body, .Object, node)
    }
    else
    {
        markOverwrite(body, range.first, node)
    }

    if list.count == 0
    {
        let type = range.first.type
        if needsValue(body, type)
        {
            discard rejectDefault(body, type, what)
        }
        else if range.first.kind != .Place
        {
            // A variable held in registers.
            let place = body.addStorage(type)
            initialize(body, place)
            body.store(range.first, place)
        }
        else
        {
            guardValues(body, ref range, node)
            if range.count != NoValue and body.sizeOf(type) and not holdsDefaults(body, type)
            {
                let types   = ref body.program.types
                let builder = ref body.builder
                let size    = builder.compute(.Mul, .I64, range.count, builder.constant(.I64, body.sizeOf(type)))
                let start   = Operand.value(types.blockPointerTo(Native.U8), body.addressOf(range.first))
                discard callMemory(body, "fill", [start, Operand.constant(Native.U8, 0), Operand.value(Native.U64, size)], node)
            }
            else
            {
                var loop = RangeLoop.start(body, ref range)
                initialize(body, loop.value)
                loop.finish(body)
            }
        }

        markInitialized(body, what)
        return
    }

    // A value fills every element of an array.
    var count = 1_u64
    var type  = range.first.type
    while body.kindOf(type) == .Array
    {
        let record = deref body.typeOf(type)
        count *= record.count
        type  = record.element
    }

    if range.first.type != type
    {
        let builder = ref body.builder
        let factor  = builder.constant(.I64, count)
        range.count      = range.count == NoValue ? factor : builder.compute(.Mul, .I64, range.count, factor)
        range.first.type = type
    }

    let isStruct = body.kindOf(type) == .Struct
    var values: Array!{Operand}
    var isWhole  = not isStruct
    if list.count == 1 or not isStruct
    {
        let kind  = tree.kindOf(list[0])
        let isRaw = kind == .StructLiteral or kind == .StructInitializerList
        let field = isStruct and not isRaw ? fieldTypeOf(body, type, 0) : type
        values.add(evaluateGiven(body, list[0], field))
        let found = body.kindOf(values[0].type)
        isWhole = not isStruct or values[0].type == type or found == .Struct or found == .Record
    }

    let limit = isWhole ? 1_u64 : cast(u64, program.types.structOf(type).fieldCount)
    if list.count > limit
    {
        body.report(.SemaErrTooManyArguments, list[limit], {"sym", "Swag.init"}, {"what", countText(limit)}, {"value", Format.toString("%", list.count)})
        return
    }

    for i in values.count until list.count
    {
        values.add(evaluateGiven(body, list[i], fieldTypeOf(body, type, i)))
    }

    var isWrong = false
    for i in list.count
    {
        let isSingle = range.count == NoValue
        var value    = convert(body, values[i], isWhole ? type : fieldTypeOf(body, type, i), list[i])
        if not isSingle and not value.isError()
        {
            // Every element gets a copy of the same value.
            value       = body.detach(settleMove(body, value, list[i]))
            value.flags &= ~OperandFlags.Owned
        }

        isWrong   = isWrong or value.isError()
        values[i] = value
    }

    if isWrong
    {
        return
    }

    let layout = isWhole ? StructLayout{} : deref program.types.structOf(type)
    for i in cast(u64, values.count) until isWhole ? 0_u64 : cast(u64, layout.fieldCount)
    {
        let field = deref ref program.types.fields[layout.firstField + i]
        if field.init == 0 and not field.isLate and needsValue(body, field.type)
        {
            discard rejectDefault(body, type, what)
            return
        }
    }

    var loop = RangeLoop.start(body, ref range)
    if isWhole
    {
        discard give(body, loop.value, values[0], list[0])
    }
    else
    {
        initialize(body, loop.value)
        for i in values.count
        {
            let field = deref ref program.types.fields[layout.firstField + i]
            discard give(body, Operand.place(field.type, loop.value.first, loop.value.bits + field.offset, .Mutable), values[i], list[i])
        }
    }

    loop.finish(body)
    markInitialized(body, what)
}

private func fieldTypeOf(body: *Body, type: TypeId, index: u64)->TypeId
{
    let layout = deref body.program.types.structOf(type)
    return index < layout.fieldCount ? body.program.types.fields[layout.firstField + index].type : Native.Invalid
}

// Remembers that a variable declared without a value received one.
private func markInitialized(body: *Body, node: NodeId)
{
    let tree  = body.tree()
    let isRef = tree.kindOf(node) == .UnaryExpr and body.operatorOf(node) == .KwdRef
    markAssigned(body, pathOf(body, isRef ? tree.child(node, Slot.UnaryExpr.Value) : node))
}
