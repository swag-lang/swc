#global #[Swag.StrictSafety]
#global #[Swag.Safety(.Math | .Overflow, false)]     // The IR defines these results

using Core

#[Swag.CallingConvention(.C)]
private alias Loop    = func(*const void, *void, u64)->u64

#[Swag.CallingConvention(.C)]
private alias Numbers = func(u64, *void, u64)->u64

private const Count = 70_u64

private enum CounterUse
{
    Address     // Only addresses read the counter after it grows
    Value       // The loop also stores it
    Choice      // A comparison between the two chooses what to store
}

// Writes `loop(from, into, count)`, which stores `from[i] ^ from[i + 1]` and makes the counter grow between the two reads.
private func buildNeighbors(module: *IrModule, shape: CounterUse, step: u32)
{
    var b     = IrWriter.start(module, "loop", .I64, [.I64, .I64, .I64])
    let {index, loop, done} = b.beginTurns()
    let size  = b.integer(.I64, 4)
    let into  = b.op(.Add, .I64, 1, b.op(.Mul, .I64, index, size))
    let first = b.op(.Load, .I32, b.op(.Add, .I64, 0, b.op(.Mul, .I64, index, size)))
    b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, step)))
    let next = b.op(.Load, .I32, b.op(.Add, .I64, 0, b.op(.Mul, .I64, index, size)))
    var sum  = b.op(.Xor, .I32, first, next)
    switch shape
    {
    case .Address: break
    case .Value:   sum = b.op(.Xor, .I32, sum, b.op(.Truncate, .I32, index))
    case .Choice:  sum = b.op(.Select, .I32, sum, next, b.op(.LtS, .I32, first, next))
    }

    b.store(.I32, into, sum)
    b.branch(b.op(.LtU, .I64, index, 2), loop, done)
    b.begin(done)
    b.ret(index)
}

// A loop that reads the next element with a counter which has already grown.
#test
{
    for shape in CounterUse
    {
        for step in [1_u32, 2]
        {
            let name = Format.toString("% %", shape, step)
            var module: IrModule
            buildNeighbors(ref module, shape, step)
            requireValid(ref module)
            Swag.require((countVectorLoops(ref module) == 1) == (shape != .Value and step == 1), name.toString())
            let program = expect JitProgram.compile(ref module)
            for count in [1_u64, 2, 7, 8, 9, 16, 33, Count - 2]
            {
                // The arrays apart, then the same one at several distances.
                for distance in [100_u64, 0, 1, 2, 9]
                {
                    var bytes, wanted: [200] s32
                    for i in 200_u32
                    {
                        bytes[i]  = cast #wrap (s32, i * 0x9E37_79B9)
                        wanted[i] = bytes[i]
                    }

                    var last: u64
                    #[Swag.Trusted("The JIT loop reads and writes within these two 200-element arrays for every tested count and distance")]
                    {
                        last = cast(Loop, program.address(0))(ref bytes[0], ref bytes[distance], count)
                    }
                    var i    = 0_u64
                    for
                    {
                        let x    = wanted[i]
                        let y    = wanted[i + step]
                        let into = i + distance
                        i += step
                        wanted[into] = shape == .Value ? x ^ y ^ cast(s32, i) : shape == .Choice and x >= y ? y : x ^ y
                        if i >= count
                        {
                            break
                        }
                    }

                    Swag.require(last == i and bytes == wanted, Format.toString("% count % distance %", name, count, distance).toString())
                }
            }
        }
    }
}

// A number that grows by any step, which the loop stores as it is.
#test
{
    for step in [1_s32, 2, 3, 7, 1664525, -1, -4, -5, Swag.S32.Min + 7]
    {
        var module: IrModule
        var b     = IrWriter.start(ref module, "loop", .I64, [.I64, .I64, .I64])
        let index = b.value(.I32)
        let count = b.op(.Truncate, .I32, 2)
        b.copy(index, b.integer(.I32, 0))
        let loop = b.addBlock()
        let done = b.addBlock()
        b.jump(loop)
        b.begin(loop)
        let number = b.op(.Add, .I32, b.op(.Mul, .I32, index, b.integer(.I32, step)), b.op(.Truncate, .I32, 0))
        let place  = b.op(.Mul, .I64, b.op(.ExtendS, .I64, index), b.integer(.I64, 4))
        b.store(.I32, b.op(.Add, .I64, 1, place), number)
        b.copy(index, b.op(.Add, .I32, index, b.integer(.I32, 1)))
        b.branch(b.op(.LtS, .I32, index, count), loop, done)
        b.begin(done)
        b.ret(0)
        let body = bodyOf(ref module)
        Swag.require(body.vectorLoops.count == 1, Format.toString("step %", step).toString())
        var hasStart = false
        for ref op in body.vectorOps where op.shape == .Index and op.a != NoValue
        {
            hasStart = true
        }

        Swag.require(hasStart, Format.toString("step %", step).toString())
        let program = expect JitProgram.compile(ref module)
        for last in 1_u64 until 70
        {
            var numbers: [72] s32
            #[Swag.Trusted("The JIT loop writes at most the 70 tested numbers in this 72-element array")]
            {
                discard cast(Numbers, program.address(0))(1000, ref numbers, last)
            }
            for i in 72_u32
            {
                Swag.require(numbers[i] == (i < last ? 1000 + #wrap cast(s32, i) * #wrap step : 0))
            }
        }
    }
}

// The same with a byte, in a loop whose few turns are known: too few for vectors of bytes.
#test
{
    for type in [IrType.I32, .I64]
    {
        for turns in 1_u64 until 20
        {
            var module: IrModule
            var b     = IrWriter.start(ref module, "loop", .I64, [.I64, .I64, .I64])
            let index = b.value(type)
            let size  = cast(u64, sizeOf(type))
            b.copy(index, b.integer(type, 0))
            let loop = b.addBlock()
            let done = b.addBlock()
            b.jump(loop)
            b.begin(loop)
            let place = b.op(.Mul, .I64, type == .I64 ? index : b.op(.ExtendU, .I64, index), b.integer(.I64, cast(s64, size)))
            let added = b.op(.ExtendU, type, b.op(.Load, .I8, 0, imm: 7))
            let next  = b.op(.Add, type, index, b.integer(type, 1))
            b.store(type, b.op(.Add, .I64, 1, place), b.op(.Add, type, b.op(.Mul, type, index, b.integer(type, 8)), added))
            b.copy(index, next)
            b.branch(b.op(.LtU, type, next, b.integer(type, cast(s64, turns))), loop, done)
            b.begin(done)
            b.ret(0)
            let program = expect JitProgram.compile(ref module)
            var from, into: [160] u8
            for i in 160
            {
                from[i] = cast(u8, i ^ 5)
            }

            #[Swag.Trusted("The JIT loop reads and writes the 160 bytes held by each array")]
            {
                discard cast(Loop, program.address(0))(ref from, ref into, 0)
            }
            for i in 160_u64
            {
                let k = i / size
                Swag.require(into[i] == (i % size == 0 and k < turns ? cast(u8, k * 8 + 2) : 0), Format.toString("% turns of %, byte %", turns, type, i).toString())
            }
        }
    }
}

// A scaled 64-bit counter and the ordinary index advance independently, even on a tail.
#test
{
    for step in [1_s64, 3, 13579, 1664525, -1, -3, -1025]
    {
        var module: IrModule
        var b     = IrWriter.start(ref module, "scaled", .I64, [.I64, .I64, .I64])
        let {index, loop, done} = b.beginTurns()
        let product = b.op(.Mul, .I64, index, b.integer(.I64, step))
        let number  = b.op(.Xor, .I64, index, b.op(.Add, .I64, product, 0))
        let place   = b.op(.Mul, .I64, index, b.integer(.I64, 8))
        b.store(.I64, b.op(.Add, .I64, 1, place), number)
        b.nextTurn(index, 2, loop, done)
        b.ret(0)
        let body = bodyOf(ref module)
        Swag.require(body.vectorLoops.count == 1, Format.toString("step %", step).toString())
        var starts = 0
        for ref op in body.vectorOps where op.shape == .Index and op.a != NoValue
        {
            starts += 1
        }

        Swag.require(starts == 2, Format.toString("starts % step %", starts, step).toString())
        let program = expect JitProgram.compile(ref module)
        for last in 1_u64 until Count
        {
            var numbers: [Count] u64
            let start = Swag.U64.Max - 9
            #[Swag.Trusted("The JIT loop writes at most Count numbers in this Count-element array")]
            {
                discard cast(Numbers, program.address(0))(start, ref numbers, last)
            }
            for i in Count
            {
                let wanted = (start + #wrap i * #wrap cast #bit(u64, step)) ^ i
                Swag.require(numbers[i] == (i < last ? wanted : 0))
            }
        }
    }
}

// A counter that goes down is stored after it moved: its step is negative.
#test
{
    var module: IrModule
    var b     = IrWriter.start(ref module, "loop", .I64, [.I64, .I64, .I64])
    let index = b.value(.I32)
    let down  = b.value(.I32)
    b.copy(index, b.integer(.I32, 0))
    b.copy(down, b.integer(.I32, 100))
    let loop = b.addBlock()
    let done = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    let place = b.op(.Mul, .I64, b.op(.ExtendU, .I64, index), b.integer(.I64, 4))
    let next  = b.op(.Add, .I32, index, b.integer(.I32, 1))
    b.copy(down, b.op(.Add, .I32, down, b.integer(.I32, -1)))
    b.store(.I32, b.op(.Add, .I64, 1, place), down)
    b.copy(index, next)
    b.branch(b.op(.LtU, .I32, next, b.integer(.I32, 64)), loop, done)
    b.begin(done)
    b.ret(0)
    let program = expect JitProgram.compile(ref module)
    var from: [64] s32
    var into: [65] s32
    #[Swag.Trusted("The JIT loop reads 64 s32 values and writes 64 s32 values in these arrays")]
    {
        discard cast(Loop, program.address(0))(cast([*] u8, ref from), cast([*] u8, ref into), 0)
    }
    for i in 64
    {
        Swag.require(into[i] == 99 - cast(s32, i), Format.toString("element %", i).toString())
    }

    Swag.require(into[64] == 0)
}

// Two addresses of a decreasing index use the same last iteration. The scalar
// tail must resume at the next lower element, also for overlapping
// buffers that require the whole loop to stay scalar.
#test
{
    for inclusive in [false, true]
    {
        for fixedLimit in [false, true]
        {
            var module: IrModule
            var b     = IrWriter.start(ref module, "down", .I64, [.I64, .I64, .I64])
            let index = b.value(.I32)
            let one   = b.integer(.I32, 1)
            let step  = b.integer(.I32, -1)
            let width = b.integer(.I64, 4)
            b.copy(index, b.op(.Truncate, .I32, 2))
            let limit = fixedLimit ? one : b.op(.And, .I32, b.op(.Truncate, .I32, 2), one)
            let loop  = b.addBlock()
            let done  = b.addBlock()
            b.jump(loop)
            b.begin(loop)
            let from = b.op(.Mul, .I64, b.op(.ExtendU, .I64, index), width)
            let into = b.op(.Mul, .I64, b.op(.ExtendU, .I64, index), width)
            let x    = b.op(.Load, .I32, b.op(.Add, .I64, 0, from))
            b.store(.I32, b.op(.Add, .I64, 1, into), b.op(.Add, .I32, x, one))
            b.copy(index, b.op(.Add, .I32, index, step))
            b.branch(b.op(inclusive ? .LeS : .LtS, .I32, limit, index), loop, done)
            b.begin(done)
            b.ret(b.op(.ExtendU, .I64, index))
            Swag.require(verifyModule(ref module).isValid())
            Swag.require(countVectorLoops(ref module) == 1)
            let program = expect JitProgram.compile(ref module)
            for count in 2_u64 until Count
            {
                for offset in [0_u64, 1, 5, 24, 80]
                {
                    var bytes, wanted: [160]u32
                    for i in 160_u32
                    {
                        bytes[i]  = cast #wrap (u32, i * 0x9E37_79B9)
                        wanted[i] = bytes[i]
                    }

                    var last: u64
                    #[Swag.Trusted("The JIT loop reads and writes within the 160-element array for these counts and offsets")]
                    {
                        last = cast(Loop, program.address(0))(ref bytes[offset], ref bytes[0], count)
                    }
                    var cursor = count + 1
                    let stop   = (fixedLimit ? 1_u64 : count & 1) + (inclusive ? 0_u64 : 1)
                    while cursor > stop
                    {
                        cursor         -= 1
                        wanted[cursor] = wanted[offset + cursor] + #wrap 1
                    }

                    Swag.require(last == ((stop - #wrap 1) & 0xFFFF_FFFF) and bytes == wanted, Format.toString("count % offset %", count, offset).toString())
                }
            }
        }
    }
}
