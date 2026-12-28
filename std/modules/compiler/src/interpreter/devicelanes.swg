#global internal

using Core

// Writes a function of a device without vectors, for the interpreter, which only has numbers.
//
// Each lane becomes a value of its own. The first one takes the place of the vector.
private struct LaneSplitter
{
    source:   *const IrFunction
    result:   *IrFunction
    first:    Array!{u32}     // Value of the second lane of each vector, the next ones after it
    position: u32
}

// Tells whether some value of `function` has lanes.
func hasLaneValues(function: *const IrFunction)->bool
{
    for type in function.values where hasLanes(type)
    {
        return true
    }

    return false
}

// Writes in `result` the code of `source` without lanes.
func splitLaneValues(source: *const IrFunction, result: *IrFunction)
{
    deref result = deref source
    result.code.clear()
    var splitter = LaneSplitter{source, result}
    for type, i in source.values
    {
        splitter.first.add(cast(u32, result.values.count))
        for _ in 1 until laneCount(type)
        {
            discard result.addValue(laneOf(type))
        }

        result.values[i] = laneOf(type)
    }

    for block, i in source.blocks
    {
        result.beginBlock(cast(u32, i))
        for at in block.first until block.first + block.count
        {
            splitter.visit(ref source.code[at])
        }

        result.blocks[i].count = cast(u32, result.code.count) - result.blocks[i].first
    }
}

private impl LaneSplitter
{
    // Returns the value of a lane. The lanes of a number are all itself.
    mtd const laneAt(value, lane: u32)->u32 => lane == 0 or not hasLanes(.source.values[value]) ? value : .first[value] + lane - 1

    mtd const countOf(value: u32)->u32 => laneCount(.source.values[value])

    mtd emit(inst: IrInst)
    {
        .result.code.add(inst)
        .result.code.backPtr().position = .position
    }

    // Computes a new value.
    mtd compute(op: IrOp, type: IrType, a = 0_u32, b = 0_u32, imm = 0_u64, into = NoValue)->u32
    {
        let target = into == NoValue ? .result.addValue(type) : into
        .emit({op: op, type: type, dst: target, a: a, b: b, imm: imm})
        return target
    }

    // Calls a function of the device on numbers.
    mtd call(function: IrDeviceCall, type: IrType, a: u32, b = NoValue, into = NoValue)->u32
    {
        let target = into == NoValue ? .result.addValue(type) : into
        let first  = cast(u32, .result.arguments.count)
        .result.arguments.add(a)
        if b != NoValue
        {
            .result.arguments.add(b)
        }

        .emit({op: .Compute, type: type, dst: target, a: NoValue, b: first, imm: b == NoValue ? 1 : 2, detail: cast(u8, function)})
        return target
    }

    // Writes the lanes of `target` once all of them are known: they can be made of its own.
    mtd keep(target: u32, type: IrType, lanes: [..] const u32)
    {
        var held: [4] u32
        for lane, i in lanes
        {
            held[i] = .compute(.Copy, type, lane)
        }

        for i in cast(u32, lanes.count)
        {
            discard .compute(.Copy, type, held[i], into: .laneAt(target, i))
        }
    }

    // Returns the sum of the products of the lanes.
    mtd dot(a, b: u32)->u32
    {
        var sum: u32
        for i in .countOf(a)
        {
            let product = .compute(.MulF, .F32, .laneAt(a, i), .laneAt(b, i))
            sum = i == 0 ? product : .compute(.AddF, .F32, sum, product)
        }

        return sum
    }

    mtd visit(inst: *const IrInst)
    {
        .position = inst.position
        let type  = laneOf(inst.type)
        let count = laneCount(inst.type)
        switch inst.op
        {
        case .Each:
            let op = eachOpOf(inst.detail)
            for i in count
            {
                .visitLane(op, type, .laneAt(inst.dst, i), .laneAt(inst.a, i), .laneAt(inst.b, i), .laneAt(cast(u32, inst.imm), i))
            }

        case .Extract:
            discard .compute(.Copy, type, .laneAt(inst.a, inst.detail), into: inst.dst)

        case .Spread:
            for i in count
            {
                discard .compute(.Copy, type, inst.a, into: .laneAt(inst.dst, i))
            }

        case .Insert:
            var lanes: [4] u32
            for i in count
            {
                lanes[i] = i == inst.detail ? inst.b : .laneAt(inst.a, i)
            }

            .keep(inst.dst, type, lanes[0 until count])

        case .Shuffle:
            var lanes: [4] u32
            let limit = .countOf(inst.a)
            for i in count
            {
                let lane = shuffledLane(inst.detail, i)
                lanes[i] = lane < limit ? .laneAt(inst.a, lane) : .laneAt(inst.b, lane - limit)
            }

            .keep(inst.dst, type, lanes[0 until count])

        case .Compute:
            let code = cast(u8, inst.detail)
            .visitCall(inst, deref cast(*const IrDeviceCall, ref code), type, count)

        case .Load, .Store where count > 1:
            for i in count
            {
                var lane = deref inst
                lane.type = type
                lane.imm  += i * 4_u64
                if inst.op == .Load
                {
                    lane.dst = .laneAt(inst.dst, i)
                }
                else
                {
                    lane.b = .laneAt(inst.b, i)
                }

                .emit(lane)
            }

        case .Const, .Copy, .BitCast, .Select where count > 1:
            for i in count
            {
                var lane = deref inst
                lane.type = type
                lane.dst  = .laneAt(inst.dst, i)
                lane.a    = inst.op == .Const ? inst.a : .laneAt(inst.a, i)
                lane.b    = inst.op == .Select ? .laneAt(inst.b, i) : inst.b
                .emit(lane)
            }

        default:

            // The rest works on numbers. What only a device knows stops the interpreter, whatever its type is.
            var copy = deref inst
            copy.type = type
            .emit(copy)
        }
    }

    // Does the operation of an [[Compiler.IrOp.Each]] on one lane.
    mtd visitLane(op: IrOp, type: IrType, target, a, b, c: u32)
    {
        switch op
        {
        case .Eq, .Ne, .LtS, .LeS, .LtU, .LeU, .EqF, .NeF, .LtF, .LeF:
            let holds = .result.addValue(.I8)
            .emit({op: op, type: .result.values[a], dst: holds, a: a, b: b})
            discard .compute(.Neg, .I32, .compute(.ExtendU, .I32, holds), into: target)

        case .Select:
            let holds = .result.addValue(.I8)
            .emit({op: .Ne, type: .I32, dst: holds, a: c, b: .compute(.Const, .I32)})
            discard .compute(.Select, type, a, b, holds, into: target)

        default:
            discard .compute(op, type, a, b, c, into: target)
        }
    }

    // Calls a function that only depends on its arguments, lane by lane or as a whole.
    mtd visitCall(inst: *const IrInst, function: IrDeviceCall, type: IrType, count: u32)
    {
        var given: [2] u32
        let arguments = .source.arguments[inst.b until inst.b + inst.imm]
        if function >= .DerivativeX or arguments.count > 2
        {
            var copy = deref inst
            copy.type = type
            .emit(copy)
            return
        }

        for argument, i in arguments
        {
            given[i] = argument
        }

        let {a, b} = {a: given[0], b: given[1]}
        switch function
        {
        case .Dot:
            discard .compute(.Copy, .F32, .dot(a, b), into: inst.dst)

        case .Length:
            discard .compute(.SqrtF, .F32, .dot(a, a), into: inst.dst)

        case .Normalize:
            let length = .compute(.SqrtF, .F32, .dot(a, a))
            for i in count
            {
                discard .compute(.DivF, .F32, .laneAt(a, i), length, into: .laneAt(inst.dst, i))
            }

        case .Cross:
            var lanes: [4] u32
            for i in 3_u32
            {
                let next  = (i + 1) % 3
                let last  = (i + 2) % 3
                let left  = .compute(.MulF, .F32, .laneAt(a, next), .laneAt(b, last))
                let right = .compute(.MulF, .F32, .laneAt(a, last), .laneAt(b, next))
                lanes[i] = .compute(.SubF, .F32, left, right)
            }

            .keep(inst.dst, .F32, lanes[0 until 3])

        case .Any, .All:
            var bits = a
            for i in 1 until .countOf(a)
            {
                bits = .compute(function == .Any ? .Or : .And, .I32, bits, .laneAt(a, i))
            }

            .emit({op: .Ne, type: .I32, dst: inst.dst, a: bits, b: .compute(.Const, .I32)})

        case .PackHalf2, .PackUnorm2, .PackSnorm2, .PackUnorm4, .PackSnorm4:
            let lanes = .countOf(a)
            var bits: u32
            for i in lanes
            {
                let coded = .call(function, .I32, .laneAt(a, i))
                let moved = .compute(.Shl, .I32, coded, .compute(.Const, .I32, imm: i * 32 / lanes))
                bits = i == 0 ? moved : .compute(.Or, .I32, bits, moved)
            }

            discard .compute(.Copy, .I32, bits, into: inst.dst)

        case .UnpackHalf2, .UnpackUnorm2, .UnpackSnorm2, .UnpackUnorm4, .UnpackSnorm4:
            for i in count
            {
                let coded = .compute(.ShrU, .I32, a, .compute(.Const, .I32, imm: i * 32 / count))
                discard .call(function, .F32, coded, into: .laneAt(inst.dst, i))
            }

        default:
            for i in count
            {
                discard .call(function, type, .laneAt(a, i), arguments.count == 2 ? .laneAt(b, i) : NoValue, .laneAt(inst.dst, i))
            }
        }
    }
}

// ------------------------------------------------------------------------------------------------
// Functions of a device on numbers

// Computes a function of a device on the bits of numbers, or stops with `false` when only a device knows its result.
//
// One that packs or unpacks a vector does it for one lane, in the low bits.
func computeDevice(function: IrDeviceCall, first, second: u64, result: *u64)->bool
{
    let x = cast #bit (f32, cast(u32, first & 0xFFFF_FFFF))
    let y = cast #bit (f32, cast(u32, second & 0xFFFF_FFFF))
    let a = cast(u32, first & 0xFFFF_FFFF)
    let b = cast(u32, second & 0xFFFF_FFFF)
    let s = cast #bit (s32, a)
    let t = cast #bit (s32, b)
    var bits: u32
    switch function
    {
    case .MinF:         bits = cast #bit (u32, y < x ? y : x)
    case .MaxF:         bits = cast #bit (u32, x < y ? y : x)
    case .MinS:         bits = s < t ? a : b
    case .MaxS:         bits = s < t ? b : a
    case .MinU:         bits = a < b ? a : b
    case .MaxU:         bits = a < b ? b : a
    case .AbsF:         bits = a & 0x7FFF_FFFF
    case .AbsS:         bits = s < 0 ? 0 - #wrap a : a
    case .Sin:          bits = bitsOf(Swag.sin(cast(f64, x)))
    case .Cos:          bits = bitsOf(Swag.cos(cast(f64, x)))
    case .Tan:          bits = bitsOf(Swag.tan(cast(f64, x)))
    case .ASin:         bits = bitsOf(Swag.asin(cast(f64, x)))
    case .ACos:         bits = bitsOf(Swag.acos(cast(f64, x)))
    case .ATan:         bits = bitsOf(Swag.atan(cast(f64, x)))
    case .ATan2:        bits = bitsOf(Swag.atan2(cast(f64, x), cast(f64, y)))
    case .SinH:         bits = bitsOf(Swag.sinh(cast(f64, x)))
    case .CosH:         bits = bitsOf(Swag.cosh(cast(f64, x)))
    case .TanH:         bits = bitsOf(Swag.tanh(cast(f64, x)))
    case .Pow:          bits = bitsOf(Swag.pow(cast(f64, x), cast(f64, y)))
    case .Exp:          bits = bitsOf(Swag.exp(cast(f64, x)))
    case .Exp2:         bits = bitsOf(Swag.exp2(cast(f64, x)))
    case .Log:          bits = bitsOf(Swag.log(cast(f64, x)))
    case .Log2:         bits = bitsOf(Swag.log2(cast(f64, x)))
    case .RoundEven:    bits = cast #bit (u32, roundEven(x))
    case .ReverseBits:  bits = Math.reverse(a)
    case .PackHalf2:    bits = halfOf(x)
    case .PackUnorm2:   bits = cast(u32, roundEven(Math.clamp(x, 0, 1) * 65535))
    case .PackUnorm4:   bits = cast(u32, roundEven(Math.clamp(x, 0, 1) * 255))
    case .PackSnorm2:   bits = cast #bit (u32, cast(s32, roundEven(Math.clamp(x, -1, 1) * 32767))) & 0xFFFF
    case .PackSnorm4:   bits = cast #bit (u32, cast(s32, roundEven(Math.clamp(x, -1, 1) * 127))) & 0xFF
    case .UnpackHalf2:  bits = cast #bit (u32, fromHalf(a & 0xFFFF))
    case .UnpackUnorm2: bits = cast #bit (u32, cast(f32, a & 0xFFFF) / 65535)
    case .UnpackUnorm4: bits = cast #bit (u32, cast(f32, a & 0xFF) / 255)
    case .UnpackSnorm2: bits = cast #bit (u32, Swag.max(cast(f32, cast #bit (s32, a << 16) >> 16) / 32767, -1))
    case .UnpackSnorm4: bits = cast #bit (u32, Swag.max(cast(f32, cast #bit (s32, a << 24) >> 24) / 127, -1))
    default:            return false
    }

    deref result = bits
    return true
}

private func bitsOf(value: f64)->u32 => cast #bit (u32, cast(f32, value))

// Returns the nearest whole number, the even one when there are two.
private func roundEven(value: f32)->f32
{
    let below = Swag.floor(value)
    let rest  = value - below
    let isUp  = rest > 0.5 or rest == 0.5 and Swag.floor(below / 2) * 2 != below
    return isUp ? below + 1 : below
}

// Returns the bits of the half float nearest to a number.
private func halfOf(value: f32)->u32
{
    let bits = cast #bit (u32, value)
    let sign = bits >> 16 & 0x8000
    let size = bits & 0x7FFF_FFFF
    if size > 0x7F80_0000
    {
        return sign | 0x7E00
    }

    // From this one on, the nearest is the infinity.
    if size >= 0x477F_F000
    {
        return sign | 0x7C00
    }

    if size < 0x3880_0000
    {
        // Its last bit is worth the same for all the small ones.
        return sign | cast(u32, roundEven(cast #bit (f32, size) * 16777216))
    }

    let kept = (size - 0x3800_0000) >> 13
    let rest = size & 0x1FFF
    return sign | (kept + (rest > 0x1000 or rest == 0x1000 and kept & 1 != 0 ? 1_u32 : 0))
}

private func fromHalf(bits: u32)->f32
{
    let sign = (bits & 0x8000) << 16
    let size = bits & 0x7FFF
    if size < 0x400
    {
        return cast #bit (f32, cast #bit (u32, cast(f32, size) / 16777216) | sign)
    }

    return cast #bit (f32, ((size << 13) + (size >= 0x7C00 ? 0x7000_0000_u32 : 0x3800_0000)) | sign)
}
