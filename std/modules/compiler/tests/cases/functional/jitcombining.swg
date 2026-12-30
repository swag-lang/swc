#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

const TreeBytes = 64_u32

// Writes small trees of operations that one machine instruction can replace, or almost.
struct TreeWriter
{
    dice:   IrDice
    b:      IrBuilder
    memory: u32
    hash:   u32
    values: [3] u32     // Variables of 64 bits
}

impl TreeWriter
{
    mtd write(seed: u64)
    {
        .dice = IrDice{seed}
        discard .b.begin("trees", .I64, [.I64, .I64, .I64, .I64])
        .memory = .b.emit(.SlotAddress, .I64, .I64, .b.slot(TreeBytes), NoValue)
        for i in TreeBytes / 8
        {
            let mixed = .b.binary(.Mul, .I64, .b.binary(.Add, .I64, i & 3, .b.constant(.I64, i + 1)), .b.constant(.I64, 0x9E37_79B9_7F4A_7C15))
            .b.store(.I64, .memory, mixed, i * 8)
        }

        .hash = .b.value(.I64)
        .b.copy(.hash, 3)
        for i in 3_u32
        {
            .values[i] = .b.value(.I64)
            .b.copy(.values[i], i)
        }

        for _ in 6
        {
            let type:   IrType = .dice.chance(50) ? .I32 : .I64
            var result: u32
            switch .dice.below(12)
            {
            case 0:  result = .turn(type)
            case 1:  result = .turnBy(type)
            case 2:  result = .bytes(type)
            case 3:  result = .halves(type)
            case 4:  result = .choices(type)
            case 5:  result = .carries(type)
            case 6:  result = .scales(type)
            case 7:  result = .lowBits(type)
            case 8:  result = .field(type)
            case 9:  result = .lowestBit(type)
            case 10: result = .loadedField(type)
            default: result = .masks(type)
            }

            let wide = type == .I64 ? result : .b.emit(.ExtendU, .I64, .I64, result)
            .b.copy(.hash, .b.binary(.Mul, .I64, .b.binary(.Xor, .I64, .hash, wide), .b.constant(.I64, 0x100_0000_01B3)))
            .disturb(20)
        }

        for i in 3
        {
            .b.copy(.hash, .b.binary(.Add, .I64, .b.binary(.Mul, .I64, .hash, .b.constant(.I64, 31)), .values[i]))
        }

        .b.ret(.I64, .hash)
    }

    // Changes a variable or a part of the memory, sometimes.
    mtd disturb(percent: u32)
    {
        if .dice.chance(percent)
        {
            .b.copy(.values[.dice.below(3)], .b.binary(.Add, .I64, .hash, .b.constant(.I64, 17)))
        }

        if .dice.chance(percent)
        {
            .b.store(.I8, .memory, .b.emit(.Truncate, .I8, .I8, .hash), .dice.below(TreeBytes))
        }
    }

    mtd operand(type: IrType)->u32
    {
        let value = .values[.dice.below(3)]
        return type == .I64 ? value : .b.emit(.Truncate, type, type, value)
    }

    // Adds a multiple of a value, and sometimes tests whether the sum is too large.
    mtd scales(type: IrType)->u32
    {
        let value  = .operand(type)
        let base   = .operand(type)
        let factor = .dice.pick([6_u64, 7, 10, 12, 16, 18, 20, 24, 40, 72, 80, 144])
        let scaled = .dice.chance(50) ? .b.binary(.Mul, type, value, .b.constant(type, factor))
                     : .b.binary(.Shl, type, value, .b.constant(type, 1 + .dice.below(4)))
        if .dice.chance(30)
        {
            .disturb(60)
        }

        let isFirst = .dice.chance(50)
        let sum     = .b.binary(.Add, type, isFirst ? scaled : base, isFirst ? base : scaled)
        if .dice.chance(60)
        {
            return sum
        }

        let carry = .b.compare(.LtU, type, sum, base)
        return .b.binary(.Xor, type, sum, .b.emit(.ExtendU, type, type, carry))
    }

    mtd join(type: IrType, a, b: u32)->u32
    {
        let isFirst = .dice.chance(50)
        return .b.binary(.dice.chance(70) ? .Or : .Xor, type, isFirst ? a : b, isFirst ? b : a)
    }

    // Uses `value` once more, sometimes.
    mtd reuse(type: IrType, value: u32)
    {
        if .dice.chance(10)
        {
            .b.copy(.hash, .b.binary(.Add, .I64, .hash, type == .I64 ? value : .b.emit(.ExtendU, .I64, .I64, value)))
        }
    }

    mtd turn(type: IrType)->u32
    {
        let width  = cast(u64, widthOf(type)) * 8
        let amount = 1 + .dice.below(width - 1)
        let other  = .dice.chance(85) ? width - amount : 1 + .dice.below(width - 1)
        let source = .operand(type)
        let left   = .b.binary(.Shl, type, source, .b.constant(type, amount))
        .disturb(5)
        let right = .b.binary(.dice.chance(90) ? .ShrU : .ShrS, type, .dice.chance(90) ? source : .operand(type), .b.constant(type, other))
        .reuse(type, left)
        .disturb(5)
        return .dice.chance(20) ? .b.binary(.Add, type, left, right) : .join(type, left, right)
    }

    mtd turnBy(type: IrType)->u32
    {
        let width  = cast(u64, widthOf(type)) * 8
        let source = .operand(type)
        let mask   = .b.constant(type, width - 1)
        let amount = .b.binary(.And, type, .operand(type), mask)
        .disturb(5)
        let isNeg  = .dice.chance(50)
        let total  = .dice.chance(85) ? width : width - 1
        let rest   = isNeg ? .b.unary(.Neg, type, amount) : .b.binary(.Sub, type, .b.constant(type, total), amount)
        let back   = .b.binary(.And, type, rest, mask)
        let isLeft = .dice.chance(50)
        let left   = .b.binary(.Shl, type, source, isLeft ? amount : back)
        .reuse(type, back)
        .disturb(5)
        let right = .b.binary(.ShrU, type, source, isLeft == .dice.chance(90) ? back : amount)
        .reuse(type, right)
        return .dice.chance(15) ? .b.binary(.Add, type, left, right) : .join(type, left, right)
    }

    // Adds or subtracts wide numbers, whose carry a comparison tells, or almost.
    mtd carries(type: IrType)->u32
    {
        let factor = .b.constant(.I64, 0x9E37_79B9_7F4A_7C15)
        let first  = .b.binary(.Mul, .I64, .operand(.I64), factor)
        let second = .b.binary(.Mul, .I64, .operand(.I64), factor)
        var a      = type == .I64 ? first : .b.emit(.Truncate, type, type, first)
        var b      = type == .I64 ? second : .b.emit(.Truncate, type, type, second)
        var high   = .operand(type)
        if type == .I64 and .dice.chance(60)
        {
            let isTurned = .dice.chance(30)
            let isHigh   = .dice.chance(50)
            let top      = .b.binary(isHigh ? .MulHigh : .Mul, .I64, a, b)
            .disturb(5)
            let low = .b.binary(isHigh ? .Mul : .MulHigh, .I64, isTurned ? b : a, isTurned ? a : b)
            high = top
            a    = low
        }

        if .dice.chance(20)
        {
            b = .b.constant(type, .dice.pick([1_u64, 0x7FFF_FFF0, 0x8000_0001]))
        }

        for _ in 1 + .dice.below(3)
        {
            let isSum  = .dice.chance(75)
            let source = .dice.chance(50) ? a : .b.value(type)
            if source != a
            {
                .b.copy(source, a)
            }

            let total = .b.binary(isSum ? .Add : .Sub, type, source, b)
            .reuse(type, total)
            .disturb(5)
            let less  = isSum ? total : source
            let more  = isSum and .dice.chance(50) ? source : b
            let isUp  = .dice.chance(80)
            let test  = .b.compare(.dice.chance(85) ? .LtU : .LeU, type, isUp ? less : more, isUp ? more : less)
            let carry = .b.emit(.ExtendU, type, type, test)
            .disturb(5)
            high = .dice.chance(85) ? .b.binary(.Add, type, high, carry) : .b.binary(.Sub, type, high, carry)
            a    = total
        }

        return .b.binary(.Xor, type, high, a)
    }

    // Puts bytes next to each other in an integer, in one order or the other.
    mtd bytes(type: IrType)->u32
    {
        const Sizes: [3] u32 = [2, 4, 8]
        let size  = Math.min(.dice.pick(Sizes), widthOf(type))
        let isUp  = .dice.chance(50)
        let start = .dice.below(TreeBytes - 9)
        let part  = isUp and size > 2 and .dice.chance(30) ? 2_u32 : 1
        let base  = .dice.chance(50) ? .memory : .b.binary(.Add, .I64, .memory, .b.binary(.And, .I64, .operand(.I64), .b.constant(.I64, 7)))
        var sum   = NoValue
        for i in size / part
        {
            let from: IrType = part == 2 ? .I16 : .I8
            let offset       = (isUp ? i : size / part - 1 - i) * part + (.dice.chance(3) ? 1_u32 : 0)
            let loaded       = .b.load(from, base, base == .memory ? start + offset : offset % (TreeBytes - 9))
            let wide         = .b.emit(.dice.chance(97) ? .ExtendU : .ExtendS, type, type, loaded)
            let shift        = i * part * 8 + (.dice.chance(2) ? 1_u32 : 0)
            let placed       = shift ? .b.binary(.Shl, type, wide, .b.constant(type, shift % (widthOf(type) * 8))) : wide
            .disturb(2)
            if .dice.chance(2)
            {
                .reuse(from == .I8 ? type : type, wide)
            }

            sum = sum == NoValue ? placed : .join(type, sum, placed)
        }

        return sum
    }

    // Compares two integers, or one with a constant.
    mtd test()->u32
    {
        const Ops:    [6] IrOp   = [.Eq, .Ne, .LtS, .LeS, .LtU, .LeU]
        const Types:  [3] IrType = [.I8, .I32, .I64]
        const Limits: [6] u64    = [0, 1, 0x7E, 0x7F, 0x7FFF_FFFF, 0xFFFF_FFFF_FFFF_FFFF]
        let type = .dice.pick(Types)
        let one  = .operand(type)
        if .dice.chance(50)
        {
            return .b.compare(.dice.pick(Ops), type, one, .operand(type))
        }

        let limit = .b.constant(type, .dice.pick(Limits) & maskOf(type))
        return .dice.chance(70) ? .b.compare(.dice.pick(Ops), type, one, limit) : .b.compare(.dice.pick(Ops), type, limit, one)
    }

    // Counts what one or several conditions tell.
    mtd choices(type: IrType)->u32
    {
        let base = .operand(type)
        var best = .dice.chance(80) ? .b.binary(.Add, type, base, .b.constant(type, .dice.chance(90) ? 1 : 2)) : .operand(type)
        let last = .test()
        for _ in 1 + .dice.below(3)
        {
            var truth = .dice.chance(80) ? .test() : last
            if .dice.chance(20)
            {
                truth = .b.binary(.dice.chance(50) ? .And : .Or, .I8, truth, .test())
            }

            if .dice.chance(20)
            {
                truth = .b.binary(.Eq, .I8, truth, .b.constant(.I8, 0))
            }

            if .dice.chance(10)
            {
                .b.copy(.hash, .b.binary(.Add, .I64, .hash, .b.emit(.ExtendU, .I64, .I64, truth)))
            }

            let other   = .dice.chance(95) ? base : .operand(type)
            let isFirst = .dice.chance(60)
            best = .b.emit(.Select, type, type, isFirst ? best : other, isFirst ? other : best, truth)
            .reuse(type, best)
            .disturb(5)
        }

        return best
    }

    // Keeps half of an integer, or one bit of a truth value.
    mtd halves(type: IrType)->u32
    {
        const Masks: [4] u64 = [0xFFFF_FFFF, 0xFFFF_FFFF, 0x7FFF_FFFF, 0xFFFF_FFFE]
        if type == .I64
        {
            let half = .b.binary(.And, .I64, .operand(.I64), .b.constant(.I64, .dice.pick(Masks)))
            .reuse(.I64, half)
            return .b.binary(.dice.chance(50) ? .Add : .Mul, .I64, half, .operand(.I64))
        }

        let one   = .b.compare(.LtU, .I32, .operand(.I32), .operand(.I32))
        let other = .b.compare(.LtS, .I64, .operand(.I64), .operand(.I64))
        let both  = .b.binary(.dice.chance(50) ? .And : .Or, .I8, one, other)
        let bit   = .b.binary(.And, .I32, .b.emit(.ExtendU, .I32, .I32, both), .b.constant(.I32, .dice.chance(80) ? 1 : 3))
        let isOne = .dice.chance(50)
        let pick  = .b.emit(.Select, .I32, .I32, .b.constant(.I32, isOne ? 1 : 0), .b.constant(.I32, isOne ? 0 : 1), .dice.chance(50) ? both : other)
        return .b.binary(.Add, .I32, .b.binary(.Mul, .I32, bit, .b.constant(.I32, 5)), pick)
    }

    // Keeps the low bits of a value, or almost.
    mtd lowBits(type: IrType)->u32
    {
        let one   = .b.constant(type, .dice.chance(90) ? 1 : 2)
        let count = .b.binary(.And, type, .operand(type), .b.constant(type, widthOf(type) * 8 - 1))
        .disturb(5)
        let power = .b.binary(.Shl, type, one, count)
        .reuse(type, power)
        let mask = .dice.chance(50) ? .b.binary(.Sub, type, power, .b.constant(type, 1)) : .b.binary(.Add, type, power, .b.constant(type, Swag.U64.Max))
        .disturb(5)
        let value = .operand(type)
        return .dice.chance(50) ? .b.binary(.And, type, mask, value) : .b.binary(.And, type, value, mask)
    }

    // Takes the lowest bit of a value, or removes it, or almost.
    mtd lowestBit(type: IrType)->u32
    {
        let value = .operand(type)
        let other = .dice.chance(90) ? value : .operand(type)
        let kind  = .dice.below(4)
        let less  = kind == 0 ? .b.unary(.Neg, type, value)
                    : kind == 1 ? .b.binary(.Sub, type, .b.constant(type, 0), value)
                    : kind == 2 ? .b.binary(.Sub, type, value, .b.constant(type, 1))
                    : .b.binary(.Add, type, value, .b.constant(type, .dice.chance(90) ? Swag.U64.Max : 1))
        .reuse(type, less)
        .disturb(10)
        let result = .dice.chance(50) ? .b.binary(.And, type, less, other) : .b.binary(.And, type, other, less)
        return .dice.chance(70) ? result : .b.emit(.Select, type, type, value, .operand(type), .b.compare(.Eq, type, result, .b.constant(type, 0)))
    }

    // Takes one byte or two from a value.
    mtd field(type: IrType)->u32
    {
        let shift = .dice.chance(85) ? .dice.below(widthOf(type)) * 8 : .dice.below(widthOf(type) * 8)
        let moved = .b.binary(.dice.chance(90) ? .ShrU : .ShrS, type, .operand(type), .b.constant(type, shift))
        .reuse(type, moved)
        .disturb(5)
        return .b.binary(.And, type, moved, .b.constant(type, .dice.pick([0xFF_u64, 0xFF, 0xFFFF, 0x7F])))
    }

    // Takes a part of an integer that comes from the memory, which can change in between.
    mtd loadedField(type: IrType)->u32
    {
        let loaded = .b.load(type, .memory, .dice.below(TreeBytes - widthOf(type) + 1))
        .reuse(type, loaded)
        .disturb(10)
        let shift = .b.constant(type, .dice.chance(85) ? .dice.below(widthOf(type)) * 8 : .dice.below(widthOf(type) * 8))
        let moved = .dice.chance(15) ? loaded : .b.binary(.dice.chance(90) ? .ShrU : .ShrS, type, loaded, shift)
        .reuse(type, moved)
        .disturb(5)
        return .dice.chance(25) ? moved : .b.binary(.And, type, moved, .b.constant(type, .dice.pick([0xFF_u64, 0xFF, 0xFFFF, 0x7F])))
    }

    mtd masks(type: IrType)->u32
    {
        let x     = .operand(type)
        let y     = .operand(type)
        let z     = .operand(type)
        let first = .b.binary(.And, type, .dice.chance(50) ? .b.unary(.Not, type, x) : x, y)
        .disturb(5)
        let second = .dice.chance(50) ? .b.binary(.And, type, x, z) : .b.binary(.And, type, z, .b.unary(.Not, type, x))
        .reuse(type, first)
        .disturb(5)
        return .join(type, first, second)
    }
}

// Returns how many instructions of the last function of `module` have form `form`.
func countForm(module: *const IrModule, form: X64.InstForm)->u32
{
    var body: X64.Body
    var copy  = deref module
    var count = 0_u32
    optimizeModule(ref copy, .Full)
    body.build(ref copy, cast(u32, copy.functions.count - 1))
    for ref inst in body.insts
    {
        count += inst.form == form ? 1 : 0
    }

    return count
}

#test
{
    let seeds = seedCount(500)
    var turns, swaps, inverted, counts, scaled, lows, fields, lowest, others: u32
    for seed in seeds
    {
        var writer: TreeWriter
        writer.write(seed)
        let source = ref writer.b.module
        Swag.require(verifyModule(source).isValid())
        var module = deref source
        optimizeModule(ref module, .Full)
        Swag.require(checkModule(source) and checkModule(ref module, source), Format.toString("seed %", seed).toString())
        turns    += countForm(source, .Rotate)
        swaps    += countForm(source, .SwapBytes)
        inverted += countForm(source, .AndNot)
        counts   += countForm(source, .Count)
        scaled   += countForm(source, .Scaled)
        lows     += countForm(source, .LowBits)
        fields   += countForm(source, .Field)
        lowest   += countForm(source, .LowestBit)
        others   += countForm(source, .NoLowestBit)
    }

    Swag.require(lowest > seeds / 10 and others > seeds / 10, Format.toString("% %", lowest, others).toString())
    Swag.require(lows > seeds / 7 and fields > seeds / 7, Format.toString("% %", lows, fields).toString())
    Swag.require(scaled > seeds / 10 and
                 turns > seeds / 2 and
                 swaps > seeds / 7 and
                 inverted > seeds / 7 and
                 counts > seeds / 20,
                 Format.toString("% % % % %", turns, swaps, inverted, counts, scaled).toString())
}

// Returns the type and the offset of the load that `(load >> shift) & mask` runs, or nothing when it has other operations.
// `change` is what makes it impossible.
enum FieldChange
{
    Nothing
    Reuse     // Something else reads the loaded value
    Store     // Something writes between the load and the mask
}

func fieldOf(type: IrType, shift, mask: u64, change: FieldChange = .Nothing)->String
{
    var b: IrBuilder
    discard b.begin("field", .I64, [.I64, .I64, .I64, .I64])
    let loaded = b.load(type, 0, 16)
    let moved  = shift ? b.binary(.ShrU, type, loaded, b.constant(type, shift)) : loaded
    if change == .Store
    {
        b.store(.I64, 1, 2)
    }

    var result = mask ? b.binary(.And, type, moved, b.constant(type, mask)) : moved
    if change == .Reuse
    {
        result = b.binary(.Mul, type, result, loaded)
    }

    b.ret(.I64, type == .I64 ? result : b.emit(.ExtendU, .I64, .I64, result))
    var body: X64.Body
    body.build(ref b.module, 0)
    var text: String
    for ref inst in body.insts where inst.dst != NoValue and body.values[inst.dst].uses
    {
        if inst.op == .Load
        {
            text = Format.toString("% %", inst.type, body.addresses[inst.c].disp)
        }
        else if inst.op == .ShrU or inst.op == .And
        {
            return "more"
        }
    }

    return text
}

// Only the bytes that are needed come from the memory.
#test
{
    Swag.require(fieldOf(.I32, 0, 0xFF) == "IrType.I8 16")
    Swag.require(fieldOf(.I32, 8, 0xFF) == "IrType.I8 17")
    Swag.require(fieldOf(.I32, 24, 0) == "IrType.I8 19")
    Swag.require(fieldOf(.I32, 8, 0xFFFF) == "IrType.I16 17")
    Swag.require(fieldOf(.I64, 40, 0xFF) == "IrType.I8 21")
    Swag.require(fieldOf(.I64, 48, 0) == "IrType.I16 22")
    Swag.require(fieldOf(.I32, 4, 0xFF) == "more")
    Swag.require(fieldOf(.I32, 24, 0xFFFF) == "more")
    Swag.require(fieldOf(.I32, 8, 0x7F) == "more")
    Swag.require(fieldOf(.I32, 8, 0xFF, .Store) == "more")
    Swag.require(fieldOf(.I32, 8, 0xFF, .Reuse) == "more")
}

// A conversion can reuse the register of a clean unsigned input. Truncation alone
// can leave the discarded bits in it and needs an explicit zero extension.
#test
{
    var b: IrBuilder
    for from in [IrType.I8, .I16, .I32]
    {
        for into in [IrType.F32, .F64]
        {
            for clean in [false, true]
            {
                let bits: IrType = into == .F64 ? .I64 : .I32
                discard b.begin("unsigned", bits, [.I64])
                var value = b.emit(.Truncate, from, from, 0)
                if clean
                {
                    value = b.binary(.And, from, value, b.constant(from, 0xAAAA_AAAA & maskOf(from)))
                }

                let number = b.emit(.IntToFloatU, into, into, value)
                b.ret(bits, b.emit(.BitCast, bits, bits, number))
            }
        }
    }

    Swag.require(verifyModule(ref b.module).isValid())
    for v in VariantCount
    {
        let variant = compileVariant(ref b.module, v)
        for i in b.module.functions.count
        {
            let index = cast(u32, i)
            for x in [0_u64, 0xFFFF_FFFF_0000_0000, 0x8000_0080_8000_8080, Swag.U64.Max]
            {
                var interpreter = IrInterpreter{module: ref b.module}
                let wanted      = interpreter.run(index, [x])
                let mask        = maskOf(b.module.functions[i].returnType)
                Swag.require((variant.call(index, x, 0, 0, 0) & mask) == (wanted & mask))
            }
        }
    }
}

// Returns whether four bytes read at `offsets`, each one shifted by eight more than the one before, become one
// load, with a store after the first byte when `isWritten`.
func isJoined(offsets: [4] u64, isWritten: bool, isSwap: bool)->bool
{
    var b: IrBuilder
    discard b.begin("bytes", .I64, [.I64, .I64, .I64, .I64])
    var sum = NoValue
    for i in 4_u64
    {
        let wide   = b.emit(.ExtendU, .I32, .I32, b.load(.I8, 0, offsets[i]))
        let placed = i ? b.binary(.Shl, .I32, wide, b.constant(.I32, i * 8)) : wide
        if isWritten and i == 0
        {
            b.store(.I64, 1, 2)
        }

        sum = i ? b.binary(.Or, .I32, sum, placed) : placed
    }

    b.ret(.I64, b.emit(.ExtendU, .I64, .I64, sum))
    var body:  X64.Body
    var loads: u32
    body.build(ref b.module, 0)
    for ref inst in body.insts where inst.op == .Load
    {
        loads += 1
    }

    return loads == 1 and countForm(ref b.module, .SwapBytes) == (isSwap ? 1_u32 : 0)
}

#test
{
    Swag.require(isJoined([4, 5, 6, 7], false, false))
    Swag.require(isJoined([7, 6, 5, 4], false, true))

    // Something writes between the bytes, one is missing, twice there, or at the wrong place.
    Swag.require(not isJoined([4, 5, 6, 7], true, false))
    Swag.require(not isJoined([4, 5, 6, 8], false, false))
    Swag.require(not isJoined([4, 5, 5, 6], false, false))
    Swag.require(not isJoined([5, 4, 6, 7], false, false))
    Swag.require(not isJoined([7, 6, 4, 5], false, true))
}

// A sum of products takes one multiplication for the two halves, and no comparison.
#test
{
    var b: IrBuilder
    discard b.begin("wide", .I64, [.I64, .I64, .I64])
    let high  = b.binary(.MulHigh, .I64, 0, 1)
    let low   = b.binary(.Mul, .I64, 0, 1)
    let total = b.binary(.Add, .I64, low, 2)
    let carry = b.emit(.ExtendU, .I64, .I64, b.compare(.LtU, .I64, total, 2))
    b.ret(.I64, b.binary(.Xor, .I64, total, b.binary(.Add, .I64, high, carry)))
    optimizeModule(ref b.module, .Full)
    let compiled = compileVariant(ref b.module, 0)
    for a in [0_u64, 1, 0xFFFF_FFFF, 1 << 63, Swag.U64.Max]
    {
        for c in [0_u64, 1, 1 << 63, Swag.U64.Max]
        {
            var top: u64
            let expected = Swag.mulWide(a, a, c, 0, ref top)
            Swag.require(compiled.call(0, a, a, c, 0) == (expected ^ top))
        }
    }
}

// Two sums can scale a shared product, unless another use needs the whole product.
#test
{
    for factor in [6_u64, 12, 16, 24, 20, 72]
    {
        for isRead in [false, true]
        {
            var module: IrModule
            var b       = IrWriter.start(ref module, "shared", .I64, [.I64, .I64, .I64, .I64])
            let product = b.op(.Mul, .I64, 2, b.integer(.I64, factor))
            let left    = b.op(.Add, .I64, 0, product)
            let right   = b.op(.Add, .I64, product, 1)
            let both    = b.op(.Xor, .I64, left, right)
            b.ret(isRead ? b.op(.Xor, .I64, both, product) : both)

            var body: X64.Body
            body.build(ref module, 0)
            var scaled: u32
            for ref inst in body.insts where inst.form == .Scaled
            {
                scaled += 1
            }

            Swag.require(scaled == (isRead ? 0_u32 : 2))
            Swag.require(checkModule(ref module))
        }
    }
}

// Counting a zero or nonzero integer needs only the carry from a comparison with one.
#test
{
    for type in [IrType.I8, .I16, .I32, .I64]
    {
        for op in [IrOp.Eq, IrOp.Ne]
        {
            for direct in [false, true]
            {
                var module: IrModule
                var b     = IrWriter.start(ref module, "count", .I64, [.I64, .I64, .I64, .I64])
                let value = type == .I64 ? 0_u32 : b.op(.Truncate, type, 0)
                let truth = b.op(op, type, value, b.integer(type, 0))
                if direct
                {
                    b.ret(b.op(.Add, .I64, 1, b.op(.ExtendU, .I64, truth)))
                }
                else
                {
                    let next = b.op(.Add, .I64, 1, b.integer(.I64, 1))
                    b.ret(b.op(.Select, .I64, next, 1, truth))
                }

                var body: X64.Body
                body.build(ref module, 0)
                var found: bool
                for ref inst in body.insts where inst.form == .Count
                {
                    let compare = body.insts[inst.c]
                    found = compare.imm == 1 and compare.op == (op == .Eq ? .LtU : .LeU)
                }

                Swag.require(found)
                Swag.require(checkModule(ref module))
            }
        }
    }
}
