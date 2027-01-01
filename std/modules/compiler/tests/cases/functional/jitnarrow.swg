#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results
#global #[Swag.StrictSafety]

using Core

#[Swag.CallingConvention(.C)]
private alias Loop = func(*const void, *const void, *void, u64)->u64

private const Count = 97

private enum Shape
{
    Product      // The low bits of `a * b >> amount`, stored in 16 bits
    Factor       // The same with a constant
    Blend        // `(a * b + c * (255 - b) + 255) >> 8` on bytes
    Smooth       // The mean of neighbors, on bytes
    Greatest     // The sum of `max(a, 0)`
    Least        // The sum of `min(a, b)`
    Chosen       // The sum of `a < b ? a : 0` and of `a < b ? 0 : b`
}

// Writes `loop(a, b, into, count)`, which returns a sum.
private func buildShape(module: *IrModule, shape: Shape, left, right, shift: IrOp, amount, factor: s32)
{
    let isByte = shape == .Blend or shape == .Smooth
    let type   = isByte ? IrType.I8 : shape <= .Factor ? .I16 : .I32
    let size   = isByte ? 1_u32 : shape <= .Factor ? 2 : 4
    var b      = IrWriter.start(module, "loop", .I64, [.I64, .I64, .I64, .I64])
    let index  = b.value(.I64)
    let total  = b.value(.I64)
    b.copy(index, b.integer(.I64, 0))
    b.copy(total, b.integer(.I64, 0))
    let loop = b.addBlock()
    let done = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    let offset = b.op(.Mul, .I64, index, b.integer(.I64, size))
    let x      = b.op(.Load, type, b.op(.Add, .I64, 0, offset))
    let y      = b.op(.Load, type, b.op(.Add, .I64, 1, offset))
    let into   = b.op(.Add, .I64, 2, offset)
    switch shape
    {
    case .Product, .Factor:
        let wide  = b.op(left, .I32, x)
        let other = shape == .Factor ? b.integer(.I32, factor) : b.op(right, .I32, y)
        let bits  = b.op(shift, .I32, b.op(.Mul, .I32, wide, other), b.integer(.I32, amount))
        b.store(.I16, into, b.op(.Truncate, .I16, bits))

    case .Blend:
        let weight = b.op(.ExtendU, .I32, y)
        let most   = b.integer(.I32, 255)
        let first  = b.op(.Mul, .I32, b.op(.ExtendU, .I32, x), weight)
        let old    = b.op(.ExtendU, .I32, b.op(.Load, .I8, into))
        let second = b.op(.Mul, .I32, old, b.op(.Sub, .I32, most, weight))
        let sum    = b.op(.Add, .I32, b.op(.Add, .I32, first, second), most)
        b.store(.I8, into, b.op(.Truncate, .I8, b.op(.ShrU, .I32, sum, b.integer(.I32, 8))))

    case .Smooth:
        let next = b.op(.ExtendU, .I32, b.op(.Load, .I8, b.op(.Add, .I64, b.op(.Add, .I64, 0, offset), b.integer(.I64, 1))))
        let sum  = b.op(.Add, .I32, b.op(.Add, .I32, b.op(.ExtendU, .I32, x), next), b.op(.ExtendU, .I32, y))
        b.store(.I8, into, b.op(.Truncate, .I8, b.op(.ShrU, .I32, sum, b.integer(.I32, 1))))

    case .Greatest:
        let zero = b.integer(.I32, 0)
        let most = b.op(.Select, .I32, x, zero, b.op(.LtS, .I32, zero, x))
        b.copy(total, b.op(.Add, .I64, total, b.op(.ExtendS, .I64, most)))

    case .Least:
        let least = b.op(.Select, .I32, y, x, b.op(.LtS, .I32, y, x))
        b.copy(total, b.op(.Add, .I64, total, b.op(.ExtendS, .I64, least)))

    case .Chosen:
        let zero   = b.integer(.I32, 0)
        let test   = b.op(.LtS, .I32, x, y)
        let first  = b.op(.Select, .I32, x, zero, test)
        let second = b.op(.Select, .I32, zero, y, test)
        b.copy(total, b.op(.Add, .I64, total, b.op(.ExtendS, .I64, first)))
        b.copy(total, b.op(.Add, .I64, total, b.op(.ExtendS, .I64, second)))
    }

    b.nextTurn(index, 3, loop, done)
    b.ret(total)
}

private func check(module: *IrModule, name: string)
{
    Swag.require(countVectorLoops(module) == 1, name)
}

// The low bits of a product after a shift only need the high and the low halves of the product.
#test
{
    var a, b: [Count] u16
    for i in Count
    {
        a[i] = cast #wrap(u16, i * 40503 + 7)
        b[i] = cast #wrap(u16, i * 25717 + 32761)
    }

    // The products of the extreme numbers.
    a[3] = 0x8000
    b[3] = 0x8000
    a[4] = 0xFFFF
    b[4] = 0xFFFF
    a[5] = 0x8000
    b[5] = 0x7FFF

    let extensions: [4, 2] IrOp = [[.ExtendS, .ExtendS], [.ExtendU, .ExtendU], [.ExtendS, .ExtendU], [.ExtendU, .ExtendS]]
    for amount in 1_s32 until 32
    {
        for shift in [IrOp.ShrS, .ShrU]
        {
            for kind in 6
            {
                // A constant that is a number with a sign, then one without.
                let isFactor = kind >= 4
                let factor   = kind == 4 ? -12345_s32 : 54321
                let left     = isFactor ? (kind == 4 ? IrOp.ExtendS : .ExtendU) : extensions[kind, 0]
                let right    = isFactor ? left : extensions[kind, 1]
                let name     = Format.toString("kind % shift % amount %", kind, shift, amount)
                var module: IrModule
                buildShape(ref module, isFactor ? .Factor : .Product, left, right, shift, amount, factor)
                check(ref module, name.toString())

                let program = expect JitProgram.compile(ref module)
                var into: [Count] u16
                #[Swag.Trusted("buildShape emits loop with the Loop signature and C calling convention, and its Count iterations stay within these buffers")]
                {
                    discard cast(Loop, program.address(0))(ref a, ref b, ref into, Count)
                }
                for i in Count
                {
                    let x       = left == .ExtendS ? cast(s32, cast #bit(s16, a[i])) : cast(s32, a[i])
                    let y       = isFactor ? factor : right == .ExtendS ? cast(s32, cast #bit(s16, b[i])) : cast(s32, b[i])
                    let product = x * #wrap y
                    let bits    = shift == .ShrS ? cast #bit(u32, product >> cast(u32, amount)) : cast #bit(u32, product) >> cast(u32, amount)
                    Swag.require(into[i] == cast #wrap(u16, bits), name.toString())
                }
            }
        }
    }
}

// Elements that a register extends to twice their size, and products of small numbers.
#test
{
    for shape in [Shape.Blend, .Smooth]
    {
        var module: IrModule
        buildShape(ref module, shape, .ExtendU, .ExtendU, .ShrU, 0, 0)
        check(ref module, Format.toString("shape %", shape).toString())
        let program = expect JitProgram.compile(ref module)
        for count in 1 until Count
        {
            var a, b, into, old: [Count] u8
            for i in Count
            {
                a[i]    = cast #wrap(u8, i * 91 + 250)
                b[i]    = cast #wrap(u8, i * 53 + 255)
                old[i]  = cast #wrap(u8, i * 29 + 254)
                into[i] = old[i]
            }

            #[Swag.Trusted("buildShape emits loop with the Loop signature and C calling convention, and count is below the length of these byte buffers")]
            {
                discard cast(Loop, program.address(0))(ref a, ref b, ref into, count)
            }
            for i in Count
            {
                var wanted = cast(u32, old[i])
                if i < count
                {
                    let x = cast(u32, a[i])
                    let y = cast(u32, b[i])
                    wanted = shape == .Blend ? (x * y + wanted * (255 - y) + 255) >> 8 : (x + a[i + 1] + y) >> 1
                }

                Swag.require(into[i] == cast #wrap(u8, wanted), Format.toString("shape % count % element %", shape, count, i).toString())
            }
        }
    }
}

// Choices that are an extremum, or that keep zero.
#test
{
    var a, b: [Count] s32
    for i in Count
    {
        a[i] = (cast(s32, i) * 7919 % 101 - 50) * 40_000_000
        b[i] = (cast(s32, i) * 6733 % 97 - 48) * 40_000_000
    }

    for shape in [Shape.Greatest, .Least, .Chosen]
    {
        var module: IrModule
        buildShape(ref module, shape, .ExtendS, .ExtendS, .ShrS, 0, 0)
        check(ref module, Format.toString("shape %", shape).toString())
        let program = expect JitProgram.compile(ref module)
        for count in 1 until Count + 1
        {
            var wanted: s64
            for i in count
            {
                let x = a[i]
                let y = b[i]
                wanted += shape == .Greatest ? Math.max(x, 0) : shape == .Least ? Math.min(x, y) : x < y ? x : y
            }

            var into: u64
            var result: u64
            #[Swag.Trusted("buildShape emits loop with the Loop signature and C calling convention, and count bounds its reads from a and b")]
            {
                result = cast(Loop, program.address(0))(ref a, ref b, ref into, count)
            }
            Swag.require(result == cast #bit(u64, wanted), Format.toString("shape % count %", shape, count).toString())
        }
    }
}

// Numbers of 32 bits next to bytes. A last step works on half of the registers of each wide value.
#test
{
    for isWidening in [false, true]
    {
        var module: IrModule
        var b     = IrWriter.start(ref module, "loop", .I64, [.I64, .I64, .I64, .I64])
        let index = b.value(.I64)
        let total = b.value(.I32)
        b.copy(index, b.integer(.I64, 0))
        b.copy(total, b.integer(.I32, 0))
        let loop = b.addBlock()
        let done = b.addBlock()
        b.jump(loop)
        b.begin(loop)
        let wide = b.op(.Mul, .I64, index, b.integer(.I64, 4))
        let x    = b.op(.Load, .I32, b.op(.Add, .I64, 0, wide))
        let y    = b.op(.Load, .I8, b.op(.Add, .I64, 1, index))
        let into = b.op(.Add, .I64, 2, isWidening ? wide : index)
        let test = b.op(.LtS, .I32, x, b.integer(.I32, 40))
        if isWidening
        {
            let both = b.op(.LtU, .I8, y, b.integer(.I8, 100))
            b.store(.I32, into, b.op(.Select, .I32, x, b.op(.ExtendS, .I32, y), both))
        }
        else
        {
            b.store(.I8, into, b.op(.Select, .I8, y, b.integer(.I8, 7), test))
            b.copy(total, b.op(.Add, .I32, total, b.op(.ExtendU, .I32, test)))
        }

        b.nextTurn(index, 3, loop, done)
        b.ret(b.op(.ExtendU, .I64, total))
        check(ref module, Format.toString("widening %", isWidening).toString())

        let program = expect JitProgram.compile(ref module)
        for count in 1 until Count
        {
            var numbers, wideInto: [Count] s32
            var bytes, byteInto:   [Count] u8
            for i in Count
            {
                numbers[i] = cast(s32, i * 53 % 80) - (i % 3 ? 0_s32 : 100_000)
                bytes[i]   = cast #wrap(u8, i * 91 + 200)
            }

            let from   = isWidening ? cast(*void, ref wideInto) : cast(*void, ref byteInto)
            var result: u64
            #[Swag.Trusted("the generated loop has the Loop signature, and count bounds its reads and its writes to the selected output buffer")]
            {
                result = cast(Loop, program.address(0))(ref numbers, ref bytes, from, count)
            }
            var wanted: u32
            for i in Count
            {
                let isDone = i < count
                let isLess = numbers[i] < 40
                let isLow  = bytes[i] < 100
                let y      = cast(s32, cast #bit(s8, bytes[i]))
                if isDone
                {
                    wanted += not isWidening and isLess ? 1_u32 : 0
                }

                Swag.require(wideInto[i] == (isDone and isWidening ? (isLow ? numbers[i] : y) : 0))
                Swag.require(byteInto[i] == (isDone and not isWidening ? (isLess ? bytes[i] : 7_u8) : 0))
            }

            Swag.require(result == cast(u64, wanted), Format.toString("widening % count %", isWidening, count).toString())
        }
    }
}

// Writes in `into` the two choices that one test makes: `a op b ? a : b`, and the other one after `Count` numbers of 8 bytes.
private func buildPair(module: *IrModule, op: IrOp, type: IrType, isCrossed: bool)
{
    var b     = IrWriter.start(module, "loop", .I64, [.I64, .I64, .I64, .I64])
    let {index, loop, done} = b.beginTurns()
    let offset = b.op(.Mul, .I64, index, b.integer(.I64, cast(s64, sizeOf(type))))
    let x      = b.op(.Load, type, b.op(.Add, .I64, 0, offset))
    let y      = b.op(.Load, type, b.op(.Add, .I64, 1, offset))
    let into   = b.op(.Add, .I64, 2, offset)
    let test   = b.op(op, type, x, y)
    let first  = b.op(.Select, type, isCrossed ? y : x, isCrossed ? x : y, test)
    let second = b.op(.Select, type, isCrossed ? x : y, isCrossed ? y : x, test)
    b.store(type, into, first)
    b.store(type, b.op(.Add, .I64, into, b.integer(.I64, Count * 8)), second)
    b.nextTurn(index, 3, loop, done)
    b.ret(index)
}

// Returns a random number, or one that is not ordered or only has a sign when it is a float of 32 or 64 bits.
private func pickBits(dice: *IrDice)->u64
{
    let special = [0x7FC0_0001_8000_0000_u64, 0x8000_0000_0000_0000, 0x7FF8_0000_0000_0001, 0]
    return dice.chance(30) ? special[dice.below(4)] : cast(u64, dice.below(0xFFFF_FFFF)) << 32 | dice.below(0xFFFF_FFFF)
}

// Two choices of one test are the least and the greatest number, without a mask.
#test
{
    const Ops: [6] IrOp = [.LtS, .LeS, .LtU, .LeU, .LtF, .LeF]
    var dice = IrDice{77}
    for type in [IrType.I8, .I16, .I32, .I64, .F32, .F64]
    {
        for op in Ops where isFloat(type) == (op == .LtF or op == .LeF)
        {
            for isCrossed in [false, true]
            {
                let name = Format.toString("% % %", type, op, isCrossed)
                var module: IrModule
                buildPair(ref module, op, type, isCrossed)
                let body = bodyOf(ref module)
                Swag.require(body.vectorLoops.count == 1, name.toString())
                var blends = 0_u32
                for ref vector in body.vectorOps where vector.shape == .Blend
                {
                    blends += 1
                }

                // There is no instruction for integers of 64 bits, nor for floats that are the same or not ordered.
                Swag.require((blends == 0) == (type != .I64 and op != .LeF), name.toString())

                var a, b: [Count] u64
                for i in Count
                {
                    a[i] = pickBits(ref dice)
                    b[i] = dice.chance(20) ? a[i] : pickBits(ref dice)
                }

                let program = expect JitProgram.compile(ref module)
                var run: Loop
                #[Swag.Trusted("buildPair emits loop with the Loop signature and C calling convention")]
                {
                    run = cast(Loop, program.address(0))
                }
                let size    = sizeOf(type)
                var into, wanted: [Count * 2] u64
                discard run(ref a, ref b, ref into, Count)
                for i in Count
                {
                    // One number at a time needs no vector.
                    let at = i * size
                    discard run(cast([*] const u8, ref a) + at, cast([*] const u8, ref b) + at, cast([*] u8, ref wanted) + at, 1)
                }

                for i in Count * 2
                {
                    Swag.require(into[i] == wanted[i], Format.toString("% element %", name, i).toString())
                }
            }
        }
    }
}
