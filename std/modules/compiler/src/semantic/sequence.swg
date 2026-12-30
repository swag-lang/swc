#global internal
#global namespace Semantic

using Core

// Counts the elements of arrays, slices, texts and block pointers, and reads one or some of them.

// Returns whether an expression whose type accepts null is known when compiling, and is not null.
private func isPresent(body: *Body, node: NodeId)->bool
{
    let facts = saveFacts(body)
    let tried = beginAttempt(body.program)
    let value = evaluateConstant(body, node, Native.Invalid, 0)
    endAttempt(body.program, tried)
    restoreFacts(body, ref facts)
    return value.kind == .Data
}

// Returns the number of elements of a value or of an enum.
func countOf(body: *Body, value: Operand, node: NodeId)->Operand
{
    let record = deref body.typeOf(value.type)
    let kind   = record.kind
    if kind == .CString and value.isValue()
    {
        return countOf(body, viewCString(body, value, node), node)
    }

    if value.kind == .Type or kind == .Enum
    {
        if kind == .Enum
        {
            completeType(body.program, value.type)
            return Operand.constant(Native.IntegerLiteral, body.program.types.enumOf(value.type).memberCount)
        }

        return kind == .Array
               ? Operand.constant(Native.IntegerLiteral, elementCount(body, value.type))
               : rejectNonValue(body, value, node)
    }

    if kind == .Array
    {
        return Operand.constant(Native.IntegerLiteral, elementCount(body, value.type))
    }

    if TypeTable.isPair(kind) and not TypeTable.isDynamic(kind)
    {
        if value.kind == .Data
        {
            return Operand.constant(Native.IntegerLiteral, value.count)
        }

        if value.kind == .Place
        {
            return Operand.place(Native.U64, value.first, value.bits + 8)
        }

        return Operand.value(Native.U64, body.pair(value).second)
    }

    if TypeTable.isInteger(kind) and not TypeTable.isSigned(kind)
    {
        return convert(body, value, Native.U64, node)
    }

    let told = tellSpecial(body, value, "opCount", node)
    if told.kind != .Nothing
    {
        return told
    }

    return body.reject(.SemaErrInvalidCountofType, node, {"type", body.program.typeName(value.type)})
}

// Returns the `count` of a number, which is the number itself.
func countOfNumber(body: *Body, value: Operand, node: NodeId)->Operand
{
    let kind = body.kindOf(value.type)
    if not TypeTable.isInteger(kind) and kind != .IntegerLiteral
    {
        return body.reject(.SemaErrInvalidCountofType, node, {"type", body.program.typeName(value.type)})
    }

    if value.kind == .Constant and body.program.isNegative(value)
    {
        return body.reject(.SemaErrCountNegative, node, {"value", body.program.constantText(value)})
    }

    return settle(body, body.detach(value), node, true)
}

// Returns the number of elements of an array over all the dimensions written together.
private func elementCount(body: *Body, type: TypeId)->u64
{
    let record = body.typeOf(type)
    return record.flags & .Joined ? record.count * elementCount(body, record.element) : record.count
}

func bufferOf(body: *Body, value: Operand, node: NodeId)->Operand
{
    discard node
    let types  = ref body.program.types
    let record = deref types.get(value.type)
    if record.kind == .Array
    {
        let isConst = record.flags & .Const or not value.hasWritableElements()
        let type    = types.blockPointerTo(types.leafOf(value.type), isConst ? .Const : .Zero)
        let place   = isConst ? value : body.lent(value)
        return place.kind == .Data ? Operand.data(type, place.bits) : Operand.value(type, body.addressOf(place))
    }

    let isText   = record.kind == .CString
    let isString = record.kind == .String
    let element  = isString or isText ? Native.U8 : TypeTable.isDynamic(record.kind) ? Native.Void : record.element
    let isConst  = isString or isText or record.flags & .Const
    // A method table can be present without an object, even on a proven interface.
    let isInterface = record.kind == .Interface
    let isMaybe     = isInterface or types.get(provenType(body, value)).flags & .Maybe != .Zero
    let type        = types.blockPointerTo(element, (isConst ? TypeFlags.Const : .Zero) | (isMaybe ? TypeFlags.Maybe : .Zero))
    if value.kind == .Data
    {
        // A folded interface stores zero in place of the data offset when it has no object.
        return isInterface and value.bits == 0 ? Operand.constant(type, 0) : Operand.data(type, value.bits)
    }

    return Operand.value(type, isText ? body.scalar(value) : body.pair(value).first)
}

func evaluateIndex(body: *Body, node: NodeId)->Operand
{
    let isPlace = body.asksPlace
    let value   = evaluateIndexed(body, node)
    return value.isError() ? value : indexOf(body, value, node, isPlace)
}

// Evaluates the value whose element an expression gives.
func evaluateIndexed(body: *Body, node: NodeId)->Operand
{
    let subject = body.tree().slot(node, 0)
    body.asksPlace = false
    let value = evaluatePlace(body, subject)
    body.asksPlace = false
    return value.isValue() or value.isError() ? value : rejectNonValue(body, value, subject)
}

// Returns the element, or the part, of a value that an expression names.
func indexOf(body: *Body, value: Operand, node: NodeId, isPlace: bool)->Operand
{
    let tree = body.tree()
    if tree.kindOf(node) == .IndexListExpr
    {
        return indexList(body, value, node, isPlace)
    }

    let index      = tree.child(node, Slot.IndexExpr.Index)
    let isStructed = specialOwner(body.program, value) != Native.Invalid
    let isRange    = tree.kindOf(index) == .RangeExpr
    if isStructed
    {
        let found = isRange ? sliceSpecial(body, value, index, node) : indexSpecial(body, value, [index], node, isPlace)
        if found.kind != .Nothing
        {
            return found
        }
    }

    return isRange ? slice(body, value, index, node) : elementOf(body, value, index, node)
}

private func indexList(body: *Body, value: Operand, node: NodeId, isPlace: bool)->Operand
{
    let tree = body.tree()
    let list = tree.childList(node, Slot.IndexListExpr.Indices)
    var item = value
    if specialOwner(body.program, value) != Native.Invalid
    {
        let found = indexSpecial(body, value, list, node, isPlace)
        if found.kind != .Nothing
        {
            return found
        }
    }

    for index, i in list
    {
        if item.isError()
        {
            return item
        }

        let isJoined = body.typeOf(item.type).flags & .Joined
        let isLast   = i + 1 == list.count
        if not isJoined and not isLast and not isListed(body, item.type)
        {
            let kind = body.kindOf(body.typeOf(item.type).element)
            let id   = kind == .Array or kind == .Slice
                       ? DiagnosticId.SemaErrIndexNestedOneBracket
                       : DiagnosticId.SemaErrArrayNumDims
            let given = Format.toString("%", list.count)
            let count = Format.toString("%", i + 1)
            return body.reject(id, list[i + 1], {"value", given}, {"count", count})
        }

        item = elementOf(body, item, index, node)
    }

    return item
}

// Returns the distance between two values of type `type` side by side, or reports that it depends on itself.
func strideOf(body: *Body, type: TypeId, node: NodeId)->u64
{
    let program = body.program
    if program.types.kindOf(type) == .Struct
    {
        let layout = deref program.types.structOf(type)
        if layout.state == .Running or layout.isUnset
        {
            if not reportNeeds(program, layout.symbol)
            {
                body.report(.SemaErrCyclicDependency, node, {"sym", program.names.get(layout.name)})
            }

            return 1
        }

        completeType(program, type)
    }

    return body.sizeOf(type)
}

// Returns the bytes of a `cstring`, whose number is counted. One that is null has none.
func viewCString(body: *Body, value: Operand, node: NodeId)->Operand
{
    let program = body.program
    let flags   = program.types.get(value.type).flags & .Const
    let type    = program.types.sliceOf(Native.U8, flags)
    if value.kind == .Data and flags != .Zero
    {
        let data  = ref program.module.data
        var count = 0_u64
        while value.bits + count < data.count and data[value.bits + count] != 0
        {
            count += 1
        }

        return Operand.data(type, value.bits, count)
    }

    let address = body.scalar(value)
    let view    = Operand.value(program.types.blockPointerTo(Native.U8, .Const | .Maybe), address)
    return Operand.value(type, address, body.scalar(callLibrary(body, "lengthOf", [view], node)))
}

// Returns whether a type is the one of an array literal whose elements have different types.
func isListed(body: *Body, type: TypeId)->bool
{
    return body.kindOf(type) == .Record and body.typeOf(type).flags & .Listed != .Zero
}

// Returns an element of an array literal whose elements have different types, which a constant tells.
private func listedElement(body: *Body, value, index: Operand, node: NodeId)->Operand
{
    let place = indexValue(body, index, node)
    if place.isError()
    {
        return place
    }

    if place.kind != .Constant
    {
        return body.reject(.SemaErrExprNotConst, node)
    }

    let count = body.program.types.structOf(value.type).fieldCount
    if place.bits >= count
    {
        let limit = Format.toString("%", count)
        return body.reject(.SemaErrIndexOutOfRange, node, {"value", body.program.constantText(place)}, {"count", limit})
    }

    return fieldOf(body, value, body.program.names.intern(Format.toString("item%", place.bits)), node)
}

// Returns one element of an array, a slice, a string or a block pointer.
private func elementOf(body: *Body, whole: Operand, indexNode, node: NodeId)->Operand
{
    let program = body.program
    let value   = openCString(body, whole, node)
    let record  = deref body.typeOf(value.type)
    if isTooLarge(body, indexNode)
    {
        return body.reject(.SemaErrIndexTooLarge, indexNode)
    }

    let isDotted = body.tree().kindOf(indexNode) == .AutoMemberAccessExpr
    if isDotted and record.index == 0 and body.subjects.count == 0 and body.findReceiver() == 0
    {
        return body.reject(.SemaErrNotValueExpr, indexNode)
    }

    let index = evaluateValue(body, indexNode, record.kind == .Array ? record.index : 0)
    if index.isError()
    {
        return index
    }

    switch record.kind
    {
    case .Record where record.flags & .Listed:
        return listedElement(body, value, index, indexNode)

    case .BlockPointer where program.types.plainOf(record.element) == Native.Void:
        return rejectVoid(body, value, node)

    case .Array, .Slice, .String, .BlockPointer, .CString, .Variadic:
        break

    case .Pointer where record.flags & .Maybe and body.kindOf(record.element) == .Struct and not (value.flags & .Checked):
        break

    case .Pointer:
        return body.reject(.SemaErrPointerArithmeticValuePtr, node, {"type", program.typeName(value.type)})

    default:
        let place = record.kind == .Struct ? body.tree().slot(node, 0) : node
        return body.reject(.SemaErrTypeNotIndexable, place, {"type", program.typeName(value.type)})
    }

    let isLost = mayBeNull(record, value)
    if isLost and not isPresent(body, body.tree().slot(node, 0))
    {
        return body.reject(.SemaErrNullableIndex, body.tree().slot(node, 0), {"type", program.typeName(value.type)})
    }

    // An array declared with an enum refuses the values of another one.
    var position = index
    if record.kind == .Array and record.index != 0
    {
        let given = body.kindOf(index.type)
        if given == .Enum and program.types.plainOf(index.type) != record.index
        {
            let wanted = program.typeName(record.index)
            return body.reject(.SemaErrIndexEnumMismatch, indexNode, {"requested-type", wanted}, {"type", program.typeName(index.type)})
        }

        position.type = given == .Enum ? body.typeOf(record.index).element : index.type
    }

    let offset = indexValue(body, position, indexNode)
    if offset.isError()
    {
        return offset
    }

    let element    = sequenceElement(body, record)
    let size       = strideOf(body, element, node)
    let isPointer  = record.kind == .BlockPointer
    let isKnown    = offset.kind == .Constant
    let knownCount = record.kind == .Array ? record.count : value.count
    let hasCount   = record.kind == .Array or value.kind == .Data and not isPointer
    if isKnown and value.kind == .Data and hasCount and offset.bits >= knownCount
    {
        let count = Format.toString("%", knownCount)
        return body.reject(.SemaErrIndexOutOfRange, indexNode, {"value", program.constantText(index)}, {"count", count})
    }

    if isKnown and value.kind == .Data
    {
        return partOf(value, body.loadData(element, value.bits + offset.bits * size))
    }

    body.locate(node)
    var base:  Operand
    var count: IrValue = NoValue
    var flags: OperandFlags
    if record.kind == .Array
    {
        base  = body.placeOf(value)
        flags = value.flags & (OperandFlags.Mutable | .Let | .Constant | .Parameter | .Temporary | .Dotted)
        if value.hasWritableElements() and not isVector(body.program, value.type)
        {
            flags = value.flags & .Temporary | .Mutable
        }

        if record.flags & .Const
        {
            flags &= ~OperandFlags.Mutable
        }

        if record.flags & .Simd
        {
            // A lane of a computed vector can be named.
            flags &= ~OperandFlags.Temporary
        }
    }
    else
    {
        if isPointer
        {
            base = Operand.place(element, body.scalar(value))
        }
        else
        {
            let parts = body.pair(value)
            base  = Operand.place(element, parts.first)
            count = parts.second
        }

        if isPointer or record.kind == .CString
        {
            markRaw(body, .Index, node, base.first)
        }

        flags = record.kind == .String or record.kind == .Variadic or record.flags & .Const ? .Zero : .Mutable
    }

    let builder = ref body.builder
    if isKnown
    {
        // An index that an array does not have is only an error once the code runs.
        let isOutside = record.kind == .Array and offset.bits >= record.count
        if (count != NoValue or isOutside) and body.has(.BoundCheck)
        {
            let wanted = builder.constant(.I64, offset.bits)
            let limit  = count != NoValue ? count : builder.constant(.I64, record.count)
            checkIndex(body, wanted, limit, false, indexNode)
        }

        // The address of an element is a value of its own, as with an index that is not known: the analysis of
        // the values only takes a pointer for null where the access itself starts from it.
        var result = Operand.place(element, base.first, base.bits + offset.bits * size, flags)
        if record.kind != .Array and offset.bits != 0
        {
            result.first = builder.compute(.Add, .I64, base.first, builder.constant(.I64, result.bits))
            result.bits  = 0
        }

        body.lastElement = {result.first, NoValue, offset.bits, roomOf(record, value), size}
        return result
    }

    let number = body.scalar(offset)
    if not isPointer and
       record.kind != .CString and
       not body.has(.BoundCheck) and
       body.kindOf(position.type) == .S32
    {
        builder.markIndex(number)
    }

    if not isPointer and body.has(.BoundCheck)
    {
        let limit = count != NoValue ? count : builder.constant(.I64, record.count)
        checkIndex(body, number, limit, TypeTable.isSigned(body.kindOf(position.type)), indexNode)
    }

    let distance = size == 1 ? number : builder.compute(.Mul, .I64, number, builder.constant(.I64, size))
    let room     = roomOf(record, value)

    // A device finds the member that holds an array from what comes before the index: no offset can wait for the access.
    let isApart = body.program.machine.isDevice and base.bits != 0
    let start   = isApart ? builder.compute(.Add, .I64, base.first, builder.constant(.I64, base.bits)) : base.first
    let deferredOffset = isApart ? 0_u64 : base.bits
    let address = builder.markElement(builder.compute(.Add, .I64, start, distance), room, size, body.has(.BoundCheck), deferredOffset)
    let result  = Operand.place(element, address, deferredOffset, flags)
    body.lastElement = {result.first, number, 0, room, size}
    return result
}

// A read-only sequence of boxed values also lends read-only views of their payloads.
func sequenceElement(body: *Body, record: TypeRecord)->TypeId
{
    if record.kind == .String
    {
        return Native.U8
    }

    if record.flags & .Const
    {
        let types = ref body.program.types
        let leaf  = record.flags & .Joined ? types.leafOf(record.element) : record.element
        if types.kindOf(leaf) == .Any
        {
            return types.withFlags(record.element, .Const)
        }
    }

    return record.element
}

// Returns the number of elements that bounds the addresses of the elements of `value`, or zero when none does.
private func roomOf(record: TypeRecord, value: Operand)->u64
    => record.kind == .Array and not (value.flags & .Trailing) ? record.count : 0

// Returns an index as a 64-bit number, reporting a constant below zero.
func indexValue(body: *Body, value: Operand, node: NodeId)->Operand
{
    let kind = body.kindOf(value.type)
    if not TypeTable.isInteger(kind) and kind != .IntegerLiteral
    {
        return body.reject(.SemaErrIndexNotInt, node, {"type", body.program.typeName(value.type)})
    }

    if value.kind == .Constant
    {
        if body.program.isNegative(value)
        {
            return body.reject(.SemaErrIndexNegative, node, {"value", body.program.constantText(value)})
        }

        return Operand.constant(Native.U64, value.bits)
    }

    // A negative index becomes larger than any count.
    return Operand.value(Native.U64, resize(body, body.scalar(value), kind, .I64))
}

// Returns the bytes of a `cstring` that is not null, and any other value as it is.
private func openCString(body: *Body, value: Operand, node: NodeId)->Operand
{
    let record = body.typeOf(value.type)
    let isOpen = not (record.flags & .Maybe) or value.flags & .Checked
    return record.kind == .CString and isOpen ? viewCString(body, value, node) : value
}

// Reports an index in a pointer whose elements have no size.
private func rejectVoid(body: *Body, value: Operand, node: NodeId)->Operand
{
    let type = body.program.typeName(value.type)
    discard body.rejectToken(.SemaErrPointerArithmeticVoidPtr, node, {"type", type})
    body.report(.SemaNotePointerOperandHasType, body.tree().slot(node, 0), {"type", type})
    return Operand.error()
}

private func slice(body: *Body, whole: Operand, range, node: NodeId)->Operand
{
    var value     = openCString(body, whole, node)
    let program   = body.program
    let types     = ref program.types
    let tree      = body.tree()
    let record    = deref types.get(value.type)
    let isPointer = record.kind == .BlockPointer or record.kind == .Pointer
    if isPointer and types.plainOf(record.element) == Native.Void
    {
        return rejectVoid(body, value, node)
    }

    let isValid = record.kind == .Array or TypeTable.isPair(record.kind) and not TypeTable.isDynamic(record.kind) and record.kind != .Variadic or isPointer or record.kind == .CString
    if not isValid
    {
        return body.reject(.SemaErrTypeNotIndexable, node, {"type", program.typeName(value.type)})
    }

    if mayBeNull(record, value)
    {
        return body.reject(.SemaErrNullableIndex, body.tree().slot(node, 0), {"type", program.typeName(value.type)})
    }

    let lowNode     = tree.child(range, Slot.RangeExpr.Low)
    let highNode    = tree.child(range, Slot.RangeExpr.High)
    let isInclusive = tree.node(range).flags & NodeFlag.RangeInclusive != 0
    var shape       = isInclusive and highNode != 0 ? SliceShape.InclusiveEnd : .Zero
    var low         = Operand.constant(Native.U64, 0)
    var high        = Operand.nothing()
    if lowNode != 0
    {
        low = indexBound(body, lowNode, ref shape, .SignedStart)
    }

    if highNode != 0
    {
        high = indexBound(body, highNode, ref shape, .SignedEnd)
    }

    if low.isError() or high.isError()
    {
        return Operand.error()
    }

    let isString = record.kind == .String
    let element  = isString ? Native.U8 : record.element
    let isConst  = record.flags & .Const or record.kind == .Array and not value.hasWritableElements()
    let type     = isString ? Native.String : types.sliceOf(element, isConst ? .Const : .Zero)
    value = record.kind == .Array and not isConst ? body.lent(value) : value
    let size   = body.sizeOf(element)
    let isLong = record.kind == .Array or value.kind == .Data and not isPointer
    let known  = record.kind == .Array ? record.count : value.count
    if high.kind == .Nothing
    {
        if isPointer
        {
            return body.reject(.SemaErrTypeNotIndexable, node, {"type", program.typeName(value.type)})
        }

        high = isLong ? Operand.constant(Native.U64, known) : Operand.value(Native.U64, body.pair(value).second)
    }
    else if isInclusive
    {
        if low.kind == .Constant and high.kind == .Constant and low.bits > high.bits
        {
            return rejectRange(body, low, high, range)
        }

        if high.kind == .Constant
        {
            high = exclusiveConstantSliceEnd(body, high, highNode)
            if high.isError()
            {
                return high
            }
        }
    }

    if isPointer
    {
        // The callers of a function only know that a `*T` shows one value, so no reason of a trusted block is enough here.
        if record.kind == .Pointer and
           body.builder.isStrict and
           (high.kind != .Constant or high.bits > 1)
        {
            return body.reject(.StrictErrOneValue, node, {"type", program.typeName(value.type)})
        }

        markRaw(body, .Slice, node)
    }

    if low.kind == .Constant and high.kind == .Constant
    {
        if low.bits > high.bits
        {
            return rejectRange(body, low, high, range)
        }

        if isLong and value.kind == .Data and high.bits > known
        {
            let last = Format.toString("%", high.bits - (isInclusive ? 1_u64 : 0_u64))
            return body.reject(.SemaErrIndexOutOfRange, highNode, {"value", last}, {"count", Format.toString("%", known)})
        }

        if value.kind == .Data
        {
            return Operand.data(type, value.bits + low.bits * size, high.bits - low.bits)
        }
    }

    body.locate(node)
    let builder        = ref body.builder
    let first          = body.scalar(low)
    var last           = body.scalar(high)
    var base:  IrValue
    var limit: IrValue = NoValue
    if record.kind == .Array
    {
        base  = body.addressOf(value)
        limit = builder.constant(.I64, record.count)
    }
    else if isPointer
    {
        base = body.scalar(value)
    }
    else
    {
        let parts = body.pair(value)
        base  = parts.first
        limit = parts.second
    }

    if shape & .InclusiveEnd and high.kind != .Constant
    {
        last = exclusiveRuntimeSliceEnd(body, first, last, limit, shape, range)
    }

    if body.has(.BoundCheck)
    {
        if low.kind != .Constant or low.bits != 0
        {
            checkSlice(body, builder.compare(.LtU, .I64, last, first), first, last, limit, shape, range)
        }

        if limit != NoValue and highNode != 0
        {
            checkSlice(body, builder.compare(.LtU, .I64, limit, last), first, last, limit, shape, range)
        }
    }

    var count = builder.compute(.Sub, .I64, last, first)
    if not body.has(.BoundCheck)
    {
        // Nothing stops an inverted range, which is then empty.
        let isInverted = builder.compare(.LtU, .I64, last, first)
        count = builder.compute(.Select, .I64, builder.constant(.I64, 0), count, isInverted)
    }

    let distance = size == 1 ? first : builder.compute(.Mul, .I64, first, builder.constant(.I64, size))
    return Operand.value(type, builder.compute(.Add, .I64, base, distance), count)
}

private func indexBound(body: *Body, node: NodeId, shape: *SliceShape, signed: SliceShape)->Operand
{
    let value = evaluateValue(body, node)
    if TypeTable.isSigned(body.kindOf(value.type))
    {
        deref shape |= signed
    }

    return value.isError() ? value : indexValue(body, value, node)
}

// Converts a known included position to its following boundary.
func exclusiveConstantSliceEnd(body: *Body, high: Operand, node: NodeId)->Operand
{
    return high.bits == Swag.U64.Max
           ? body.reject(.SafetyErrIntegerOverflow, node)
           : Operand.constant(Native.U64, high.bits + 1)
}

func rejectRange(body: *Body, low, high: Operand, node: NodeId)->Operand
{
    let left  = body.program.constantText(low)
    let right = body.program.constantText(high)
    return body.reject(.SemaErrRangeInvalidBounds, node, {"left", left}, {"right", right})
}
