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
    }, func(out, _, scale)
    {
        for i in 4
        {
            out[i] += out[i + 4] * scale
        }
    }, isPacked: true)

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
    }, func(out, _, scale)
    {
        for i in 4
        {
            out[i + 4] *= scale
            out[i]     += out[i + 4]
        }
    }, isPacked: true)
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
    }, func(out, _, scale)
    {
        for i in 4
        {
            out[i + 1] = out[i] * scale
        }
    }, isPacked: false)

    requireWork(func(b)
    {
        for i in 4_u64
        {
            b.store(.F32, 0, b.op(.MulF, .F32, b.op(.Load, .F32, 1, imm: i * 4), 2), i * 4)
        }
    }, func(out, from, scale)
    {
        for i in 4
        {
            out[i] = from[i] * scale
        }
    }, isPacked: false)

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
    }, func(out, from, scale)
    {
        let row = [from[0], from[1], from[2], from[3]]
        for i in 4
        {
            out[i] = row[i] * scale
        }
    }, isPacked: true)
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
    }, func(out, _, scale)
    {
        let row = [out[8] * scale, out[9] * scale, out[10] * scale, out[11] * scale]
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
    }, isPacked: false)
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
