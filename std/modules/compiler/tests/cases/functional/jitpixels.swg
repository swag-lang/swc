#global #[Swag.StrictSafety]
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Four neighbor bytes computed on integers of 32 bits, as the bytes of a pixel are: random work on bytes that can
// overlap, next to its interpretation, in every register and calling variant.
#test
{
    let seeds  = seedCount(1500)
    var packed = 0_u64
    for seed in seeds
    {
        var module: IrModule
        var writer = PixelWriter{dice: IrDice{seed}, builder: IrWriter{ref module, 0, 0}}
        writer.write(ref module)
        let isRight = verifyModule(ref module).isValid() and checkModule(ref module)
        Swag.require(isRight, Format.toString("seed %", seed).toString())
        packed += hasPack(ref module) ? 1 : 0
    }

    Swag.require(packed > seeds / 5, Format.toString("only % packs", packed).toString())
}

private const PixelBytes         = 64_u32
private const Factors:  [17] s64 = [0, 1, 4, 6, 85, 127, 128, 129, 255, 256, 257, 258, 0x7FFF, 0xFFFF, 0x1FFFF, 0x10001, -1]
private const Divisors: [8] s64  = [2, 3, 7, 16, 255, 256, 257, 65535]

// A byte to store at `at` bytes from the first address.
private struct PixelStore
{
    value: u32
    at:    u32
}

private struct PixelWriter
{
    dice:    IrDice
    builder: IrWriter
    noise:   u32     // Chances in a hundred for a lane to be different
    waiting: Array!{PixelStore}
}

private impl PixelWriter
{
    // Writes `work`, which gets two addresses and a number, and `main`, which mixes the bytes that `work` leaves.
    mtd write(module: *IrModule)
    {
        .noise   = .dice.pick([0_u32, 0, 0, 10])
        .builder = IrWriter.start(module, "work", .Void, [.I64, .I64, .I32])
        let count = 1 + .dice.below(3)
        for i in count
        {
            .writePixel(i + 1 == count)
        }

        .builder.retVoid()

        .builder = IrWriter.start(module, "main", .I64, [.I64, .I64, .I64, .I64])
        let b     = ref .builder
        let bytes = b.op(.SlotAddress, .I64, b.slot(PixelBytes, 16))
        for at in cast(u64, PixelBytes)
        {
            // The ends of the range say more than what is between.
            let value = .dice.chance(40) ? 255_s64 : .dice.chance(20) ? 0 : cast(s64, .dice.below(256))
            b.store(.I8, bytes, b.integer(.I8, value), at)
        }

        let second = b.op(.Add, .I64, bytes, b.integer(.I64, .dice.below(40)))
        discard b.call(.Call, .Void, 0, [b.op(.Add, .I64, bytes, b.integer(.I64, 8)), second, b.op(.Truncate, .I32, 0)])
        let hash = b.value(.I64)
        b.copy(hash, b.integer(.I64, 7))
        for at in cast(u64, PixelBytes / 8)
        {
            let mixed = b.op(.Mul, .I64, b.op(.Xor, .I64, hash, b.op(.Load, .I64, bytes, imm: at * 8)), b.integer(.I64, 0x100000001B3))
            b.copy(hash, b.op(.Xor, .I64, mixed, b.op(.ShrU, .I64, mixed, b.integer(.I64, 29))))
        }

        b.ret(hash)
    }

    mtd isDifferent()->bool => .dice.chance(.noise)

    // Writes four lanes that all do the operations drawn from the same seed, and their stores, in some order.
    mtd writePixel(isLast: bool)
    {
        let b       = ref .builder
        let at      = .dice.below(16)
        let waits   = .dice.chance(70)
        let turns   = .dice.chance(30)
        let noisy   = .dice.chance(30)     // Other loads and stores come between the lanes
        let pattern = .dice.next()
        let shift   = .dice.pick([0_s64, 4, 8, 16, 24])     // The bytes above say more of what was computed
        var bytes: [4] u32
        for i in 4_u32
        {
            let lane  = turns ? 3 - i : i
            var same  = IrDice{pattern}
            let whole = .expression(ref same, lane, 0)
            bytes[lane] = b.op(.Truncate, .I8, b.op(.ShrU, .I32, whole, b.integer(.I32, shift)))
            if not waits
            {
                b.store(.I8, 0, bytes[lane], at + lane)
            }

            if noisy and .dice.chance(30)
            {
                b.store(.I8, .dice.below(2), b.op(.Load, .I8, .dice.below(2), imm: .dice.below(16)), .dice.below(16))
            }
        }

        for lane in 4_u32 where waits
        {
            .waiting.add(PixelStore{bytes[lane], at + lane})
        }

        // The stores of two pixels can come in any order.
        while not .waiting.isEmpty() and (isLast or .dice.chance(80))
        {
            let index = .dice.chance(80) ? 0 : .dice.below(cast(u32, .waiting.count))
            b.store(.I8, 0, .waiting[index].value, .waiting[index].at)
            .waiting.removeAt(index)
        }
    }

    // Returns what lane `lane` computes. `same` draws the same choices for each lane.
    mtd expression(same: *IrDice, lane, depth: u32)->u32
    {
        let b      = ref .builder
        let kind   = same.below(depth < 4 ? 14 : 4)
        let number = same.pick(Factors)
        switch kind
        {
        case 0, 1:
            let address = same.below(2)
            let offset  = same.below(12) + (.isDifferent() ? .dice.below(4) : lane)
            return b.op(.ExtendU, .I32, b.op(.Load, .I8, address, imm: offset))

        case 2:
            return same.chance(30) ? 2 : b.integer(.I32, .isDifferent() ? .dice.pick(Factors) : number)

        case 3:

            // A constant of its own for each lane.
            return b.integer(.I32, .dice.pick(Factors))
        }

        let choice = same.next()
        let a      = .expression(same, lane, depth + 1)
        switch kind
        {
        case 4:
            let op: IrOp = choice % 3 == 0 ? .Shl : choice % 3 == 1 ? .ShrU : .ShrS
            let count    = .isDifferent() ? .dice.below(32) : (choice >> 8) % (choice & 0x80 ? 32 : 9)
            return b.op(op, .I32, a, b.integer(.I32, cast(s64, count)))

        case 5, 6:
            return b.op(.DivU, .I32, a, b.integer(.I32, .isDifferent() ? .dice.pick(Divisors) : Divisors[(choice >> 8) % Divisors.count]))

        case 7, 8:
            return b.op(.Mul, .I32, a, b.integer(.I32, number))

        case 9:
            return b.op(.And, .I32, a, b.integer(.I32, number))

        case 10:
            return b.op(.Sub, .I32, b.integer(.I32, number), a)
        }

        const Ops: [8] IrOp = [.Add, .Add, .Add, .Sub, .Mul, .And, .Or, .Xor]
        let c        = .expression(same, lane, depth + 1)
        let op       = .isDifferent() ? .dice.pick(Ops) : Ops[choice % Ops.count]
        let isTurned = op != .Sub and .dice.chance(20)
        return b.op(op, .I32, isTurned ? c : a, isTurned ? a : c)
    }
}

// Writes `count` bytes that mix two pixels, `apart` bytes after one another, and stores them in the order `order`.
private func buildMix(module: *IrModule, order: [4] u64, step: u64 = 1)
{
    var b    = IrWriter.start(module, "work", .Void, [.I64, .I64, .I32])
    let rest = b.op(.Sub, .I32, b.integer(.I32, 255), 2)
    var bytes: [4] u32
    for ref byte, i in bytes
    {
        let first  = b.op(.Mul, .I32, b.op(.ExtendU, .I32, b.op(.Load, .I8, 0, imm: i * step)), 2)
        let second = b.op(.Mul, .I32, b.op(.ExtendU, .I32, b.op(.Load, .I8, 1, imm: i * step)), rest)
        let sum    = b.op(.ShrU, .I32, b.op(.Add, .I32, first, second), b.integer(.I32, 8))
        deref byte = b.op(.Truncate, .I8, sum)
    }

    for i in order
    {
        b.store(.I8, 0, bytes[i], i)
    }

    b.retVoid()
}

// The bytes of a pixel use vectors in any order of the stores, but not when they are not neighbors.
#test
{
    for order in [[0_u64, 1, 2, 3], [3_u64, 2, 1, 0], [2_u64, 0, 3, 1]]
    {
        var module: IrModule
        buildMix(ref module, order)
        Swag.require(countPacks(ref module) == 1)
    }

    var module: IrModule
    buildMix(ref module, [0, 1, 2, 3], 2)
    Swag.require(countPacks(ref module) == 0)
}

#[Swag.CallingConvention(.C)]
private alias DivideWork = func(*void, *void, u32)

// A division works on vectors when the dividend is known to have 16 bits, and is right for all of them.
#test
{
    for divisor in [3_u32, 7, 255, 257, 641, 65535]
    {
        for isLarge in [false, true]
        {
            var module: IrModule
            var b = IrWriter.start(ref module, "work", .Void, [.I64, .I64, .I32])
            var bytes:  [4] u32
            for ref byte, i in bytes
            {
                let high  = b.op(.Mul, .I32, b.op(.ExtendU, .I32, b.op(.Load, .I8, 1, imm: i)), b.integer(.I32, isLarge ? 257 : 256))
                let low   = b.op(.ExtendU, .I32, b.op(.Load, .I8, 1, imm: 4 + i))
                let sum   = b.op(isLarge ? .Add : .Or, .I32, high, low)
                let whole = b.op(.And, .I32, sum, b.integer(.I32, isLarge ? 0x1FFFF : 0xFFFF))
                deref byte = b.op(.Truncate, .I8, b.op(.DivU, .I32, whole, b.integer(.I32, divisor)))
            }

            for byte, i in bytes
            {
                b.store(.I8, 0, byte, i)
            }

            b.retVoid()

            // The factors of the other ones have more than 16 bits.
            let isPacked = not isLarge and divisor != 7 and divisor != 641
            Swag.require(countPacks(ref module) == (isPacked ? 1_u64 : 0), Format.toString("% packs by %", countPacks(ref module), divisor).toString())
            let program = expect JitProgram.compile(ref module)
            for start in 0x4000_u32
            {
                var from:   [8] u8
                var result: [4] u8
                for i in 4_u32
                {
                    let value = start * 4 + i
                    from[i]     = cast(u8, value >> 8)
                    from[4 + i] = cast(u8, value & 0xFF)
                }

                #[Swag.Trusted("The JIT function reads eight input bytes and writes four output bytes, which these arrays hold")]
                {
                    cast(DivideWork, program.address(0))(ref result[0], ref from[0], 0)
                }
                for i in 4_u32
                {
                    let whole = isLarge ? from[i] * 257_u32 + from[4 + i] : start * 4 + i
                    Swag.require(result[i] == cast(u8, (whole / divisor) & 0xFF), Format.toString("% / %", whole, divisor).toString())
                }
            }
        }
    }
}

#[Swag.CallingConvention(.C)]
private alias ProductWork = func(*void, *void, u32)

// The products of numbers of 15 bits have a shorter operation, which reads larger ones as negative.
#test
{
    for factor in [127_s64, 128, 129, 255, 257]
    {
        var module: IrModule
        var b = IrWriter.start(ref module, "work", .Void, [.I64, .I64, .I32])
        var bytes:  [4] u32
        for ref byte, i in bytes
        {
            let first  = b.op(.Mul, .I32, b.op(.ExtendU, .I32, b.op(.Load, .I8, 1, imm: i)), b.integer(.I32, factor))
            let second = b.op(.Mul, .I32, b.op(.ExtendU, .I32, b.op(.Load, .I8, 1, imm: 4 + i)), b.integer(.I32, 100))
            deref byte = b.op(.Truncate, .I8, b.op(.ShrU, .I32, b.op(.Mul, .I32, first, second), b.integer(.I32, 24)))
        }

        for byte, i in bytes
        {
            b.store(.I8, 0, byte, i)
        }

        b.retVoid()
        Swag.require(countPacks(ref module) == 1)
        let program = expect JitProgram.compile(ref module)
        for value in 256_u32
        {
            let from = [cast(u8, value), 255, 128, 127, 255, cast(u8, value), 255, 254]
            var result: [4] u8
            #[Swag.Trusted("The JIT function reads eight input bytes and writes four output bytes, which these arrays hold")]
            {
                cast(ProductWork, program.address(0))(ref result[0], ref from[0], 0)
            }
            for i in 4
            {
                let whole = from[i] * cast(u32, factor) * (from[4 + i] * 100_u32)
                Swag.require(result[i] == cast(u8, whole >> 24), Format.toString("% by %", value, factor).toString())
            }
        }
    }
}
