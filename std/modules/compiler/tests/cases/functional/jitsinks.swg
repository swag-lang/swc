#global private
#global #[Swag.Safety(.Overflow, false)]

using Core

const Records = 16_u64     // Of 32 bytes each, from `Start` in the data
const Start   = 64_u64

// Writes functions that read a record and compute from it, then go to one of several branches that use a part of this.
struct ChoiceWriter
{
    b:       IrBuilder
    dice:    IrDice
    records: u32     // Address of the constants
    slot:    u32     // Address of the variables
    total:   u32
    known:   Array!{u32}     // Values that the code can use
}

impl ChoiceWriter
{
    mtd pick()->u32 => .known[.dice.below(cast(u32, .known.count))]

    mtd addTotal(value: u32)
    {
        .b.copy(.total, .b.binary(.Add, .I64, .b.binary(.Mul, .I64, .total, .b.constant(.I64, 31)), value))
    }

    // Computes a value from a record, a variable or other values.
    mtd compute(record: u32)->u32
    {
        const Ops: [7] IrOp = [.Add, .Sub, .Mul, .Xor, .And, .MulHigh, .LtU]
        switch .dice.below(4)
        {
        case 0:
            return .b.load(.I64, record, .dice.below(4) * 8)

        case 1:
            return .b.unary(.ExtendU, .I64, .b.load(.I32, .slot, .dice.below(8) * 4))

        case 2:
            return .b.binary(.Add, .I64, .pick(), .b.constant(.I64, .dice.below(50)))

        default:
            let op    = Ops[.dice.below(7)]
            let value = op == .LtU ? .b.compare(.LtU, .I64, .pick(), .pick()) : .b.binary(op, .I64, .pick(), .pick())
            return op == .LtU ? .b.unary(.ExtendU, .I64, value) : value
        }
    }

    mtd writeWork(depth: u32, record: u32)
    {
        let count = .known.count
        for _ in 1 + .dice.below(6)
        {
            .known.add(.compute(record))
        }

        if .dice.below(3) == 0
        {
            .b.store(.I32, .slot, .b.unary(.Truncate, .I32, .pick()), .dice.below(8) * 4)
        }

        if depth < 3 and .dice.below(4) != 0
        {
            // One of a few branches.
            let end    = .b.newBlock()
            let choice = .b.binary(.And, .I64, .dice.below(2) ? .pick() : .total, .b.constant(.I64, 7))
            for i in 1 + .dice.below(5)
            {
                let yes = .b.newBlock()
                let no  = .b.newBlock()
                .b.branch(.b.compare(.Eq, .I64, choice, .b.constant(.I64, cast(u64, i))), yes, no)
                .b.enter(yes)
                .writeWork(depth + 1, record)
                switch .dice.below(8)
                {
                case 0:  .b.ret(.I64, .pick())
                default: .b.jump(end)
                }

                .b.enter(no)
            }

            if .dice.below(2)
            {
                .writeWork(depth + 1, record)
            }

            .b.jump(end)
            .b.enter(end)
        }

        if depth < 3 and .dice.below(6) == 0
        {
            .writeLoop(depth + 1)
        }

        for _ in 1 + .dice.below(3)
        {
            .addTotal(.pick())
        }

        // The end of a branch does not have what it computed.
        .known.resize(count)
    }

    mtd writeLoop(depth: u32)
    {
        let turn = .b.value(.I64)
        let loop = .b.newBlock()
        let done = .b.newBlock()
        .b.copy(turn, .b.constant(.I64, 0))
        .b.jump(loop)
        .b.enter(loop)
        let place  = .b.binary(.Shl, .I64, .b.binary(.And, .I64, .total, .b.constant(.I64, Records - 1)), .b.constant(.I64, 5))
        let record = .b.binary(.Add, .I64, .records, place)
        let count  = .known.count
        .known.add(turn)
        .writeWork(depth, record)
        .known.resize(count)
        .b.copy(turn, .b.binary(.Add, .I64, turn, .b.constant(.I64, 1)))
        .b.branch(.b.compare(.LtU, .I64, turn, .b.constant(.I64, 2 + .dice.below(6))), loop, done)
        .b.enter(done)
    }

    mtd write(seed: u64)
    {
        .dice = IrDice{seed}
        .b.module.data.resize(Start + Records * 32 + 1)
        .b.module.variables.add(IrVariable{Start, Records * 32 + 1, 8, true})
        for i in Records * 32
        {
            .b.module.data[Start + i] = cast(u8, .dice.below(i & 7 == 0 ? 256 : 3))
        }

        discard .b.begin("choices", .I64, [.I64, .I64, .I64, .I64])
        .records = .b.emit(.GlobalAddress, .I64, .I64, NoValue, NoValue, Start)
        .b.module.functions[0].code.backPtr().detail = 1
        .slot    = .b.emit(.SlotAddress, .I64, .I64, .b.slot(32), NoValue, 0)
        for i in 4_u64
        {
            .b.store(.I64, .slot, cast(u32, i), i * 8)
            .known.add(cast(u32, i))
        }

        .total = .b.value(.I64)
        .b.copy(.total, 0)
        .writeLoop(0)
        .writeWork(1, .records)
        for i in 4_u64
        {
            .addTotal(.b.load(.I64, .slot, i * 8))
        }

        .b.ret(.I64, .total)
    }
}

// Runs the code as it is written, and once optimized.
#test
{
    for seed in seedCount(600)
    {
        var writer: ChoiceWriter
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
        let plain = compileVariant(source, 0)
        for v in VariantCount
        {
            let variant = compileVariant(ref module, v)
            for i in 6_u64
            {
                let wanted = plain.call(0, i, i * 7 + 1, seed, 3 - i)
                let result = variant.call(0, i, i * 7 + 1, seed, 3 - i)
                if result != wanted
                {
                    Console.println("seed ", seed, " variant ", v)
                    Swag.require(false)
                }
            }
        }
    }
}

// Writes a loop that reads three integers of a record at each turn, then uses each of them in one branch, or two of them
// in all when `isShared` is set.
func buildChoices(b: *IrBuilder, isShared: bool)
{
    discard b.begin("choices", .I64, [.I64, .I64, .I64, .I64])
    let total = b.value(.I64)
    let place = b.value(.I64)
    b.copy(total, b.constant(.I64, 0))
    b.copy(place, 0)
    let loop = b.newBlock()
    let next = b.newBlock()
    let done = b.newBlock()
    b.jump(loop)
    b.enter(loop)
    let kind   = b.load(.I64, place, 0)
    let first  = b.load(.I64, place, 8)
    let second = b.load(.I64, place, 16)
    for i in 3_u64
    {
        let yes = b.newBlock()
        let no  = b.newBlock()
        b.branch(b.compare(.Eq, .I64, kind, b.constant(.I64, i)), yes, no)
        b.enter(yes)
        let value = isShared ? b.binary(.Mul, .I64, first, second) : i == 0 ? first : i == 1 ? second : total
        b.store(.I64, 1, b.binary(.Add, .I64, value, b.constant(.I64, i)), i * 8)
        b.copy(total, b.binary(.Xor, .I64, total, value))
        b.jump(next)
        b.enter(no)
    }

    b.store(.I64, 1, isShared ? b.binary(.Add, .I64, first, second) : total, 24)
    b.jump(done)
    b.enter(next)
    b.copy(place, b.binary(.Add, .I64, place, b.constant(.I64, 24)))
    b.branch(b.compare(.LtU, .I64, place, 2), loop, done)
    b.enter(done)
    b.ret(.I64, total)
}

// Each branch reads what it needs, and what they all need is read once.
#test
{
    for isShared in [false, true]
    {
        var b: IrBuilder
        buildChoices(ref b, isShared)
        var module = b.module
        optimizeModule(ref module, .Full)
        let function = ref module.functions[0]
        var most     = 0_u32
        for ref block in function.blocks
        {
            var loads = 0_u32
            for at in block.first until block.first + block.count
            {
                loads += function.code[at].op == .Load ? 1 : 0
            }

            most = Math.max(most, loads)
        }

        Swag.require(most == (isShared ? 3 : 1))
    }
}
