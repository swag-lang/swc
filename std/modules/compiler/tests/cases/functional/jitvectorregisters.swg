#global #[Swag.Safety(.Math | .Overflow, false)]     // The IR defines these results

using Core

#[Swag.CallingConvention(.C)]
private alias Blur = func(*const u8, *u8, u64)->u64

private const Row   = 128_u64
private const Count = 100_u64

// Weight of each neighbor.
private const Weights: [3] [3] u8 = [[1, 2, 1], [2, 4, 2], [1, 2, 1]]

// Writes `blur(from, into, count)`, which sums nine neighbors as integers of 32 bits.
private func buildBlur(module: *IrModule)
{
    var b     = IrWriter.start(module, "blur", .I64, [.I64, .I64, .I64])
    let index = b.value(.I64)
    b.copy(index, b.integer(.I64, 0))
    let loop = b.addBlock()
    let done = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    let base = b.op(.Add, .I64, 0, index)
    var sum  = NoValue
    for y in 3
    {
        for x in 3
        {
            let offset = b.integer(.I64, cast(s64, y * Row + x))
            let value  = b.op(.ExtendU, .I32, b.op(.Load, .I8, b.op(.Add, .I64, base, offset)))
            let weight = Weights[y][x]
            let part   = weight == 1 ? value : b.op(.Shl, .I32, value, b.integer(.I32, cast(s64, weight / 2)))
            sum = sum == NoValue ? part : b.op(.Add, .I32, sum, part)
        }
    }

    let result = b.op(.Truncate, .I8, b.op(.ShrU, .I32, sum, b.integer(.I32, 4)))
    b.store(.I8, b.op(.Add, .I64, 1, index), result)
    b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, index, 2), loop, done)
    b.begin(done)
    b.ret(index)
}

// A sum of many loads fits the vector registers when each load waits for the sum that reads it.
#test
{
    var module: IrModule
    buildBlur(ref module)
    Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
    var body: X64.Body
    body.build(ref module, 0)
    Swag.require(body.vectorLoops.count == 1)

    var from: [Row * 3] u8
    for i in cast(u32, from.count)
    {
        from[i] = cast #wrap (u8, (i * 0x9E37_79B9) >> 13)
    }

    let program = expect JitProgram.compile(ref module)
    let run     = cast(Blur, program.address(0))
    for count in [1_u64, 15, 16, 31, 32, 33, 64, Count]
    {
        var into: [Count + 1] u8
        into[count] = 0xA5
        Swag.require(run(ref from[0], ref into[0], count) == count)
        for i in count
        {
            var sum = 0_u32
            for y in 3_u32
            {
                for x in 3_u32
                {
                    sum += cast(u32, from[i + y * Row + x]) * Weights[y][x]
                }
            }

            Swag.require(into[i] == sum / 16, Format.toString("% %", count, i).toString())
        }

        Swag.require(into[count] == 0xA5)
    }
}
