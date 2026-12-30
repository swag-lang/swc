#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Compares random loops over arrays with their interpretation, in every register and calling variant.
#test
{
    for seed in seedCount(100)
    {
        Swag.require(checkLoops(seed), Format.toString("seed %", seed).toString())
    }

    // Two neighboring bytes in one iteration, one of them with its sign.
    Swag.require(checkLoops(322))
}

#[Swag.CallingConvention(.C)]
private alias Loop = func(*void, *void, *void, u64)

// Writes a loop over the arrays that the first three parameters point to, as many times as the last says.
//
// `body` receives the bytes from their start to the elements of the iteration, `stride` bytes long.
private func buildLoop(module: *IrModule, stride: s64, body: func||(b: *IrWriter, offset: u32))
{
    var b       = IrWriter.start(module, "loop", .Void, [.I64, .I64, .I64, .I64])
    let {index: counter, loop, done} = b.beginTurns()
    body(ref b, b.op(.Mul, .I64, counter, b.integer(.I64, stride)))
    b.nextTurn(counter, 3, loop, done)
    b.emit({op: .Return, dst: NoValue})
    Swag.require(verifyModule(module).isValid())
}

// Returns whether the machine code of the loop works on vectors.
private func isVectorized(module: *const IrModule)->bool
{
    return countVectorLoops(module) != 0
}

// A masked count can put every turn below the minimum for a wide dot product.
#test
{
    enum Limit
    {
        Masked
        Increased
        Decreased
        Long
        Wraps
    }

    for type in [IrType.I64, .I32]
    {
        for limit in Limit
        {
            var module: IrModule
            var b       = IrWriter.start(ref module, "dot", .I64, [.I64, .I64, type])
            let counter = b.value(.I64)
            let sum     = b.value(.I64)
            let zero    = b.integer(.I64, 0)
            let one     = b.integer(.I64, 1)
            let mask    = b.integer(type, limit == .Long ? 63 : 15)
            let bits    = b.op(.And, type, 2, mask)
            var count   = bits
            switch limit
            {
            case .Increased, .Long: count = b.op(.Add, type, bits, b.integer(type, 1))
            case .Decreased:        count = b.op(.Sub, type, b.integer(type, 16), bits)
            case .Wraps:            count = b.op(.Sub, type, b.integer(type, 13), bits)
            default:                break
            }

            if type == .I32
            {
                count = b.op(.ExtendU, .I64, count)
            }

            b.copy(counter, zero)
            b.copy(sum, zero)
            let loop = b.addBlock()
            let done = b.addBlock()
            b.jump(loop)
            b.begin(loop)
            let offset = b.op(.Mul, .I64, counter, b.integer(.I64, 4))
            let left   = b.op(.Load, .I32, b.op(.Add, .I64, 0, offset))
            let right  = b.op(.Load, .I32, b.op(.Add, .I64, 1, offset))
            let term   = b.op(.Mul, .I64, b.op(.ExtendU, .I64, left), b.op(.ExtendU, .I64, right))
            b.copy(sum, b.op(.Add, .I64, sum, term))
            b.copy(counter, b.op(.Add, .I64, counter, one))
            b.branch(b.op(.LtU, .I64, counter, count), loop, done)
            b.begin(done)
            b.ret(sum)
            Swag.require(verifyModule(ref module).isValid())
            Swag.require(isVectorized(ref module) == (limit == .Long or limit == .Wraps), Format.toString("%", limit).toString())
        }
    }
}

// A signed shift of a qword fills every vacated bit with the original sign.
#test
{
    var dice = IrDice{53}
    for shift in [1_s64, 3, 12, 31, 32, 33, 62, 63]
    {
        var module: IrModule
        buildLoop(ref module, 8, func|shift|(b, offset)
        {
            let input = b.op(.Load, .I64, b.op(.Add, .I64, 1, offset))
            let value = b.op(.ShrS, .I64, input, b.integer(.I64, shift))
            b.store(.I64, b.op(.Add, .I64, 0, offset), value)
        })

        Swag.require(isVectorized(ref module))
        let program = expect JitProgram.compile(ref module)
        var input: [68] s64
        for ref x in input
        {
            deref x = cast #bit(s64, dice.next())
        }

        input[0] = Swag.S64.Min
        input[1] = Swag.S64.Max
        input[2] = -1
        input[3] = 0
        for count in 1_u64 until 68
        {
            var out: [68] s64
            cast(Loop, program.address(0))(ref out, ref input, ref input, count)
            for i in 68_u32
            {
                Swag.require(out[i] == (i < count ? input[i] >> cast(u32, shift) : 0))
            }
        }
    }
}

// Truncate toward zero at both signed limits and on either side of zero.
// Invalid conversions give the same indefinite dword as scalar cvttsd2si.
#test
{
    var input: [68] f64
    for i in 68_u32
    {
        input[i] = cast(f64, i) * 0.75 - 23.125
    }

    input[0] = -2147483648.875
    input[1] = 2147483647.875
    input[2] = -0.999
    input[3] = 0.999
    input[4] = -1.999
    input[5] = 1.999
    input[6] = 2147483648.0
    input[7] = Swag.F64.Inf
    var module: IrModule
    buildLoop(ref module, 4, func(b, offset)
    {
        let from = b.op(.Add, .I64, offset, offset)
        let x    = b.op(.Load, .F64, b.op(.Add, .I64, 1, from))
        b.store(.I32, b.op(.Add, .I64, 0, offset), b.op(.FloatToIntS, .I32, x))
        b.store(.F64, b.op(.Add, .I64, 2, from), x)
    })

    Swag.require(isVectorized(ref module))
    let program = expect JitProgram.compile(ref module)
    for count in 1_u64 until 68
    {
        var out:  [68] s32
        var copy: [68] f64
        cast(Loop, program.address(0))(ref out, ref input, ref copy, count)
        for i in count
        {
            let expected = i == 0 or i == 6 or i == 7 ? Swag.S32.Min : cast(s32, input[i])
            Swag.require(out[i] == expected and copy[i] == input[i])
        }

        Swag.require(out[count] == 0 and copy[count] == 0)
    }
}

// Two registers of doubles become one of singles in input order. Check rounding
// at a midpoint and its neighbors and keep the original doubles for a second use.
#test
{
    var input: [68] f64
    for i in 68_u32
    {
        input[i] = cast(f64, i) * 0.1 - 2
    }

    input[0] = cast #bit(f64, 0x8000_0000_0000_0000_u64)
    input[1] = cast #bit(f64, 0x3FF0_0000_0FFF_FFFF_u64)
    input[2] = cast #bit(f64, 0x3FF0_0000_1000_0000_u64)
    input[3] = cast #bit(f64, 0x3FF0_0000_1000_0001_u64)
    input[4] = cast #bit(f64, 0x7FF8_1234_5600_0000_u64)
    input[5] = 1e-45
    input[6] = -1e60
    input[7] = Swag.F64.Inf
    for reuse in [false, true]
    {
        var module: IrModule
        buildLoop(ref module, 4, func|reuse|(b, offset)
        {
            let from   = b.op(.Add, .I64, offset, offset)
            let x      = b.op(.Load, .F64, b.op(.Add, .I64, 1, from))
            let single = b.op(.FloatToFloat, .F32, x)
            b.store(.F32, b.op(.Add, .I64, 0, offset), single)
            if reuse
            {
                b.store(.F64, b.op(.Add, .I64, 2, from), x)
            }
        })

        Swag.require(isVectorized(ref module))
        let program = expect JitProgram.compile(ref module)
        for count in 1_u64 until 68
        {
            var out:  [68] f32
            var copy: [68] f64
            cast(Loop, program.address(0))(ref out, ref input, ref copy, count)
            for i in count
            {
                Swag.require(cast #bit(u32, out[i]) == cast #bit(u32, cast(f32, input[i])))
                Swag.require(not reuse or cast #bit(u64, copy[i]) == cast #bit(u64, input[i]))
            }

            Swag.require(out[count] == 0 and copy[count] == 0)
        }
    }
}

// A conversion that consumes a load can take the four singles directly from memory.
// It must leave the single-precision input intact when a second operation reads it.
#test
{
    var input: [68] f32
    for i in 68_u32
    {
        input[i] = cast(f32, i) * 0.125 - 2
    }

    input[0] = cast #bit(f32, 0x8000_0000_u32)
    input[1] = cast #bit(f32, 1_u32)
    input[2] = cast #bit(f32, 0x7F7F_FFFF_u32)
    input[3] = cast #bit(f32, 0xFF80_0000_u32)
    input[4] = cast #bit(f32, 0x7FC0_1234_u32)
    for reuse in [false, true]
    {
        var module: IrModule
        buildLoop(ref module, 4, func|reuse|(b, offset)
        {
            let input = b.op(.Load, .F32, b.op(.Add, .I64, 1, offset))
            let into  = b.op(.Add, .I64, 0, b.op(.Add, .I64, offset, offset))
            let wide  = b.op(.FloatToFloat, .F64, input)
            b.store(.F64, into, wide)
            if reuse
            {
                b.store(.F32, b.op(.Add, .I64, 2, offset), input)
            }
        })

        Swag.require(isVectorized(ref module))
        let program = expect JitProgram.compile(ref module)
        for count in [1_u64, 4, 7, 8, 15, 16, 33, 67]
        {
            var out:  [68] f64
            var copy: [68] f32
            cast(Loop, program.address(0))(ref out, ref input, ref copy, count)
            for i in count
            {
                Swag.require(cast #bit(u64, out[i]) == cast #bit(u64, cast(f64, input[i])))
                Swag.require(not reuse or cast #bit(u32, copy[i]) == cast #bit(u32, input[i]))
            }

            Swag.require(out[count] == 0 and copy[count] == 0)
        }
    }
}

// Converting the computed dwords uses each half of a register in turn.
#test
{
    var input: [68] s32
    for i in 68_u32
    {
        input[i] = cast(s32, i) * 1234567 - 39000000
    }

    input[1] = Swag.S32.Min
    input[6] = Swag.S32.Max
    var module: IrModule
    buildLoop(ref module, 4, func(b, offset)
    {
        let x    = b.op(.Load, .I32, b.op(.Add, .I64, 1, offset))
        let bits = b.op(.Xor, .I32, x, b.integer(.I32, 123))
        let into = b.op(.Add, .I64, 0, b.op(.Add, .I64, offset, offset))
        b.store(.F64, into, b.op(.IntToFloatS, .F64, bits))
    })

    Swag.require(isVectorized(ref module))
    let program = expect JitProgram.compile(ref module)
    for count in 1_u64 until 68
    {
        var out: [68] f64
        cast(Loop, program.address(0))(ref out, ref input, ref input, count)
        for i in count
        {
            Swag.require(out[i] == cast(f64, input[i] ^ 123))
        }

        Swag.require(out[count] == 0)
    }
}

// A qword one above a midpoint can first round down to the midpoint.
// Converting the double then gives a different result from rounding once.
#test
{
    var input: [260] u64
    var dice = IrDice{516}
    for ref x in input
    {
        deref x = dice.next()
    }

    input[0] = 0
    input[1] = 1
    input[2] = Swag.U64.Max
    for bit in 53_u32 to 63
    {
        let base = 1_u64 << bit
        let half = 1_u64 << (bit - 24)
        let at   = 3 + (bit - 53) * 6
        for i in 3_u32
        {
            input[at + i]     = base + half + i - 1
            input[at + i + 3] = base + 3 * half + i - 1
        }
    }

    var module: IrModule
    buildLoop(ref module, 4, func(b, offset)
    {
        let from = b.op(.Add, .I64, offset, offset)
        let x    = b.op(.Load, .I64, b.op(.Add, .I64, 1, from))
        b.store(.F32, b.op(.Add, .I64, 0, offset), b.op(.IntToFloatU, .F32, x))
    })

    Swag.require(isVectorized(ref module))
    let program = expect JitProgram.compile(ref module)
    for count in [1_u64, 3, 4, 7, 8, 15, 16, 33, 259]
    {
        var out: [260] f32
        cast(Loop, program.address(0))(ref out, ref input, ref input, count)
        for i in count
        {
            Swag.require(out[i] == cast(f32, cast(f64, input[i])))
        }

        Swag.require(out[count] == 0)
    }
}

// The final addition rounds once, even at a midpoint whose low word is not zero.
#test
{
    var input: [1030] u64
    var dice = IrDice{107}
    for ref x in input
    {
        deref x = dice.next()
    }

    input[0] = 0
    input[1] = 1
    input[2] = Swag.U64.Max
    input[3] = 0x8000_0000_0000_0000
    input[4] = 0x7FFF_FFFF_FFFF_FFFF
    for bit in 53_u32 to 63
    {
        let base = 1_u64 << bit
        let half = 1_u64 << (bit - 53)
        let at   = 5 + (bit - 53) * 8
        for i in 4_u32
        {
            input[at + i]     = base + half + i - 1
            input[at + i + 4] = 0_u64 - #wrap input[at + i]
        }
    }

    for op in [IrOp.IntToFloatS, .IntToFloatU]
    {
        var module: IrModule
        buildLoop(ref module, 8, func|op|(b, offset)
        {
            let x = b.op(.Load, .I64, b.op(.Add, .I64, 1, offset))
            b.store(.F64, b.op(.Add, .I64, 0, offset), b.op(op, .F64, x))
        })

        Swag.require(isVectorized(ref module))
        let program = expect JitProgram.compile(ref module)
        for count in [1_u64, 3, 4, 7, 8, 15, 16, 33, 1029]
        {
            var out: [1030] f64
            cast(Loop, program.address(0))(ref out, ref input, ref input, count)
            for i in count
            {
                let expected = op == .IntToFloatS ? cast(f64, cast #bit(s64, input[i])) : cast(f64, input[i])
                Swag.require(cast #bit(u64, out[i]) == cast #bit(u64, expected))
            }

            Swag.require(out[count] == 0)
        }
    }
}

// Every signed or unsigned input of up to 32 bits has an exact double, including
// the two values on each side of the bit where the sign changes.
#test
{
    var dice = IrDice{79}
    for type in [IrType.I8, .I16, .I32]
    {
        let size = cast(s64, sizeOf(type))
        var bytes: [1040] u8
        var raw:   [259] u64
        for i in 259
        {
            raw[i] = dice.next() & maskOf(type)
        }

        raw[0] = 0
        raw[1] = maskOf(type)
        raw[2] = maskOf(type) >> 1
        raw[3] = raw[2] + 1
        for x, i in raw
        {
            for j in size
            {
                bytes[i * cast(u64, size) + cast(u64, j)] = cast(u8, (x >> cast(u32, j * 8)) & 255)
            }
        }

        for op in [IrOp.IntToFloatS, .IntToFloatU]
        {
            var module: IrModule
            buildLoop(ref module, size, func|op, type, size|(b, offset)
            {
                let x    = b.op(.Load, type, b.op(.Add, .I64, 1, offset))
                let into = b.op(.Mul, .I64, offset, b.integer(.I64, 8 / size))
                b.store(.F64, b.op(.Add, .I64, 0, into), b.op(op, .F64, x))
            })

            Swag.require(isVectorized(ref module), Format.toString("% %", op, type).toString())
            let program = expect JitProgram.compile(ref module)
            for count in [1_u64, 7, 8, 15, 16, 31, 32, 33, 259]
            {
                var out: [260] f64
                cast(Loop, program.address(0))(ref out, ref bytes, ref bytes, count)
                for i in count
                {
                    let below    = op == .IntToFloatS and raw[i] > maskOf(type) >> 1
                    let expected = cast(f64, cast(s64, raw[i]) - (below ? cast(s64, maskOf(type) + 1) : 0))
                    Swag.require(cast #bit(u64, out[i]) == cast #bit(u64, expected))
                }

                Swag.require(out[count] == 0)
            }
        }
    }
}

// A shift of a byte must keep even the set bits of its neighbor out of its result.
#test
{
    var input: [514] u8
    for i in 256_u32
    {
        input[2 * i]     = cast(u8, i)
        input[2 * i + 1] = cast(u8, 255 - i)
    }

    input[512] = 0x81
    for op in [IrOp.Shl, .ShrU, .ShrS]
    {
        for amount in 1_u64 until 8
        {
            var module: IrModule
            buildLoop(ref module, 1, func|op, amount|(b, offset)
            {
                let x     = b.op(.Load, .I8, b.op(.Add, .I64, 1, offset))
                let value = b.op(op, .I8, x, b.integer(.I8, cast(s64, amount)))
                b.store(.I8, b.op(.Add, .I64, 0, offset), value)
            })

            Swag.require(isVectorized(ref module))
            let program = expect JitProgram.compile(ref module)
            for count in [31_u64, 32, 33, 48, 63, 64, 65, 513]
            {
                var out: [514] u8
                cast(Loop, program.address(0))(ref out, ref input, ref input, count)
                for i in count
                {
                    Swag.require(out[i] == foldBinary(op, .I8, input[i], amount).bits)
                }

                Swag.require(out[count] == 0)
            }
        }
    }
}

// A byte store needs no wider lanes for a product or a shift of an unsigned byte.
// The high bits of a product shifted to the right, however, cannot be discarded.
#test
{
    var input, out: [259] u8
    for i in 259_u32
    {
        input[i] = cast(u8, (i + 127) & 255)
    }

    for mode in 4_u32
    {
        var module: IrModule
        buildLoop(ref module, 1, func|mode|(w, offset)
        {
            let x     = w.op(.Load, .I8, w.op(.Add, .I64, 1, offset))
            var value = w.op(.ExtendU, .I32, x)
            if mode >= 2
            {
                value = w.op(.Mul, .I32, value, w.integer(.I32, 113))
            }

            if mode != 2
            {
                value = w.op(mode == 0 ? .Shl : .ShrU, .I32, value, w.integer(.I32, 3))
            }

            w.store(.I8, w.op(.Add, .I64, 0, offset), w.op(.Truncate, .I8, value))
        })

        let body = bodyOf(ref module)
        Swag.require(body.vectorLoops.count != 0)
        var narrow: bool
        for op in body.vectorOps where op.shape == .Store
        {
            narrow = op.type == .I8
        }

        Swag.require(mode == 3 or narrow, Format.toString("mode %", mode).toString())

        let program = expect JitProgram.compile(ref module)
        cast(Loop, program.address(0))(ref out, ref input, ref input, 259)
        for i in 259
        {
            let x        = cast(u32, input[i])
            let value    = mode >= 2 ? x * 113 : x
            let expected = mode == 2 ? value : mode == 0 ? value << 3 : value >> 3
            Swag.require(out[i] == cast(u8, expected & 255))
        }
    }
}

// A full product keeps both cross terms. Squares share one and small factors lose one.
#test
{
    var dice = IrDice{107}
    var a, b: [68] u64
    for i in 68
    {
        a[i] = dice.next()
        b[i] = dice.next()
    }

    a[0] = Swag.U64.Max
    b[0] = Swag.U64.Max
    a[1] = 0x8000_0000_0000_0000
    b[1] = 3
    for mode in 4_u32
    {
        var module: IrModule
        buildLoop(ref module, 8, func|mode|(w, offset)
        {
            var x = w.op(.Load, .I64, w.op(.Add, .I64, 1, offset))
            var y = mode == 1 ? x : w.op(.Load, .I64, w.op(.Add, .I64, 2, offset))
            if mode == 2
            {
                x = w.op(.And, .I64, x, w.integer(.I64, 0xFFFF_FFFF))
            }

            if mode == 3
            {
                y = w.op(.And, .I64, y, w.integer(.I64, 0xFFFF_FFFF))
            }

            w.store(.I64, w.op(.Add, .I64, 0, offset), w.op(.Mul, .I64, x, y))
        })

        Swag.require(isVectorized(ref module))
        let program = expect JitProgram.compile(ref module)
        for count in 1_u64 until 68
        {
            var out: [68] u64
            cast(Loop, program.address(0))(ref out, ref a, ref b, count)
            for i in 68_u32
            {
                let x = mode == 2 ? a[i] & 0xFFFF_FFFF : a[i]
                let y = mode == 1 ? x : mode == 3 ? b[i] & 0xFFFF_FFFF : b[i]
                Swag.require(out[i] == (i < count ? x * #wrap y : 0))
            }
        }
    }
}

// Every byte product in each half of a word. The other half holds different factors.
#test
{
    var a, b, out: [514] u8
    for factor in [0_u32, 3, 5, 113]
    {
        var module: IrModule
        buildLoop(ref module, 1, func|factor|(w, offset)
        {
            let x = w.op(.Load, .I8, w.op(.Add, .I64, 1, offset))
            let y = factor ? w.integer(.I8, factor) : w.op(.Load, .I8, w.op(.Add, .I64, 2, offset))
            w.store(.I8, w.op(.Add, .I64, 0, offset), w.op(.Mul, .I8, x, y))
        })

        Swag.require(isVectorized(ref module))
        let program = expect JitProgram.compile(ref module)
        for k in (factor ? 1_u32 : 256)
        {
            for i in 513_u32
            {
                a[i] = cast(u8, (i >> 1) & 255) ^ (i & 1 ? 0xD5_u8 : 0)
                b[i] = factor ? cast(u8, factor) : cast(u8, k) ^ (i & 1 ? 0xBF_u8 : 0)
            }

            cast(Loop, program.address(0))(ref out, ref a, ref b, 513)
            for i in 513
            {
                Swag.require(out[i] == a[i] * #wrap b[i])
            }

            Swag.require(out[513] == 0)
        }
    }
}

// A rounded word reciprocal must give exactly the same byte as scalar division.
#test
{
    var input, out: [259] u8
    for i in 259_u32
    {
        input[i] = cast(u8, (i + 127) & 255)
    }

    for op in [IrOp.DivU, .RemU, .DivS, .RemS]
    {
        for divisor in 2_u64 until 256
        {
            if divisor == 255 and (op == .DivS or op == .RemS)
            {
                continue
            }

            var module: IrModule
            buildLoop(ref module, 1, func|op, divisor|(b, offset)
            {
                let x     = b.op(.Load, .I8, b.op(.Add, .I64, 1, offset))
                let value = b.op(op, .I8, x, b.op(.Const, .I8, imm: divisor))
                b.store(.I8, b.op(.Add, .I64, 0, offset), value)
            })

            Swag.require(isVectorized(ref module), Format.toString("% %", op, divisor).toString())
            let program = expect JitProgram.compile(ref module)
            cast(Loop, program.address(0))(ref out, ref input, ref input, 259)
            for i in 259
            {
                let expected = foldBinary(op, .I8, input[i], divisor).bits
                Swag.require(out[i] == expected, Format.toString("% % % got % wanted %", op, divisor, input[i], out[i], expected).toString())
            }
        }
    }
}

// A negative divisor changes only the quotient. Compare every lane with the scalar IR.
#test
{
    var dice = IrDice{107}
    for type in [IrType.I8, .I16, .I32, .I64]
    {
        let size = sizeOf(type)
        let high = 1_u64 << cast(u32, size * 8 - 1)
        for divisor in [2_u64, 8, Swag.U64.Max - 1, Swag.U64.Max - 7, high]
        {
            for op in [IrOp.DivS, .RemS]
            {
                var module: IrModule
                buildLoop(ref module, cast(s64, size), func|op, type, divisor|(b, offset)
                {
                    let x     = b.op(.Load, type, b.op(.Add, .I64, 1, offset))
                    let value = b.op(op, type, x, b.op(.Const, type, imm: divisor & maskOf(type)))
                    b.store(type, b.op(.Add, .I64, 0, offset), value)
                })

                Swag.require(isVectorized(ref module), Format.toString("% % %", type, divisor, op).toString())
                let program = expect JitProgram.compile(ref module)
                var input, out: [68 * 8] u8
                for i in 68_u64
                {
                    let value = i == 0 ? high : i == 1 ? high - 1 : i == 2 ? Swag.U64.Max : dice.next()
                    Memory.copy(ref input[i * size], ref value, size)
                }

                for count in 1_u64 until 68
                {
                    cast(Loop, program.address(0))(ref out, ref input, ref input, count)
                    for i in count
                    {
                        var x, value: u64
                        Memory.copy(ref x, ref input[i * size], size)
                        Memory.copy(ref value, ref out[i * size], size)
                        let expected = foldBinary(op, type, x, divisor & maskOf(type)).bits
                        Swag.require(value == expected, Format.toString("% % % count % i % x % got % wanted %", type, op, divisor, count, i, x, value, expected).toString())
                    }
                }
            }
        }
    }
}

// The scalar loop after the vectors is aligned as the other ones: a short loop spends its time there.
#test
{
    var module: IrModule
    buildLoop(ref module, 4, func(b, offset)
    {
        let address = b.op(.Add, .I64, 0, offset)
        b.store(.I32, address, b.op(.Add, .I32, b.op(.Load, .I32, address), b.integer(.I32, 3)))
    })

    let body = bodyOf(ref module)
    Swag.require(body.vectorLoops.count == 1)
    var loops: u32
    for block, i in body.blocks
    {
        let last = body.insts[block.end - 1]
        if last.op == .Branch and (last.a == i or last.b == i)
        {
            loops += 1
            Swag.require(block.isLoop)
        }
    }

    Swag.require(loops == 2)
}

// Fused operations, in one direction and the other, with a rounding less only after `contractFloats`, which
// leaves the marked operations.
#test
{
    func write(b: *IrWriter, offset: u32, op: IrOp, isFirst: bool, marks = 0_u64)
    {
        let x       = b.op(.Load, .F32, b.op(.Add, .I64, 1, offset))
        let y       = b.op(.Load, .F32, b.op(.Add, .I64, 2, offset))
        let address = b.op(.Add, .I64, 0, offset)
        let z       = b.op(.Load, .F32, address)
        if op == .MulAddF
        {
            b.store(.F32, address, b.op(op, .F32, x, y, z))
            return
        }

        let product = b.op(.MulF, .F32, x, y, marks & 1 ? RoundedFloat : 0)
        b.store(.F32, address, b.op(op, .F32, isFirst ? product : z, isFirst ? z : product, marks & 2 ? RoundedFloat : 0))
    }

    // `x * x` is `1 + 2^-11 + 2^-24`, whose last bit a rounding loses.
    const Count = 37
    let x    = 1.0_f32 + 1.0 / 4096.0
    let y    = 1.0_f32 + 1.0 / 2048.0
    let rest = 1.0_f32 / 16777216.0
    for k in 6_u32
    {
        var module: IrModule
        switch k
        {
        case 0:  buildLoop(ref module, 4, func(b, offset) { write(b, offset, .MulAddF, true) })
        case 1:  buildLoop(ref module, 4, func(b, offset) { write(b, offset, .AddF, false) })
        case 2:  buildLoop(ref module, 4, func(b, offset) { write(b, offset, .SubF, true) })
        case 3:  buildLoop(ref module, 4, func(b, offset) { write(b, offset, .SubF, false) })
        case 4:  buildLoop(ref module, 4, func(b, offset) { write(b, offset, .AddF, true, 1) })
        default: buildLoop(ref module, 4, func(b, offset) { write(b, offset, .AddF, false, 2) })
        }

        for isJoined in [false, true]
        {
            if isJoined
            {
                contractFloats(ref module.functions[0])
            }

            Swag.require(isVectorized(ref module))
            let program = expect JitProgram.compile(ref module)
            var out, a, b: [Count] f32
            for i in Count
            {
                out[i] = k < 2 or k > 3 ? -y : y
                a[i]   = x
                b[i]   = x
            }

            cast(Loop, program.address(0))(ref out, ref a, ref b, Count)
            let isFused = k == 0 or (isJoined and k > 0 and k < 4)
            for value in out
            {
                Swag.require(value == (not isFused ? 0.0 : k == 3 ? -rest : rest))
            }
        }
    }
}

// Structures of two to four fields, handled from the first one or from the last one.
#test
{
    const Count = 41

    func write(b: *IrWriter, offset: u32, fields: u32, isReversed: bool)
    {
        for i in fields
        {
            let field = (isReversed ? fields - 1 - i : i) * 4
            let from  = b.op(.Load, .I32, b.op(.Add, .I64, 1, offset), imm: field)
            b.store(.I32, b.op(.Add, .I64, 0, offset), b.op(.Add, .I32, from, b.integer(.I32, 1)), field)
        }
    }

    for k in 6_u32
    {
        let fields     = k / 2 + 2
        let isReversed = (k & 1) != 0
        var module: IrModule
        switch k
        {
        case 0:  buildLoop(ref module, 8, func(b, offset) { write(b, offset, 2, false) })
        case 1:  buildLoop(ref module, 8, func(b, offset) { write(b, offset, 2, true) })
        case 2:  buildLoop(ref module, 12, func(b, offset) { write(b, offset, 3, false) })
        case 3:  buildLoop(ref module, 12, func(b, offset) { write(b, offset, 3, true) })
        case 4:  buildLoop(ref module, 16, func(b, offset) { write(b, offset, 4, false) })
        default: buildLoop(ref module, 16, func(b, offset) { write(b, offset, 4, true) })
        }

        // The arrays are one field apart. From the last field, each one reads what the one before wrote.
        Swag.require(isVectorized(ref module) == not isReversed)
        let program = expect JitProgram.compile(ref module)
        for count in 1_u32 until Count
        {
            var found, wanted: [Count * 4 + 1] u32
            for i in wanted.count
            {
                found[i]  = cast(u32, i * i)
                wanted[i] = cast(u32, i * i)
            }

            for i in count
            {
                for f in fields
                {
                    let at = i * fields + (isReversed ? fields - 1 - f : f)
                    wanted[at] = wanted[at + 1] + 1
                }
            }

            cast(Loop, program.address(0))(ref found, ref found[1], ref found, count)
            for i in wanted.count
            {
                Swag.require(found[i] == wanted[i])
            }
        }
    }
}

// Two neighboring bytes, extended with their sign, chosen and stored again: packing must cut the
// lanes, since a negative number does not fit a byte without a sign.
#test
{
    const Count = 40

    var module: IrModule
    buildLoop(ref module, 2, func(b, offset)
    {
        for field in 2_u64
        {
            let from  = b.op(.Load, .I8, b.op(.Add, .I64, 1, offset), imm: field)
            let value = b.op(.ExtendS, .I16, from)
            let test  = b.op(.LeS, .I16, b.integer(.I16, 8), value)
            let next  = b.op(.Select, .I16, value, value, test)
            b.store(.I8, b.op(.Add, .I64, 0, offset), b.op(.Truncate, .I8, next), field)
        }
    })

    Swag.require(isVectorized(ref module))
    let program = expect JitProgram.compile(ref module)
    var from, into: [Count * 2] u8
    for i in from.count
    {
        from[i] = cast(u8, (i * 37) & 255)
    }

    cast(Loop, program.address(0))(ref into, ref from, ref from, Count)
    for i in from.count
    {
        Swag.require(into[i] == from[i])
    }
}

// Counts of bits and exchanges of bytes, which work on the lanes with simpler operations.
#test
{
    const Count = 301     // One-hot bits, all byte patterns and a scalar tail

    func write(b: *IrWriter, offset: u32, op: IrOp, type: IrType)
    {
        b.store(type, b.op(.Add, .I64, 0, offset), b.op(op, type, b.op(.Load, type, b.op(.Add, .I64, 1, offset))))
    }

    for k in 8_u32
    {
        var module: IrModule
        switch k
        {
        case 0:  buildLoop(ref module, 4, func(b, offset) { write(b, offset, .CountOnes, .I32) })
        case 1:  buildLoop(ref module, 4, func(b, offset) { write(b, offset, .LeadingZeros, .I32) })
        case 2:  buildLoop(ref module, 4, func(b, offset) { write(b, offset, .TrailingZeros, .I32) })
        case 3:  buildLoop(ref module, 4, func(b, offset) { write(b, offset, .SwapBytes, .I32) })
        case 4:  buildLoop(ref module, 8, func(b, offset) { write(b, offset, .CountOnes, .I64) })
        case 5:  buildLoop(ref module, 8, func(b, offset) { write(b, offset, .LeadingZeros, .I64) })
        case 6:  buildLoop(ref module, 8, func(b, offset) { write(b, offset, .TrailingZeros, .I64) })
        default: buildLoop(ref module, 8, func(b, offset) { write(b, offset, .SwapBytes, .I64) })
        }

        let body = bodyOf(ref module)
        var tables: u32
        for ref op in body.vectorOps where op.shape == .ByteTable
        {
            tables += 1
        }

        Swag.require(body.vectorLoops.count == 1 and tables == 1)
        let program = expect JitProgram.compile(ref module)
        if k < 4
        {
            var from, into: [Count] u32
            for i in Count
            {
                from[i] = i < 33 ? cast(u32, 0x8000_0000_u64 >> i) : 0x0102_0305_u32 * #wrap cast(u32, i)
            }

            cast(Loop, program.address(0))(ref into, ref from, ref from, Count)
            for i in Count
            {
                let value  = from[i]
                let wanted = k == 0 ? Swag.countOnes(value) : k == 1 ? Swag.leadingZeros(value) : k == 2 ? Swag.trailingZeros(value) : Swag.byteSwap(value)
                Swag.require(into[i] == wanted)
            }
        }
        else
        {
            var from, into: [Count] u64
            for i in Count
            {
                from[i] = i == 0 ? 0 : i < 33 ? 0x8000_0000_0000_0000_u64 >> (i * 2 - 1) : 0x0102_0304_0506_0708_u64 * #wrap cast(u64, i)
            }

            cast(Loop, program.address(0))(ref into, ref from, ref from, Count)
            for i in Count
            {
                let value  = from[i]
                let wanted = k == 4 ? Swag.countOnes(value) : k == 5 ? Swag.leadingZeros(value) : k == 6 ? Swag.trailingZeros(value) : Swag.byteSwap(value)
                Swag.require(into[i] == wanted)
            }
        }
    }
}

// A copy choosing between two short strings cannot reach the vector loop. One long alternative is enough to keep it.
#test
{
    for other in [2_s64, 3, 64]
    {
        var module: IrModule
        var b       = IrWriter.start(ref module, "copy", .Void, [.I64, .I64, .I64, .I64])
        let zero    = b.integer(.I64, 0)
        let one     = b.integer(.I64, 1)
        let size    = b.op(.Select, .I64, one, b.integer(.I64, other), b.op(.Eq, .I64, 3, zero))
        let index   = b.value(.I64)
        b.copy(index, zero)
        let loop = b.addBlock()
        let done = b.addBlock()
        b.jump(loop)
        b.begin(loop)
        b.store(.I8, b.op(.Add, .I64, 0, index), b.op(.Load, .I8, b.op(.Add, .I64, 1, index)))
        b.copy(index, b.op(.Add, .I64, index, one))
        b.branch(b.op(.LtU, .I64, index, size), loop, done)
        b.begin(done)
        b.emit({op: .Return, dst: NoValue})
        Swag.require(verifyModule(ref module).isValid())
        let body = bodyOf(ref module)
        Swag.require((body.vectorLoops.count != 0) == (other == 64))
        for block in body.blocks where block.isLoop
        {
            Swag.require(block.isAligned == (other > 2))
        }

        let program = expect JitProgram.compile(ref module)
        for choice in [0_u64, 1]
        {
            var out, input: [65] u8
            for ref byte, i in input
            {
                deref byte = cast(u8, i + 1)
            }

            cast(Loop, program.address(0))(ref out, ref input, ref input, choice)
            let count = choice == 0 ? 1_u64 : cast(u64, other)
            for byte, i in out
            {
                Swag.require(byte == (i < count ? input[i] : 0))
            }
        }
    }
}

// Earlier rewrites can leave the latch with fewer recorded predecessors than the turns that now stop early.
#test
{
    var body: X64.Body
    body.values.resize(2)
    body.insts.add({op: .Jump, form: .Table, dst: NoValue, a: 1, c: 0})
    body.tableEntries.add(3)
    body.insts.add({op: .Branch, dst: NoValue, a: 2, b: 3, c: 1})
    body.insts.add({op: .Jump, dst: NoValue, a: 3})
    body.insts.add({op: .Branch, dst: NoValue, a: 1, b: 4, c: 1})
    body.insts.add({op: .Return, dst: NoValue, a: NoValue})
    for i in cast(u32, body.insts.count)
    {
        body.blocks.add({first: i, end: i + 1})
    }

    var copier: X64.LatchCopier
    copier.run(ref body)

    // The early turn takes the copy. The table and the rest of the loop still reach the original latch.
    Swag.require(body.blocks.count == 6)
    Swag.require(body.insts[2].b == 1 and body.tableEntries[0] == 4)
    for count, i in [0_u32, 1, 3, 1, 2, 2]
    {
        Swag.require(body.blocks[i].predecessors == count)
    }
}

// Three neighboring reads need only one test of the distance to the output.
// Compare against scalar execution on both sides of each vector boundary.
#test
{
    for reverse in [false, true]
    {
        var module: IrModule
        buildLoop(ref module, reverse ? -1 : 1, func(b, offset)
        {
            let from = b.op(.Add, .I64, 1, offset)
            let high = b.op(.Load, .I8, from, imm: 2)
            let low  = b.op(.Load, .I8, from)
            let mid  = b.op(.Load, .I8, from, imm: 1)
            b.store(.I8, b.op(.Add, .I64, 0, offset), b.op(.Add, .I8, b.op(.Add, .I8, high, low), mid), 1)
        })

        let body = bodyOf(ref module)
        Swag.require(body.vectorLoops.count == 1)
        var checks: u32
        for block in body.blocks
        {
            let last = body.insts[block.end - 1]
            if last.op == .Branch and body.insts[block.end - 2].op == .LeU
            {
                // The middle store cancels the shift in either direction.
                Swag.require(body.insts[block.end - 3].op == .Sub)
                checks += 1
            }
        }

        Swag.require(checks == 1, Format.toString("% checks", checks).toString())
        let program = expect JitProgram.compile(ref module)
        let run     = cast(Loop, program.address(0))
        for count in [31_u64, 32, 63, 64, 65, 129]
        {
            for start in 76_u32
            {
                var found, wanted: [208] u8
                for i in wanted.count
                {
                    wanted[i] = cast(u8, i)
                    found[i]  = wanted[i]
                }

                let base = reverse ? 72_u64 : 4
                for j in count
                {
                    let i = reverse ? count - 1 - j : j
                    wanted[start + i + 1] = wanted[i + base + 2] + #wrap wanted[i + base] + #wrap wanted[i + base + 1]
                }

                let last = reverse ? count - 1 : 0
                run(ref found[start + last], ref found[base + last], ref found, count)
                for i in wanted.count
                {
                    Swag.require(found[i] == wanted[i])
                }
            }
        }
    }
}

// A scan in front of a loop can leave its counter unchanged or advance it.
#test
{
    for moves in [false, true]
    {
        var module: IrModule
        var b     = IrWriter.start(ref module, "scan", .Void, [.I64, .I64, .I64, .I64])
        let scan  = b.addBlock()
        let loop  = b.addBlock()
        let other = b.addBlock()
        let done  = b.addBlock()
        let index = b.value(.I64)
        let count = b.value(.I64)
        let zero  = b.integer(.I64, 0)
        let one   = b.integer(.I64, 1)
        let limit = b.integer(.I64, 64)
        b.copy(index, zero)
        b.copy(count, zero)
        b.branch(b.op(.Eq, .I64, 3, zero), other, scan)
        b.begin(scan)
        if moves
        {
            b.copy(index, b.op(.Add, .I64, index, one))
        }

        b.copy(count, b.op(.Add, .I64, count, one))
        b.branch(b.op(.LtU, .I64, count, 3), scan, loop)
        b.begin(loop)
        let address = b.op(.Add, .I64, 0, index)
        b.store(.I8, address, b.op(.Add, .I8, b.op(.Load, .I8, address), b.integer(.I8, 1)))
        b.copy(index, b.op(.Add, .I64, index, one))
        b.branch(b.op(.LtU, .I64, index, limit), loop, done)
        b.begin(other)
        b.copy(index, one)
        b.jump(done)
        b.begin(done)
        b.store(.I8, 0, b.op(.Truncate, .I8, index), 64)
        b.emit({op: .Return, dst: NoValue})
        Swag.require(verifyModule(ref module).isValid())
        let body = bodyOf(ref module)
        Swag.require(body.vectorLoops.count == 1)
        var branches: u32
        for inst in body.insts where inst.op == .Branch
        {
            branches += 1
        }

        Swag.require(moves or branches == 2, Format.toString("% branches", branches).toString())
        let program = expect JitProgram.compile(ref module)
        let run     = cast(Loop, program.address(0))
        for n in 64_u64
        {
            var bytes: [65] u8
            run(ref bytes, ref bytes, ref bytes, n)
            Swag.require(bytes[64] == (n == 0 ? 1 : 64))
            for i in 64_u32
            {
                Swag.require(bytes[i] == (n != 0 and (not moves or i >= n) ? 1 : 0))
            }
        }
    }
}

// The boundary check of a counted loop can return to the update.
// Only the entry of the loop should get padding on the common path.
#test
{
    var module: IrModule
    var b     = IrWriter.start(ref module, "boundary", .I64, [.I64, .I64, .I64])
    let index = b.value(.I64)
    let loop  = b.addBlock()
    let next  = b.addBlock()
    let done  = b.addBlock()
    let cold  = b.addBlock()
    let bad   = b.addBlock()
    b.copy(index, b.integer(.I64, 0))
    b.jump(loop)
    b.begin(loop)
    b.branch(b.op(.LeU, .I64, 1, index), cold, next)
    b.begin(next)
    b.nextTurn(index, 0, loop, done)
    b.ret(index)
    b.begin(cold)
    b.branch(b.op(.LtU, .I64, 2, index), bad, next)
    b.begin(bad)
    b.trap(.Overflow)
    Swag.require(verifyModule(ref module).isValid())
    let body = bodyOf(ref module)
    var aligned = 0
    for block in body.blocks where block.isAligned
    {
        aligned += 1
    }

    Swag.require(aligned == 1)
    let program = expect JitProgram.compile(ref module)
    let run = cast(func(u64, u64, u64)->u64, program.address(0))
    Swag.require(run(10, 8, 9) == 10)
}

// A loop moves only when it would be in more lines than from the start of one, and then by as little as it needs.
#test
{
    for line in [32_u32, 64]
    {
        for at in 128_u32
        {
            for size in 1_u32 until 200
            {
                let padding = X64.linePadding(at, size, line)
                let place   = at + padding
                Swag.require(padding < line)
                for part in [32_u32, line]
                {
                    Swag.require((place + size - 1) / part - place / part == (size - 1) / part)
                }

                if padding
                {
                    let less = place - 1
                    Swag.require((less + size - 1) / 32 - less / 32 != (size - 1) / 32 or
                                 (less + size - 1) / line - less / line != (size - 1) / line)
                }
            }
        }
    }
}

// A short loop gives the same result wherever the code before it ends, which moves it or not.
#test
{
    for before in 24_u32
    {
        for inside in [1_u32, 3, 6, 9]
        {
            var module: IrModule
            var b     = IrWriter.start(ref module, "tight", .I64, [.I64, .I64])
            let index = b.value(.I64)
            let total = b.value(.I64)
            let loop  = b.addBlock()
            let done  = b.addBlock()
            b.copy(total, 1)
            for i in before
            {
                b.copy(total, b.op(.Xor, .I64, b.op(.Mul, .I64, total, b.integer(.I64, 5 + i)), 1))
            }

            b.copy(index, b.integer(.I64, 0))
            b.jump(loop)
            b.begin(loop)
            for i in inside
            {
                b.copy(total, b.op(.Xor, .I64, b.op(.Mul, .I64, total, b.integer(.I64, 3 + i)), index))
            }

            b.nextTurn(index, 0, loop, done)
            b.ret(total)
            Swag.require(verifyModule(ref module).isValid())

            var expected = 7_u64
            for i in before
            {
                expected = (expected * #wrap (5 + i)) ^ 7
            }

            for turn in 20_u64
            {
                for i in inside
                {
                    expected = (expected * #wrap (3 + i)) ^ turn
                }
            }

            let program = expect JitProgram.compile(ref module)
            let run     = cast(func(u64, u64)->u64, program.address(0))
            Swag.require(run(20, 7) == expected)
        }
    }
}

// The next turn reads the byte just written. Only bits outside the mask of
// each read can change if all the reads are to run at once.
#test
{
    enum Flags
    {
        Apart
        Overlap
        MoreBits
        Replace
        AnotherStore
    }

    for mode in Flags
    {
        var module: IrModule
        let bit = mode == .Overlap ? 1_s64 : 2_s64
        buildLoop(ref module, 1, func|mode, bit|(b, offset)
        {
            let at       = b.op(.Add, .I64, 0, offset)
            let previous = b.op(.Load, .I8, at)
            let low      = b.op(.And, .I8, previous, b.integer(.I8, 1))
            var used     = low
            if mode == .MoreBits
            {
                used = b.op(.Or, .I8, low, b.op(.And, .I8, previous, b.integer(.I8, 2)))
            }

            let test = b.op(.LtU, .I8, b.integer(.I8, 0), used)
            let flag = b.op(.Select, .I8, b.integer(.I8, bit), b.integer(.I8, 0), test)
            let old  = b.op(.Load, .I8, at, imm: mode == .Replace ? 2 : 1)
            b.store(.I8, at, b.op(.Or, .I8, old, flag), 1)
            if mode == .AnotherStore
            {
                b.store(.I8, at, b.integer(.I8, 1), 2)
            }
        })

        Swag.require(isVectorized(ref module) == (mode == .Apart), Format.toString("%", mode).toString())
        let program = expect JitProgram.compile(ref module)
        for count in [1_u64, 15, 16, 17, 31, 32, 33, 63, 64, 65, 257]
        {
            var bytes: [260] u8
            for i in bytes.count
            {
                bytes[i] = cast(u8, i * 31 + 1)
            }

            var expected = bytes
            for i in count
            {
                let mask = mode == .MoreBits ? 3_u8 : 1_u8
                let base = expected[i + (mode == .Replace ? 2 : 1)]
                expected[i + 1] = base | (expected[i] & mask ? cast(u8, bit) : 0)
                if mode == .AnotherStore
                {
                    expected[i + 2] = 1
                }
            }

            cast(Loop, program.address(0))(ref bytes, ref bytes, ref bytes, count)
            for i in bytes.count
            {
                Swag.require(bytes[i] == expected[i])
            }
        }
    }
}
