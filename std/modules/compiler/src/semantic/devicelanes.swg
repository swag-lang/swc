#global internal
#global namespace Semantic

using Core

// ------------------------------------------------------------------------------------------------
// Vectors of a device
//
// A target with [[Compiler.CodeTarget.hasLanes]] computes on whole vectors, whose types tell their lanes. A vector of
// the program still lives in memory: each operation reads its operands as values and writes its result in a variable,
// which the optimizer replaces by that value.

// Adds an operation on numbers of type `type`, on each lane when it is a vector.
private func emitEach(body: *Body, op: IrOp, type: IrType, a: IrValue, b = NoValue, c = NoValue)->IrValue
{
    return emitDeviceLanes(ref body.builder, op, type, a, b, c)
}

// The same lane operations also serve independent generated range kernels.
func emitDeviceLanes(builder: *FunctionBuilder, op: IrOp, type: IrType, a: IrValue, b = NoValue, c = NoValue)->IrValue
{
    if not hasLanes(type)
    {
        return builder.compute(op, type, a, b, c != NoValue ? cast(u64, c) : 0_u64)
    }

    let result = builder.newValue(type)
    builder.emit({op: .Each, type: type, dst: result, a: a, b: b != NoValue ? b : a, imm: c != NoValue ? c : a, detail: cast(u8, op)})
    return result
}

// Calls a function of the device, whose result has type `type`.
func emitDevice(body: *Body, call: IrDeviceCall, type: IrType, arguments: [..] const IrValue)->IrValue
{
    let builder = ref body.builder
    let first   = cast(u32, builder.target.arguments.count)
    let result  = type == .Void ? NoValue : builder.newValue(type)
    builder.target.arguments.add(arguments)
    builder.emit({op: call < FirstDeviceEffect ? IrOp.Compute : .Device, type: type, dst: result, a: NoValue, b: first, imm: arguments.count, detail: cast(u8, call)})
    return result
}

// Returns the type of a vector as a value, or `Void` when a device has none.
func laneTypeOf(shape: VectorShape)->IrType => vectorTypeOf(shape.machine, cast(u32, shape.count))

// Returns whether the operations on a vector take it as a value, as a device does.
//
// A device has no type for some vectors. They then stay in memory, as on a processor: only what runs at compile time can
// do it, and [[refuseReached]] reports the others.
func usesLanes(body: *Body, shape: VectorShape, node: NodeId)->bool
{
    if not body.program.machine.hasLanes
    {
        return false
    }

    if laneTypeOf(shape) != .Void
    {
        return true
    }

    if body.builder.target.refused == 0
    {
        body.program.refusals.add({body.unit, node, shape.type})
        body.builder.target.refused = cast(u32, body.program.refusals.count)
    }

    return false
}

// Reports what a device does not have in the functions that it runs: `functions`, and those that they call.
func refuseReached(program: *Program, functions: [..] const u32)
{
    if program.refusals.isEmpty()
    {
        return
    }

    var isKnown: BitArray
    isKnown.resize(program.module.functions.count)
    var pending: Array!{u32}
    pending.add(functions)
    while not pending.isEmpty()
    {
        let index = pending.popBack()
        if isKnown[index]
        {
            continue
        }

        isKnown.set(index, true)
        let function = ref program.module.functions[index]
        if function.refused != 0
        {
            let refusal = program.refusals[function.refused - 1]
            program.report(refusal.unit, .SemaErrNotSupported, refusal.node, {"what", Format.toString("'%' in a shader, whose vectors have 2 to 4 lanes of 32 bits", program.typeName(refusal.type))})
        }

        for ref inst in function.code where inst.op == .Call
        {
            pending.add(inst.a)
        }
    }
}

// Reads a vector as one value.
func laneValue(body: *Body, value: Operand)->IrValue
{
    let shape = shapeOf(body, value.type)
    let type  = laneTypeOf(shape)
    if value.kind != .Data
    {
        let place = body.placeOf(value)
        return body.builder.load(type, place.first, place.bits)
    }

    // The most common lane fills the vector, and the others are written in it.
    let first  = body.loadData(shape.lane, value.bits)
    var result = body.builder.constant(type, body.machineBits(first))
    for i in 1 until shape.count
    {
        let lane = body.loadData(shape.lane, value.bits + i * 4)
        if lane.bits != first.bits
        {
            result = insertLane(body, type, result, cast(u32, i), body.scalar(lane))
        }
    }

    return result
}

// Reads a vector, or fills one with a number that already has the type of its lanes.
private func spreadValue(body: *Body, shape: VectorShape, value: Operand)->IrValue
{
    if isVector(body.program, value.type)
    {
        return laneValue(body, value)
    }

    let type = laneTypeOf(shape)
    return value.kind == .Constant
           ? body.builder.constant(type, body.machineBits(value))
           : body.builder.compute(.Spread, type, body.scalar(value))
}

// Keeps a value as a vector of the program.
func keepLanes(body: *Body, type: TypeId, value: IrValue)->Operand
{
    let result = body.addStorage(type)
    body.builder.store(laneTypeOf(shapeOf(body, type)), result.first, result.bits, value)
    return vectorAt(type, body.addressOf(result))
}

// Makes a vector whose lanes are all `lane`.
func fillDeviceLanes(body: *Body, shape: VectorShape, lane: Operand)->Operand => keepLanes(body, shape.type, spreadValue(body, shape, lane))

private func insertLane(body: *Body, type: IrType, vector: IrValue, lane: u32, value: IrValue)->IrValue
{
    let result = body.builder.newValue(type)
    body.builder.emit({op: .Insert, type: type, dst: result, a: vector, b: value, detail: lane})
    return result
}

private func extractLane(body: *Body, type: IrType, vector: IrValue, lane: u32)->IrValue
{
    let result = body.builder.newValue(type)
    body.builder.emit({op: .Extract, type: type, dst: result, a: vector, b: NoValue, detail: lane})
    return result
}

private func shuffleLanes(body: *Body, type: IrType, a, b: IrValue, lanes: u32)->IrValue
{
    let result = body.builder.newValue(type)
    body.builder.emit({op: .Shuffle, type: type, dst: result, a: a, b: b, detail: lanes})
    return result
}

// Copies a vector.
func storeDeviceVector(body: *Body, target, value: Operand)
{
    body.builder.store(laneTypeOf(shapeOf(body, target.type)), target.first, target.bits, laneValue(body, value))
}

// Returns what is at `offset` in a value.
private func partOf(body: *Body, value: Operand, type: TypeId, offset: u64)->Operand
{
    return value.kind == .Data ? body.loadData(type, value.bits + offset) : Operand.place(type, value.first, value.bits + offset)
}

// Copies a value as its type describes it, for each access of the code to have the type of what it reads.
//
// `source` is a place or a constant.
func copyFields(body: *Body, target, source: Operand)
{
    const MaxElements = 16_u64
    let types  = ref body.program.types
    let kind   = types.storageKind(target.type)
    let record = deref body.typeOf(target.type)
    if isVector(body.program, target.type) and laneTypeOf(shapeOf(body, target.type)) != .Void
    {
        storeDeviceVector(body, target, source)
    }
    else if kind == .Array and record.count <= MaxElements
    {
        let size = body.sizeOf(record.element)
        for i in record.count
        {
            copyFields(body, partOf(body, target, record.element, i * size), partOf(body, source, record.element, i * size))
        }
    }
    else if (kind == .Struct or kind == .Record) and not hasSharedPlaces(body, target.type)
    {
        let layout = deref types.structOf(target.type)
        for i in layout.fieldCount
        {
            let field = types.fields[layout.firstField + i]
            copyFields(body, partOf(body, target, field.type, field.offset), partOf(body, source, field.type, field.offset))
        }
    }
    else if body.isAggregate(target.type) or body.isPair(target.type)
    {
        let place = body.placeOf(source)
        body.builder.copyMemory(target.first, target.bits, place.first, place.bits, body.sizeOf(target.type))
    }
    else
    {
        body.builder.store(body.irType(target.type), target.first, target.bits, body.scalar(source))
    }
}

// Returns whether two fields of a structure are at the same place.
private func hasSharedPlaces(body: *Body, type: TypeId)->bool
{
    let types  = ref body.program.types
    let layout = deref types.structOf(type)
    var end    = 0_u64
    for i in layout.fieldCount
    {
        let field = types.fields[layout.firstField + i]
        if field.offset < end
        {
            return true
        }

        end = field.offset + body.sizeOf(field.type)
    }

    return false
}

// ------------------------------------------------------------------------------------------------
// Operators

// Applies an arithmetic or bitwise operator to each lane. The operands have the type of the vector or of its lanes.
func applyDeviceLanes(body: *Body, operator: TokenKind, shape: VectorShape, left, right: Operand)->Operand
{
    let isFloat = shape.isFloat
    var op: IrOp
    switch operator
    {
    case .SymPlus:      op = isFloat ? .AddF : .Add
    case .SymMinus:     op = isFloat ? .SubF : .Sub
    case .SymAsterisk:  op = isFloat ? .MulF : .Mul
    case .SymSlash:     op = isFloat ? .DivF : shape.isSigned ? .DivS : .DivU
    case .SymPercent:   op = shape.isSigned ? .RemS : .RemU
    case .SymAmpersand: op = .And
    case .SymPipe:      op = .Or
    default:            op = .Xor
    }

    let first  = spreadValue(body, shape, left)
    let second = spreadValue(body, shape, right)
    return keepLanes(body, shape.type, emitEach(body, op, laneTypeOf(shape), first, second))
}

// Applies `-` or `~` to each lane.
func applyUnaryDeviceLanes(body: *Body, operator: TokenKind, shape: VectorShape, value: Operand)->Operand
{
    let op: IrOp = operator == .SymTilde ? .Not : shape.isFloat ? .NegF : .Neg
    return keepLanes(body, shape.type, emitEach(body, op, laneTypeOf(shape), laneValue(body, value)))
}

// Shifts each lane by the same number of bits. One that is too large leaves only the sign.
func shiftDeviceLanes(body: *Body, isLeft: bool, shape: VectorShape, value, count: Operand)->Operand
{
    let builder  = ref body.builder
    let type     = laneTypeOf(shape)
    let op: IrOp = isLeft ? .Shl : shape.isSigned ? .ShrS : .ShrU
    let lanes    = laneValue(body, value)
    let last     = builder.constant(.I32, shape.bits - 1)
    if count.kind == .Constant
    {
        let isIn = count.bits < shape.bits
        return keepLanes(body,
                         shape.type,
                         isIn or op == .ShrS
                         ? emitEach(body, op, type, lanes, builder.constant(type, isIn ? count.bits : shape.bits - 1))
                         : builder.constant(type, 0))
    }

    let amount  = resize(body, body.scalar(count), body.kindOf(count.type), .I32)
    let least   = emitDevice(body, .MinU, .I32, [amount, last])
    let shifted = emitEach(body, op, type, lanes, builder.compute(.Spread, type, least))
    if op == .ShrS
    {
        return keepLanes(body, shape.type, shifted)
    }

    let isIn = builder.compare(.LeU, .I32, amount, last)
    let kept = builder.compute(.Select, .I32, builder.constant(.I32, Swag.U32.Max), builder.constant(.I32, 0), isIn)
    return keepLanes(body, shape.type, emitEach(body, .And, type, shifted, builder.compute(.Spread, type, kept)))
}

// Compares each lane. Those of the result have all their bits where it holds.
func compareDeviceLanes(body: *Body, operator: TokenKind, shape: VectorShape, left, right: Operand)->Operand
{
    let isFloat  = shape.isFloat
    let isTurned = operator == .SymGreater or operator == .SymGreaterEqual
    var op: IrOp
    switch operator
    {
    case .SymEqualEqual:        op = isFloat ? .EqF : .Eq
    case .SymBangEqual:         op = isFloat ? .NeF : .Ne
    case .SymLess, .SymGreater: op = isFloat ? .LtF : shape.isSigned ? .LtS : .LtU
    default: op = isFloat ? .LeF : shape.isSigned ? .LeS : .LeU
    }

    let mask   = maskShape(body, shape)
    let first  = spreadValue(body, shape, left)
    let second = spreadValue(body, shape, right)
    return keepLanes(body, mask.type, emitEach(body, op, laneTypeOf(mask), isTurned ? second : first, isTurned ? first : second))
}

// ------------------------------------------------------------------------------------------------
// Construction

// Builds a vector from numbers and from vectors that give all their lanes.
func joinDeviceVector(body: *Body, type: TypeId, parts: [..] const Operand)->Operand
{
    let shape   = shapeOf(body, type)
    let machine = laneTypeOf(shape)
    var result  = body.builder.constant(machine, 0)
    var at      = 0_u32
    for part in parts
    {
        if not isVector(body.program, part.type)
        {
            result = insertLane(body, machine, result, at, body.scalar(part))
            at     += 1
            continue
        }

        let count = cast(u32, body.typeOf(part.type).count)
        var lanes = 0_u32
        for i in cast(u32, shape.count)
        {
            let isGiven = i >= at and i < at + count
            lanes |= (isGiven ? i - at + cast(u32, shape.count) : i) << (4 * i)
        }

        result = shuffleLanes(body, machine, result, laneValue(body, part), lanes)
        at     += count
    }

    return keepLanes(body, type, result)
}

// Copies the lanes of a vector that `lanes` tells, four bits for each one.
func pickDeviceLanes(body: *Body, type: TypeId, value: Operand, lanes: u32)->Operand
{
    let source = laneValue(body, value)
    return keepLanes(body, type, shuffleLanes(body, laneTypeOf(shapeOf(body, type)), source, source, lanes))
}

// Converts each lane to the type of those of `target`, or returns `Nothing` when a device has no operation for it.
func convertDeviceLanes(body: *Body, value: Operand, target: TypeId)->Operand
{
    let from = shapeOf(body, value.type)
    let into = shapeOf(body, target)
    let type = laneTypeOf(into)
    if value.kind == .Data or laneTypeOf(from) == .Void or type == .Void
    {
        return Operand.nothing()
    }

    let op: IrOp = from.isFloat == into.isFloat
                   ? .Copy
                   : into.isFloat
                   ? (from.isSigned ? .IntToFloatS : .IntToFloatU)
                   : into.isSigned ? .FloatToIntS : .FloatToIntU
    let lanes = laneValue(body, value)
    return keepLanes(body, target, op == .Copy ? lanes : emitEach(body, op, type, lanes))
}

// ------------------------------------------------------------------------------------------------
// Functions

// Computes a function on numbers, or on vectors lane by lane. `type` is the one of the operands and of the result.
func deviceNumber(body: *Body, kind: IntrinsicKind, type: IrType, isSigned: bool, values: [..] const IrValue)->IrValue
{
    let builder = ref body.builder
    let isFloat = laneOf(type) == .F32 or type == .F64
    switch kind
    {
    case .Min:
        return emitDevice(body, isFloat ? .MinF : isSigned ? .MinS : .MinU, type, values)

    case .Max:
        return emitDevice(body, isFloat ? .MaxF : isSigned ? .MaxS : .MaxU, type, values)

    case .Abs:
        return emitDevice(body, isFloat ? .AbsF : .AbsS, type, values)

    case .Sqrt:
        return emitEach(body, .SqrtF, type, values[0])

    case .Floor:
        return emitEach(body, .FloorF, type, values[0])

    case .Ceil:
        return emitEach(body, .CeilF, type, values[0])

    case .Trunc:
        return emitEach(body, .TruncF, type, values[0])

    case .Round:
        return emitEach(body, .RoundF, type, values[0])

    case .FusedMulAdd:
        return emitEach(body, .MulAddF, type, values[0], values[1], values[2])

    case .MulAdd:
        return emitEach(body, .AddF, type, emitEach(body, .MulF, type, values[0], values[1]), values[2])

    case .Sin:
        return emitDevice(body, .Sin, type, values)

    case .Cos:
        return emitDevice(body, .Cos, type, values)

    case .Tan:
        return emitDevice(body, .Tan, type, values)

    case .ASin:
        return emitDevice(body, .ASin, type, values)

    case .ACos:
        return emitDevice(body, .ACos, type, values)

    case .ATan:
        return emitDevice(body, .ATan, type, values)

    case .ATan2:
        return emitDevice(body, .ATan2, type, values)

    case .Sinh:
        return emitDevice(body, .SinH, type, values)

    case .Cosh:
        return emitDevice(body, .CosH, type, values)

    case .Tanh:
        return emitDevice(body, .TanH, type, values)

    case .Pow:
        return emitDevice(body, .Pow, type, values)

    case .Exp:
        return emitDevice(body, .Exp, type, values)

    case .Exp2:
        return emitDevice(body, .Exp2, type, values)

    case .Log:
        return emitDevice(body, .Log, type, values)

    case .Log2:
        return emitDevice(body, .Log2, type, values)

    case .Log10:
        let scale = builder.constant(type, cast #bit (u32, 0.4342944819032518_f32))
        return emitEach(body, .MulF, type, emitDevice(body, .Log, type, values), scale)

    case .CountOnes:
        return emitEach(body, .CountOnes, type, values[0])

    case .TrailingZeros:
        return emitEach(body, .TrailingZeros, type, values[0])

    case .LeadingZeros:
        return emitEach(body, .LeadingZeros, type, values[0])

    case .ByteSwap:
        return emitEach(body, .SwapBytes, type, values[0])

    case .Rol, .Ror:
        let mask  = builder.constant(type, 31)
        let count = emitEach(body, .And, type, values[1], mask)
        let back  = emitEach(body, .And, type, emitEach(body, .Neg, type, count), mask)
        let left  = emitEach(body, .Shl, type, values[0], kind == .Rol ? count : back)
        let right = emitEach(body, .ShrU, type, values[0], kind == .Rol ? back : count)
        return emitEach(body, .Or, type, left, right)

    default:
        return NoValue
    }
}

// Calls a function on numbers with vectors, or with numbers that stand for all the lanes.
func lowerDeviceNumbers(body: *Body, kind: IntrinsicKind, shape: VectorShape, values: *const Array!{Operand})->Operand
{
    var arguments: Array!{IrValue}
    for value, i in values
    {
        let isTurn = i == 1 and (kind == .Rol or kind == .Ror)
        arguments.add(isTurn
                      ? body.builder.compute(.Spread, laneTypeOf(shape), resize(body, body.scalar(value), body.kindOf(value.type), .I32))
                      : spreadValue(body, shape, value))
    }

    return keepLanes(body, shape.type, deviceNumber(body, kind, laneTypeOf(shape), shape.isSigned, arguments.toSlice()))
}

// Lowers a function that only works on vectors.
func lowerDeviceVector(body: *Body, kind: IntrinsicKind, node: NodeId, list: [..] const u32, given: Operand)->Operand
{
    let builder = ref body.builder
    let shape   = shapeOf(body, given.type)
    let type    = laneTypeOf(shape)
    let isMask  = not shape.isFloat and not shape.isSigned

    // The next arguments can change what the first one names.
    let isLast = list.count == 1 or not actsBetween(body, list[0], list[list.count - 1])
    let value  = isLast ? given : heldVector(body, given)
    switch kind
    {
    case .VecDot, .VecCross where shape.isFloat and (kind == .VecDot or shape.count == 3):
        let other = convert(body, evaluateValue(body, list[1], shape.type), shape.type, list[1], {role: .Argument, index: 2})
        if other.isError()
        {
            return other
        }

        body.locate(node)
        let both = [laneValue(body, value), laneValue(body, other)]
        return kind == .VecDot
               ? Operand.value(shape.lane, emitDevice(body, .Dot, .F32, both))
               : keepLanes(body, shape.type, emitDevice(body, .Cross, type, both))

    case .VecLength where shape.isFloat:
        body.locate(node)
        return Operand.value(shape.lane, emitDevice(body, .Length, .F32, [laneValue(body, value)]))

    case .VecNormalized where shape.isFloat:
        body.locate(node)
        return keepLanes(body, shape.type, emitDevice(body, .Normalize, type, [laneValue(body, value)]))

    case .VecAny, .VecAll where isMask:
        body.locate(node)
        return Operand.value(Native.Bool, emitDevice(body, kind == .VecAny ? .Any : .All, .I8, [laneValue(body, value)]))

    case .VecMask where isMask:
        body.locate(node)
        let lanes = laneValue(body, value)
        var result: IrValue
        for i in cast(u32, shape.count)
        {
            let lane = extractLane(body, .I32, lanes, i)
            let sign = builder.compute(.ShrU, .I32, lane, builder.constant(.I32, 31))
            let bit  = builder.compute(.Shl, .I32, sign, builder.constant(.I32, i))
            result = i == 0 ? bit : builder.compute(.Or, .I32, result, bit)
        }

        return Operand.value(Native.U32, result)

    case .VecSelect where isMask:
        let yes = body.detach(evaluateValue(body, list[1]))
        if yes.isError() or not isVector(body.program, yes.type)
        {
            return yes.isError() ? yes : rejectArgument(body, yes, node)
        }

        let kept = shapeOf(body, yes.type)
        let no   = convert(body, evaluateValue(body, list[2], yes.type), yes.type, list[2], {role: .Argument, index: 3})
        if no.isError() or laneTypeOf(kept) == .Void or maskShape(body, kept).type != value.type
        {
            return no.isError() ? no : rejectArgument(body, value, node)
        }

        body.locate(node)
        return keepLanes(body, yes.type, emitEach(body, .Select, laneTypeOf(kept), laneValue(body, yes), laneValue(body, no), laneValue(body, value)))

    case .VecReduceAdd, .VecReduceMin, .VecReduceMax:
        return reduceDeviceLanes(body, kind, shape, value, node)

    case .VecReduceAnd, .VecReduceOr, .VecReduceXor where not shape.isFloat:
        return reduceDeviceLanes(body, kind, shape, value, node)

    default:
        return rejectArgument(body, value, node)
    }
}

private func reduceDeviceLanes(body: *Body, kind: IntrinsicKind, shape: VectorShape, value: Operand, node: NodeId)->Operand
{
    let builder = ref body.builder
    body.locate(node)
    let lanes  = laneValue(body, value)
    let type   = shape.machine
    var result = extractLane(body, type, lanes, 0)
    for i in 1 until cast(u32, shape.count)
    {
        let lane = extractLane(body, type, lanes, i)
        switch kind
        {
        case .VecReduceAdd: result = builder.compute(shape.isFloat ? .AddF : .Add, type, result, lane)
        case .VecReduceMin: result = deviceNumber(body, .Min, type, shape.isSigned, [result, lane])
        case .VecReduceMax: result = deviceNumber(body, .Max, type, shape.isSigned, [result, lane])
        case .VecReduceAnd: result = builder.compute(.And, type, result, lane)
        case .VecReduceOr:  result = builder.compute(.Or, type, result, lane)
        default: result = builder.compute(.Xor, type, result, lane)
        }
    }

    return Operand.value(shape.lane, result)
}
