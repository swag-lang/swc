#global #[Swag.StrictSafety]
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Compares random loops that keep totals with their interpretation, in every register and calling variant.
#test
{
    for seed in seedCount(200)
    {
        Swag.require(checkTotals(seed), Format.toString("seed %", seed).toString())
    }
}

#[Swag.CallingConvention(.C)]
private alias Loop = func(*const void, *void, u64)->u64

private enum Shape
{
    WideSum            // Bytes added to a 64-bit total
    Count              // Elements below a number
    ConditionalSum     // The elements below a number
    TrueCount          // A boolean loaded directly selects a one
    OddSum             // A low bit selects the bytes to add
    Distance           // Absolute values
    Position           // First smallest element
    LastPosition       // Last smallest element
    SignedSquare       // A signed 32-bit value squared in 64 bits
    UnsignedSquare     // The same bits extended without a sign
    NarrowSquares      // Differences of bytes, whose squares fit
    WideSquares        // A difference can be too large for a signed word
    SignedDistance     // A distance can exceed the greatest signed word
    UnsignedDistance   // The same words read without signs
    MixedDistance      // The inputs need different extensions
    SignedByteGap      // Signed bytes span the entire unsigned range
    UnsignedByteGap    // Unsigned bytes need no bias
    BitCount           // Each word contributes up to 32 to the sum of the byte counts
    MixedProduct       // The two factors need different extensions
    FloatSum           // Rounds in the order of the elements
    RunningSum         // Each iteration stores the total
    OtherPosition      // The position follows another condition than the smallest element
    ReadPosition       // Each iteration stores the position
}

// Writes `loop(from, into, count)`, which returns a total over the elements at `from`.
private func buildShape(module: *IrModule, shape: Shape)
{
    var type = IrType.I32
    switch shape
    {
    case .WideSum, .TrueCount, .OddSum, .NarrowSquares, .SignedByteGap, .UnsignedByteGap:
        type = .I8
    case .WideSquares, .SignedDistance, .UnsignedDistance, .MixedDistance:
        type = .I16
    case .FloatSum: type = .F32
    default:        break
    }

    let sum   = shape == .FloatSum ? IrType.F32 : .I64
    let size  = type == .I8 ? 1 : type == .I16 ? 2 : 4
    var b     = IrWriter.start(module, "loop", .I64, [.I64, .I64, .I64])
    let index = b.value(.I64)
    let total = b.value(sum)
    let best  = b.value(.I32)
    b.copy(index, b.integer(.I64, 0))
    b.copy(total, sum == .F32 ? b.float32(0) : b.integer(.I64, 0))
    b.copy(best, b.integer(.I32, 1000))
    let loop = b.addBlock()
    let done = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    let offset = b.op(.Mul, .I64, index, b.integer(.I64, size))
    let value  = b.op(.Load, type, b.op(.Add, .I64, 0, offset))
    let into   = b.op(.Add, .I64, 1, b.op(.Mul, .I64, index, b.integer(.I64, 8)))
    switch shape
    {
    case .WideSum, .RunningSum:
        b.copy(total, b.op(.Add, .I64, total, b.op(.ExtendU, .I64, value)))

    case .BitCount:
        b.copy(total, b.op(.Add, .I64, total, b.op(.ExtendU, .I64, b.op(.CountOnes, .I32, value))))

    case .Count:
        let next = b.op(.Add, .I64, total, b.integer(.I64, 1))
        b.copy(total, b.op(.Select, .I64, next, total, b.op(.LtS, .I32, value, b.integer(.I32, 3))))

    case .ConditionalSum:
        let next = b.op(.Add, .I64, total, b.op(.ExtendS, .I64, value))
        b.copy(total, b.op(.Select, .I64, next, total, b.op(.LtS, .I32, value, b.integer(.I32, 3))))

    case .TrueCount:
        let next = b.op(.Add, .I64, total, b.integer(.I64, 1))
        b.copy(total, b.op(.Select, .I64, next, total, value))

    case .OddSum:
        let next = b.op(.Add, .I64, total, b.op(.ExtendU, .I64, value))
        b.copy(total, b.op(.Select, .I64, next, total, b.op(.And, .I8, value, b.integer(.I8, 1))))

    case .Distance:
        let zero     = b.integer(.I32, 0)
        let apart    = b.op(.Sub, .I32, value, b.integer(.I32, 3))
        let distance = b.op(.Select, .I32, b.op(.Sub, .I32, zero, apart), apart, b.op(.LtS, .I32, apart, zero))
        b.copy(total, b.op(.Add, .I64, total, b.op(.ExtendS, .I64, distance)))

    case .SignedSquare, .UnsignedSquare, .MixedProduct:
        let a = b.op(shape == .UnsignedSquare ? .ExtendU : .ExtendS, .I64, value)
        let c = shape == .MixedProduct ? b.op(.ExtendU, .I64, value) : a
        b.copy(total, b.op(.Add, .I64, total, b.op(.Mul, .I64, a, c)))

    case .NarrowSquares, .WideSquares:
        let next  = b.op(.Add, .I64, offset, b.integer(.I64, size))
        let other = b.op(.Load, type, b.op(.Add, .I64, 0, next))
        let delta = b.op(.Sub, .I64, b.op(.ExtendU, .I64, value), b.op(.ExtendU, .I64, other))
        b.copy(total, b.op(.Add, .I64, total, b.op(.Mul, .I64, delta, delta)))

    case .SignedDistance, .UnsignedDistance, .MixedDistance, .SignedByteGap, .UnsignedByteGap:
        let next     = b.op(.Add, .I64, offset, b.integer(.I64, size))
        let other    = b.op(.Load, type, b.op(.Add, .I64, 0, next))
        let a        = b.op(shape == .UnsignedDistance or shape == .UnsignedByteGap ? .ExtendU : .ExtendS, .I32, value)
        let c        = b.op(shape == .SignedDistance or shape == .SignedByteGap ? .ExtendS : .ExtendU, .I32, other)
        let zero     = b.integer(.I32, 0)
        let apart    = b.op(.Sub, .I32, a, c)
        let distance = b.op(.Select, .I32, b.op(.Sub, .I32, zero, apart), apart, b.op(.LtS, .I32, apart, zero))
        b.copy(total, b.op(.Add, .I64, total, b.op(.ExtendS, .I64, distance)))

    case .FloatSum:
        b.copy(total, b.op(.AddF, .F32, total, value))

    case .Position, .LastPosition, .OtherPosition, .ReadPosition:
        let better = b.op(shape == .LastPosition ? .LeS : .LtS, .I32, value, best)
        let other  = shape == .OtherPosition ? b.op(.LtS, .I32, value, b.integer(.I32, 3)) : better
        b.copy(total, b.op(.Select, .I64, index, total, other))
        b.copy(best, b.op(.Select, .I32, value, best, better))
    }

    if shape == .RunningSum or shape == .ReadPosition
    {
        b.store(.I64, into, total)
    }

    b.nextTurn(index, 2, loop, done)
    b.ret(sum == .F32 ? b.op(.ExtendU, .I64, b.op(.BitCast, .I32, total)) : total)
}

// A total works on vectors when nothing reads it before the end and its order does not matter.
#test
{
    const Count = 100

    for shape in Shape
    {
        var module: IrModule
        buildShape(ref module, shape)
        Swag.require(verifyModule(ref module).isValid())

        let body = bodyOf(ref module)
        let isKept = shape >= .FloatSum
        Swag.require((body.vectorLoops.count == 0) == isKept, Format.toString("shape %", shape).toString())

        if shape >= .SignedDistance and shape <= .BitCount
        {
            let opcode = shape >= .SignedByteGap ? X64.PairSumBytes : X64.PairSumWords
            var paired: bool
            for ref op in body.vectorOps
            {
                paired = paired or (op.shape == .Binary and op.code.opcode == opcode)
            }

            Swag.require(paired == (shape != .MixedDistance))
        }

        var values: [Count] s32
        var bytes:  [Count + 1] u8
        var words:  [Count + 1] u16
        var into:   [Count] u64
        for i in Count
        {
            values[i] = cast(s32, (i * 37 + 11) % 23) - 9
            bytes[i]  = cast(u8, (255 + i * 31) & 255)
            words[i]  = cast(u16, (65535 + i * 521) & 65535)
        }

        bytes[0] = 0x80
        bytes[1] = 0x7F
        bytes[2] = 0x80
        bytes[3] = 0
        words[0] = 0x8000
        words[1] = 0x7FFF
        words[2] = 0x8000
        words[3] = 0
        words[4] = 0xFFFF
        words[5] = 0

        if shape == .TrueCount
        {
            for i in Count
            {
                bytes[i] &= 1
            }
        }

        let program = expect JitProgram.compile(ref module)
        for count in 1_u64 until Count + 1
        {
            var wanted: s64
            var best   = 1000_s32
            var number = 0_f32
            for i in count
            {
                let value = values[i]
                switch shape
                {
                case .WideSum:
                    wanted += bytes[i]

                case .BitCount:
                    wanted += Swag.countOnes(cast #bit(u32, value))

                case .RunningSum:
                    wanted += cast(s64, cast #bit(u32, value))

                case .Count:
                    wanted += value < 3 ? 1 : 0

                case .ConditionalSum:
                    wanted += value < 3 ? value : 0

                case .TrueCount:
                    wanted += bytes[i] != 0 ? 1 : 0

                case .OddSum:
                    wanted += bytes[i] & 1 != 0 ? bytes[i] : 0

                case .Distance:
                    wanted += Math.abs(value - 3)

                case .SignedSquare, .UnsignedSquare, .MixedProduct:
                    let signed   = cast(s64, value)
                    let unsigned = cast(s64, cast #bit(u32, value))
                    wanted += (shape == .UnsignedSquare ? unsigned : signed) * (shape == .SignedSquare ? signed : unsigned)

                case .NarrowSquares, .WideSquares:
                    let delta = shape == .NarrowSquares ? cast(s64, bytes[i]) - bytes[i + 1] : cast(s64, words[i]) - words[i + 1]
                    wanted += delta * delta

                case .SignedDistance, .UnsignedDistance, .MixedDistance:
                    let a = shape == .UnsignedDistance ? cast(s32, words[i]) : cast(s32, cast #bit(s16, words[i]))
                    let c = shape == .SignedDistance ? cast(s32, cast #bit(s16, words[i + 1])) : cast(s32, words[i + 1])
                    wanted += Math.abs(a - c)

                case .SignedByteGap:
                    wanted += Math.abs(cast(s32, cast #bit(s8, bytes[i])) - cast #bit(s8, bytes[i + 1]))

                case .UnsignedByteGap:
                    wanted += Math.abs(cast(s32, bytes[i]) - bytes[i + 1])

                case .FloatSum:
                    number += cast(f32, value)

                case .OtherPosition:
                    wanted = value < 3 ? cast(s64, i) : wanted

                case .Position, .ReadPosition:
                    wanted = value < best ? cast(s64, i) : wanted
                    best   = Math.min(best, value)

                case .LastPosition:
                    wanted = value <= best ? cast(s64, i) : wanted
                    best   = Math.min(best, value)
                }
            }

            var floats: [Count] f32
            for i in Count
            {
                floats[i] = cast(f32, values[i])
            }

            var from = cast(*const void, ref values)
            switch shape
            {
            case .WideSum, .TrueCount, .OddSum, .NarrowSquares, .SignedByteGap, .UnsignedByteGap:
                from = cast(*const void, ref bytes)
            case .WideSquares, .SignedDistance, .UnsignedDistance, .MixedDistance:
                from = cast(*const void, ref words)
            case .FloatSum: from = cast(*const void, ref floats)
            default:        break
            }

            var result: u64
            #[Swag.Trusted("The JIT loop reads at most Count elements from the selected Count-element input array and writes at most Count results to into")]
            {
                result = cast(Loop, program.address(0))(from, ref into, count)
            }
            Swag.require(result == (shape == .FloatSum ? cast(u64, cast #bit(u32, number)) : cast(u64, wanted)), Format.toString("shape % count %", shape, count).toString())
        }
    }
}

private enum Dot
{
    Wide          // Sign-extend both operands to 64 bits
    Signed        // Sign-extend a 32-bit product
    Square        // A nonnegative pair can reach 2^31
    Unsigned      // Zero-extend a possibly negative product
    Mixed         // A word can exceed the signed maximum
    Full          // Multiply two unsigned words in 64 bits
    Low           // Zero-extend their 32-bit product
    LowSigned     // Interpret the same product as signed
}

// Only the sum of two products of the most negative word by itself reaches 2^31.
#test
{
    const Count = 97

    for shape in Dot
    {
        var module: IrModule
        var b     = IrWriter.start(ref module, "loop", .I64, [.I64, .I64, .I64])
        let index = b.value(.I64)
        let total = b.value(.I64)
        b.copy(index, b.integer(.I64, 0))
        b.copy(total, b.integer(.I64, 17))
        let loop = b.addBlock()
        let done = b.addBlock()
        b.jump(loop)
        b.begin(loop)
        let full   = shape >= .Full
        let type   = shape == .Wide or shape == .Full ? IrType.I64 : .I32
        let offset = b.op(.Mul, .I64, index, b.integer(.I64, 2))
        let first  = b.op(.Add, .I64, 0, offset)
        let second = b.op(.Add, .I64, 1, offset)
        let x      = b.op(full ? .ExtendU : .ExtendS, type, b.op(.Load, .I16, first))
        let y      = shape == .Square ? x : b.op(full or shape == .Mixed ? .ExtendU : .ExtendS, type, b.op(.Load, .I16, second))
        let prod   = b.op(.Mul, type, x, y)
        let term   = type == .I64 ? prod : b.op(shape == .Unsigned or shape == .Low ? .ExtendU : .ExtendS, .I64, prod)
        b.copy(total, b.op(.Add, .I64, total, term))
        b.nextTurn(index, 2, loop, done)
        b.ret(total)
        Swag.require(verifyModule(ref module).isValid())

        let body = bodyOf(ref module)
        var paired, split: bool
        for ref op in body.vectorOps
        {
            paired = paired or (op.shape == .Binary and op.code.opcode == X64.PairSumWords)
            split  = split or (op.shape == .Binary and op.code.opcode == 0xE4)
        }

        Swag.require(paired == (shape <= .Square) and split == full, Format.toString("dot %", shape).toString())

        var left, right: [Count] s16
        let program = expect JitProgram.compile(ref module)
        var wanted = 17_s64
        for i in Count
        {
            left[i]  = i % 8 < 4 ? Swag.S16.Min : cast(s16, i * 713)
            right[i] = i % 8 < 2 ? Swag.S16.Min : i % 8 < 4 ? Swag.S16.Max : cast(s16, i * 351)
            if i % 8 == 4
            {
                left[i]  = -1
                right[i] = -1
            }

            let a = full ? cast(s64, cast #bit(u16, left[i])) : cast(s64, left[i])
            let c = full or shape == .Mixed ? cast(s64, cast #bit(u16, right[i])) : cast(s64, right[i])
            let p = a * (shape == .Square ? a : c)
            wanted += shape == .Unsigned ? cast(s64, cast(u32, p)) : shape == .LowSigned ? cast(s64, cast(s32, p)) : p
            var result: u64
            #[Swag.Trusted("The JIT loop reads at most i + 1 elements from both Count-element arrays")]
            {
                result = cast(Loop, program.address(0))(ref left, ref right, i + 1)
            }
            Swag.require(result == cast(u64, wanted), Format.toString("dot % index %", shape, i).toString())
        }
    }
}

// Unsigned integers become floats with one rounding, also above the greatest signed one.
#test
{
    const Count = 48
    const Edges: [12] u32 = [
        0, 1, 0xFFFF, 0x1_0000, 0x100_0001, 0x100_0003, 0x7FFF_FFFF, 0x8000_0000, 0x8000_0080, 0x8000_0081, 0xFFFF_FF7F, 0xFFFF_FFFF]

    var module: IrModule
    var b     = IrWriter.start(ref module, "loop", .I64, [.I64, .I64, .I64])
    let {index, loop, done} = b.beginTurns()
    let offset = b.op(.Mul, .I64, index, b.integer(.I64, 4))
    let value  = b.op(.Load, .I32, b.op(.Add, .I64, 0, offset))
    b.store(.F32, b.op(.Add, .I64, 1, offset), b.op(.IntToFloatU, .F32, value))
    b.nextTurn(index, 2, loop, done)
    b.ret(index)

    Swag.require(countVectorLoops(ref module) == 1)

    var values: [Count] u32
    var into:   [Count] f32
    for i in Count
    {
        values[i] = Edges[i % Edges.count] ^ (i < Edges.count ? 0_u32 : cast(u32, i))
    }

    let program = expect JitProgram.compile(ref module)
    var result: u64
    #[Swag.Trusted("The JIT loop reads and writes Count elements in these Count-element arrays")]
    {
        result = cast(Loop, program.address(0))(ref values, ref into, Count)
    }
    Swag.require(result == Count)
    for i in Count
    {
        Swag.require(into[i] == cast(f32, values[i]))
    }
}

// Bytes computed from two neighbors work on 16-bit lanes when no bit is lost before the shift. The
// loop computes the number of the next iteration first, to read the second neighbor.
#test
{
    const Count = 100

    for factor in [150_u32, 179, 180, 1000]
    {
        var module: IrModule
        var b     = IrWriter.start(ref module, "loop", .I64, [.I64, .I64, .I64])
        let {index, loop, done} = b.beginTurns()
        let next   = b.op(.Add, .I64, index, b.integer(.I64, 1))
        let first  = b.op(.ExtendU, .I32, b.op(.Load, .I8, b.op(.Add, .I64, 0, index)))
        let second = b.op(.ExtendU, .I32, b.op(.Load, .I8, b.op(.Add, .I64, 0, next)))
        let left   = b.op(.Mul, .I32, first, b.integer(.I32, 78))
        let right  = b.op(.Mul, .I32, second, b.integer(.I32, factor))
        let sum    = b.op(.ShrU, .I32, b.op(.Add, .I32, left, right), b.integer(.I32, 8))
        b.store(.I8, b.op(.Add, .I64, 1, index), b.op(.Truncate, .I8, sum))
        b.copy(index, next)
        b.branch(b.op(.LtU, .I64, next, 2), loop, done)
        b.begin(done)
        b.ret(index)

        let body = bodyOf(ref module)
        Swag.require(body.vectorLoops.count == 1)
        var isWide: bool
        for ref op in body.vectorOps
        {
            isWide = isWide or op.type == .I32
        }

        // 255 * (78 + 179) is the greatest 16-bit number.
        Swag.require(isWide == (factor > 179))

        var values: [Count + 1] u8
        for i in values.count
        {
            values[i] = i % 5 == 0 ? 255_u8 : cast(u8, (i * 91) & 255)
        }

        let program = expect JitProgram.compile(ref module)
        for count in 1_u64 until Count + 1
        {
            var into: [Count + 1] u8
            var result: u64
            #[Swag.Trusted("The JIT loop reads count + 1 bytes from values and writes count bytes to into; each array holds Count + 1")]
            {
                result = cast(Loop, program.address(0))(ref values, ref into, count)
            }
            Swag.require(result == count)
            for i in count
            {
                let wanted = (cast(u32, values[i]) * 78 + cast(u32, values[i + 1]) * factor) >> 8
                Swag.require(into[i] == cast(u8, wanted & 255))
            }

            Swag.require(into[count] == 0)
        }
    }
}

// One field of small structures works on vectors, from two to four fields.
#test
{
    const Count = 70

    for stride in [2_u64, 3, 4, 5]
    {
        var module: IrModule
        var b     = IrWriter.start(ref module, "loop", .I64, [.I64, .I64, .I64])
        let {index, loop, done} = b.beginTurns()
        let place = b.op(.Mul, .I64, index, b.integer(.I64, cast(s64, stride)))
        let field = b.op(.ExtendU, .I32, b.op(.Load, .I8, b.op(.Add, .I64, 0, place)))
        let value = b.op(.ShrU, .I32, b.op(.Mul, .I32, field, b.integer(.I32, 77)), b.integer(.I32, 3))
        b.store(.I8, b.op(.Add, .I64, 1, index), b.op(.Truncate, .I8, value))
        b.nextTurn(index, 2, loop, done)
        b.ret(index)

        Swag.require((countVectorLoops(ref module) == 1) == (stride <= 4))

        var values: [Count * 5] u8
        for i in values.count
        {
            values[i] = cast(u8, (i * 91 + 7) & 255)
        }

        let program = expect JitProgram.compile(ref module)
        for count in 1_u64 until Count + 1
        {
            var into: [Count + 1] u8
            var result: u64
            #[Swag.Trusted("The JIT loop reads at most Count times stride bytes from values and writes at most Count bytes to into")]
            {
                result = cast(Loop, program.address(0))(ref values, ref into, count)
            }
            Swag.require(result == count)
            for i in count
            {
                Swag.require(into[i] == cast(u8, ((cast(u32, values[i * stride]) * 77) >> 3) & 255))
            }

            Swag.require(into[count] == 0)
        }
    }
}

// Both orders and both bounds of an unsigned half range only need the sign of the lane.
#test
{
    const Count = 129_u64
    for type in [IrType.I8, .I16, .I32, .I64]
    {
        let width = cast(u64, widthOf(type))
        let high  = 1_u64 << (width * 8 - 1)
        for upper in [false, true]
        {
            for strict in [false, true]
            {
                var module: IrModule
                var b     = IrWriter.start(ref module, "half", .I64, [.I64, .I64, .I64])
                let index = b.value(.I64)
                let total = b.value(.I64)
                b.copy(index, b.integer(.I64, 0))
                b.copy(total, b.integer(.I64, 0))
                let loop = b.addBlock()
                let done = b.addBlock()
                b.jump(loop)
                b.begin(loop)
                let offset = b.op(.Mul, .I64, index, b.integer(.I64, width))
                let value  = b.op(.Load, type, b.op(.Add, .I64, 0, offset))
                let bound  = b.integer(type, upper == strict ? high - 1 : high)
                let test   = b.op(strict ? .LtU : .LeU, type, upper ? bound : value, upper ? value : bound)
                b.copy(total, b.op(.Add, .I64, total, b.op(.ExtendU, .I64, test)))
                b.nextTurn(index, 2, loop, done)
                b.ret(total)

                let body = bodyOf(ref module)
                var found: bool
                for ref op in body.vectorOps where op.isMask and op.code.opcode == X64.vectorCodeOf(.LtS, type).opcode
                {
                    found = true
                }

                Swag.require(found)
                let program = expect JitProgram.compile(ref module)
                var bytes: [Count * 8] u8
                var unused: u8
                var wanted: u64
                for i in Count
                {
                    let isHigh = i % 3 == 0
                    for j in width
                    {
                        bytes[i * width + j] = isHigh ? 0 : 255
                    }

                    bytes[(i + 1) * width - 1] = isHigh ? 128 : 127
                    wanted += isHigh == upper ? 1 : 0
                    var result: u64
                    #[Swag.Trusted("The JIT loop reads at most Count times width bytes from this Count * 8-byte array and writes no output")]
                    {
                        result = cast(Loop, program.address(0))(ref bytes[0], ref unused, i + 1)
                    }
                    Swag.require(result == wanted)
                }
            }
        }
    }
}
