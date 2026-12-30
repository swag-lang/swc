#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Compares random work on neighboring places with its interpretation, in every register and calling variant.
#test
{
    let seeds  = seedCount(80)
    var packed = 0_u32
    for seed in seeds
    {
        Swag.require(checkPacks(seed), Format.toString("seed %", seed).toString())
        let module = buildPackModule(seed)
        packed += hasPack(ref module) ? 1 : 0
    }

    Swag.require(packed > seeds / 5, Format.toString("only % packs", packed).toString())
}

#[Swag.CallingConvention(.C)]
private alias Work = func(*void, *void, f32)

// Writes a function that gets two addresses and a number.
private func buildWork(module: *IrModule, body: func(b: *IrWriter))
{
    var b = IrWriter.start(module, "work", .Void, [.I64, .I64, .F32])
    body(ref b)
    b.retVoid()
    Swag.require(verifyModule(module).isValid())
}

// Requires that `body` does as the fields that `expected` computes, with or without vectors.
//
// The two addresses are in the same array: at `apart` floats from each other.
private func requireWork(body: func(b: *IrWriter), expected: func(out: [*] f32, from: [*] f32, scale: f32), isPacked: bool, loc = #callerlocation)
{
    var module: IrModule
    buildWork(ref module, body)
    Swag.require(hasPack(ref module) == isPacked, "wrong shape", loc)
    let program = expect JitProgram.compile(ref module)
    for apart in 12_u32
    {
        var found, wanted: [24] f32
        for i in found.count
        {
            found[i]  = cast(f32, i * i % 11) + 0.5
            wanted[i] = found[i]
        }

        cast(Work, program.address(0))(ref found[4], ref found[apart], 0.75)
        expected(cast([*] f32, ref wanted[4]), cast([*] f32, ref wanted[apart]), 0.75)
        for i in found.count
        {
            Swag.require(found[i] == wanted[i], "wrong result", loc)
        }
    }
}

// The fields of one structure, in any order, and two groups that share a vector.
#test
{
    requireWork(func(b)
    {
        for field in [1_u64, 0, 3, 2]
        {
            let speed = b.op(.Load, .F32, 0, imm: 16 + field * 4)
            let moved = b.op(.AddF, .F32, b.op(.Load, .F32, 0, imm: field * 4), b.op(.MulF, .F32, 2, speed))
            b.store(.F32, 0, moved, field * 4)
        }
    },
                func(out, _, scale)
                {
                    for i in 4
                    {
                        out[i] += out[i + 4] * scale
                    }
                },
                isPacked: true)

    requireWork(func(b)
    {
        var speeds: [4] u32
        for ref speed, i in speeds
        {
            deref speed = b.op(.MulF, .F32, b.op(.Load, .F32, 0, imm: 16 + i * 4), 2)
            b.store(.F32, 0, deref speed, 16 + i * 4)
        }

        for speed, i in speeds
        {
            b.store(.F32, 0, b.op(.AddF, .F32, b.op(.Load, .F32, 0, imm: i * 4), speed), i * 4)
        }
    },
                func(out, _, scale)
                {
                    for i in 4
                    {
                        out[i + 4] *= scale
                        out[i]     += out[i + 4]
                    }
                },
                isPacked: true)
}

// Lanes that read what the one before wrote, and two addresses that can meet.
#test
{
    requireWork(func(b)
    {
        for i in 4_u64
        {
            b.store(.F32, 0, b.op(.MulF, .F32, b.op(.Load, .F32, 0, imm: i * 4), 2), 4 + i * 4)
        }
    },
                func(out, _, scale)
                {
                    for i in 4
                    {
                        out[i + 1] = out[i] * scale
                    }
                },
                isPacked: false)

    requireWork(func(b)
    {
        for i in 4_u64
        {
            b.store(.F32, 0, b.op(.MulF, .F32, b.op(.Load, .F32, 1, imm: i * 4), 2), i * 4)
        }
    },
                func(out, from, scale)
                {
                    for i in 4
                    {
                        out[i] = from[i] * scale
                    }
                },
                isPacked: false)

    // Reading all the lanes first makes it right again.
    requireWork(func(b)
    {
        var row: [4] u32
        for ref value, i in row
        {
            deref value = b.op(.MulF, .F32, b.op(.Load, .F32, 1, imm: i * 4), 2)
        }

        for value, i in row
        {
            b.store(.F32, 0, value, i * 4)
        }
    },
                func(out, from, scale)
                {
                    let row = [from[0], from[1], from[2], from[3]]
                    for i in 4
                    {
                        out[i] = row[i] * scale
                    }
                },
                isPacked: true)
}

// Two groups that need the same vector write one place twice, in an order that a pack
// would not keep.
#test
{
    requireWork(func(b)
    {
        var row: [4] u32
        for ref value, i in row
        {
            deref value = b.op(.MulF, .F32, b.op(.Load, .F32, 0, imm: 32 + i * 4), 2)
        }

        b.store(.F32, 0, row[0], 2)
        for value, i in row
        {
            b.store(.F32, 0, value, i * 4)
        }

        for i in 1_u64 until 4
        {
            b.store(.F32, 0, row[i], 2 + i * 4)
        }
    },
                func(out, _, scale)
                {
                    let row    = [out[8] * scale, out[9] * scale, out[10] * scale, out[11] * scale]
                    let inside = cast([*] f32, cast([*] u8, out) + 2)
                    inside[0] = row[0]
                    for i in 4
                    {
                        out[i] = row[i]
                    }

                    for i in 1 until 4
                    {
                        inside[i] = row[i]
                    }
                },
                isPacked: false)
}

// A result is apart from the parameters only when the function says so.
#test
{
    for isNew in [false, true]
    {
        var module: IrModule
        buildWork(ref module, func(b)
        {
            for i in 4_u64
            {
                b.store(.F32, 0, b.op(.MulF, .F32, b.op(.Load, .F32, 1, imm: i * 4), 2), i * 4)
            }
        })
        module.functions[0].hasNewResult = isNew
        Swag.require(hasPack(ref module) == isNew)
    }
}

#[Swag.CallingConvention(.C)]
private alias Product = func(*void, *void, *void)

// The product of two matrices: each row needs the second one, whose numbers are loaded before the first row is written.
//
// The result can only be written by rows when it is not one of the matrices.
#test
{
    for isNew in [false, true]
    {
        var module:  IrModule
        var b = IrWriter.start(ref module, "work", .Void, [.I64, .I64, .I64])
        var columns: [16] u32
        for ref value, i in columns
        {
            deref value = b.op(.Load, .F32, 2, imm: i * 4)
        }

        for i in 4_u64
        {
            var row: [4] u32
            for ref value, k in row
            {
                deref value = b.op(.Load, .F32, 1, imm: i * 16 + k * 4)
            }

            for j in 4_u64
            {
                var sum = b.op(.MulF, .F32, row[0], columns[j])
                for k in 1_u64 until 4
                {
                    sum = b.op(.AddF, .F32, sum, b.op(.MulF, .F32, row[k], columns[k * 4 + j]))
                }

                b.store(.F32, 0, sum, i * 16 + j * 4)
            }
        }

        b.retVoid()
        module.functions[0].hasNewResult = isNew
        Swag.require(countPacks(ref module) == (isNew ? 4_u64 : 1), Format.toString("% packs", countPacks(ref module)).toString())
        let program = expect JitProgram.compile(ref module)
        for apart in isNew ? 1_u32 : 20
        {
            var found, wanted: [64] f32
            for i in found.count
            {
                found[i]  = cast(f32, i * i % 11) + 0.5
                wanted[i] = found[i]
            }

            // The first matrix is `apart` floats from the result when they can meet.
            let first = isNew ? 20_u32 : apart
            cast(Product, program.address(0))(ref found[0], ref found[first], ref found[40])
            for i in 4
            {
                let row = [wanted[first + i * 4], wanted[first + i * 4 + 1], wanted[first + i * 4 + 2], wanted[first + i * 4 + 3]]
                for j in 4
                {
                    var sum = row[0] * wanted[40 + j]
                    for k in 1 until 4
                    {
                        sum += row[k] * wanted[40 + k * 4 + j]
                    }

                    wanted[i * 4 + j] = sum
                }
            }

            Swag.require(found == wanted, Format.toString("wrong product % apart", apart).toString())
        }
    }
}

// Writes `out = a * b` for the complex numbers `a` and `b`, or the product with the conjugate of `b`.
private func buildComplex(module: *IrModule, isConjugate: bool)
{
    var b   = IrWriter.start(module, "work", .Void, [.I64, .I64, .I64])
    let one = [b.op(.Load, .F64, 1), b.op(.Load, .F64, 1, imm: 8)]
    let two = [b.op(.MulF, .F64, b.op(.Load, .F64, 2), one[0]), b.op(.MulF, .F64, b.op(.Load, .F64, 2, imm: 8), one[0])]
    let re  = b.op(.MulF, .F64, one[0], two[0])
    let im  = b.op(.MulF, .F64, one[0], two[1])
    if isConjugate
    {
        b.store(.F64, 0, b.op(.MulAddF, .F64, one[1], two[1], re), 0)
        b.store(.F64, 0, b.op(.MulAddF, .F64, one[1], two[0], b.op(.NegF, .F64, im)), 8)
    }
    else
    {
        b.store(.F64, 0, b.op(.MulAddF, .F64, b.op(.NegF, .F64, one[1]), two[1], re), 0)
        b.store(.F64, 0, b.op(.MulAddF, .F64, one[1], two[0], im), 8)
    }

    b.retVoid()
}

// The two parts of a product of complex numbers only differ by a sign and by the order of the factors.
#test
{
    for isConjugate in [false, true]
    {
        var module: IrModule
        buildComplex(ref module, isConjugate)
        module.functions[0].hasNewResult = true
        Swag.require(countPacks(ref module) == 1, Format.toString("% packs", countPacks(ref module)).toString())
        let program      = expect JitProgram.compile(ref module)
        var a:   [2] f64 = [2.5, -3]
        var b:   [2] f64 = [0.75, 4]
        var out: [2] f64
        cast(Product, program.address(0))(ref out[0], ref a[0], ref b[0])
        b = [b[0] * a[0], b[1] * a[0]]
        let im = isConjugate ? -b[1] : b[1]
        Swag.require(out[0] == a[0] * b[0] - a[1] * im and out[1] == (isConjugate ? a[1] * b[0] + a[0] * im : a[0] * im + a[1] * b[0]))
    }
}

// A zero keeps its sign when some lanes add and the others subtract.
#test
{
    for minus in 16_u32
    {
        var module: IrModule
        var b = IrWriter.start(ref module, "work", .Void, [.I64, .I64, .I64])
        for i in 4_u64
        {
            let isMinus = minus >> cast(u32, i) & 1 != 0
            b.store(.F32, 0, b.op(isMinus ? .SubF : .AddF, .F32, b.op(.Load, .F32, 1, imm: i * 4), b.op(.Load, .F32, 2, imm: i * 4)), i * 4)
        }

        b.retVoid()
        module.functions[0].hasNewResult = true
        Swag.require(countPacks(ref module) == 1)
        let program = expect JitProgram.compile(ref module)
        for signs in 256_u32
        {
            var one, two, out: [4] f32
            for i in 4_u32
            {
                one[i] = signs >> i & 1 ? -0.0 : 0.0
                two[i] = signs >> (i + 4) & 1 ? -0.0 : 0.0
            }

            cast(Product, program.address(0))(ref out[0], ref one[0], ref two[0])
            for i in 4_u32
            {
                let wanted = minus >> i & 1 ? one[i] - two[i] : one[i] + two[i]
                Swag.require(cast #bit(u32, out[i]) == cast #bit(u32, wanted), Format.toString("lane % of % with %", i, minus, signs).toString())
            }
        }
    }
}

// The lanes of a vector that is there already, in any order.
#test
{
    for order in 256_u32
    {
        var module: IrModule
        var b = IrWriter.start(ref module, "work", .Void, [.I64, .I64, .I64])
        var made:   [4] u32
        for ref value, i in made
        {
            deref value = b.op(.MulF, .F32, b.op(.Load, .F32, 1, imm: i * 4), b.op(.Load, .F32, 2, imm: i * 4))
        }

        for value, i in made
        {
            b.store(.F32, 0, b.op(.SubF, .F32, value, made[order >> (2 * i) & 3]), i * 4)
        }

        b.retVoid()
        module.functions[0].hasNewResult = true
        Swag.require(countPacks(ref module) == 1)
        let program      = expect JitProgram.compile(ref module)
        var one: [4] f32 = [1, 2, 3, 4]
        var two: [4] f32 = [5, 7, 11, 13]
        var out: [4] f32
        cast(Product, program.address(0))(ref out[0], ref one[0], ref two[0])
        for i in 4_u32
        {
            let from = order >> (2 * i) & 3
            Swag.require(out[i] == one[i] * two[i] - one[from] * two[from], Format.toString("lane % of order %", i, order).toString())
        }
    }
}

// A signed double word can be saturated to a byte in a packed store.
#test
{
    var module: IrModule
    var b = IrWriter.start(ref module, "clamp", .Void, [.I64, .I64])
    let zero = b.integer(.I32, 0)
    let top  = b.integer(.I32, 255)
    var words: [4] u32
    for ref word, i in words
    {
        deref word = b.op(.Load, .I32, 1, imm: i * 8)
    }

    for word, i in words
    {
        let above = b.op(.LtS, .I32, top, word)
        let high  = b.op(.Select, .I32, top, word, imm: above)
        let below = b.op(.LtS, .I32, word, zero)
        let limit = b.op(.Select, .I32, zero, high, imm: below)
        b.store(.I8, 0, b.op(.Truncate, .I8, limit), i)
    }

    b.retVoid()
    Swag.require(verifyModule(ref module).isValid())
    var body: X64.Body
    body.build(ref module, 0)
    var isPacked: bool
    for ref op in body.packOps where op.shape == .Narrow and op.imm != 0
    {
        isPacked = true
    }

    Swag.require(isPacked)
    let program = expect JitProgram.compile(ref module)
    #[Swag.CallingConvention(.C)]
    alias Clamp = func(*u8, *s32)
    let call = cast(Clamp, program.address(0))
    var out: [4] u8
    for start in [-1, 252]
    {
        var input: [8] s32 = [Swag.S32.Min, 0, start, 0, start + 4, 0, Swag.S32.Max, 0]
        call(ref out[0], ref input[0])
        for value, i in out
        {
            Swag.require(value == cast(u8, Swag.max(0, Swag.min(input[i * 2], 255))))
        }
    }
}
