#global internal
#global namespace Semantic

using Core, Core.Math

// Returns whether an intrinsic only works on vectors.
func isVectorIntrinsic(kind: IntrinsicKind)->bool => kind >= .VecAesDecryptLastRound and kind <= .VecWidenLo

// Reads what the processor tells about itself.
func lowerCpu(body: *Body, kind: IntrinsicKind, node: NodeId, list: [..] const u32, values: *Array!{Operand})->Operand
{
    let builder = ref body.builder
    if kind == .X64ReadXcr0
    {
        let place = builder.addSlot(4, 4)
        builder.emit({op: .Vector, type: .I32, dst: NoValue, a: place, b: place, imm: place, detail: vectorDetail(.ReadXcr0, false)})
        return Operand.value(Native.U32, builder.load(.I32, place))
    }

    let leaf    = convert(body, values[1], Native.U32, list[1])
    let subleaf = convert(body, values[2], Native.U32, list[2])
    if leaf.isError() or subleaf.isError() or not isMemory(body, values[0], true)
    {
        return leaf.isError() or subleaf.isError() ? Operand.error() : rejectArgument(body, values[0], node)
    }

    markAddress(body, values[0], 16, list[0], node)
    let place = body.scalar(values[0])
    builder.store(.I32, place, 0, body.scalar(leaf))
    builder.store(.I32, place, 4, body.scalar(subleaf))
    builder.emit({op: .Vector, type: .I32, dst: NoValue, a: place, b: place, imm: place, detail: vectorDetail(.CpuId, false)})
    return Operand.nothing()
}

// Returns whether an intrinsic for numbers has instructions for whole vectors, rather than for one lane at a time.
private func hasVectorForm(kind: IntrinsicKind)->bool
{
    switch kind
    {
    case .Min, .Max, .Abs, .Sqrt, .Floor, .Ceil, .Trunc, .MulAdd, .FusedMulAdd: return true
    case .Rol, .Ror, .CountOnes, .TrailingZeros, .LeadingZeros, .ByteSwap:      return true
    default: return false
    }
}

// Holds a call to an intrinsic whose first operand is a vector.
private struct VectorCall
{
    body:  *Body
    kind:  IntrinsicKind
    node:  NodeId
    list:  [..] const u32
    value: Operand         // First argument
    shape: VectorShape     // Shape of the first argument
}

private impl VectorCall
{
    mtd reject()->Operand => rejectArgument(.body, .value, .node)

    mtd code()->VectorCode => {.body, .shape.isWide}

    mtd first()->IrValue => .body.addressOf(.value)

    mtd result(shape: VectorShape, address: IrValue)->Operand => vectorAt(shape.type, address)
    mtd result(address: IrValue)->Operand => vectorAt(.shape.type, address)

    // Evaluates argument `index`, which has type `type`.
    mtd argument(index: u64, type: TypeId)->Operand
    {
        let node  = .list[index]
        let value = evaluateValue(.body, node, type)
        return value.isError()
               ? value
               : .body.detach(convert(.body, value, type, node, {role: .Argument, index: cast(u32, index + 1)}))
    }

    // Evaluates argument `index`, a vector of the same type as the first one.
    mtd same(index: u64)->Operand => .argument(index, .shape.type)

    // Evaluates argument `index`, a number that the instruction itself holds.
    mtd selector(index: u64)->Operand
    {
        let value = .argument(index, Native.U8)
        return value.isError() or value.kind == .Constant ? value : .body.reject(.SemaErrExprNotConst, .list[index])
    }

    // Writes one operation on the first argument and another one.
    mtd binary(op: IrVector, type: IrType, shape: VectorShape, other: Operand, selector = 0_u8)->Operand
    {
        if other.isError()
        {
            return other
        }

        .body.locate(.node)
        return .result(shape, .code().run(op, type, .first(), .body.addressOf(other), selector))
    }
}

// Returns the shape whose lanes have another width, for a vector of the same size.
private func resized(body: *Body, shape: VectorShape, bits: u32, isSigned: bool)->VectorShape
{
    return vectorOf(body, laneOf(bits, isSigned), shape.count * shape.bits / bits)
}

// Lowers a call to an intrinsic of `Swag` that only works on vectors.
func lowerVector(body: *Body, kind: IntrinsicKind, node: NodeId, list: [..] const u32)->Operand
{
    if kind == .VecSplat or kind == .VecSplatWide
    {
        return lowerSplat(body, node, list[0], kind == .VecSplatWide)
    }

    if kind == .VecGather
    {
        return lowerGather(body, node, list)
    }

    if kind == .VecClmul2XorPair or
       kind == .VecClmul2XorQuad or
       kind == .VecWeightedByteSums or
       kind == .VecCarrylessProductSum16
    {
        return lowerRange(body, kind, node, list)
    }

    let value = evaluateValue(body, list[0])
    if value.isError()
    {
        return value
    }

    if not isVector(body.program, value.type)
    {
        return rejectArgument(body, value, node)
    }

    if usesLanes(body, shapeOf(body, value.type), node)
    {
        return lowerDeviceVector(body, kind, node, list, value)
    }

    if kind == .VecCross or kind == .VecDot or kind == .VecLength or kind == .VecNormalized
    {
        return lowerGeometry(body, kind, node, list, value)
    }

    if shapeOf(body, value.type).isSmall
    {
        return lowerSmallVector(body, kind, node, list, value)
    }

    // The next arguments can change what the first one names.
    let isLast = list.count == 1 or not actsBetween(body, list[0], list[list.count - 1])
    return lowerLanes(body, kind, node, list, isLast ? value : heldVector(body, value))
}

// Lowers a call to an intrinsic that also works on scalars, when its first argument is a vector.
func lowerNumberVector(body: *Body, kind: IntrinsicKind, node: NodeId, list: [..] const u32, values: *Array!{Operand})->Operand
{
    let shape   = shapeOf(body, values[0].type)
    let isTurn  = kind == .Rol or kind == .Ror
    let hasLane = usesLanes(body, shape, node)
    let isWhole = hasVectorForm(kind) and not shape.isSmall and not hasLane
    for i in 1 until values.count
    {
        // A number stands for a vector filled with it.
        let isFilled = not isTurn and TypeTable.isNumeric(body.kindOf(values[i].type))
        let wanted   = isTurn ? Native.U8 : isFilled ? shape.lane : shape.type
        values[i] = body.detach(convert(body, values[i], wanted, list[i], {role: .Argument, index: cast(u32, i + 1)}))
        if values[i].isError()
        {
            return values[i]
        }

        if isFilled and isWhole
        {
            values[i] = vectorAt(shape.type, splat(body, shape, values[i]))
        }
    }

    body.locate(node)
    var code     = codeOf(body, shape)
    let type     = shape.machine
    let isPlain  = not shape.isFloat and not shape.isSigned
    let isLikely = isTurn or
                   kind == .CountOnes or
                   kind == .TrailingZeros or
                   kind == .LeadingZeros or
                   kind == .ByteSwap and
                   shape.bits != 8
                   ? isPlain
                   : kind == .Min or kind == .Max or (kind == .Abs ? not isPlain : shape.isFloat)
    if not isLikely
    {
        return rejectArgument(body, values[0], node)
    }

    if hasLane
    {
        return lowerDeviceNumbers(body, kind, shape, values)
    }

    if not isWhole
    {
        return lowerNumberLanes(body, kind, shape, node, list, values)
    }

    let a = body.addressOf(values[0])
    var result: IrValue
    switch kind
    {
    case .Min, .Max:
        result = code.extreme(shape, a, body.addressOf(values[1]), kind == .Max)

    case .Abs:
        if shape.isFloat
        {
            result = code.both(a, code.fill(integerOf(type), (1_u64 << (shape.bits - 1)) - 1))
        }
        else if type == .I64
        {
            let sign = code.run(.Gt, .I64, code.zero(), a)
            result = code.run(.Sub, .I64, code.differ(a, sign), sign)
        }
        else
        {
            result = code.run(.Abs, type, a)
        }

    case .Sqrt:
        result = code.run(.Sqrt, type, a)

    case .Floor:
        result = code.run(.Floor, type, a)

    case .Ceil:
        result = code.run(.Ceil, type, a)

    case .Trunc:
        result = code.run(.Trunc, type, a)

    case .MulAdd:
        let product = code.run(.Mul, type, a, body.addressOf(values[1]), RoundedLanes)
        result = code.run(.Add, type, product, body.addressOf(values[2]), RoundedLanes)

    case .FusedMulAdd:
        result = code.copy(a)
        code.into(result, .MulAdd, type, body.addressOf(values[1]), body.addressOf(values[2]))

    case .Rol, .Ror:
        result = turn(ref code, shape, a, values[1], kind == .Rol)

    case .CountOnes:
        result = code.countOnes(type, a)

    case .TrailingZeros:

        // The bits below the lowest one: `~x & (x - 1)`.
        let below = code.run(.Add, type, a, code.fill(.I64, Swag.U64.Max))
        result = code.countOnes(type, code.run(.AndNot, .I64, a, below))

    case .LeadingZeros:

        // The bits above the highest one.
        var filled = a
        var step   = 1_u64
        while step < shape.bits
        {
            filled = code.either(filled, code.shift(.ShrU, type, filled, step))
            step   <<= 1
        }

        result = code.countOnes(type, code.invert(filled))

    case .ByteSwap:
        var table: [16] u64
        let size = shape.bits / 8
        for i in 16_u32
        {
            table[i] = i ^ (size - 1)
        }

        result = code.run(.Permute, .I8, a, code.known(1, table))

    default:
        return body.unsupported(node, "this intrinsic on a vector")
    }

    return vectorAt(shape.type, result)
}

// Turns the bits of each lane.
private func turn(code: *VectorCode, shape: VectorShape, a: IrValue, count: Operand, isLeft: bool)->IrValue
{
    let builder = ref code.body.builder
    let mask    = cast(u64, shape.bits - 1)
    if count.kind == .Constant and count.bits % 8 == 0 and shape.bits > 8
    {
        // The bytes only change places.
        let bytes = shape.bits / 8
        let steps = cast(u32, count.bits & mask) / 8
        var places: [32] u64
        for i in 32_u32
        {
            places[i] = i / bytes * bytes + (i + (isLeft ? bytes - steps : steps)) % bytes
        }

        return steps ? moveBytes(code, a, places) : code.copy(a)
    }

    var amount: IrValue
    var back:   IrValue
    if count.kind == .Constant
    {
        amount = code.fill(.I64, count.bits & mask)
        back   = code.fill(.I64, (shape.bits - count.bits % shape.bits) & mask)
    }
    else
    {
        let limit = builder.constant(.I64, mask)
        let wide  = builder.compute(.And, .I64, builder.compute(.ExtendU, .I64, code.body.scalar(count)), limit)
        let rest  = builder.compute(.And, .I64, builder.compute(.Neg, .I64, wide), limit)
        amount = builder.addSlot(16, 16)
        back   = builder.addSlot(16, 16)
        builder.clearMemory(amount, 0, 16)
        builder.clearMemory(back, 0, 16)
        builder.store(.I64, amount, 0, wide)
        builder.store(.I64, back, 0, rest)
    }

    let left  = code.shiftBy(.Shl, shape.machine, a, isLeft ? amount : back)
    let right = code.shiftBy(.ShrU, shape.machine, a, isLeft ? back : amount)
    return code.either(left, right)
}

private func lowerSplat(body: *Body, node, valueNode: NodeId, isWide: bool)->Operand
{
    let value = evaluateValue(body, valueNode)
    let lane  = body.detach(settle(body, value, valueNode))
    if lane.isError()
    {
        return lane
    }

    let type = body.program.types.plainOf(lane.type)
    let kind = body.kindOf(type)
    if not TypeTable.isInteger(kind) and not TypeTable.isFloat(kind)
    {
        return rejectArgument(body, lane, node)
    }

    body.locate(node)
    let shape = vectorOf(body, type, (isWide ? 256 : 128) / bitWidth(kind))
    // Device vectors are values. A native SIMD splat writes into a separate
    // slot, which would leave its destination uninitialized on the device.
    if usesLanes(body, shape, node)
    {
        return fillDeviceLanes(body, shape, lane)
    }

    let filled = splat(body, shape, lane)

    // The lanes of a constant are in the module data, which a variable must not take as its own storage.
    return lane.kind == .Constant ? Operand.place(shape.type, filled, flags: .Let | .Temporary) : vectorAt(shape.type, filled)
}

private func lowerGather(body: *Body, node: NodeId, list: [..] const u32)->Operand
{
    let builder = ref body.builder
    let base    = body.detach(evaluateValue(body, list[0]))
    let indices = evaluateValue(body, list[1])
    if base.isError() or indices.isError()
    {
        return Operand.error()
    }

    let pointer = body.typeOf(base.type)
    if pointer.kind != .BlockPointer or pointer.element != Native.S32
    {
        return rejectArgument(body, base, node)
    }

    if not isVector(body.program, indices.type) or body.typeOf(indices.type).element != Native.U32
    {
        return rejectArgument(body, indices, node)
    }

    body.locate(node)
    markAddress(body, base, 0, list[0], node)
    let shape  = shapeOf(body, indices.type)
    let result = body.addStorage(vectorOf(body, Native.S32, shape.count).type)
    let start  = body.scalar(base)
    let from   = body.addressOf(indices)
    for i in shape.count
    {
        let index  = builder.compute(.ExtendU, .I64, builder.load(.I32, from, i * 4))
        let offset = builder.compute(.Shl, .I64, index, builder.constant(.I64, 2))
        builder.store(.I32, result.first, i * 4, builder.load(.I32, builder.compute(.Add, .I64, start, offset)))
    }

    return result
}

private func lowerLanes(body: *Body, kind: IntrinsicKind, node: NodeId, list: [..] const u32, value: Operand)->Operand
{
    let shape = shapeOf(body, value.type)
    var call  = VectorCall{body, kind, node, list, value, shape}
    let type  = shape.machine
    let isInt = not shape.isFloat
    let bits  = shape.bits
    switch kind
    {
    case .VecSatAdd, .VecSatSub:
        let isAdd = kind == .VecSatAdd
        let op    = shape.isSigned ? (isAdd ? IrVector.AddSatS : .SubSatS) : isAdd ? .AddSatU : .SubSatU
        return isInt and bits <= 16 ? call.binary(op, type, shape, call.same(1)) : call.reject()

    case .VecAvgR:
        return isInt and bits <= 16 and not shape.isSigned ? call.binary(.AverageU, type, shape, call.same(1)) : call.reject()

    case .VecInterleaveLo, .VecInterleaveHi:
        let op = kind == .VecInterleaveLo ? IrVector.UnpackLow : .UnpackHigh
        return isInt and not shape.isSigned ? call.binary(op, type, shape, call.same(1)) : call.reject()

    case .VecMulRoundQ15:
        return shape.lane == Native.S16 ? call.binary(.MulHighRound, .I16, shape, call.same(1)) : call.reject()

    case .VecMadd:
        return shape.lane == Native.S16 ? call.binary(.MulAddPairs, .I16, resized(body, shape, 32, true), call.same(1)) : call.reject()

    case .VecMaddUBS:
        let signed = resized(body, shape, 8, true)
        return shape.lane == Native.U8
               ? call.binary(.MulAddPairsSat, .I8, resized(body, shape, 16, true), call.argument(1, signed.type))
               : call.reject()

    case .VecSad:
        if not isInt or bits != 8
        {
            return call.reject()
        }

        let other = call.same(1)
        if other.isError() or not shape.isSigned
        {
            return call.binary(.SumAbsDiff, .I8, resized(body, shape, 64, false), other)
        }

        // The distance between two numbers does not change when both move.
        body.locate(node)
        var code  = call.code()
        let bias  = code.fill(.I8, 0x80)
        let left  = code.differ(call.first(), bias)
        let right = code.differ(body.addressOf(other), bias)
        return call.result(resized(body, shape, 64, false), code.run(.SumAbsDiff, .I8, left, right))

    case .VecPerm:
        return shape.lane == Native.U8 ? call.binary(.Permute, .I8, shape, call.same(1)) : call.reject()

    case .VecPackUS, .VecPackSS:
        let op = kind == .VecPackUS ? IrVector.PackU : .PackS
        return shape.isSigned and (bits == 16 or bits == 32)
               ? call.binary(op, type, resized(body, shape, bits / 2, op == .PackS), call.same(1))
               : call.reject()

    case .VecMulHi:
        let other = isInt ? call.same(1) : call.reject()
        body.locate(node)
        return other.isError() ? other : call.result(call.code().multiplyHigh(type, call.first(), body.addressOf(other), shape.isSigned))

    case .VecWidenLo, .VecWidenHi:
        body.locate(node)
        return isInt and bits != 64
               ? call.result(resized(body, shape, bits * 2, shape.isSigned), call.code().widen(type, call.first(), shape.isSigned, kind == .VecWidenHi))
               : call.reject()

    case .VecTruncS32:
        body.locate(node)
        return shape.lane == Native.F32
               ? call.result(resized(body, shape, 32, true), call.code().run(.TruncToInt, .I32, call.first()))
               : call.reject()

    case .VecHalfLo, .VecHalfHi:
        if not shape.isWide
        {
            return call.reject()
        }

        body.locate(node)
        let half = body.addStorage(vectorOf(body, shape.lane, shape.count / 2).type)
        body.builder.copyVector(half.first, 0, call.first(), kind == .VecHalfHi ? 16 : 0, 16)
        return half

    case .VecJoin:
        let other = shape.isWide ? call.reject() : call.same(1)
        if other.isError()
        {
            return other
        }

        body.locate(node)
        let whole = body.addStorage(vectorOf(body, shape.lane, shape.count * 2).type)
        body.builder.copyVector(whole.first, 0, call.first(), 0, 16)
        body.builder.copyVector(whole.first, 16, body.addressOf(other), 0, 16)
        return whole

    case .VecDotAddPairs:
        let words = resized(body, shape, 16, true)
        let left  = shape.lane == Native.S32 ? call.argument(1, words.type) : call.reject()
        let right = left.isError() ? left : call.argument(2, words.type)
        if right.isError()
        {
            return right
        }

        body.locate(node)
        var code  = call.code()
        let pairs = code.run(.MulAddPairs, .I16, body.addressOf(left), body.addressOf(right))
        return call.result(code.run(.Add, .I32, call.first(), pairs))

    case .VecClmul:
        let other = shape.lane == Native.U64 ? call.same(1) : call.reject()
        let which = other.isError() ? other : call.selector(2)
        return which.isError() ? which : call.binary(.MulCarryless, .I64, shape, other, cast(u8, which.bits & 0x11))

    case .VecRotateRight:
        let count = isInt and not shape.isSigned and bits >= 32 ? call.selector(1) : call.reject()
        if count.isError()
        {
            return count
        }

        body.locate(node)
        var code = call.code()
        return call.result(code.run(.RotateRight, type, call.first(), call.first(), cast(u8, count.bits & (bits - 1))))

    case .VecMask, .VecAny, .VecAll:
        body.locate(node)
        return isInt and not shape.isSigned ? lowerMask(ref call) : call.reject()

    case .VecReduceAdd, .VecReduceMin, .VecReduceMax:
        body.locate(node)
        return lowerReduce(ref call)

    case .VecReduceAnd, .VecReduceOr, .VecReduceXor:
        body.locate(node)
        return isInt ? lowerReduce(ref call) : call.reject()

    case .VecSelect:
        return lowerSelect(ref call)

    case .VecAlign:
        return lowerAlign(ref call)

    case .VecShuffle:
        return lowerShuffle(ref call, false)

    case .VecShuffle2:
        return lowerShuffle(ref call, true)

    case .VecMultiplyAdd52Low, .VecMultiplyAdd52High:
        return shape.lane == Native.U64 ? lowerMultiplyAdd52(ref call) : call.reject()

    default:
        return lowerCrypto(ref call)
    }
}

// Gathers the sign of each lane.
private func lowerMask(call: *VectorCall)->Operand
{
    let builder = ref call.body.builder
    let shape   = call.shape
    var code    = call.code()
    let signs   = signsOf(ref code, shape, call.first())
    if call.kind == .VecMask
    {
        return Operand.value(Native.U32, signs)
    }

    let isAll = call.kind == .VecAll
    let every = builder.constant(.I32, isAll ? (1_u64 << shape.count) - 1 : 0)
    return Operand.value(Native.Bool, builder.compare(isAll ? .Eq : .Ne, .I32, signs, every))
}

// Returns one bit for each lane, its highest one.
private func signsOf(code: *VectorCode, shape: VectorShape, a: IrValue)->IrValue
{
    if shape.bits != 16
    {
        return code.signs(shape.machine, a)
    }

    // A byte is enough for the sign of a word. Each half of the vector gives its own eight.
    let bytes = code.signs(.I8, code.run(.PackS, .I16, a, code.zero()))
    if not shape.isWide
    {
        return bytes
    }

    let builder = ref code.body.builder
    let high    = builder.compute(.ShrU, .I32, bytes, builder.constant(.I32, 8))
    return builder.compute(.Or, .I32, high, builder.compute(.And, .I32, bytes, builder.constant(.I32, 0xFF)))
}

// Combines every lane, the adjacent ones first.
private func lowerReduce(call: *VectorCall)->Operand
{
    let body    = call.body
    let builder = ref body.builder
    let shape   = call.shape
    let type    = shape.machine
    var code    = call.code()
    if call.kind == .VecReduceAdd and type == .I8
    {
        // The sum of the differences with zero is the one of the bytes.
        let sums  = code.run(.SumAbsDiff, .I8, call.first(), code.zero())
        var total = code.lane(.I64, sums, 0)
        for i in 1 until shape.isWide ? 4_u64 : 2
        {
            total = builder.compute(.Add, .I64, total, code.lane(.I64, sums, i))
        }

        return Operand.value(shape.lane, builder.compute(.Truncate, .I8, total))
    }

    if not shape.isFloat and shape.count > 4
    {
        return Operand.value(shape.lane, code.fold(shape, call.kind, call.first()))
    }

    var lanes: [8] IrValue
    let source = call.first()
    for i in shape.count
    {
        lanes[i] = code.lane(type, source, i)
    }

    var count = shape.count
    while count > 1
    {
        count >>= 1
        for i in count
        {
            lanes[i] = combineLanes(body, call.kind, shape, lanes[i * 2], lanes[i * 2 + 1])
        }
    }

    return Operand.value(shape.lane, lanes[0])
}

func combineLanes(body: *Body, kind: IntrinsicKind, shape: VectorShape, a, b: IrValue)->IrValue
{
    let builder = ref body.builder
    let type    = shape.machine
    let isFloat = shape.isFloat
    switch kind
    {
    case .VecReduceAdd: return builder.compute(isFloat ? .AddF : .Add, type, a, b)
    case .VecReduceAnd: return builder.compute(.And, type, a, b)
    case .VecReduceOr:  return builder.compute(.Or, type, a, b)
    case .VecReduceXor: return builder.compute(.Xor, type, a, b)
    default: break
    }

    // The second one is kept when nothing tells which comes first.
    let isMax = kind == .VecReduceMax
    let test  = builder.compare(isFloat ? .LtF : shape.isSigned ? .LtS : .LtU, type, isMax ? b : a, isMax ? a : b)
    return builder.compute(.Select, type, a, b, test)
}

private func lowerSelect(call: *VectorCall)->Operand
{
    // The type of the two others tells the one of the mask.
    let body = call.body
    let yes  = evaluateValue(body, call.list[1])
    if yes.isError() or not isVector(body.program, yes.type)
    {
        return yes.isError() ? yes : rejectArgument(body, yes, call.node)
    }

    let no     = call.argument(2, yes.type)
    let wanted = maskShape(body, shapeOf(body, yes.type))
    let mask   = convert(body, call.value, wanted.type, call.list[0], {role: .Argument, index: 1})
    if no.isError() or mask.isError()
    {
        return Operand.error()
    }

    body.locate(call.node)
    return vectorAt(yes.type, call.code().choose(call.first(), body.addressOf(yes), body.addressOf(no)))
}

private func lowerAlign(call: *VectorCall)->Operand
{
    let body    = call.body
    let builder = ref body.builder
    let other   = call.same(1)
    let count   = other.isError() ? other : call.argument(2, Native.U8)
    if count.isError() or count.kind == .Constant
    {
        return count.isError() ? count : call.binary(.ByteAlign, .I8, call.shape, other, cast(u8, Math.min(count.bits, 32)))
    }

    // The bytes are read from the two vectors and what follows them, side by side.
    body.locate(call.node)
    let line   = builder.addSlot(64, 16)
    let result = body.addStorage(call.shape.type)
    let limit  = builder.constant(.I64, 32)
    let asked  = builder.compute(.ExtendU, .I64, body.scalar(count))
    let from   = builder.compute(.Select, .I64, limit, asked, builder.compare(.LtU, .I64, limit, asked))
    let start  = builder.compute(.Add, .I64, line, from)
    let first  = call.first()
    let second = body.addressOf(other)
    builder.clearMemory(line, 32, 32)
    for half in call.shape.isWide ? 2_u64 : 1
    {
        builder.copyVector(line, 0, first, half * 16, 16)
        builder.copyVector(line, 16, second, half * 16, 16)
        builder.copyVector(result.first, half * 16, start, 0, 16)
    }

    return result
}

// Moves the lanes of one vector, or of two side by side, to the places a pattern tells.
private func lowerShuffle(call: *VectorCall, isPair: bool)->Operand
{
    let body  = call.body
    let shape = call.shape
    if shape.isWide and shape.bits < 32
    {
        return call.reject()
    }

    let other   = isPair ? call.same(1) : Operand.nothing()
    let mask    = maskShape(body, shape)
    let pattern = other.isError() ? other : call.argument(isPair ? 2 : 1, mask.type)
    if pattern.isError()
    {
        return pattern
    }

    body.locate(call.node)
    let first  = call.first()
    let second = isPair ? body.addressOf(other) : first
    let limit  = shape.count * (isPair ? 2 : 1)
    var code   = call.code()
    if pattern.kind == .Data
    {
        var lanes: [16] u64
        for i in shape.count
        {
            lanes[i] = body.loadData(mask.lane, pattern.bits + i * shape.bits / 8).bits & (limit - 1)
        }

        return call.result(shuffleKnown(ref code, shape, first, second, lanes))
    }

    let places = moverOf(ref code, shape, body.addressOf(pattern))
    let left   = moveLanes(ref code, shape, first, places)
    if not isPair
    {
        return call.result(left)
    }

    // The bit that tells the vector goes to the sign of its lane, then to each byte.
    let right   = moveLanes(ref code, shape, second, places)
    let index   = body.addressOf(pattern)
    let isBytes = shape.bits == 8
    let lane    = isBytes ? IrType.I16 : integerOf(shape.machine)
    let above   = isBytes ? 3_u64 : shape.bits - 1 - Swag.trailingZeros(cast(u32, shape.count))
    let signs   = code.shift(.Shl, lane, index, above)
    let marks   = code.run(.Gt, isBytes ? .I8 : lane, code.zero(), signs)
    return call.result(code.choose(marks, right, left))
}

// Returns what tells the machine to move lanes to the places of `pattern`, a vector that can be anything.
private func moverOf(code: *VectorCode, shape: VectorShape, pattern: IrValue)->IrValue
{
    switch shape.bits
    {
    case 8:
        return code.both(pattern, code.fill(.I8, 15))

    case 16:

        // The two bytes of each lane.
        let index = code.both(pattern, code.fill(.I16, 7))
        return code.run(.Add, .I16, code.run(.Mul, .I16, index, code.fill(.I16, 0x0202)), code.fill(.I16, 0x0100))

    case 64:

        // The two halves of each lane.
        let low  = code.both(code.run(.Add, .I64, pattern, pattern), code.fill(.I64, 6))
        let high = code.shift(.Shl, .I64, low, 32)
        return code.either(code.either(low, high), code.fill(.I64, 0x1_0000_0000))

    default:
        return pattern
    }
}

private func moveLanes(code: *VectorCode, shape: VectorShape, value, places: IrValue)->IrValue
{
    return shape.bits < 32 ? code.run(.Permute, .I8, value, places) : code.run(shape.isWide ? .PermuteWide : .PermuteLanes, .I32, value, places)
}

// Moves lanes whose places are known. Those from `count` on belong to `second`.
private func shuffleKnown(code: *VectorCode, shape: VectorShape, first, second: IrValue, lanes: [16] u64)->IrValue
{
    // Bytes from 32 on are the ones of `second`.
    let size       = cast(u64, shape.bits / 8)
    let all        = code.size()
    var lefts, rights: [32] u64
    var usesFirst  = false
    var usesSecond = false
    for i in all
    {
        let lane     = lanes[i / size]
        let isSecond = lane >= shape.count
        let place    = lane % shape.count * size + i % size
        lefts[i]   = isSecond ? NoPlace : place
        rights[i]  = isSecond ? place : NoPlace
        usesFirst  = usesFirst or not isSecond
        usesSecond = usesSecond or isSecond
    }

    if not usesFirst or not usesSecond
    {
        let source = usesFirst ? first : second
        let result = moveBytesOf(code, source, usesFirst ? lefts : rights)
        return result == source ? code.copy(source) : result
    }

    for isTurned in [false, true]
    {
        let one    = isTurned ? second : first
        let two    = isTurned ? first : second
        let result = joinBytes(code, one, two, isTurned ? rights : lefts, isTurned ? lefts : rights)
        if result != NoValue
        {
            return result
        }
    }

    if size >= 4
    {
        var selector = 0_u8
        for i in all / 4
        {
            selector |= lefts[i * 4] == NoPlace ? 1_u8 << cast(u32, i) : 0
        }

        return code.run(.Blend, .I32, moveBytesOf(code, first, lefts), moveBytesOf(code, second, rights), selector)
    }

    return code.either(moveBytes(code, first, lefts), moveBytes(code, second, rights))
}

private const NoPlace = 0xFF_u64     // The byte is not one of this vector

// Returns the result of the one operation that takes the bytes of two vectors to their places, or `NoValue`.
private func joinBytes(code: *VectorCode, one, two: IrValue, lefts, rights: [32] u64)->IrValue
{
    let all = code.size()
    if code.isWide
    {
        // Whole halves.
        var selector = 0_u8
        var isWhole  = true
        for i in all
        {
            let isRight = lefts[i] == NoPlace
            let place   = isRight ? rights[i] : lefts[i]
            let half    = cast(u8, place / 16) + (isRight ? 2 : 0)
            isWhole = isWhole and
                      place % 16 == i % 16 and
                      (i % 16 == 0 or (selector >> cast(u32, i / 16 * 4) & 3) == half)
            selector |= i % 16 == 0 ? half << cast(u32, i / 16 * 4) : 0
        }

        if isWhole
        {
            return code.run(.PickHalves, .I32, one, two, selector)
        }
    }

    // Lanes in turn from the two vectors.
    for type in [IrType.I8, .I16, .I32, .I64]
    {
        let size = sizeOf(type)
        for isHigh in [false, true]
        {
            var holds = true
            for i in all
            {
                let half  = i % 16
                let lane  = half / size
                let place = i / 16 * 16 + (isHigh ? 8_u64 : 0) + lane / 2 * size + half % size
                holds = holds and (lane % 2 ? rights[i] : lefts[i]) == place
            }

            if holds
            {
                return code.run(isHigh ? .UnpackHigh : .UnpackLow, type, one, two)
            }
        }
    }

    // The end of a vector and the start of the other one.
    let start = lefts[0]
    if start == NoPlace or start >= 16
    {
        return NoValue
    }

    for i in all
    {
        let place = i % 16 + start
        let half  = i / 16 * 16
        if (place < 16 ? lefts[i] : rights[i]) != half + place % 16
        {
            return NoValue
        }
    }

    return code.run(.ByteAlign, .I8, one, two, cast(u8, start))
}

// Moves the bytes of one vector. Nothing reads the ones of the result that have no place.
private func moveBytesOf(code: *VectorCode, value: IrValue, places: [32] u64)->IrValue
{
    let all     = code.size()
    var isSame  = true
    var isNear  = true     // Each byte stays in its half
    var isLanes = true     // Lanes of 32 bits move as a whole
    for i in all where places[i] != NoPlace
    {
        isSame  = isSame and places[i] == i
        isNear  = isNear and places[i] / 16 == i / 16
        isLanes = isLanes and places[i] % 4 == i % 4 and places[i] / 4 == places[i / 4 * 4] / 4
    }

    if isSame
    {
        return value
    }

    if not isLanes
    {
        return moveBytes(code, value, places)
    }

    var table: [8] u64
    for i in all / 4
    {
        table[i] = places[i * 4] == NoPlace ? i : places[i * 4] / 4
    }

    return code.run(isNear ? .PermuteLanes : .PermuteWide, .I32, value, code.known(4, table))
}

// Moves the bytes of one vector inside its halves. The ones without a place become zero.
private func moveBytes(code: *VectorCode, value: IrValue, places: [32] u64)->IrValue
{
    var table: [32] u64
    for i in code.size()
    {
        table[i] = places[i] == NoPlace ? 0x80 : places[i] % 16
    }

    return code.run(.Permute, .I8, value, code.known(1, table))
}

// Adds one half of the 104-bit products of numbers of 52 bits.
private func lowerMultiplyAdd52(call: *VectorCall)->Operand
{
    let body  = call.body
    let left  = call.same(1)
    let right = left.isError() ? left : call.same(2)
    if right.isError()
    {
        return right
    }

    body.locate(call.node)
    var code = call.code()
    let sum  = code.copy(call.first())
    code.into(sum, call.kind == .VecMultiplyAdd52Low ? .MulAdd52Low : .MulAdd52High, .I64, body.addressOf(left), body.addressOf(right))
    return call.result(sum)
}

// Lowers the operations of the processor for ciphers and digests, one instruction each.
private func lowerCrypto(call: *VectorCall)->Operand
{
    let shape = call.shape
    let kind  = call.kind
    if kind >= .VecAesDecryptLastRound and kind <= .VecAesInverseMixColumns
    {
        let isWhole = kind == .VecAesInverseMixColumns
        if shape.lane != Native.U8 and (shape.lane != Native.U32 or not shape.isWide or isWhole) or shape.lane == Native.U8 and shape.isWide
        {
            return call.reject()
        }

        switch kind
        {
        case .VecAesDecryptLastRound: return call.binary(.AesDecryptLast, .I8, shape, call.same(1))
        case .VecAesDecryptRound:     return call.binary(.AesDecrypt, .I8, shape, call.same(1))
        case .VecAesEncryptLastRound: return call.binary(.AesEncryptLast, .I8, shape, call.same(1))
        case .VecAesEncryptRound:     return call.binary(.AesEncrypt, .I8, shape, call.same(1))
        default: return call.binary(.AesInverseMix, .I8, shape, call.value)
        }
    }

    if shape.lane != Native.U32 or shape.isWide
    {
        return call.reject()
    }

    let other = call.same(1)
    if other.isError()
    {
        return other
    }

    switch kind
    {
    case .VecSha1Schedule1:
        return call.binary(.Sha1Schedule1, .I32, shape, other)

    case .VecSha1Schedule2:
        return call.binary(.Sha1Schedule2, .I32, shape, other)

    case .VecSha1NextE:
        return call.binary(.Sha1NextE, .I32, shape, other)

    case .VecSha256Schedule1:
        return call.binary(.Sha256Schedule1, .I32, shape, other)

    case .VecSha256Schedule2:
        return call.binary(.Sha256Schedule2, .I32, shape, other)

    case .VecSha1Rounds4:
        let phase = call.selector(2)
        return phase.isError() ? phase : call.binary(.Sha1Rounds, .I32, shape, other, cast(u8, phase.bits & 3))

    default:
        let words = call.same(2)
        if words.isError()
        {
            return words
        }

        call.body.locate(call.node)
        var code   = call.code()
        let result = code.copy(call.first())
        code.into(result, .Sha256Rounds, .I32, call.body.addressOf(other), call.body.addressOf(words))
        return call.result(result)
    }
}

// ------------------------------------------------------------------------------------------------
// Ranges of memory

// What works on more bytes than a vector of this compiler has, with its own operations.
//
// The processors that have these operations also have the ones on 32 bytes. The ranges can overlap, so every
// read comes before the writes. The state stays in variables rather than in an array, to be in registers.
private const VectorText =
    """
        alias Words = #simd [4] u64
        alias Bytes = #simd [32] u8
        alias Shorts = #simd [16] s16
        alias Unsigned = #simd [16] u16
        alias Counts = #simd [8] u32

        func read!{T}(from: [*] const u8, at: u64)->T
        {
        var result: T
        Swag.memcpy(ref result, ref from[at], 32)
        return result
        }

        #[Swag.Inline]
        func fold(value, factor, input: Words)->Words
        {
        return Swag.vecCarrylessMul(value, factor, 0) ^ Swag.vecCarrylessMul(value, factor, 0x11) ^ input
        }

        #[Swag.Inline]
        func shuffled(input: [*] const u8, at: u64, shuffle: Bytes)->Words
        {
        return cast #bit (Words, Swag.vecPermute(read!{Bytes}(input, at), shuffle))
        }

        func foldQuad(state: [*] u8, input: [*] const u8, groups: u64, isShuffled: bool)
        {
        if groups == 0
        {
            return
        }
        var a = read!{Words}(state, 0)
        var b = read!{Words}(state, 32)
        var c = read!{Words}(state, 64)
        var d = read!{Words}(state, 96)
        var e = read!{Words}(state, 128)
        var f = read!{Words}(state, 160)
        var g = read!{Words}(state, 192)
        var h = read!{Words}(state, 224)
        let left  = read!{Words}(state, 256)
        let right = read!{Words}(state, 288)
        if isShuffled
        {
         let first  = read!{Bytes}(state, 320)
         let second = read!{Bytes}(state, 352)
         for group in groups
         {
             a = fold(a, left, shuffled(input, group * 256, first))
             b = fold(b, right, shuffled(input, group * 256 + 32, second))
             c = fold(c, left, shuffled(input, group * 256 + 64, first))
             d = fold(d, right, shuffled(input, group * 256 + 96, second))
             e = fold(e, left, shuffled(input, group * 256 + 128, first))
             f = fold(f, right, shuffled(input, group * 256 + 160, second))
             g = fold(g, left, shuffled(input, group * 256 + 192, first))
             h = fold(h, right, shuffled(input, group * 256 + 224, second))
         }
        }
        else
        {
         for group in groups
         {
             a = fold(a, left, read!{Words}(input, group * 256))
             b = fold(b, right, read!{Words}(input, group * 256 + 32))
             c = fold(c, left, read!{Words}(input, group * 256 + 64))
             d = fold(d, right, read!{Words}(input, group * 256 + 96))
             e = fold(e, left, read!{Words}(input, group * 256 + 128))
             f = fold(f, right, read!{Words}(input, group * 256 + 160))
             g = fold(g, left, read!{Words}(input, group * 256 + 192))
             h = fold(h, right, read!{Words}(input, group * 256 + 224))
         }
        }

        let into = cast([*] Words, state)
        into[0] = a
        into[1] = b
        into[2] = c
        into[3] = d
        into[4] = e
        into[5] = f
        into[6] = g
        into[7] = h
        }

        // The products of a pair of bytes can be too large for 16 bits: the even bytes and the odd ones are
        // extended first, which `Swag.vecMulAddPairs` then adds on 32 bits.
        func weighBytes(result: [*] u32, input: [*] const u8, weights: [*] const s8, groups: u64)
        {
        let ones: Shorts = Swag.vecSplatWide(1_s16)
        let low:  Shorts = Swag.vecSplatWide(255_s16)
        let from   = cast([*] const u8, weights)
        let firsts = read!{Shorts}(from, 0)
        let lasts  = read!{Shorts}(from, 32)
        let evens  = (firsts << 8) >> 8
        let odds   = firsts >> 8
        let evens2 = (lasts << 8) >> 8
        let odds2  = lasts >> 8
        var sums, sums2, totals, totals2: Counts
        for group in groups
        {
         let bytes  = read!{Shorts}(input, group * 64)
         let even   = bytes & low
         let odd    = cast #bit (Shorts, cast #bit (Unsigned, bytes) >> 8)
         let bytes2 = read!{Shorts}(input, group * 64 + 32)
         let even2  = bytes2 & low
         let odd2   = cast #bit (Shorts, cast #bit (Unsigned, bytes2) >> 8)
         let pairs  = Swag.vecMulAddPairs(even, evens) + Swag.vecMulAddPairs(odd, odds)
         let pairs2 = Swag.vecMulAddPairs(even2, evens2) + Swag.vecMulAddPairs(odd2, odds2)
         totals  = totals + (sums << 6) + cast #bit (Counts, pairs)
         totals2 = totals2 + (sums2 << 6) + cast #bit (Counts, pairs2)
         sums    = sums + cast #bit (Counts, Swag.vecMulAddPairs(even + odd, ones))
         sums2   = sums2 + cast #bit (Counts, Swag.vecMulAddPairs(even2 + odd2, ones))
        }

        let into = cast([*] Counts, result)
        into[0] = sums
        into[1] = sums2
        into[2] = totals
        into[3] = totals2
        }

        func sumProducts(result: [*] u64, input: [*] const u8, factors: [*] const u8, shuffle: #simd [16] u8)
        {
        var low, middle, high: Words
        let order = Swag.vecJoin(shuffle, shuffle)
        var start = cast(Words, [result[0], result[1], 0, 0])
        for i in 8_u64
        {
         let data   = cast #bit (Words, Swag.vecPermute(read!{Bytes}(input, i * 32), order)) ^ start
         let factor = read!{Words}(factors, i * 32)
         start  ^= start
         low    ^= Swag.vecCarrylessMul(data, factor, 0)
         middle ^= Swag.vecCarrylessMul(data, factor, 0x10) ^ Swag.vecCarrylessMul(data, factor, 1)
         high   ^= Swag.vecCarrylessMul(data, factor, 0x11)
        }

        let lows    = Swag.vecHalfLo(low) ^ Swag.vecHalfHi(low)
        let middles = Swag.vecHalfLo(middle) ^ Swag.vecHalfHi(middle)
        let highs   = Swag.vecHalfLo(high) ^ Swag.vecHalfHi(high)
        result[0] = lows[0]
        result[1] = lows[1] ^ middles[0]
        result[2] = highs[0] ^ middles[1]
        result[3] = highs[1]
        }

        """

// More bytes than any object has.
private const NoBytes = 0xFFFFFFFFFFFFFFFF_u64

// Lowers an intrinsic that reads and writes ranges of memory instead of vectors.
private func lowerRange(body: *Body, kind: IntrinsicKind, node: NodeId, list: [..] const u32)->Operand
{
    let types   = ref body.program.types
    let isShort = kind == .VecClmul2XorPair or kind == .VecClmul2XorQuad and list.count == 5
    var values: Array!{Operand}
    for child, i in list
    {
        let isLast = i == 3 and kind == .VecCarrylessProductSum16
        let last   = isLast ? types.arrayOf(Native.U8, 16, .Simd) : isShort ? Native.U8 : Native.U64
        let isSize = isShort ? i >= 3 : i == list.count - 1
        var value  = evaluateValue(body, child, isSize ? last : 0)
        value = value.isError() or not isSize ? value : convert(body, value, last, child, {role: .Argument, index: cast(u32, i + 1)})
        if value.isError()
        {
            return value
        }

        if not isSize and not isMemory(body, value, i == 0)
        {
            return rejectArgument(body, value, node)
        }

        if isShort and isSize and value.kind != .Constant
        {
            return body.reject(.SemaErrExprNotConst, child)
        }

        values.add(body.detach(value))
    }

    body.locate(node)
    for value, i in values where i < 3
    {
        // A number of groups or of bytes says nothing of what is there.
        let bytes = kind == .VecClmul2XorPair ? 32_u64 : isShort ? 64_u64 : kind != .VecCarrylessProductSum16 ? NoBytes : i == 0 ? 32_u64 : 256_u64
        markAddress(body, value, bytes, list[i], node)
    }

    if isShort
    {
        return foldLanes(body, kind == .VecClmul2XorQuad ? 4 : 2, ref values)
    }

    let element  = body.typeOf(values[0].type).element
    let isMany   = kind == .VecClmul2XorQuad
    let isLonger = isMany and body.typeOf(element).count == 6
    let bytes    = types.blockPointerTo(Native.U8)
    let source   = types.blockPointerTo(Native.U8, .Const)
    let first    = body.scalar(values[0])
    let second   = Operand.value(source, body.scalar(values[1]))
    if isMany
    {
        return callVector(body, "foldQuad", [Operand.value(bytes, first), second, values[2], Operand.boolean(isLonger)], node)
    }

    let third = body.scalar(values[2])
    if kind == .VecWeightedByteSums
    {
        let words   = Operand.value(types.blockPointerTo(Native.U32), first)
        let weights = Operand.value(types.blockPointerTo(Native.S8, .Const), third)
        return callVector(body, "weighBytes", [words, second, weights, values[3]], node)
    }

    let words = Operand.value(types.blockPointerTo(Native.U64), first)
    return callVector(body, "sumProducts", [words, second, Operand.value(source, third), values[3]], node)
}

// Multiplies the halves of `count` lanes of 16 bytes twice, and adds other ones. Every lane is read
// before any is written.
private func foldLanes(body: *Body, count: u64, values: *Array!{Operand})->Operand
{
    let builder = ref body.builder
    var code    = VectorCode{body, false}
    let target  = body.scalar(values[0])
    let factor  = body.scalar(values[1])
    let addend  = body.scalar(values[2])
    var results: [4] IrValue
    for i in count
    {
        let a      = builder.addressAt(target, i * 16)
        let b      = builder.addressAt(factor, i * 16)
        let first  = code.run(.MulCarryless, .I64, a, b, cast(u8, values[3].bits & 0x11))
        let second = code.run(.MulCarryless, .I64, a, b, cast(u8, values[4].bits & 0x11))
        results[i] = code.differ(code.differ(first, second), builder.addressAt(addend, i * 16))
    }

    for i in count
    {
        builder.copyVector(target, i * 16, results[i], 0, 16)
    }

    return Operand.nothing()
}

private func callVector(body: *Body, name: string, values: [..] const Operand, node: NodeId)->Operand
{
    return callText(body, ref body.program.library.vectorScope, "vector", VectorText, name, values, node)
}
