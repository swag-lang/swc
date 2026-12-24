#global private

using Core

// Writes straight code made of shifts and masks, most of them the halves of a rotation or a mask
// without some bits, between writes of what they read.
struct BitWriter
{
    b:      IrBuilder
    dice:   IrDice
    values: [3] IrValue     // Variables, written again and again
    type:   IrType
}

impl BitWriter
{
    mtd next(count: u32)->u32 => .dice.below(count)

    mtd variable()->IrValue => .values[.next(3)]

    mtd shift(op: IrOp, source: IrValue, count: u64)->IrValue => .b.binary(op, .type, source, .b.constant(.type, count))

    mtd statement()
    {
        const Sums: [4] IrOp = [.Or, .Xor, .Add, .And]
        let source = .variable()
        let target = .variable()
        let width  = widthOf(.type) * 8
        let wider  = .type == .I64 ? source : .b.emit(.ExtendU, .I64, .I64, source)
        switch .next(5)
        {
        case 0, 1:

            // One time in three, something makes it different from a rotation.
            let count   = 1 + .next(cast(u32, width) - 1)
            let isNear  = .next(3) == 0
            let isRight = .next(2) != 0
            let one     = .shift(isRight ? .ShrU : .Shl, source, count)
            if isNear and .next(2)
            {
                .b.copy(.variable(), .variable())
            }

            let left  = isNear and .next(2) ? .next(cast(u32, width)) : width - count
            let other = .shift(isRight ? .Shl : isNear and .next(3) == 0 ? .ShrS : .ShrU, isNear ? .variable() : source, left)
            let sum   = .b.binary(Sums[.next(4)], .type, .next(2) ? one : other, .next(2) ? other : one)
            .b.copy(target, isNear and .next(2) ? .b.binary(.Add, .type, sum, one) : sum)

        case 2:
            let mask = .b.unary(.Not, .type, source)
            if .next(3) == 0
            {
                .b.copy(.variable(), .variable())
            }

            let kept = .b.binary(.And, .type, .next(2) ? mask : .variable(), .next(2) ? mask : .variable())
            let test = .b.compare(.next(2) ? .Eq : .Ne, .type, kept, .b.constant(.type, 0))
            .b.raw(.Select, .type, target, kept, .variable(), cast(u64, test))

        case 3:

            // The count comes from a variable, and is cut to the bits that count.
            let limit = .b.constant(.I64, width - 1)
            let other = .b.constant(.I64, width * .next(3))
            let first = .b.binary(.And, .I64, wider, limit)
            let last  = .b.binary(.And, .I64, .b.binary(.Sub, .I64, other, wider), limit)
            let one   = .b.binary(.Shl, .type, target, .type == .I64 ? first : .b.emit(.Truncate, .type, .type, first))
            let two   = .b.binary(.ShrU, .type, target, .type == .I64 ? last : .b.emit(.Truncate, .type, .type, last))
            .b.copy(target, .b.binary(Sums[.next(4)], .type, one, two))

        default:
            .b.copy(target, .b.binary(.Mul, .type, .b.binary(.Add, .type, target, source), .b.constant(.type, 0x9E37_79B1)))
        }
    }

    mtd write(seed: u64)
    {
        .dice = IrDice{seed}
        .type = .next(2) ? .I32 : .I64
        discard .b.begin("bits", .I64, [.I64, .I64, .I64, .I64])
        for i in 3_u32
        {
            .values[i] = .b.value(.type)
            .b.copy(.values[i], .type == .I64 ? i : .b.emit(.Truncate, .type, .type, i))
        }

        for 14
        {
            .statement()
        }

        var result = .b.constant(.I64, 0)
        for value in .values
        {
            let wide = .type == .I64 ? value : .b.emit(.ExtendU, .I64, .I64, value)
            result = .b.binary(.Add, .I64, .b.binary(.Mul, .I64, result, .b.constant(.I64, 31)), wide)
        }

        .b.ret(.I64, result)
    }
}

// Runs the operations as they are written, and once optimized.
#test
{
    for seed in 0_u64 until 1500
    {
        var writer: BitWriter
        writer.write(seed)
        let source = ref writer.b.module
        let check  = verifyModule(source)
        if not check.isValid()
        {
            Console.println(check.message)
            Swag.require(false)
        }

        var module = deref source
        optimizeModule(ref module, .Full)
        if not checkModule(source) or not checkModule(ref module, source)
        {
            Console.println("seed ", seed)
            Swag.require(false)
        }
    }
}

// Two shifts are a rotation only when they take the two halves of the same value.
#test
{
    enum TurnShape { Turn, OtherCount, OtherValue, Changed, Signed, Shared, Mask }
    for shape in TurnShape
    {
        var b: IrBuilder
        discard b.begin("turn", .I32, [.I32, .I32])
        let x     = b.value(.I32)
        b.copy(x, 0)
        b.copy(x, b.binary(.Mul, .I32, x, 1))
        let left  = b.binary(.Shl, .I32, x, b.constant(.I32, 7))
        if shape == .Changed
        {
            b.copy(x, 1)
        }

        let right = b.binary(shape == .Signed ? .ShrS : .ShrU, .I32, shape == .OtherValue ? 1 : x,
                             b.constant(.I32, shape == .OtherCount ? 24 : 25))
        let sum   = b.binary(shape == .Mask ? .And : .Or, .I32, left, right)
        b.ret(.I32, shape == .Shared ? b.binary(.Mul, .I32, sum, left) : sum)

        var body: X64.Body
        body.build(ref b.module, 0)
        var turns = 0
        for ref inst in body.insts where inst.form == .Rotate
        {
            turns += 1
        }

        Swag.require(turns == (shape == .Turn ? 1 : 0))
    }
}
