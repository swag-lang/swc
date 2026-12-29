#global private
#global #[Swag.Safety(.Overflow, false)]

using Core

// Writes functions that change memory again and again, through addresses that are often the same, and
// that several instructions compute into one value.
struct UpdateWriter
{
    b:      IrBuilder
    dice:   IrDice
    type:   IrType
    slot:   u32
    index:  u32
    values: [3] u32
    places: [2] u32
}

impl UpdateWriter
{
    mtd next(limit: u32)->u32 => cast(u32, .dice.below(limit))

    // Returns one of the addresses of the slot, some of which are equal without being one value.
    mtd address()->u32
    {
        let scaled = .b.binary(.Shl, .I64, .index, .b.constant(.I64, X64.sizeLog2(.type)))
        switch .next(6)
        {
        case 4, 5: return .places[.next(2)]
        case 0:    return .slot
        case 1:    return .b.binary(.Add, .I64, .slot, scaled)
        case 2:    return .b.binary(.Add, .I64, .slot, .b.constant(.I64, 8))
        default:   return .b.binary(.Add, .I64, .b.binary(.Add, .I64, .slot, scaled), .b.constant(.I64, 8))
        }
    }

    // Computes one of the kept addresses again.
    mtd movePlace(at: u32)
    {
        let scaled = .b.binary(.Shl, .I64, .index, .b.constant(.I64, X64.sizeLog2(.type)))
        let start  = .next(2) ? .slot : .b.binary(.Add, .I64, .slot, .b.constant(.I64, 8))
        let isNear = .next(4) == 0
        .b.raw(.Add, .I64, .places[at], start, isNear ? .b.constant(.I64, 8) : .next(2) ? scaled : .index, 0)
    }

    mtd operand()->u32
    {
        const Numbers: [6] u64 = [1, 0xFF, 0x80, 0x7FFF_FFFF, 0xFFFF_FFFF, 0x1234_5678_9ABC]
        return .next(3) ? .values[.next(3)] : .b.constant(.type, clip(.type, Numbers[.next(6)]))
    }

    mtd statement()
    {
        if .next(3) == 0
        {
            .movePlace(.next(2))
        }

        if .next(6) == 0
        {
            // The place comes from one side or the other.
            let yes  = .b.newBlock()
            let join = .b.newBlock()
            .b.branch(.b.compare(.Eq, .type, .values[0], .operand()), yes, join)
            .b.enter(yes)
            .movePlace(.next(2))
            .b.store(.type, .places[.next(2)], .operand(), 0)
            .b.jump(join)
            .b.enter(join)
        }

        const Ops: [7] IrOp = [.Add, .Sub, .And, .Or, .Xor, .Mul, .Shl]
        let from  = .address()
        let place = .next(5) ? from : .address()
        let value = .b.load(.type, from, 0)
        let op    = Ops[.next(7)]
        var other = op == .Shl ? .b.constant(.type, 1) : .operand()
        if op != .Shl and not .next(8)
        {
            other = value
        }

        // The write that comes between can be to the same place.
        if not .next(6)
        {
            .b.store(.type, .address(), .operand(), 0)
        }

        let result = .next(3) or op == .Shl ? .b.binary(op, .type, value, other) : .b.binary(op, .type, other, value)
        switch .next(8)
        {
        case 0:  .b.copy(.values[.next(3)], .operand())
        case 1:  .b.copy(.values[.next(3)], result)
        case 2:  .b.copy(.values[.next(3)], value)
        case 3:  .b.copy(.index, .b.binary(.Xor, .I64, .index, .b.constant(.I64, 1)))
        case 4:  .b.store(.type, .address(), .operand(), 0)
        case 5:  .b.copy(.values[.next(3)], .b.load(.type, .address(), 0))
        default: break
        }

        .b.store(.type, place, result, 0)
        if not .next(4)
        {
            // Only the operation tells this condition, not the flags it leaves.
            let truth = .b.compare(.next(2) ? .Eq : .LtS, .type, .values[0], .values[1])
            .b.store(.type, from, .b.binary(.Add, .type, .b.load(.type, from, 0), .values[2]), 0)
            .b.raw(.Select, .type, .values[2], .values[0], .values[2], cast(u64, truth))
        }
    }

    mtd write(seed: u64)
    {
        const Types: [4] IrType = [.I8, .I16, .I32, .I64]
        .dice = IrDice{seed}
        .type = Types[.next(4)]
        discard .b.begin("updates", .I64, [.I64, .I64, .I64, .I64])
        .slot  = .b.emit(.SlotAddress, .I64, .I64, .b.slot(24), NoValue)
        .index = .b.value(.I64)
        .b.copy(.index, .b.binary(.And, .I64, 3, .b.constant(.I64, 1)))
        for i in 3_u32
        {
            .values[i] = .b.value(.type)
            .b.copy(.values[i], .type == .I64 ? i : .b.emit(.Truncate, .type, .type, i))
            .b.store(.I64, .slot, i, i * 8)
        }

        for i in 2_u32
        {
            .places[i] = .b.value(.I64)
            .movePlace(i)
        }

        for _ in 1 + .next(12)
        {
            .statement()
        }

        var result = .b.constant(.I64, 0)
        for i in 6_u32
        {
            var value = i < 3 ? .values[i] : .b.load(.I64, .slot, (i - 3) * 8)
            if i < 3 and .type != .I64
            {
                value = .b.emit(.ExtendU, .I64, .I64, value)
            }

            result = .b.binary(.Add, .I64, .b.binary(.Mul, .I64, result, .b.constant(.I64, 31)), value)
        }

        .b.ret(.I64, result)
    }
}

// Runs the updates as they are written, and once optimized.
#test
{
    for seed in 0_u64 until 1500
    {
        var writer: UpdateWriter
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

// Four stores can use the same base and index directly while both still hold their old values.
#test
{
    for isEarly in [false, true]
    {
        var module: IrModule
        var b      = IrWriter.start(ref module, "fields", .I64, [.I64, .I64, .I64, .I64])
        let offset = b.value(.I64)
        b.copy(offset, b.integer(.I64, 0))
        let loop = b.addBlock()
        let done = b.addBlock()
        b.jump(loop)
        b.begin(loop)
        let at = b.op(.Add, .I64, 0, offset)
        for k in 4_u64
        {
            if k == 2 and isEarly
            {
                b.copy(offset, b.op(.Add, .I64, offset, 1))
            }

            b.store(.I64, at, b.integer(.I64, k + 1), k * 8)
        }

        if not isEarly
        {
            b.copy(offset, b.op(.Add, .I64, offset, 1))
        }

        b.branch(b.op(.LtU, .I64, offset, 2), loop, done)
        b.begin(done)
        b.ret(offset)
        Swag.require(verifyModule(ref module).isValid())
        var body: X64.Body
        body.build(ref module, 0)
        Swag.require((body.values[at].uses != 0) == isEarly)
        let program = compileVariant(ref module, 0)
        var words: [80] u64
        Swag.require(program.call(0, cast(u64, ref words[0]), 40, 640, 0) == 640)
        for word, i in words
        {
            Swag.require(word == (i % 5 == 4 ? 0_u64 : i % 5 + 1))
        }
    }
}
