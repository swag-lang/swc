#global #[Swag.StrictSafety]
#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Four bytes that go from one variable of the module to another one, through indices.

private const Size = 64_u64

// Writes `main`, which fills the three variables, moves some pixels and mixes what is left.
//
// With `isApart`, the pixels are read and written in different variables. With `isWhole`, some are written through the start of
// the data, which can be any variable.
private func buildMoves(seed: u64, isApart: bool, isWhole = false)->IrModule
{
    var dice = IrDice{seed}
    var module: IrModule
    module.data.resize(cast(u64, 16 + Size * 3))

    // The start of the data tells no variable, so a constant takes it.
    module.data[3] = 5
    module.variables.add(IrVariable{0, 16, 16, true})
    for i in 3_u64
    {
        module.variables.add(IrVariable{16 + i * Size, Size, 16, false})
    }

    var b = IrWriter.start(ref module, "main", .I64, [.I64, .I64, .I64, .I64])
    var starts: [3] u32
    for i in 3_u32
    {
        starts[i] = b.op(.GlobalAddress, .I64, NoValue, NoValue, 16 + i * Size)
        for k in Size / 8
        {
            let mixed = b.op(.Mul, .I64, b.op(.Add, .I64, cast(u32, k % 4), b.integer(.I64, cast(s64, i * 91 + k))), b.integer(.I64, 0x1E37_79B9_7F4A_7C15))
            b.store(.I64, starts[i], b.op(.Xor, .I64, mixed, b.op(.ShrU, .I64, mixed, b.integer(.I64, 31))), k * 8)
        }
    }

    for _ in 1 + dice.below(3)
    {
        let into  = dice.below(3)
        let from  = isApart ? (into + 1 + dice.below(2)) % 3 : dice.below(3)
        let left  = b.op(.And, .I64, dice.below(4), b.integer(.I64, 23))
        let right = b.op(.And, .I64, dice.below(4), b.integer(.I64, 23))

        // The same place on both sides of a load is what a variable can give, and two can not.
        let source = b.op(.Add, .I64, starts[from], left)
        let near   = b.op(.Add, .I64, source, dice.chance(50) ? right : left)
        let start  = isWhole and dice.chance(50) ? b.op(.GlobalAddress, .I64, WholeData, NoValue, 16 + into * Size) : starts[into]
        let target = b.op(.Add, .I64, start, dice.chance(50) ? left : right)
        let factor = b.op(.And, .I32, b.op(.Truncate, .I32, right), b.integer(.I32, 255))
        let shift  = b.integer(.I32, 1 + dice.below(8))
        let past   = dice.below(3) * 4
        for i in 4_u64
        {
            let one   = b.op(.Mul, .I32, b.op(.ExtendU, .I32, b.op(.Load, .I8, source, imm: i)), factor)
            let other = b.op(.Mul, .I32, b.op(.ExtendU, .I32, b.op(.Load, .I8, dice.chance(98) ? near : target, imm: i + past)), b.integer(.I32, 77))
            b.store(.I8, target, b.op(.Truncate, .I8, b.op(.ShrU, .I32, b.op(.Add, .I32, one, other), shift)), i)
        }
    }

    var hash = b.op(.Load, .I64, b.op(.GlobalAddress, .I64, NoValue, NoValue, 0))
    for i in 3
    {
        for k in Size / 8
        {
            hash = b.op(.Add, .I64, b.op(.Mul, .I64, hash, b.integer(.I64, 31)), b.op(.Load, .I64, starts[i], imm: k * 8))
        }
    }

    b.ret(hash)
    return module
}

// The loads and the stores of a pixel cross each other when they are known to be in two variables, before and after
// the variables have their places.
#test
{
    let seeds = seedCount(800)
    var packed: [2] u64
    for seed in seeds * 2
    {
        let isApart = seed & 1 != 0
        let source  = buildMoves(seed, isApart)
        let place   = Format.toString("seed %", seed)
        let check   = verifyModule(ref source)
        Swag.require(check.isValid(), check.message.toString())
        packed[seed & 1] += hasPack(ref source) ? 1 : 0
        Swag.require(checkModule(ref source), place.toString())
        var module = source
        discard placeData(ref module)
        Swag.require(module.variables.isEmpty() and module.starts.count == 4)
        Swag.require(hasPack(ref module) == hasPack(ref source), place.toString())
        optimizeModule(ref module, .Full)
        Swag.require(checkModule(ref module, ref source), place.toString())
    }

    Swag.require(packed[1] > seeds / 2 and packed[0] < packed[1], Format.toString("% %", packed[0], packed[1]).toString())
}

// The start of the data is not in another variable than any address.
#test
{
    for seed in seedCount(400)
    {
        var module = buildMoves(seed, false, true)
        let place  = Format.toString("seed %", seed)
        Swag.require(checkModule(ref module), place.toString())
        let source = module
        optimizeModule(ref module, .Full)
        Swag.require(checkModule(ref module, ref source), place.toString())
    }
}
