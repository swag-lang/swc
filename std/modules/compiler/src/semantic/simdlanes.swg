#global internal
#global namespace Semantic

using Core

// Most lanes that a vector can have for them to be named.
private const NamedLanes = 4_u64

// ------------------------------------------------------------------------------------------------
// Lanes
//
// A vector of 8 or 12 bytes has no register of its own size. Its lanes are computed one by one, as scalars that the
// optimizer keeps in registers, and nothing is read past its end.

// Returns the lanes of a vector as scalars of their own, which later writes to the vector do not change.
private func lanesOf(body: *Body, value: Operand)->Array!{Operand}
{
    let record = deref body.typeOf(value.type)
    let size   = body.sizeOf(record.element)
    var result: Array!{Operand}
    result.reserve(record.count)
    for i in record.count
    {
        let offset = value.bits + i * size
        result.add(value.kind == .Data ? body.loadData(record.element, offset) : body.detach(Operand.place(record.element, value.first, offset)))
    }

    return result
}

// Returns the lanes of a vector, or the same scalar for each lane. It already has the type of the lanes.
private func spreadLanes(body: *Body, value: Operand, count: u64)->Array!{Operand}
{
    if isVector(body.program, value.type)
    {
        return lanesOf(body, value)
    }

    var result: Array!{Operand}
    let lane = body.detach(value)
    for _ in count
    {
        result.add(lane)
    }

    return result
}

// Makes a vector from its lanes, which is a constant when they all are.
private func joinLanes(body: *Body, type: TypeId, lanes: *const Array!{Operand})->Operand
{
    let record  = deref body.typeOf(type)
    let size    = body.sizeOf(record.element)
    var isKnown = true
    for ref lane in lanes
    {
        if lane.isError()
        {
            return Operand.error()
        }

        isKnown = isKnown and lane.kind == .Constant
    }

    if isKnown
    {
        let offset = body.program.addData(record.size, record.align)
        for lane, i in lanes
        {
            body.storeData(offset + i * size, lane)
        }

        return Operand.data(type, offset)
    }

    let result = body.addStorage(type)
    storeLanes(body, result, lanes)
    return result
}

// Makes a vector whose lanes are all `lane`.
func fillLanes(body: *Body, shape: VectorShape, lane: Operand)->Operand
{
    let lanes = spreadLanes(body, lane, shape.count)
    return joinLanes(body, shape.type, ref lanes)
}

private func storeLanes(body: *Body, target: Operand, lanes: *const Array!{Operand})
{
    let lane = body.typeOf(target.type).element
    let size = body.sizeOf(lane)
    for value, i in lanes
    {
        body.store(Operand.place(lane, target.first, target.bits + i * size), value)
    }
}

// Writes a vector of 8 or 12 bytes. All its lanes are read before the first one is written.
func storeSmallVector(body: *Body, target, value: Operand)
{
    let lanes = lanesOf(body, value)
    storeLanes(body, target, ref lanes)
}

// ------------------------------------------------------------------------------------------------
// Operators

// Applies an arithmetic or bitwise operator to each lane. The operands have the type of the vector or of its lanes.
func applyLanes(body: *Body, operator: TokenKind, shape: VectorShape, left, right: Operand, node, leftNode, rightNode: NodeId)->Operand
{
    // The lanes wrap, as those of the other vectors.
    let isWrapped = not shape.isFloat and (operator == .SymPlus or operator == .SymMinus or operator == .SymAsterisk)
    let first     = spreadLanes(body, left, shape.count)
    let second    = spreadLanes(body, right, shape.count)
    var result: Array!{Operand}
    for i in shape.count
    {
        let value = applyBinary(body, operator, isWrapped ? NodeModifier.Wrap : 0, first[i], second[i], node, leftNode, rightNode)
        if value.isError()
        {
            return value
        }

        result.add(value)
    }

    return joinLanes(body, shape.type, ref result)
}

// Applies `-` or `~` to each lane.
func applyUnaryLanes(body: *Body, operator: TokenKind, shape: VectorShape, value: Operand, node: NodeId)->Operand
{
    if operator == .SymTilde
    {
        let ones = Operand.constant(shape.lane, canonicalBits(body.kindOf(shape.lane), Swag.U64.Max))
        return applyLanes(body, .SymCircumflex, shape, value, ones, node, node, node)
    }

    if not shape.isFloat
    {
        return applyLanes(body, .SymMinus, shape, Operand.constant(shape.lane, 0), value, node, node, node)
    }

    var lanes = lanesOf(body, value)
    for ref lane in lanes
    {
        deref lane = lane.kind == .Constant
                     ? Operand.float(shape.lane, -lane.toFloat())
                     : Operand.value(shape.lane, body.builder.compute(.NegF, shape.machine, body.scalar(deref lane)))
    }

    return joinLanes(body, shape.type, ref lanes)
}

// Shifts each lane by the same number of bits. One that is too large leaves only the sign.
func shiftLanes(body: *Body, isLeft: bool, shape: VectorShape, value, count: Operand)->Operand
{
    let builder = ref body.builder
    let type    = shape.machine
    let op      = isLeft ? IrOp.Shl : shape.isSigned ? .ShrS : .ShrU
    let isSign  = op == .ShrS
    let width   = builder.constant(.I64, shape.bits)
    let wide    = resize(body, body.scalar(count), body.kindOf(count.type), .I64)
    let isIn    = builder.compare(.LtU, .I64, wide, width)
    let last    = builder.constant(.I64, shape.bits - 1)
    let amount  = builder.compute(.Truncate, type, builder.compute(.Select, .I64, wide, last, isIn))
    var lanes   = lanesOf(body, value)
    for ref lane in lanes
    {
        let shifted = builder.compute(op, type, body.scalar(deref lane), amount)
        deref lane = Operand.value(shape.lane, isSign ? shifted : builder.compute(.Select, type, shifted, builder.constant(type, 0), isIn))
    }

    return joinLanes(body, shape.type, ref lanes)
}

// Compares each lane. Those of the result have all their bits where it holds.
func compareLanes(body: *Body, operator: TokenKind, shape: VectorShape, left, right: Operand, node, leftNode, rightNode: NodeId)->Operand
{
    let builder = ref body.builder
    let mask    = maskShape(body, shape)
    let first   = spreadLanes(body, left, shape.count)
    let second  = spreadLanes(body, right, shape.count)
    var result: Array!{Operand}
    for i in shape.count
    {
        let value = compareValues(body, operator, first[i], second[i], node, leftNode, rightNode)
        if value.isError()
        {
            return value
        }

        result.add(value.kind == .Constant
                   ? Operand.constant(mask.lane, value.bits != 0 ? Swag.U32.Max : 0)
                   : Operand.value(mask.lane, builder.compute(.Neg, mask.machine, builder.compute(.ExtendU, mask.machine, body.scalar(value)))))
    }

    return joinLanes(body, mask.type, ref result)
}

// ------------------------------------------------------------------------------------------------
// Construction

// Builds a vector from an array literal whose elements are lanes, or vectors that give all of theirs.
func joinVector(body: *Body, node: NodeId, children: [..] const u32, type: TypeId)->Operand
{
    let program = body.program
    let shape   = shapeOf(body, type)
    var lanes: Array!{Operand}
    var parts: Array!{Operand}
    var isWrong = false
    body.destination = {}
    for child in children
    {
        let value = evaluateValue(body, child, shape.lane)
        if value.isValue() and
           isVector(program, value.type) and
           body.typeOf(value.type).element == shape.lane
        {
            for lane in lanesOf(body, value)
            {
                lanes.add(lane)
            }

            parts.add(program.machine.hasLanes ? heldVector(body, value) : value)
            continue
        }

        lanes.add(body.detach(convert(body, value, shape.lane, child, {isGiven: true})))
        parts.add(lanes.back())
        isWrong = isWrong or lanes.back().isError()
    }

    if isWrong
    {
        return Operand.error()
    }

    if lanes.count != shape.count
    {
        let given = Format.toString("%", lanes.count)
        let count = Format.toString("%", shape.count)
        return body.reject(.SemaErrSimdLaneCount, node, {"requested-type", program.typeName(type)}, {"value", count}, {"count", given})
    }

    body.locate(node)
    var isKnown = true
    for part in parts
    {
        isKnown = isKnown and (part.kind == .Constant or part.kind == .Data)
    }

    return not isKnown and usesLanes(body, shape, node)
           ? joinDeviceVector(body, type, parts.toSlice())
           : joinLanes(body, type, ref lanes)
}

// ------------------------------------------------------------------------------------------------
// Named lanes

// Holds the lanes that a name such as `x`, `zy` or `rgb` gives.
private struct LaneNames
{
    lanes: [NamedLanes] u64
    count: u64     // Zero when the name gives none
}

private impl LaneNames
{
    // Reads a name whose letters are all in `x`, `y`, `z`, `w`, or all in `r`, `g`, `b`, `a`.
    func read(text: string, laneCount: u64)->LaneNames
    {
        for letters in ["xyzw", "rgba"] where text.count <= NamedLanes and laneCount <= NamedLanes
        {
            var result: LaneNames
            for c in text
            {
                for letter, i in letters where i < laneCount and letter == c
                {
                    result.lanes[result.count] = i
                    result.count += 1
                    break
                }
            }

            if result.count == text.count
            {
                return result
            }
        }

        return {}
    }

    // Returns whether each lane is the one after the previous one.
    mtd const isRun()->bool
    {
        for i in 1 until .count where .lanes[i] != .lanes[i - 1] + 1
        {
            return false
        }

        return true
    }

    // Keeps the names in one number, which is not zero.
    mtd const pack()->u64
    {
        var result = 1_u64
        for i in .count
        {
            result = (result << 2) | .lanes[i]
        }

        return result
    }

    func unpack(packed, count: u64)->LaneNames
    {
        var result = LaneNames{count: count}
        for i in count
        {
            result.lanes[i] = (packed >> (2 * (count - 1 - i))) & 3
        }

        return result
    }

    mtd const isRepeated()->bool
    {
        for i in .count
        {
            for j in i where .lanes[i] == .lanes[j]
            {
                return true
            }
        }

        return false
    }
}

// Returns the lanes that a member access names in a vector, or `Nothing` when it names none.
//
// Lanes that follow each other are a part of the vector. The other ones are copied, and the copy tells where they come
// from: see [[writeBackLanes]].
func namedLanes(body: *Body, value: Operand, name: NameId, node: NodeId)->Operand
{
    let program = body.program
    let shape   = shapeOf(body, value.type)
    let names   = LaneNames.read(program.names.get(name), shape.count)
    let size    = shape.bits / 8
    if names.count == 0
    {
        return Operand.nothing()
    }

    let type = names.count == 1 ? shape.lane : program.types.arrayOf(shape.lane, names.count, .Simd)
    if names.count > 1 and not isVectorSize(shape.bits, names.count)
    {
        return body.reject(.SemaErrSimdShape, node, {"type", program.typeName(program.types.arrayOf(shape.lane, names.count))})
    }

    if value.kind == .Data and names.isRun()
    {
        return body.loadData(type, value.bits + names.lanes[0] * size)
    }

    body.locate(node)
    var flags = value.flags & (OperandFlags.Mutable | .Let | .Constant | .Parameter | .Dotted)
    if names.isRun()
    {
        // A lane of a computed vector can be named.
        return Operand.place(type, value.first, value.bits + names.lanes[0] * size, flags)
    }

    var result: Operand
    if program.machine.hasLanes and value.kind != .Data and laneTypeOf(shape) != .Void
    {
        var picked = 0_u32
        for i in names.count
        {
            picked |= cast(u32, names.lanes[i]) << (4 * cast(u32, i))
        }

        result = pickDeviceLanes(body, type, value, picked)
    }
    else
    {
        let lanes = lanesOf(body, value)
        var chosen: Array!{Operand}
        for i in names.count
        {
            chosen.add(lanes[names.lanes[i]])
        }

        result = joinLanes(body, type, ref chosen)
    }

    if result.kind == .Place
    {
        result.flags  = flags & .Mutable ? flags | .Temporary : flags
        result.second = flags & .Mutable ? body.addressOf(value) : NoValue
        result.count  = names.pack()
    }

    return result
}

// Returns whether a value is a copy of named lanes that do not follow each other.
func isLaneCopy(program: *const Program, value: Operand)->bool
{
    return value.kind == .Place and value.count != 0 and isVector(program, value.type)
}

// Returns whether a copy of named lanes holds the same one twice.
func repeatsLane(program: *const Program, value: Operand)->bool
{
    return LaneNames.unpack(value.count, program.types.get(value.type).count).isRepeated()
}

// Gives the lanes of a copy that was just written to the vector they come from.
func writeBackLanes(body: *Body, copy: Operand)
{
    let record = deref body.typeOf(copy.type)
    let size   = body.sizeOf(record.element)
    let names  = LaneNames.unpack(copy.count, record.count)
    for lane, i in lanesOf(body, copy)
    {
        body.store(Operand.place(record.element, copy.second, names.lanes[i] * size), lane)
    }
}

// ------------------------------------------------------------------------------------------------
// Functions

// Lowers a call to a function on numbers for each lane of its arguments, which have the type of the vector.
//
// `values` holds a number instead of a vector for the arguments that are the same for every lane.
func lowerNumberLanes(body: *Body, kind: IntrinsicKind, shape: VectorShape, node: NodeId, list: [..] const u32, values: *const Array!{Operand})->Operand
{
    var arguments: Array!{Array!{Operand}}
    for ref value in values
    {
        arguments.add(spreadLanes(body, deref value, shape.count))
    }

    var result: Array!{Operand}
    for i in shape.count
    {
        var items: Array!{Operand}
        for ref argument in arguments
        {
            items.add(argument[i])
        }

        let value = lowerNumber(body, kind, node, list, ref items)
        if value.isError()
        {
            return value
        }

        result.add(body.detach(value))
    }

    return joinLanes(body, shape.type, ref result)
}

// Returns the sum of the products of the lanes of two vectors.
private func dotLanes(body: *Body, left, right: *const Array!{Operand}, node: NodeId)->Operand
{
    var result = applyBinary(body, .SymAsterisk, 0, left[0], right[0], node, node, node)
    for i in 1 until left.count
    {
        let product = applyBinary(body, .SymAsterisk, 0, left[i], right[i], node, node, node)
        result = applyBinary(body, .SymPlus, 0, result, product, node, node, node)
    }

    return result
}

private func lengthOfLanes(body: *Body, lanes: *const Array!{Operand}, node, argument: NodeId)->Operand
{
    var values: Array!{Operand}
    values.add(dotLanes(body, lanes, lanes, node))
    return lowerNumber(body, .Sqrt, node, [argument], ref values)
}

// Lowers a function of geometry, whose vectors have 2 to 4 float lanes, and 3 for a cross product.
func lowerGeometry(body: *Body, kind: IntrinsicKind, node: NodeId, list: [..] const u32, value: Operand)->Operand
{
    let shape = shapeOf(body, value.type)
    if not shape.isFloat or shape.count > NamedLanes or kind == .VecCross and shape.count != 3
    {
        return rejectArgument(body, value, node)
    }

    let left = lanesOf(body, value)
    if kind == .VecLength
    {
        return lengthOfLanes(body, ref left, node, list[0])
    }

    if kind == .VecNormalized
    {
        let length = lengthOfLanes(body, ref left, node, list[0])
        return applyLanes(body, .SymSlash, shape, value, length, node, node, node)
    }

    let other = convert(body, evaluateValue(body, list[1], shape.type), shape.type, list[1], {role: .Argument, index: 2})
    if other.isError()
    {
        return other
    }

    let right = lanesOf(body, other)
    body.locate(node)
    if kind == .VecDot
    {
        return dotLanes(body, ref left, ref right, node)
    }

    var result: Array!{Operand}
    for i in shape.count
    {
        let next  = (i + 1) % shape.count
        let last  = (i + 2) % shape.count
        let plus  = applyBinary(body, .SymAsterisk, 0, left[next], right[last], node, node, node)
        let minus = applyBinary(body, .SymAsterisk, 0, left[last], right[next], node, node, node)
        result.add(applyBinary(body, .SymMinus, 0, plus, minus, node, node, node))
    }

    return joinLanes(body, shape.type, ref result)
}

// Lowers a function that only works on vectors, for one of 8 or 12 bytes.
func lowerSmallVector(body: *Body, kind: IntrinsicKind, node: NodeId, list: [..] const u32, value: Operand)->Operand
{
    let builder = ref body.builder
    let shape   = shapeOf(body, value.type)
    let isMask  = not shape.isFloat and not shape.isSigned
    let zero    = builder.constant(shape.machine, 0)
    var result: IrValue
    switch kind
    {
    case .VecReduceAdd, .VecReduceMin, .VecReduceMax:
        return reduceLanes(body, kind, shape, lanesOf(body, value), node)

    case .VecReduceAnd, .VecReduceOr, .VecReduceXor where not shape.isFloat:
        return reduceLanes(body, kind, shape, lanesOf(body, value), node)

    case .VecAny, .VecAll where isMask:
        let isAll = kind == .VecAll
        body.locate(node)
        for lane, i in lanesOf(body, value)
        {
            // Its highest bit tells whether a lane is set.
            let isSet = builder.compare(.LtS, shape.machine, body.scalar(lane), zero)
            result = i == 0 ? isSet : builder.compute(isAll ? .And : .Or, .I8, result, isSet)
        }

        return Operand.value(Native.Bool, result)

    case .VecMask where isMask:
        body.locate(node)
        for lane, i in lanesOf(body, value)
        {
            let sign = builder.compute(.ShrU, shape.machine, body.scalar(lane), builder.constant(shape.machine, shape.bits - 1))
            let bit  = builder.compute(.Shl, shape.machine, sign, builder.constant(shape.machine, i))
            result = i == 0 ? bit : builder.compute(.Or, shape.machine, result, bit)
        }

        return Operand.value(Native.U32, result)

    case .VecSelect where isMask:
        return selectLanes(body, node, list, value)

    default:
        return rejectArgument(body, value, node)
    }
}

private func reduceLanes(body: *Body, kind: IntrinsicKind, shape: VectorShape, lanes: Array!{Operand}, node: NodeId)->Operand
{
    body.locate(node)
    var result = body.scalar(lanes[0])
    for i in 1 until lanes.count
    {
        result = combineLanes(body, kind, shape, result, body.scalar(lanes[i]))
    }

    return Operand.value(shape.lane, result)
}

// Lowers `Swag.vecSelect` for a mask of 8 or 12 bytes.
private func selectLanes(body: *Body, node: NodeId, list: [..] const u32, mask: Operand)->Operand
{
    let builder = ref body.builder
    let tests   = lanesOf(body, mask)
    let yes     = evaluateValue(body, list[1])
    if yes.isError() or not isVector(body.program, yes.type)
    {
        return yes.isError() ? yes : rejectArgument(body, yes, node)
    }

    let shape = shapeOf(body, yes.type)
    let first = lanesOf(body, yes)
    let no    = convert(body, evaluateValue(body, list[2], yes.type), yes.type, list[2], {role: .Argument, index: 3})
    if no.isError() or maskShape(body, shape).type != mask.type
    {
        return no.isError() ? no : rejectArgument(body, mask, node)
    }

    let second = lanesOf(body, no)
    var result: Array!{Operand}
    body.locate(node)
    for i in shape.count
    {
        let test = builder.compare(.LtS, .I32, body.scalar(tests[i]), builder.constant(.I32, 0))
        result.add(Operand.value(shape.lane, builder.compute(.Select, shape.machine, body.scalar(first[i]), body.scalar(second[i]), test)))
    }

    return joinLanes(body, yes.type, ref result)
}
