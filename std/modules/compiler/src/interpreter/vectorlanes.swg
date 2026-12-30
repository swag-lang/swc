#global internal
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]

using Core

// Holds the two vectors that an operation reads and the one it writes.
//
// They are apart from the memory of the program, where a target can also be an operand.
private struct Lanes
{
    target: [32] u8
    first:  [32] u8
    second: [32] u8
}

private impl Lanes
{
    #[Swag.Inline]
    {
        func read(bytes: [*] const u8, type: IrType, lane: u64)->u64
        {
            let address = ref bytes[lane * sizeOf(type)]
            switch sizeOf(type)
            {
            case 1:  return deref address
            case 2:  return deref cast(*const u16, address)
            case 4:  return deref cast(*const u32, address)
            default: return deref cast(*const u64, address)
            }
        }

        mtd write(type: IrType, lane, value: u64)
        {
            let address = ref .target[lane * sizeOf(type)]
            switch sizeOf(type)
            {
            case 1:  deref address = cast #wrap(u8, value)
            case 2:  deref cast(*u16, address) = cast #wrap(u16, value)
            case 4:  deref cast(*u32, address) = cast #wrap(u32, value)
            default: deref cast(*u64, address) = value
            }
        }
    }
}

#[Swag.Inline]
{
    private func bitsOf(value: f32)->u64 => cast #bit(u32, value)
    private func bitsOf(value: f64)->u64 => cast #bit(u64, value)
}

private func narrower(type: IrType)->IrType => type == .I64 ? .I32 : type == .I32 ? .I16 : .I8

// Clamps `value` between the numbers that an integer of type `type` can hold.
private func clampTo(value: s64, type: IrType, isSigned: bool)->u64
{
    let width   = sizeOf(type) * 8
    let highest = isSigned ? (1_s64 << (width - 1)) - 1 : (1_s64 << width) - 1
    let lowest  = isSigned ? -highest - 1 : 0_s64
    return cast #bit(u64, Math.clamp(value, lowest, highest))
}

// Computes a lane of an operation on floats.
private func computeFloat!{T}(op: IrVector, a, b, old: T)->u64
{
    const Ones = #sizeof(T) == 4 ? cast(u64, Swag.U32.Max) : Swag.U64.Max
    switch op
    {
    case .Add:    return bitsOf(addFloats(a, b))
    case .Sub:    return bitsOf(a - b)
    case .Mul:    return bitsOf(multiplyFloats(a, b))
    case .Div:    return bitsOf(a / b)
    case .MinS:   return bitsOf(a < b ? a : b)
    case .MaxS:   return bitsOf(a > b ? a : b)
    case .Eq:     return a == b ? Ones : 0
    case .Ne:     return a != b ? Ones : 0
    case .Gt:     return a > b ? Ones : 0
    case .Ge:     return a >= b ? Ones : 0
    case .Sqrt:   return bitsOf(Swag.sqrt(a))
    case .Floor:  return bitsOf(Swag.floor(a))
    case .Ceil:   return bitsOf(Swag.ceil(a))
    case .Trunc:  return bitsOf(Swag.trunc(a))
    case .MulAdd: return bitsOf(fuseFloats(old, a, b))
    default:      unreachable
    }
}

// Computes a lane of an operation on integers, whose lanes only depend on the ones in the same place.
private func computeInteger(op: IrVector, type: IrType, a, b: u64)->u64
{
    let x    = signedOf(a, type)
    let y    = signedOf(b, type)
    let ones = maskOf(type)
    switch op
    {
    case .Add:
        return a + #wrap b

    case .Sub:
        return a - #wrap b

    case .Mul:
        return a * #wrap b

    case .MulHighU:
        return (a * b) >> 16

    case .MulHighS:
        return cast #bit(u64, (x * y) >> 16)

    case .MulHighRound:
        return cast #bit(u64, (x * y + 0x4000) >> 15)

    case .AddSatU:
        return Math.min(a + b, ones)

    case .SubSatU:
        return a > b ? a - b : 0

    case .AddSatS:
        return clampTo(x + y, type, true)

    case .SubSatS:
        return clampTo(x - y, type, true)

    case .AverageU:
        return (a + b + 1) >> 1

    case .MinU:
        return Math.min(a, b)

    case .MaxU:
        return Math.max(a, b)

    case .MinS:
        return x < y ? a : b

    case .MaxS:
        return x > y ? a : b

    case .And:
        return a & b

    case .Or:
        return a | b

    case .Xor:
        return a ^ b

    case .AndNot:
        return ~a & b

    case .Eq:
        return a == b ? ones : 0

    case .Gt:
        return x > y ? ones : 0

    case .MulAdd52Low, .MulAdd52High:
        const Low = (1_u64 << 52) - 1
        var high: u64
        let low = Swag.mulWide(a & Low, b & Low, ref high)
        return op == .MulAdd52Low ? low & Low : high << 12 | low >> 52

    case .ShiftEachU, .ShiftEachLeft:
        return shift(op == .ShiftEachU ? .ShrU : .Shl, type, a, b)

    case .ApplySign:
        return y < 0 ? 0 - #wrap a : y == 0 ? 0 : a

    case .Abs:
        return x < 0 ? 0 - #wrap a : a

    default:
        unreachable
    }
}

// Shifts a lane. A count that is too large leaves no bit but the sign.
private func shift(op: IrVector, type: IrType, a, count: u64)->u64
{
    let width = sizeOf(type) * 8
    if op == .ShrS
    {
        return cast #bit(u64, signedOf(a, type) >> cast(u32, Math.min(count, width - 1)))
    }

    if count >= width
    {
        return 0
    }

    return op == .Shl ? a << cast(u32, count) : a >> cast(u32, count)
}

private impl Lanes
{
    mtd const a(type: IrType, lane: u64)->u64 => read(ref .first[0], type, lane)
    mtd const b(type: IrType, lane: u64)->u64 => read(ref .second[0], type, lane)

    // Runs an operation that moves or joins lanes, on the half of 16 bytes that starts at byte `base`.
    mtd runHalf(op: IrVector, type: IrType, selector: u8, base: u64)
    {
        let size  = sizeOf(type)
        let count = 16_u64 / size
        let start = base / size
        switch op
        {
        case .MulWideU, .MulWideS:
            for i in 2_u32
            {
                let x = .a(.I32, (base + i * 8) / 4)
                let y = .b(.I32, (base + i * 8) / 4)
                let z = cast #bit(u64, signedOf(x, .I32) * #wrap signedOf(y, .I32))
                .write(.I64, base / 8 + i, op == .MulWideU ? x * y : z)
            }

        case .MulAddPairs:
            for i in 4_u32
            {
                var sum = 0_s64
                for j in 2_u32
                {
                    let lane = base / 2 + i * 2 + j
                    sum += signedOf(.a(.I16, lane), .I16) * signedOf(.b(.I16, lane), .I16)
                }

                .write(.I32, base / 4 + i, cast #bit(u64, sum))
            }

        case .MulAddPairsSat:
            for i in 8_u32
            {
                var sum = 0_s64
                for j in 2_u32
                {
                    let lane = base + i * 2 + j
                    sum += cast(s64, .a(.I8, lane)) * signedOf(.b(.I8, lane), .I8)
                }

                .write(.I16, base / 2 + i, clampTo(sum, .I16, true))
            }

        case .SumAbsDiff:
            for i in 2_u32
            {
                var sum = 0_u64
                for j in 8_u32
                {
                    let x = .a(.I8, base + i * 8 + j)
                    let y = .b(.I8, base + i * 8 + j)
                    sum += x > y ? x - y : y - x
                }

                .write(.I64, base / 8 + i, sum)
            }

        case .PackU, .PackS:
            let half = narrower(type)
            for i in count
            {
                .write(half, start * 2 + i, clampTo(signedOf(.a(type, start + i), type), half, op == .PackS))
                .write(half, start * 2 + count + i, clampTo(signedOf(.b(type, start + i), type), half, op == .PackS))
            }

        case .UnpackLow, .UnpackHigh:
            let from = op == .UnpackLow ? start : start + count / 2
            for i in count / 2
            {
                .write(type, start + i * 2, .a(type, from + i))
                .write(type, start + i * 2 + 1, .b(type, from + i))
            }

        case .Permute:
            for i in 16_u32
            {
                let place = .b(.I8, base + i)
                .write(.I8, base + i, place & 0x80 ? 0 : .a(.I8, base + (place & 15)))
            }

        case .ByteAlign:
            for i in 16_u32
            {
                let place = i + selector
                .write(.I8, base + i, place < 16 ? .a(.I8, base + place) : place < 32 ? .b(.I8, base + place - 16) : 0)
            }

        case .MulCarryless:
            let x    = .a(.I64, base / 8 + (selector & 1))
            let y    = .b(.I64, base / 8 + (selector >> 4 & 1))
            var low  = 0_u64
            var high = 0_u64
            for i in 64_u32
            {
                if (y >> i) & 1
                {
                    low  ^= x << i
                    high ^= i ? x >> (64 - i) : 0
                }
            }

            .write(.I64, base / 8, low)
            .write(.I64, base / 8 + 1, high)

        default:
            unreachable
        }
    }

    // Runs an operation of the processor for a cipher or a digest on the 16 bytes from byte `base`, as the program would.
    mtd runCrypto(op: IrVector, selector: u8, base: u64)
    {
        let bytes  = deref cast(*const #simd [16] u8, ref .first[base])
        let key    = deref cast(*const #simd [16] u8, ref .second[base])
        let words  = deref cast(*const #simd [4] u32, ref .first[base])
        let others = deref cast(*const #simd [4] u32, ref .second[base])
        let result = cast(*#simd [16] u8, ref .target[base])
        let digest = cast(*#simd [4] u32, ref .target[base])
        switch op
        {
        case .AesEncrypt:
            deref result = Swag.vecAesEncryptRound(bytes, key)

        case .AesEncryptLast:
            deref result = Swag.vecAesEncryptLastRound(bytes, key)

        case .AesDecrypt:
            deref result = Swag.vecAesDecryptRound(bytes, key)

        case .AesDecryptLast:
            deref result = Swag.vecAesDecryptLastRound(bytes, key)

        case .AesInverseMix:
            deref result = Swag.vecAesInverseMixColumns(bytes)

        case .Sha1Schedule1:
            deref digest = Swag.vecSha1Schedule1(words, others)

        case .Sha1Schedule2:
            deref digest = Swag.vecSha1Schedule2(words, others)

        case .Sha1NextE:
            deref digest = Swag.vecSha1NextE(words, others)

        case .Sha256Schedule1:
            deref digest = Swag.vecSha256Schedule1(words, others)

        case .Sha256Schedule2:
            deref digest = Swag.vecSha256Schedule2(words, others)

        case .Sha256Rounds:
            deref digest = Swag.vecSha256Rounds2(deref digest, words, others)

        case .Sha1Rounds:
            switch selector & 3
            {
            case 0:  deref digest = Swag.vecSha1Rounds4(words, others, 0)
            case 1:  deref digest = Swag.vecSha1Rounds4(words, others, 1)
            case 2:  deref digest = Swag.vecSha1Rounds4(words, others, 2)
            default: deref digest = Swag.vecSha1Rounds4(words, others, 3)
            }

        default:
            unreachable
        }
    }

    // Runs an operation on `bytes` bytes.
    mtd run(op: IrVector, type: IrType, selector: u8, bytes: u64)
    {
        let count = bytes / sizeOf(type)
        switch op
        {
        case .MulWideU, .MulWideS, .MulAddPairs, .MulAddPairsSat, .SumAbsDiff, .PackU,
             .PackS, .UnpackLow, .UnpackHigh, .Permute, .ByteAlign, .MulCarryless:
            .runHalf(op, type, selector, 0)
            if bytes == 32
            {
                .runHalf(op, type, selector, 16)
            }

        case .Shl, .ShrU, .ShrS:
            for i in count
            {
                .write(type, i, shift(op, type, .a(type, i), .b(.I64, 0)))
            }

        case .Splat:
            for i in count
            {
                .write(type, i, .a(type, 0))
            }

        case .RotateRight:
            let width = cast(u32, sizeOf(type) * 8)
            for i in count
            {
                let value = .a(type, i)
                .write(type, i, selector ? value >> selector | value << (width - selector) : value)
            }

        case .PickHalves:
            for i in 32_u32
            {
                let half  = selector >> cast(u32, i / 16 * 4) & 3
                let place = cast(u64, half & 1) * 16 + i % 16
                .write(.I8, i, half < 2 ? .a(.I8, place) : .b(.I8, place))
            }

        case .Blend:
            for i in count
            {
                .write(.I32, i, selector >> cast(u32, i) & 1 ? .b(.I32, i) : .a(.I32, i))
            }

        case .PermuteLanes:
            for i in count
            {
                .write(.I32, i, .a(.I32, i / 4 * 4 + (.b(.I32, i) & 3)))
            }

        case .PermuteWide:
            for i in 8
            {
                .write(.I32, i, .a(.I32, .b(.I32, i) & 7))
            }

        case .Select:

            // The last byte of a float has its sign.
            let last = isFloat(type) ? sizeOf(type) - 1 : 0
            for i in bytes
            {
                let isFirst = .target[i | last] & 0x80 != 0
                if i & last == last
                {
                    for k in i - last until i + 1
                    {
                        .target[k] = isFirst ? .first[k] : .second[k]
                    }
                }
            }

        case .SignMask:
            var mask = 0_u64
            for i in count
            {
                mask |= (.a(type, i) >> (sizeOf(type) * 8 - 1)) << cast(u32, i)
            }

            .write(.I32, 0, mask)

        case .TruncToInt:
            for i in count
            {
                let value = cast #bit(f32, cast(u32, .a(.I32, i)))
                let fits  = value >= -2147483648.0 and value < 2147483648.0
                .write(.I32, i, fits ? cast #bit(u32, cast(s32, value)) : 0x8000_0000)
            }

        case .IntToFloat:
            for i in count
            {
                .write(.I32, i, bitsOf(cast(f32, signedOf(.a(.I32, i), .I32))))
            }

        case .WidenS, .WidenU:
            let from: IrType = selector == 4 or type == .I16 ? .I8 : .I16
            for i in count
            {
                let value = .a(from, i)
                .write(type, i, op == .WidenS ? cast #bit(u64, signedOf(value, from)) : value)
            }

        default:
            if op >= .AesEncrypt and op < .CpuId
            {
                .runCrypto(op, selector, 0)
                if bytes == 32
                {
                    .runCrypto(op, selector, 16)
                }

                return
            }

            // The opposite of a float only changes its sign.
            let isSum      = op == .MulAdd
            let topBit     = 1_u64 << (sizeOf(type) * 8 - 1)
            let sign       = isSum and selector == NegatedProduct ? topBit : 0
            let addendSign = isSum and selector == NegatedAddend ? topBit : 0
            for i in count
            {
                let a   = .a(type, i)
                let b   = .b(type, i) ^ addendSign
                let old = read(ref .target[0], type, i) ^ sign
                if op == .MulAdd52Low or op == .MulAdd52High
                {
                    .write(type, i, old + #wrap computeInteger(op, type, a, b))
                }
                else if op >= .And and op <= .AndNot or not isFloat(type)
                {
                    .write(type, i, computeInteger(op, type, a, b))
                }
                else if type == .F64
                {
                    .write(type, i, computeFloat(op, cast #bit(f64, a), cast #bit(f64, b), cast #bit(f64, old)))
                }
                else
                {
                    .write(type,
                           i,
                           computeFloat(op, cast #bit(f32, cast(u32, a)), cast #bit(f32, cast(u32, b)), cast #bit(f32, cast(u32, old))))
                }
            }
        }
    }
}

// Describes the processor that runs the compiler: what `cpuid` gives for `leaf`, and the registers the
// system saves. Only the families of [[Swag.CpuFeature]] appear, and a leaf holds nothing else.
private func processorOf(leaf: u32)->struct { registers: [4] u32, saved: u32 }
{
    func bit(feature: Swag.CpuFeature, place: u32)->u32 => Swag.hasCpuFeature(feature) ? 1_u32 << place : 0

    let isNew  = Swag.hasCpuFeature(.CarrylessMultiply512) or Swag.hasCpuFeature(.PackedRotate)
    let isWide = isNew or Swag.hasCpuFeature(.WideCarrylessMultiply) or Swag.hasCpuFeature(.WideAes)
    let bytes  = bit(.CarrylessMultiplyShuffle512, 30) | bit(.WideByteDot, 30)
    var result: #returntype
    result.saved = isNew ? 0xE6 : isWide ? 0x06 : 0
    switch leaf
    {
    case 0:
        result.registers[0] = 7

    case 1:
        result.registers[2] = bit(.Aes, 25) | bit(.CarrylessMultiply, 1) | (isWide ? 3_u32 << 26 : 0)

    case 7:
        result.registers[1] = bit(.Sha, 29) |
                              bit(.MultiplyAdd52, 21) |
                              bit(.PackedRotate, 31) |
                              bytes |
                              (isNew ? 1_u32 << 16 : 0)
        result.registers[2] = bit(.WideAes, 9) | bit(.WideCarrylessMultiply, 10) | bit(.PackedWordDot, 11)

    default:
        break
    }

    return result
}

// Runs an operation whose lanes do not matter. The target can be an operand.
private func runBitwise(op: IrVector, target: [*] u64, first, second: [*] const u64, count: u64)
{
    var words: [4] u64
    for i in count
    {
        words[i] = computeInteger(op, .I64, first[i], second[i])
    }

    for i in count
    {
        target[i] = words[i]
    }
}

// Runs an operation of [[Compiler.IrOp.Vector]] on addresses that the program can access.
func runVector(detail: u32, type: IrType, target, first, second: u64)
{
    let op    = vectorOpOf(detail)
    let bytes = isWideVector(detail) ? 32_u64 : 16
    let place = cast(*u8, target)
    if op == .CpuId or op == .ReadXcr0
    {
        let registers = cast([*] u32, target)
        let found     = processorOf(op == .CpuId ? registers[0] : 0)
        if op == .ReadXcr0
        {
            registers[0] = found.saved
            return
        }

        for i in 4_u64
        {
            registers[i] = found.registers[i]
        }

        return
    }

    if op >= .And and op <= .AndNot
    {
        runBitwise(op, cast([*] u64, target), cast([*] const u64, first), cast([*] const u64, second), bytes / 8)
        return
    }

    var lanes: Lanes
    Memory.copy(ref lanes.first[0], cast(*const u8, first), op == .Splat ? sizeOf(type) : bytes)
    if not isUnary(op)
    {
        Memory.copy(ref lanes.second[0], cast(*const u8, second), op >= .Shl and op <= .ShrS ? 16 : bytes)
    }

    if readsTarget(op)
    {
        Memory.copy(ref lanes.target[0], place, bytes)
    }

    lanes.run(op, type, selectorOf(detail), bytes)
    Memory.copy(place, ref lanes.target[0], op == .SignMask ? 4 : bytes)
}
