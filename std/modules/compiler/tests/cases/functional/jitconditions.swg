#global #[Swag.StrictSafety]
#global private

using Core

// Writes straight code where a few comparisons are read by selections, branches and sums, between
// writes of what they compare, in registers and in memory.
struct ConditionWriter
{
    b:      IrBuilder
    dice:   IrDice
    values: [4] IrValue     // Variables, written again and again
    truths: Array!{IrValue}
    type:   IrType
    memory: IrValue
}

impl ConditionWriter
{
    mtd variable()->IrValue => .values[.dice.below(4)]

    mtd operand()->IrValue
    {
        switch .dice.below(4)
        {
        case 0:  return .b.constant(.type, cast(u64, .dice.below(3)))
        case 1:  return .b.load(.type, .memory, cast(u64, .dice.below(3)) * 8)
        default: return .variable()
        }
    }

    mtd compare()
    {
        const Ops:    [6] IrOp = [.Eq, .Ne, .LtS, .LeS, .LtU, .LeU]
        const Floats: [4] IrOp = [.EqF, .NeF, .LtF, .LeF]
        if .dice.below(4) == 0
        {
            // Tests bits, or one bit against itself.
            let bits  = .dice.below(2) ? .b.constant(.type, 1_u64 << .dice.below(9)) : .operand()
            let part  = .b.binary(.And, .type, .operand(), bits)
            let other = .dice.below(3) ? .b.constant(.type, 0) : bits
            .truths.add(.b.compare(.dice.below(2) ? .Eq : .Ne, .type, part, other))
            return
        }

        // A truth value can have another content from there on.
        if .truths.count and .dice.below(5) == 0
        {
            .b.raw(Ops[.dice.below(6)], .type, .truths[.dice.below(cast(u32, .truths.count))], .operand(), .operand(), 0)
            return
        }

        if .dice.below(6)
        {
            .truths.add(.b.compare(Ops[.dice.below(6)], .type, .operand(), .operand()))
            return
        }

        let a = .b.emit(.IntToFloatS, .F64, .F64, .variable())
        let c = .b.emit(.IntToFloatS, .F64, .F64, .variable())
        let x = .dice.below(2) ? .b.binary(.DivF, .F64, a, c) : a
        .truths.add(.b.compare(Floats[.dice.below(4)], .F64, x, c))
    }

    mtd statement()
    {
        let truth = .truths[.dice.below(cast(u32, .truths.count))]
        switch .dice.below(12)
        {
        case 0:
            .compare()

        case 1:
            .b.copy(.variable(), .b.binary(.Add, .type, .variable(), .variable()))

        case 2:
            .b.store(.type, .memory, .variable(), cast(u64, .dice.below(3)) * 8)

        case 3:
            if .dice.below(2)
            {
                .b.copy(.variable(), .variable())
                return
            }

            // The machine cuts the count by itself, for the widths it has.
            const Shifts: [3] IrOp = [.Shl, .ShrS, .ShrU]
            let limit = .b.constant(.type, .type == .I64 ? 63 : .type == .I32 ? 31 : 7)
            .b.copy(.variable(), .b.binary(Shifts[.dice.below(3)], .type, .operand(), .b.binary(.And, .type, .variable(), limit)))

        case 6:

            // The bit tested is often the last one that the shift throws away.
            let source = .variable()
            let amount = 1 + .dice.below(4)
            let bit    = .b.constant(.type, 1_u64 << (amount - .dice.below(5) / 4))
            let half   = .b.constant(.type, .dice.below(4) ? cast(u64, amount) : 2)
            let isOdd  = .b.compare(.dice.below(2) ? .Eq : .Ne, .type, .b.binary(.And, .type, source, .b.binary(.ShrU, .type, bit, .b.constant(.type, 1))), .b.constant(.type, 0))
            if .dice.below(4) == 0
            {
                .b.copy(source, .variable())
            }

            let shifted = .b.binary(.dice.below(2) ? .ShrU : .ShrS, .type, source, half)
            .b.raw(.Select, .type, .dice.below(2) ? source : .variable(), shifted, .variable(), cast(u64, isOdd))

        case 4:
            if .dice.below(3) == 0
            {
                .b.copy(.truths[.dice.below(cast(u32, .truths.count))], truth)
            }

            if .type != .I8 and .dice.below(2)
            {
                .b.copy(.variable(), .b.emit(.ExtendU, .type, .type, truth))
            }

        case 5:
            let yes  = .b.newBlock()
            let no   = .b.newBlock()
            let join = .b.newBlock()
            .b.branch(truth, yes, no)
            .b.enter(yes)
            .b.store(.type, .memory, .variable(), 8)
            .b.jump(join)
            .b.enter(no)
            .b.copy(.variable(), .variable())
            .b.jump(join)
            .b.enter(join)

        default:
            let target = .variable()
            .b.raw(.Select, .type, target, .variable(), .dice.below(3) ? target : .operand(), cast(u64, truth))
        }
    }

    mtd write(seed: u64)
    {
        const Types: [4] IrType = [.I8, .I16, .I32, .I64]
        .dice = IrDice{seed}
        .type = Types[.dice.below(4)]
        discard .b.begin("conditions", .I64, [.I64, .I64, .I64, .I64])
        .memory = .b.emit(.SlotAddress, .I64, .I64, .b.slot(24), NoValue)
        for i in 4_u32
        {
            .values[i] = .b.value(.type)
            .b.copy(.values[i], .type == .I64 ? i : .b.emit(.Truncate, .type, .type, i))
            if i < 3
            {
                .b.store(.type, .memory, .values[i], i * 8)
            }
        }

        .compare()
        for _ in 30
        {
            .statement()
        }

        var result = .b.constant(.I64, 0)
        for i in 6_u32
        {
            var value = i < 4 ? .values[i] : .b.load(.type, .memory, (i - 4) * 8)
            if .type != .I64
            {
                value = .b.emit(.ExtendU, .I64, .I64, value)
            }

            result = .b.binary(.Add, .I64, .b.binary(.Mul, .I64, result, .b.constant(.I64, 31)), value)
        }

        .b.ret(.I64, result)
    }
}

// Runs the conditions as they are written, and once optimized.
#test
{
    for seed in 0_u64 until 1500
    {
        var writer: ConditionWriter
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

// The numbers around a limit, which a comparison can move by one, in a selection and in a truth value.
#test
{
    for type in [IrType.I8, .I16, .I32, .I64]
    {
        let last = Swag.U64.Max >> (64 - 8 * cast(u32, sizeOf(type)))
        for limit in [0_u64, 1, 25, 0x7E, 0x7F, 0x80, 0x7FFF, 0x7FFF_FFFF, 0x8000_0000, last >> 1, (last >> 1) + 1, last - 1, last]
        {
            if limit > last
            {
                continue
            }

            var module: IrModule
            var b     = IrWriter.start(ref module, "main", .I64, [.I64, .I64, .I64, .I64])
            let bound = b.op(.Const, type, imm: limit)
            var sum   = 1_u32
            for i in 4
            {
                let input = b.op(.Add, .I64, b.op(.And, .I64, 0, b.integer(.I64, 1)), b.integer(.I64, cast(s64, i) - 2))
                let value = b.op(.Add, type, type == .I64 ? input : b.op(.Truncate, type, input), bound)
                for op in [IrOp.LtU, .LeU, .LtS, .LeS]
                {
                    for isTurned in [false, true]
                    {
                        let truth  = b.op(op, type, isTurned ? bound : value, isTurned ? value : bound)
                        let picked = b.op(.Select, .I64, 1, 2, b.op(op, type, isTurned ? bound : value, isTurned ? value : bound))
                        sum = b.op(.Mul, .I64, b.op(.Add, .I64, b.op(.Xor, .I64, sum, picked), b.op(.ExtendU, .I64, truth)), b.integer(.I64, 5))
                    }
                }
            }

            b.ret(sum)
            Swag.require(verifyModule(ref module).isValid())
            Swag.require(checkModule(ref module), Format.toString("% bytes, limit %", sizeOf(type), limit).toString())
        }
    }
}
