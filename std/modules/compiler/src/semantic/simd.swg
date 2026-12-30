#global internal
#global namespace Semantic

using Core, Core.Math

// Holds what the operations on a `#simd` type need to know about it.
//
// Such a type is an array of 16 or 32 bytes with [[TypeFlags.Simd]], or of 2 or 3 lanes of 32 bits. A vector is a
// value: it lives in memory of its own, that the operations read and never change.
struct VectorShape
{
    type:     TypeId     // The vector
    lane:     TypeId     // Type of a lane
    machine:  IrType     // Machine type of a lane
    count:    u64        // Number of lanes
    bits:     u32        // Width of a lane
    isWide:   bool       // It has 32 bytes
    isSmall:  bool       // It has less than 16 bytes: no operation of [[VectorCode]] works on it
    isFloat:  bool       // Its lanes are floats
    isSigned: bool       // Its lanes are signed integers
}

// Returns whether a type is a `#simd` one.
func isVector(program: *const Program, type: TypeId)->bool
{
    let record = program.types.get(type)
    return record.kind == .Array and cast(bool, record.flags & .Simd)
}

func shapeOf(body: *Body, type: TypeId)->VectorShape
{
    let record = body.typeOf(type)
    let kind   = body.kindOf(record.element)
    return {
        type: type,
        lane: record.element,
        machine: irTypeOf(kind),
        count: record.count,
        bits: bitWidth(kind),
        isWide: record.size == 32,
        isSmall: record.size < 16,
        isFloat: TypeTable.isFloat(kind),
        isSigned: TypeTable.isSigned(kind) and not TypeTable.isFloat(kind)}
}

func vectorOf(body: *Body, lane: TypeId, count: u64)->VectorShape
    where ends any Program.types
{
    return shapeOf(body, body.program.types.arrayOf(lane, count, .Simd))
}

// Returns whether a vector can have `count` lanes of `bits` bits.
func isVectorSize(bits: u32, count: u64)->bool
{
    let size = bits / 8 * count
    return size == 16 or size == 32 or bits == 32 and (count == 2 or count == 3)
}

// Returns the integer type of `bits` bits.
func laneOf(bits: u32, isSigned: bool)->TypeId
{
    switch bits
    {
    case 8:  return isSigned ? Native.S8 : Native.U8
    case 16: return isSigned ? Native.S16 : Native.U16
    case 32: return isSigned ? Native.S32 : Native.U32
    default: return isSigned ? Native.S64 : Native.U64
    }
}

// Returns the shape of the masks that select the lanes of `shape`, which is also the one of its patterns.
func maskShape(body: *Body, shape: VectorShape)->VectorShape
    where ends any Program.types
{
    return vectorOf(body, laneOf(shape.bits, false), shape.count)
}

// Resolves `#simd [count] lane`.
func resolveVector(body: *Body, node: NodeId)->TypeId
{
    let tree  = body.tree()
    let types = ref body.program.types
    let array = tree.child(node, Slot.SimdType.Array)
    if tree.kindOf(array) != .ArrayType or tree.childList(array, Slot.ArrayType.Dimensions).count != 1
    {
        let type = resolveType(body, array)
        if type != Native.Invalid
        {
            body.report(.SemaErrSimdShape, node, {"type", body.program.typeName(type)})
        }

        return Native.Invalid
    }

    let type = resolveType(body, array)
    if type == Native.Invalid
    {
        return type
    }

    let record = deref types.get(type)
    let lane   = types.plainOf(record.element)
    let kind   = types.kindOf(lane)
    if not TypeTable.isInteger(kind) and not TypeTable.isFloat(kind)
    {
        body.report(.SemaErrSimdElementType, node, {"type", body.program.typeName(record.element)})
        return Native.Invalid
    }

    if not isVectorSize(bitWidth(kind), record.count)
    {
        body.report(.SemaErrSimdShape, node, {"type", body.program.typeName(type)})
        return Native.Invalid
    }

    return types.arrayOf(lane, record.count, .Simd)
}

// Tells how a value becomes a vector, or a vector something else.
func planVector(program: *Program, value: Operand, target: TypeId, context: CastContext)->CastPlan
{
    let types  = ref program.types
    let source = types.get(value.type)
    let result = types.get(target)
    let isBoth = source.kind == .Array and result.kind == .Array
    let isSame = isBoth and source.element == result.element and source.count == result.count
    if context.bits
    {
        // The array can hold vectors.
        var leaf = isVector(program, target) ? value.type : target
        while types.kindOf(leaf) == .Array
        {
            leaf = types.get(leaf).element
        }

        return isBoth and source.size == result.size and TypeTable.isNumeric(types.kindOf(leaf)) ? plan(.Retype) : refuse(.SemaErrBitCastInvalidType)
    }

    if isSame
    {
        let isSimd = isVector(program, value.type) and isVector(program, target)
        return isSimd or context.role == .Explicit ? plan(.Retype) : refuse()
    }

    if context.role == .Explicit
    {
        // Each lane becomes a number of the other type.
        let isNumeric = isBoth and
                        TypeTable.isNumeric(types.kindOf(source.element)) and
                        TypeTable.isNumeric(types.kindOf(result.element))
        if isNumeric and source.count == result.count
        {
            return plan(.Elements)
        }

        let isStruct = source.kind == .Struct or result.kind == .Struct
        if isStruct and hasSameLanes(program, isVector(program, target) ? value.type : target, isVector(program, target) ? target : value.type)
        {
            return plan(.Retype)
        }
    }

    // A number fills the lanes, but it does not choose the function that would take it so.
    let isFilled = isVector(program, target) and
                   TypeTable.isNumeric(source.kind) and
                   not context.isTrial and
                   planCast(program, value, result.element, context).step != .Fail
    return isFilled ? plan(.Fill) : refuse()
}

// Converts a number to the type of the lanes of a vector, and writes it in each of them.
func fillVector(body: *Body, value: Operand, target: TypeId, node: NodeId, context: CastContext)->Operand
{
    let shape = shapeOf(body, target)
    let lane  = body.detach(convert(body, value, shape.lane, node, context))
    if lane.isError()
    {
        return lane
    }

    body.locate(node)
    if lane.kind == .Constant
    {
        return fillLanes(body, shape, lane)
    }

    if usesLanes(body, shape, node)
    {
        return fillDeviceLanes(body, shape, lane)
    }

    return shape.isSmall ? fillLanes(body, shape, lane) : vectorAt(shape.type, splat(body, shape, lane))
}

// Returns whether the fields of a struct are the lanes of a vector, in the same places.
private func hasSameLanes(program: *Program, type, vector: TypeId)->bool
{
    completeType(program, type)
    let types  = ref program.types
    let record = deref types.get(vector)
    let layout = deref types.structOf(type)
    if types.get(type).flags & .Union or
       layout.fieldCount != record.count or
       types.sizeOf(type) != record.size
    {
        return false
    }

    for i in layout.fieldCount where types.fields[layout.firstField + i].type != record.element
    {
        return false
    }

    return true
}

// ------------------------------------------------------------------------------------------------
// Code

// Writes the operations on vectors of one size.
//
// A vector is the value that holds its address. Each operation has a new place for its result.
struct VectorCode
{
    body:   *Body
    isWide: bool
}

func codeOf(body: *Body, shape: VectorShape)->VectorCode => {body, shape.isWide}

impl VectorCode
{
    mtd const size()->u64 => .isWide ? 32_u64 : 16

    // Reserves the place of a result.
    mtd place()->IrValue
    {
        let result = .body.builder.addSlot(.size(), 16)

        // Its numbers are not addresses, whatever the type of the elements is.
        .body.builder.markType(result, Native.U8)
        return result
    }

    // Writes an operation whose result goes to `target`, which some operations also read.
    mtd into(target: IrValue, op: IrVector, type: IrType, a, b: IrValue, selector = 0_u8)
        where ends any Body.builder.guards
        where ends any Body.builder.marks.ranges
        where ends any Body.builder.target.code
    {
        .body.builder.emit({
            op: .Vector,
            type: type,
            dst: NoValue,
            a: target,
            b: a,
            imm: b,
            detail: vectorDetail(op, .isWide, selector)})
    }

    mtd run(op: IrVector, type: IrType, a, b: IrValue, selector = 0_u8)->IrValue
        where ends any Body.builder.guards
        where ends any Body.builder.marks.ranges
        where ends any Body.builder.target.code
    {
        let result = .place()
        .into(result, op, type, a, b, selector)
        return result
    }

    mtd run(op: IrVector, type: IrType, a: IrValue)->IrValue
        where ends any Body.builder.guards
        where ends any Body.builder.marks.ranges
        where ends any Body.builder.target.code => .run(op, type, a, a)

    // Returns a new copy of a vector.
    mtd copy(a: IrValue)->IrValue
        where ends any Body.builder.guards
        where ends any Body.builder.marks.ranges
        where ends any Body.builder.target.code
        where ends any Body.builder.target.values
    {
        let result = .place()
        .body.builder.copyVector(result, 0, a, 0, .size())
        return result
    }

    // Returns the vector of constants whose lanes of `size` bytes `lanes` gives.
    mtd known(size: u64, lanes: [..] const u64)->IrValue
    {
        let program = .body.program
        let offset  = program.addData(.size(), 16)
        for i in .size() / size
        {
            program.writeData(offset + i * size, size, lanes[i % lanes.count])
        }

        return .body.builder.constantAddress(offset)
    }

    // Returns the vector whose lanes of type `type` all have the value `bits`.
    mtd fill(type: IrType, bits: u64)->IrValue => .known(sizeOf(type), [bits])

    mtd zero()->IrValue => .fill(.I64, 0)
    mtd both(a, b: IrValue)->IrValue
        where ends any Body.builder.guards
        where ends any Body.builder.marks.ranges
        where ends any Body.builder.target.code => .run(.And, .I64, a, b)
    mtd either(a, b: IrValue)->IrValue
        where ends any Body.builder.guards
        where ends any Body.builder.marks.ranges
        where ends any Body.builder.target.code => .run(.Or, .I64, a, b)
    mtd differ(a, b: IrValue)->IrValue
        where ends any Body.builder.guards
        where ends any Body.builder.marks.ranges
        where ends any Body.builder.target.code => .run(.Xor, .I64, a, b)
    mtd invert(a: IrValue)->IrValue
        where ends any Body.builder.guards
        where ends any Body.builder.marks.ranges
        where ends any Body.builder.target.code => .differ(a, .fill(.I64, Swag.U64.Max))

    // Returns the lanes of `a` where the lanes of `mask` have all their bits, and those of `b` elsewhere.
    mtd choose(mask, a, b: IrValue)->IrValue
        where ends any Body.builder.guards
        where ends any Body.builder.marks.ranges
        where ends any Body.builder.target.code
        where ends any Body.builder.target.values
    {
        let result = .copy(mask)
        .into(result, .Select, .I8, a, b)
        return result
    }

    // Shifts by a constant number of bits, below the width.
    mtd shift(op: IrVector, type: IrType, a: IrValue, count: u64)->IrValue
        where ends any Body.builder.guards
        where ends any Body.builder.marks.ranges
        where ends any Body.builder.target.code => .shiftBy(op, type, a, .fill(.I64, count))

    // Shifts by the number that begins the vector at `count`. One that is too large leaves only the sign.
    mtd shiftBy(op: IrVector, type: IrType, a, count: IrValue)->IrValue
        where ends any Body.builder.guards
        where ends any Body.builder.marks.ranges
        where ends any Body.builder.target.code
    {
        if type == .I8
        {
            // The two bytes of each word move apart.
            let high = .fill(.I16, 0xFF00)
            let low  = .fill(.I16, 0x00FF)
            if op == .ShrS
            {
                let first  = .shift(.ShrU, .I16, .shiftBy(.ShrS, .I16, .shift(.Shl, .I16, a, 8), count), 8)
                let second = .both(.shiftBy(.ShrS, .I16, a, count), high)
                return .either(first, second)
            }

            let first  = .both(.shiftBy(op, .I16, .both(a, low), count), low)
            let second = .both(.shiftBy(op, .I16, .both(a, high), count), high)
            return .either(first, second)
        }

        if type == .I64 and op == .ShrS
        {
            let sign = .run(.Gt, .I64, .zero(), a)
            return .differ(.shiftBy(.ShrU, .I64, .differ(a, sign), count), sign)
        }

        return .run(op, type, a, count)
    }

    // Returns the mask of the lanes where `a` is above `b`.
    mtd above(type: IrType, a, b: IrValue, isUnsigned: bool)->IrValue
        where ends any Body.builder.guards
        where ends any Body.builder.marks.ranges
        where ends any Body.builder.target.code
    {
        if not isUnsigned
        {
            return .run(.Gt, type, a, b)
        }

        // Without their highest bit, the order of the numbers is the signed one.
        let bias = .fill(type, 1_u64 << (sizeOf(type) * 8 - 1))
        return .run(.Gt, type, .differ(a, bias), .differ(b, bias))
    }

    mtd multiply(type: IrType, a, b: IrValue)->IrValue
        where ends any Body.builder.guards
        where ends any Body.builder.marks.ranges
        where ends any Body.builder.target.code
    {
        if type == .I8
        {
            let low    = .both(.run(.Mul, .I16, a, b), .fill(.I16, 0x00FF))
            let second = .both(b, .fill(.I16, 0xFF00))
            return .either(low, .run(.Mul, .I16, .shift(.ShrU, .I16, a, 8), second))
        }

        if type == .I64
        {
            let low    = .run(.MulWideU, .I64, a, b)
            let first  = .run(.MulWideU, .I64, .shift(.ShrU, .I64, a, 32), b)
            let second = .run(.MulWideU, .I64, a, .shift(.ShrU, .I64, b, 32))
            return .run(.Add, .I64, low, .shift(.Shl, .I64, .run(.Add, .I64, first, second), 32))
        }

        return .run(.Mul, type, a, b)
    }

    // Returns the high half of each product.
    mtd multiplyHigh(type: IrType, a, b: IrValue, isSigned: bool, isUniform = false)->IrValue
        where ends any Body.builder.guards
        where ends any Body.builder.marks.ranges
        where ends any Body.builder.target.code
    {
        switch type
        {
        case .I16:
            return .run(isSigned ? .MulHighS : .MulHighU, .I16, a, b)

        case .I8:
            let low  = .run(.Mul, .I16, .widen(type, a, isSigned, false), .widen(type, b, isSigned, false))
            let high = .run(.Mul, .I16, .widen(type, a, isSigned, true), .widen(type, b, isSigned, true))
            return .run(.PackU, .I16, .shift(.ShrU, .I16, low, 8), .shift(.ShrU, .I16, high, 8))

        case .I32:
            let op    = isSigned ? IrVector.MulWideS : .MulWideU
            let even  = .run(op, .I64, a, b)
            let other = isUniform ? b : .shift(.ShrU, .I64, b, 32)
            let odd   = .run(op, .I64, .shift(.ShrU, .I64, a, 32), other)
            return .run(.Blend, .I32, .shift(.ShrU, .I64, even, 32), odd, 0xAA)

        default:
            break
        }

        // The four products of the 32-bit halves, and what they carry.
        let mask     = .fill(.I64, 0xFFFF_FFFF)
        let aboveA   = .shift(.ShrU, .I64, a, 32)
        let aboveB   = .shift(.ShrU, .I64, b, 32)
        let lowest   = .shift(.ShrU, .I64, .run(.MulWideU, .I64, a, b), 32)
        let first    = .run(.Add, .I64, .run(.MulWideU, .I64, aboveA, b), lowest)
        let second   = .run(.Add, .I64, .run(.MulWideU, .I64, a, aboveB), .both(first, mask))
        let highest  = .run(.Add, .I64, .run(.MulWideU, .I64, aboveA, aboveB), .shift(.ShrU, .I64, first, 32))
        let unsigned = .run(.Add, .I64, highest, .shift(.ShrU, .I64, second, 32))
        if not isSigned
        {
            return unsigned
        }

        // A negative number was read as itself plus 2^64.
        let zero   = .zero()
        let extraA = .both(.run(.Gt, .I64, zero, a), b)
        let extraB = .both(.run(.Gt, .I64, zero, b), a)
        return .run(.Sub, .I64, .run(.Sub, .I64, unsigned, extraA), extraB)
    }

    // Gives lanes of twice their width to one half of the lanes.
    mtd widen(type: IrType, a: IrValue, isSigned, isHigh: bool)->IrValue
        where ends any Body.builder.guards
        where ends any Body.builder.marks.ranges
        where ends any Body.builder.target.code
    {
        let zero = .zero()
        let top  = isSigned ? .run(.Gt, type, zero, a) : zero
        return .run(isHigh ? .UnpackHigh : .UnpackLow, type, a, top)
    }

    mtd extreme(shape: VectorShape, a, b: IrValue, isMax: bool)->IrValue
        where ends any Body.builder.guards
        where ends any Body.builder.marks.ranges
        where ends any Body.builder.target.code
        where ends any Body.builder.target.values
    {
        let isUnsigned = not shape.isSigned and not shape.isFloat
        if shape.machine == .I64
        {
            return .choose(.above(.I64, a, b, isUnsigned), isMax ? a : b, isMax ? b : a)
        }

        let op = isMax ? (isUnsigned ? IrVector.MaxU : .MaxS) : isUnsigned ? .MinU : .MinS
        return .run(op, shape.machine, a, b)
    }

    // Counts the bits of each lane that are set.
    mtd countOnes(type: IrType, a: IrValue)->IrValue
        where ends any Body.builder.guards
        where ends any Body.builder.marks.ranges
        where ends any Body.builder.target.code
    {
        const Counts: [16] u64 = [0, 1, 1, 2, 1, 2, 2, 3, 1, 2, 2, 3, 2, 3, 3, 4]
        let table  = .known(1, Counts)
        let nibble = .fill(.I8, 15)
        let low    = .run(.Permute, .I8, table, .both(a, nibble))
        let high   = .run(.Permute, .I8, table, .both(.shift(.ShrU, .I16, a, 4), nibble))
        let bytes  = .run(.Add, .I8, low, high)
        if type == .I8
        {
            return bytes
        }

        if type == .I64
        {
            return .run(.SumAbsDiff, .I8, bytes, .zero())
        }

        let words = .run(.MulAddPairsSat, .I8, bytes, .fill(.I8, 1))
        return type == .I16 ? words : .run(.MulAddPairs, .I16, words, .fill(.I16, 1))
    }

    // Reads one lane.
    mtd lane(type: IrType, a: IrValue, index: u64)->IrValue
        where ends any Body.builder.guards
        where ends any Body.builder.marks.ranges
        where ends any Body.builder.target.code
        where ends any Body.builder.target.values => .body.builder.load(type, a, index * sizeOf(type))

    // Combines two vectors as a reduction does two lanes.
    mtd combine(shape: VectorShape, kind: IntrinsicKind, a, b: IrValue)->IrValue
        where ends any Body.builder.guards
        where ends any Body.builder.marks.ranges
        where ends any Body.builder.target.code
        where ends any Body.builder.target.values
    {
        switch kind
        {
        case .VecReduceAdd: return .run(.Add, shape.machine, a, b)
        case .VecReduceAnd: return .both(a, b)
        case .VecReduceOr:  return .either(a, b)
        case .VecReduceXor: return .differ(a, b)
        default: return .extreme(shape, a, b, kind == .VecReduceMax)
        }
    }

    // Combines the lanes of integers half after half, and reads the result.
    mtd fold(shape: VectorShape, kind: IntrinsicKind, a: IrValue)->IrValue
        where ends any Body.builder.guards
        where ends any Body.builder.marks.ranges
        where ends any Body.builder.target.code
        where ends any Body.builder.target.values
    {
        var code   = VectorCode{.body, false}
        var result = shape.isWide ? code.combine(shape, kind, a, .body.builder.addressAt(a, 16)) : a
        var step   = 8_u32
        while step * 8 >= shape.bits
        {
            result = code.combine(shape, kind, result, code.run(.ByteAlign, .I8, result, result, cast(u8, step)))
            step   >>= 1
        }

        return .lane(shape.machine, result, 0)
    }

    // Returns one bit for each byte of `a`, its highest one.
    mtd signs(type: IrType, a: IrValue)->IrValue
        where ends any Body.builder.guards
        where ends any Body.builder.marks.ranges
        where ends any Body.builder.target.code
        where ends any Body.builder.target.values
    {
        let result = .body.builder.addSlot(4, 4)
        .into(result, .SignMask, type, a, a)
        return .body.builder.load(.I32, result)
    }
}

// Makes the operand that a computed vector is.
func vectorAt(type: TypeId, address: IrValue)->Operand => Operand.place(type, address, flags: .Temporary)

// Writes a scalar, already of the type of the lanes, in every lane.
func splat(body: *Body, shape: VectorShape, value: Operand)->IrValue
    where ends body.builder.guards
    where ends body.builder.marks.counts
    where ends body.builder.marks.ranges
    where ends body.builder.target.code
    where ends body.builder.target.values
{
    var code = codeOf(body, shape)
    if value.kind == .Constant
    {
        return code.fill(shape.machine, body.machineBits(value))
    }

    let cell = body.builder.addSlot(8, 8)
    body.builder.store(shape.machine, cell, 0, body.scalar(value))
    return code.run(.Splat, integerOf(shape.machine), cell)
}

func integerOf(type: IrType)->IrType => type == .F32 ? .I32 : type == .F64 ? .I64 : type

// ------------------------------------------------------------------------------------------------
// Operators

private func rejectOperator(body: *Body, type: TypeId, node: NodeId)->Operand
{
    let word = body.program.tokenText(body.unit, body.tree().node(node).token)
    return body.rejectToken(.SemaErrSimdOperator, node, {"type", body.program.typeName(type)}, {"tok", word})
}

// Applies an arithmetic or bitwise operator lane by lane, where a scalar stands for a vector filled with it.
func applyVector(body: *Body, operator: TokenKind, left, right: Operand, node, leftNode, rightNode: NodeId)->Operand
{
    let program = body.program
    let isLeft  = isVector(program, left.type)
    let isRight = isVector(program, right.type)
    let type    = isLeft ? left.type : right.type
    let shape   = shapeOf(body, type)
    let other   = isLeft ? right : left
    let isShift = operator == .SymLowerLower or operator == .SymGreaterGreater
    if isLeft and isRight ? isShift or left.type != right.type : not TypeTable.isNumeric(body.kindOf(other.type)) or isShift and not isLeft
    {
        return rejectOperands(body, left, right, node, leftNode, rightNode)
    }

    let isDivision = operator == .SymSlash or operator == .SymPercent
    let isBitwise  = isShift or operator == .SymAmpersand or operator == .SymPipe or operator == .SymCircumflex
    if shape.isFloat and (isBitwise or operator == .SymPercent) or not shape.isFloat and isDivision and (shape.bits == 8 or not isLeft)
    {
        return rejectOperator(body, type, node)
    }

    if isShift
    {
        return shiftVector(body, operator == .SymLowerLower, shape, left, right, node, rightNode)
    }

    var a = left
    var b = right
    if not isLeft
    {
        a = body.detach(convert(body, left, shape.lane, leftNode))
    }

    if not isRight
    {
        b = body.detach(convert(body, right, shape.lane, rightNode))
    }

    if a.isError() or b.isError()
    {
        return Operand.error()
    }

    body.locate(node)
    if usesLanes(body, shape, node)
    {
        return applyDeviceLanes(body, operator, shape, a, b)
    }

    if isDivision and not shape.isFloat
    {
        return divideVector(body, operator == .SymSlash, shape, a, b, node, rightNode)
    }

    if shape.isSmall
    {
        return applyLanes(body, operator, shape, a, b, node, leftNode, rightNode)
    }

    var code    = codeOf(body, shape)
    let first   = isLeft ? body.addressOf(a) : splat(body, shape, a)
    let second  = isRight ? body.addressOf(b) : splat(body, shape, b)
    let machine = shape.machine
    var result: IrValue
    switch operator
    {
    case .SymPlus:      result = code.run(.Add, machine, first, second)
    case .SymMinus:     result = code.run(.Sub, machine, first, second)
    case .SymAsterisk:  result = code.multiply(machine, first, second)
    case .SymSlash:     result = code.run(.Div, machine, first, second)
    case .SymAmpersand: result = code.both(first, second)
    case .SymPipe:      result = code.either(first, second)
    default:            result = code.differ(first, second)
    }

    return vectorAt(type, result)
}

private func shiftVector(body: *Body, isLeft: bool, shape: VectorShape, value, count: Operand, node, countNode: NodeId)->Operand
{
    let kind = body.kindOf(count.type)
    if not TypeTable.isInteger(kind) and kind != .IntegerLiteral
    {
        return rejectOperands(body, value, count, node, node, countNode)
    }

    let amount = body.detach(settle(body, count, countNode))
    if amount.isError()
    {
        return amount
    }

    body.locate(node)
    if usesLanes(body, shape, node)
    {
        return shiftDeviceLanes(body, isLeft, shape, value, amount)
    }

    if shape.isSmall
    {
        return shiftLanes(body, isLeft, shape, value, amount)
    }

    var code = codeOf(body, shape)
    var by: IrValue
    if amount.kind == .Constant
    {
        by = code.fill(.I64, amount.bits)
    }
    else
    {
        // The operation reads 16 bytes, of which only the first ones matter.
        let family = body.kindOf(amount.type)
        by = body.builder.addSlot(16, 16)
        body.builder.store(.I64, by, 0, resize(body, body.scalar(amount), family, .I64))
        body.builder.store(.I64, by, 8, body.builder.constant(.I64, 0))
    }

    let op = isLeft ? IrVector.Shl : shape.isSigned ? .ShrS : .ShrU
    return vectorAt(shape.type, code.shiftBy(op, shape.machine, body.addressOf(value), by))
}

// A power of two in every lane. The shifts of 32 and 64 bits can take a vector of counts.
private func divideByPowers(body: *Body, isQuotient: bool, shape: VectorShape, left: Operand, divisors: [..] const Operand, isUniform: bool)->Operand
{
    var code   = codeOf(body, shape)
    let type   = shape.machine
    let source = body.addressOf(left)
    let first  = body.program.wideOf(divisors[0])
    if isUniform and first.magnitude == 1
    {
        if not isQuotient
        {
            return vectorAt(shape.type, code.copy(code.zero()))
        }

        // Negation wraps for the least signed lane, just as division by -1 does.
        return vectorAt(shape.type, first.isNegative ? code.run(.Sub, type, code.zero(), source) : code.copy(source))
    }

    var op = IrVector.And
    if isQuotient
    {
        op = isUniform ? .ShrU : type == .I16 ? .MulHighU : .ShiftEachU
    }

    var amount: IrValue
    var signs = NoValue
    var keep  = NoValue
    if isUniform
    {
        amount = isQuotient ? code.fill(.I64, Swag.trailingZeros(first.magnitude)) : code.fill(type, first.magnitude - 1)
    }
    else
    {
        var amounts, directions, units: [16] u64
        var hasNegative, hasUnit:       bool
        for item, i in divisors
        {
            let by = body.program.wideOf(item)
            if op == .MulHighU
            {
                // Words have no variable shift. Keep the high half of the product with 2^16 / d.
                // For d = 1 that factor wraps to zero, so preserve the dividend itself.
                amounts[i] = 0x1_0000_u64 / by.magnitude
                if by.magnitude == 1
                {
                    units[i] = 0xFFFF
                    hasUnit  = true
                }
            }
            else
            {
                amounts[i] = isQuotient ? Swag.trailingZeros(by.magnitude) : by.magnitude - 1
            }

            directions[i] = type == .I64 ? (by.isNegative ? Swag.U64.Max : 0) : by.toBits()
            hasNegative   = hasNegative or by.isNegative
        }

        amount = code.known(sizeOf(type), amounts)
        if hasUnit
        {
            keep = code.known(sizeOf(type), units)
        }

        if isQuotient and hasNegative
        {
            signs = code.known(sizeOf(type), directions)
        }
    }

    let negate = isUniform and isQuotient and first.isNegative
    if not shape.isSigned or type != .I64
    {
        let size = shape.isSigned ? code.run(.Abs, type, source) : source
        var part = code.run(op, type, size, amount)
        if keep != NoValue
        {
            part = code.either(part, code.both(size, keep))
        }

        if not shape.isSigned
        {
            return vectorAt(shape.type, part)
        }

        let result = code.run(.ApplySign, type, part, source)
        if signs != NoValue
        {
            return vectorAt(shape.type, code.run(.ApplySign, type, result, signs))
        }

        return vectorAt(shape.type, negate ? code.run(.Sub, type, code.zero(), result) : result)
    }

    let sign = code.run(.Gt, type, code.zero(), source)
    if isQuotient
    {
        // There is no arithmetic shift of 64-bit lanes. Shift the unsigned magnitude,
        // which also represents the magnitude of the least signed number.
        let magnitude = code.run(.Sub, type, code.differ(source, sign), sign)
        let direction = signs == NoValue ? sign : code.differ(sign, signs)
        let quotient  = code.differ(code.run(op, type, magnitude, amount), direction)
        let result    = negate ? code.run(.Sub, type, direction, quotient) : code.run(.Sub, type, quotient, direction)
        return vectorAt(shape.type, result)
    }

    // Bias the negative lanes, then remove the bias from their low bits.
    let bias     = code.both(sign, amount)
    let adjusted = code.run(.Add, type, source, bias)
    return vectorAt(shape.type, code.run(.Sub, type, code.both(adjusted, amount), bias))
}

// A uniform non-power divisor on 16- or 32-bit lanes uses the high half of a product.
private func divideByProduct(body: *Body, isQuotient: bool, shape: VectorShape, left: Operand, divisor: WideInteger)->Operand
{
    var code     = codeOf(body, shape)
    let type     = shape.machine
    let bits     = shape.bits
    let source   = body.addressOf(left)
    let by       = divisor.toBits()
    let magic    = shape.isSigned ? signedMagic(by, bits) : unsignedMagic(by, bits)
    let factor   = code.fill(type, magic.factor)
    var quotient = code.multiplyHigh(type, source, factor, shape.isSigned, isUniform: true)
    if shape.isSigned
    {
        let isFactorNegative = magic.factor >> (bits - 1) != 0
        if divisor.isNegative != isFactorNegative
        {
            quotient = code.run(isFactorNegative ? .Add : .Sub, type, quotient, source)
        }

        if magic.shift
        {
            quotient = code.shift(.ShrS, type, quotient, magic.shift)
        }

        // Correct a negative quotient toward zero.
        quotient = code.run(.Add, type, quotient, code.shift(.ShrU, type, quotient, bits - 1))
    }
    else if magic.needsAdd
    {
        // The extra bit of the factor contributes half the distance to the dividend.
        let half = code.shift(.ShrU, type, code.run(.Sub, type, source, quotient), 1)
        quotient = code.shift(.ShrU, type, code.run(.Add, type, half, quotient), magic.shift - 1)
    }
    else if magic.shift
    {
        quotient = code.shift(.ShrU, type, quotient, magic.shift)
    }

    if not isQuotient
    {
        quotient = code.run(.Sub, type, source, code.multiply(type, quotient, code.fill(type, by)))
    }

    return vectorAt(shape.type, quotient)
}

// A scalar divisor shares one computed factor. For a known vector, prepare a factor for each lane.
private func divideByEstimate(body: *Body, isQuotient: bool, shape: VectorShape, left: Operand, divisor: IrValue, divisors: [..] const Operand)->Operand
{
    var code      = codeOf(body, shape)
    let builder   = ref body.builder
    let type      = shape.machine
    let isUniform = divisor != NoValue
    var factors, sizes: IrValue
    var signs     = NoValue
    if isUniform
    {
        var size = divisor
        var mask = NoValue
        if shape.isSigned
        {
            mask = builder.compute(.ShrS, type, divisor, builder.constant(type, shape.bits - 1))
            size = builder.compute(.Sub, type, builder.compute(.Xor, type, divisor, mask), mask)
        }

        let factor = builder.compute(.DivU, type, builder.constant(type, maskOf(type)), size)
        factors = splat(body, shape, Operand.value(shape.lane, factor))
        sizes   = splat(body, shape, Operand.value(shape.lane, size))
        if isQuotient and shape.isSigned
        {
            signs = splat(body, shape, Operand.value(shape.lane, divisor))
        }
    }
    else
    {
        // The widest vector of words holds sixteen lanes.
        var factor, size, bits: [16] u64
        var hasNegative = false
        for item, i in divisors
        {
            let by = body.program.wideOf(item)
            size[i]     = by.magnitude
            factor[i]   = maskOf(type) / by.magnitude
            bits[i]     = by.toBits()
            hasNegative = hasNegative or by.isNegative
        }

        factors = code.known(sizeOf(type), factor)
        sizes   = code.known(sizeOf(type), size)
        if isQuotient and hasNegative
        {
            signs = code.known(sizeOf(type), bits)
        }
    }

    // For B = 2^bits and d = size, floor((B - 1) / d) is at most one below B / d.
    // The high product is therefore exact or one too small, since the dividend is below B.
    let source   = body.addressOf(left)
    let dividend = shape.isSigned ? code.run(.Abs, type, source) : source
    let quotient = code.multiplyHigh(type, dividend, factors, false, isUniform)
    let rest     = code.run(.Sub, type, dividend, code.multiply(type, quotient, sizes))
    var result: IrValue
    if isQuotient
    {
        let adjust = code.run(.Eq, type, code.run(.MinU, type, rest, sizes), sizes)
        result = code.run(.Sub, type, quotient, adjust)
    }
    else
    {
        // Subtracting the divisor either corrects the remainder or wraps to a larger unsigned value.
        result = code.run(.MinU, type, rest, code.run(.Sub, type, rest, sizes))
    }

    if shape.isSigned
    {
        result = code.run(.ApplySign, type, result, source)
        if signs != NoValue
        {
            result = code.run(.ApplySign, type, result, signs)
        }
    }

    return vectorAt(shape.type, result)
}

// A vector divisor must be known. Lanes of 64 bits need a known power of two.
private func divideVector(body: *Body, isQuotient: bool, shape: VectorShape, left, right: Operand, node, rightNode: NodeId)->Operand
{
    let isKnownList = isVector(body.program, right.type)
    if isKnownList and right.kind != .Data or shape.bits == 64 and not right.isKnown()
    {
        return rejectOperator(body, shape.type, node)
    }

    var divisors: Array!{Operand}
    if right.isKnown()
    {
        var isPower   = true
        var isUniform = true
        for i in shape.count
        {
            let item = isKnownList ? body.loadData(shape.lane, right.bits + i * shape.bits / 8) : right
            if item.bits == 0
            {
                return rejectDivision(body, node, rightNode)
            }

            let size = body.program.wideOf(item).magnitude
            isPower   = isPower and size & (size - 1) == 0
            isUniform = isUniform and (not i or item.bits == divisors[0].bits)
            divisors.add(item)
        }

        if shape.bits == 64 and not isPower
        {
            return rejectOperator(body, shape.type, node)
        }

        if isPower and not shape.isSmall
        {
            return divideByPowers(body, isQuotient, shape, left, divisors.toSlice(), isUniform)
        }

        if isUniform and not shape.isSmall
        {
            return divideByProduct(body, isQuotient, shape, left, body.program.wideOf(divisors[0]))
        }
    }

    let builder = ref body.builder
    let type    = shape.machine
    let divisor = right.isKnown() ? NoValue : body.scalar(right)
    if divisor != NoValue and body.has(.Math)
    {
        builder.trapWhen(builder.compare(.Eq, type, divisor, builder.constant(type, 0)), .DivideByZero)
    }

    if shape.bits != 64 and not shape.isSmall
    {
        return divideByEstimate(body, isQuotient, shape, left, divisor, divisors.toSlice())
    }

    let source = body.addressOf(left)
    let result = body.addStorage(shape.type)
    let op     = shape.isSigned ? (isQuotient ? IrOp.DivS : .RemS) : isQuotient ? .DivU : .RemU
    for i in shape.count
    {
        let offset = i * shape.bits / 8
        let by     = divisor != NoValue ? divisor : body.scalar(divisors[i])
        builder.store(type, result.first, result.bits + offset, builder.compute(op, type, builder.load(type, source, offset), by))
    }

    return result
}

// Applies `+`, `-` or `~` to each lane.
func applyUnaryVector(body: *Body, operator: TokenKind, value: Operand, node: NodeId)->Operand
    where ends body.builder.guards
    where ends body.builder.marks.ranges
    where ends body.builder.target.code
    where ends body.builder.target.values
{
    let shape = shapeOf(body, value.type)
    var code  = codeOf(body, shape)
    body.locate(node)
    if operator == .SymPlus
    {
        return value
    }

    if (operator == .SymTilde ? not shape.isFloat : operator == .SymMinus and (shape.isFloat or shape.isSigned)) and
       usesLanes(body, shape, node)
    {
        return applyUnaryDeviceLanes(body, operator, shape, value)
    }

    if operator == .SymTilde
    {
        return shape.isFloat
               ? rejectOperator(body, value.type, node)
               : shape.isSmall
               ? applyUnaryLanes(body, operator, shape, value, node)
               : vectorAt(value.type, code.invert(body.addressOf(value)))
    }

    if operator != .SymMinus
    {
        return rejectOperator(body, value.type, node)
    }

    if shape.isSmall and (shape.isFloat or shape.isSigned)
    {
        return applyUnaryLanes(body, operator, shape, value, node)
    }

    if shape.isFloat
    {
        let sign = code.fill(integerOf(shape.machine), 1_u64 << (shape.bits - 1))
        return vectorAt(value.type, code.differ(body.addressOf(value), sign))
    }

    if not shape.isSigned
    {
        return body.reject(.SemaErrNegateUnsigned, node, {"type", body.program.typeName(value.type)})
    }

    return vectorAt(value.type, code.run(.Sub, shape.machine, code.zero(), body.addressOf(value)))
}

// Compares two vectors lane by lane, where a scalar stands for a vector filled with it. The lanes of the result have
// all their bits where it holds.
func compareVectors(body: *Body, operator: TokenKind, left, right: Operand, node, leftNode, rightNode: NodeId)->Operand
{
    let isLeft  = isVector(body.program, left.type)
    let isRight = isVector(body.program, right.type)
    let other   = isLeft ? right : left
    if isLeft and isRight ? left.type != right.type : not TypeTable.isNumeric(body.kindOf(other.type))
    {
        return rejectOperands(body, left, right, node, leftNode, rightNode, .SemaErrCompareOperandType)
    }

    let shape  = shapeOf(body, isLeft ? left.type : right.type)
    let first  = isLeft ? left : body.detach(convert(body, left, shape.lane, leftNode))
    let second = isRight ? right : body.detach(convert(body, right, shape.lane, rightNode))
    if first.isError() or second.isError()
    {
        return Operand.error()
    }

    let type       = shape.machine
    let isUnsigned = not shape.isSigned and not shape.isFloat
    var code       = codeOf(body, shape)
    body.locate(node)
    if usesLanes(body, shape, node)
    {
        return compareDeviceLanes(body, operator, shape, first, second)
    }

    if shape.isSmall
    {
        return compareLanes(body, operator, shape, first, second, node, leftNode, rightNode)
    }

    let a = isLeft ? body.addressOf(first) : splat(body, shape, first)
    let b = isRight ? body.addressOf(second) : splat(body, shape, second)
    var result: IrValue
    switch operator
    {
    case .SymEqualEqual:   result = code.run(.Eq, type, a, b)
    case .SymBangEqual:    result = shape.isFloat ? code.run(.Ne, type, a, b) : code.invert(code.run(.Eq, type, a, b))
    case .SymLess:         result = code.above(type, b, a, isUnsigned)
    case .SymGreater:      result = code.above(type, a, b, isUnsigned)
    case .SymLessEqual:    result = shape.isFloat ? code.run(.Ge, type, b, a) : code.invert(code.above(type, a, b, isUnsigned))
    case .SymGreaterEqual: result = shape.isFloat ? code.run(.Ge, type, a, b) : code.invert(code.above(type, b, a, isUnsigned))
    default:               return rejectOperator(body, shape.type, node)
    }

    return vectorAt(maskShape(body, shape).type, result)
}

// Returns a vector that later code cannot change, since what it was read from can.
func heldVector(body: *Body, value: Operand)->Operand
{
    if value.kind != .Place or value.flags & .Temporary or value.flags & (.Let | .Parameter) and not (value.flags & .Mutable)
    {
        return value
    }

    let copy = body.addStorage(value.type)
    body.store(copy, value)
    return copy
}
