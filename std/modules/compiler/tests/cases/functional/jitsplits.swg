#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Writes functions that keep more values than there are registers, with loops that use a few of them.
struct CrowdWriter
{
    dice:     IrDice
    b:        IrBuilder
    integers: Array!{u32}     // Variables of 64 bits
    halves:   Array!{u32}     // Variables of 32 bits
    floats:   Array!{u32}
    fixed:    Array!{u32}     // Constants and addresses, which can be computed again
    truths:   Array!{u32}     // Comparisons with a constant that every path to here has made
    failed:   u32             // Block that ends early
}

impl CrowdWriter
{
    mtd write(seed: u64)
    {
        .dice = IrDice{seed}
        let mix = .b.begin("mix", .I64, [.I64])
        .b.ret(.I64, .b.binary(.Xor, .I64, 0, .b.constant(.I64, 0x5555)))
        .b.module.functions[mix].isKept = true
        discard .b.begin("crowd", .I64, [.I64, .I64, .I64, .I64])
        let count = 10 + .dice.below(12)
        for i in cast(u64, count)
        {
            let mixed = .b.binary(.Mul, .I64, cast(u32, i & 3), .b.constant(.I64, 0x9E37_79B9_7F4A_7C15 + i * 2))
            .addVariable(ref .integers, .I64, mixed)
        }

        for i in 2 + .dice.below(8)
        {
            .addVariable(ref .halves, .I32, .b.emit(.Truncate, .I32, .I32, .integers[i]))
        }

        for i in .dice.chance(50) ? 26_u32 : 2
        {
            let small = .b.binary(.And, .I64, .integers[i % count], .b.constant(.I64, 1023))
            .addVariable(ref .floats, .F64, .b.emit(.IntToFloatS, .F64, .F64, small))
        }

        // The entry of a function has no predecessor.
        .failed = .b.newBlock()
        let start = .b.newBlock()
        .b.jump(start)
        .b.enter(start)
        for i in 6_u64
        {
            .fixed.add(.b.constant(.I64, 0x1234_5678_9ABC_DEF1 * #wrap (i + 1)))
        }

        for _ in 2
        {
            let memory = .b.emit(.SlotAddress, .I64, .I64, .b.slot(16), NoValue)
            .b.store(.I64, memory, .integers[0])
            .b.store(.I64, memory, .integers[1], 8)
            .fixed.add(memory)
        }

        for _ in 3
        {
            .compare(.dice.below(4))
        }

        if .dice.chance(50)
        {
            .spend()
        }

        for _ in 2 + .dice.below(3)
        {
            .loop(.dice.chance(40) ? 1 : 0)
            .steps(.dice.below(3))
        }

        for _ in .dice.below(3)
        {
            .search(.dice.chance(50))
        }

        .finish()
        .b.enter(.failed)
        .finish()
    }

    mtd addVariable(list: *Array!{u32}, type: IrType, value: u32)
    {
        let variable = .b.value(type)
        .b.copy(variable, value)
        list.add(variable)
    }

    // Uses many times values that are of no use after, whose registers the loops can take.
    mtd spend()
    {
        const Count = 8
        var early: [Count] u32
        for i in Count
        {
            early[i] = .b.value(.I64)
            .b.copy(early[i], .b.binary(.Mul, .I64, .one(ref .integers), .b.constant(.I64, i * 2 + 3)))
        }

        for i in 12 * Count
        {
            .b.copy(early[i % Count], .b.binary(i & 1 ? .Add : .Xor, .I64, early[i % Count], early[(i * 5 + 3) % Count]))
        }

        // They need registers that a call keeps.
        .b.copy(.integers[0], .b.call(.Call, .I64, 0, [.integers[0]]))
        for i in Count
        {
            .b.copy(.integers[i], .b.binary(.Add, .I64, .integers[i], early[i]))
        }
    }

    // Returns something that depends on every variable.
    mtd finish()
    {
        var hash = .b.constant(.I64, 7)
        for i in .integers.count
        {
            hash = .b.binary(.Add, .I64, .b.binary(.Mul, .I64, hash, .b.constant(.I64, 31)), .integers[i])
        }

        for i in .halves.count
        {
            hash = .b.binary(.Xor, .I64, .b.binary(.Mul, .I64, hash, .b.constant(.I64, 33)), .b.emit(.ExtendU, .I64, .I64, .halves[i]))
        }

        for i in .floats.count
        {
            hash = .b.binary(.Add, .I64, .b.binary(.Mul, .I64, hash, .b.constant(.I64, 35)), .b.emit(.BitCast, .I64, .I64, .floats[i]))
        }

        .b.ret(.I64, hash)
    }

    mtd one(list: *const Array!{u32})->u32 => list[.dice.below(list.count)]

    // Changes a few variables with a few others.
    mtd steps(count: u32)
    {
        const Ops: [6] IrOp = [.Add, .Sub, .Xor, .Mul, .And, .Or]
        for _ in count
        {
            switch .dice.below(7)
            {
            case 0, 1:
                .b.copy(.one(ref .integers), .b.binary(.dice.pick(Ops), .I64, .one(ref .integers), .one(ref .integers)))

            case 2:
                .b.copy(.one(ref .halves), .b.binary(.dice.pick(Ops), .I32, .one(ref .halves), .one(ref .halves)))
                if .dice.chance(30)
                {
                    .b.copy(.one(ref .integers), .b.emit(.dice.chance(50) ? .ExtendU : .ExtendS, .I64, .I64, .one(ref .halves)))
                }

            case 3:
                .b.copy(.one(ref .integers), .b.binary(.dice.pick(Ops), .I64, .one(ref .integers), .fixed[.dice.below(6)]))

            case 4:
                let memory = .fixed[6 + .dice.below(2)]
                let index  = .b.binary(.And, .I64, .one(ref .integers), .b.constant(.I64, 8))
                .b.copy(.one(ref .integers), .b.load(.I64, .b.binary(.Add, .I64, memory, index)))
                if .dice.chance(30)
                {
                    .b.store(.I64, memory, .one(ref .integers), .dice.below(2) * 8_u64)
                }

            default:
                .b.copy(.one(ref .floats), .b.binary(.dice.chance(50) ? .AddF : .SubF, .F64, .one(ref .floats), .one(ref .floats)))
            }
        }
    }

    // Compares `value`, which never changes, with a constant.
    mtd compare(value: u32)
    {
        const Ops: [6] IrOp = [.Eq, .Ne, .LtS, .LeS, .LtU, .LeU]
        let bits   = .dice.chance(50) ? cast(u64, .dice.below(100)) : .dice.next() >> 1
        let narrow = .dice.chance(50)
        let left   = narrow ? .b.emit(.Truncate, .I32, .I32, value) : value
        let right  = narrow ? .b.constant(.I32, bits & 0x7FFF_FFFF) : .b.constant(.I64, bits)
        .truths.add(.b.compare(.dice.pick(Ops), narrow ? .I32 : .I64, left, right))
    }

    // Uses some truth values, most often to choose.
    mtd test()
    {
        let truth  = .one(ref .truths)
        let target = .one(ref .integers)
        if .dice.chance(8)
        {
            .b.copy(target, .b.binary(.Add, .I64, target, .b.emit(.ExtendU, .I64, .I64, truth)))
        }
        else if .dice.chance(50)
        {
            .b.copy(target, .b.emit(.Select, .I64, .I64, .one(ref .integers), .one(ref .integers), truth))
        }
        else
        {
            let other = .b.newBlock()
            let joint = .b.newBlock()
            .b.branch(truth, other, joint)
            .b.enter(other)
            .steps(1)
            .b.jump(joint)
            .b.enter(joint)
        }
    }

    // Writes a loop that leaves with what it finds. The block that does so only copies a value, and it comes in the
    // loop, or after it when the function can go there without the loop.
    mtd search(isAfter: bool)
    {
        let turn  = .b.value(.I64)
        let shown = .b.value(.I64)
        let found = .b.value(.I64)
        let head  = .b.newBlock()
        let next  = .b.newBlock()
        let early = .b.newBlock()
        let other = .b.newBlock()
        let joint = .b.newBlock()
        .b.copy(turn, .b.constant(.I64, 0))
        let turns = .b.binary(.And, .I64, .one(ref .integers), .b.constant(.I64, 7))
        .b.copy(shown, .b.binary(.Add, .I64, .one(ref .integers), turns))
        if isAfter
        {
            .b.branch(.b.compare(.Eq, .I64, turns, .b.constant(.I64, 0)), early, head)
        }
        else
        {
            .b.jump(head)
        }

        .b.enter(head)
        .steps(2 + .dice.below(4))
        .b.copy(shown, .b.binary(.Xor, .I64, .one(ref .integers), turn))
        .b.branch(.b.compare(.LtU, .I64, shown, .b.constant(.I64, 0x3FFF_FFFF_FFFF_FFFF)), isAfter ? other : early, next)
        if not isAfter
        {
            .b.enter(early)
            .b.copy(found, shown)
            .b.jump(joint)
        }

        .b.enter(next)
        .steps(1)
        .b.copy(turn, .b.binary(.Add, .I64, turn, .b.constant(.I64, 1)))
        .b.branch(.b.compare(.LtU, .I64, turn, turns), head, isAfter ? early : other)
        .b.enter(other)
        .b.copy(found, .b.constant(.I64, 5))
        .b.jump(joint)
        if isAfter
        {
            .b.enter(early)
            .b.copy(found, shown)
            .b.jump(joint)
        }

        .b.enter(joint)
        let target = .one(ref .integers)
        .b.copy(target, .b.binary(.Add, .I64, target, found))
    }

    // Writes a loop with `depth` loops inside, that ends in one or several ways.
    mtd loop(depth: u32)
    {
        let turn = .b.value(.I64)
        let skip = .b.newBlock()
        .b.copy(turn, .b.constant(.I64, 0))
        let turns = .b.binary(.And, .I64, .one(ref .integers), .b.constant(.I64, 7))
        let head  = .b.newBlock()
        let after = .b.newBlock()
        if .dice.chance(40)
        {
            // The loop does not always start.
            .b.branch(.b.compare(.Eq, .I64, turns, .b.constant(.I64, 0)), skip, head)
        }
        else
        {
            .b.jump(head)
        }

        .b.enter(head)
        .steps(1 + .dice.below(4))
        let known = .truths.count
        if .dice.chance(40)
        {
            // This one compares something else at each turn.
            .compare(.b.binary(.Xor, .I64, .one(ref .integers), .dice.below(4)))
        }

        if .dice.chance(50)
        {
            .test()
        }

        if depth
        {
            if .dice.chance(50)
            {
                let mixed = .b.call(.Call, .I64, 0, [.one(ref .integers)])
                .b.copy(.one(ref .integers), mixed)
            }

            .loop(depth - 1)
        }

        for _ in .dice.below(3)
        {
            .test()
        }

        .truths.resize(known)

        if .dice.chance(30)
        {
            // The value has changed or not when the loop ends there.
            let next  = .b.newBlock()
            let isOut = .b.compare(.LtU, .I64, .one(ref .integers), .b.constant(.I64, 0x0FFF_FFFF_FFFF_FFFF))
            .b.branch(isOut, .dice.chance(50) ? after : .failed, next)
            .b.enter(next)
            .steps(1)
        }

        if .dice.chance(30)
        {
            let other = .b.newBlock()
            let joint = .b.newBlock()
            .b.branch(.b.compare(.LtS, .I64, .one(ref .integers), .one(ref .integers)), other, joint)
            .b.enter(other)
            .steps(2)
            .b.jump(joint)
            .b.enter(joint)
        }

        .b.copy(turn, .b.binary(.Add, .I64, turn, .b.constant(.I64, 1)))
        if .dice.chance(20)
        {
            // Such a test takes two jumps, or one and a jump over it.
            let left  = .b.emit(.IntToFloatS, .F64, .F64, turn)
            let right = .b.emit(.IntToFloatS, .F64, .F64, turns)
            let isEnd = .dice.chance(50)
            let test  = .b.compare(isEnd ? .EqF : .NeF, .F64, left, right)
            let most  = .b.newBlock()
            .b.branch(.b.compare(.LtU, .I64, turn, turns), most, after)
            .b.enter(most)
            .b.branch(test, isEnd ? after : head, isEnd ? head : after)
        }
        else
        {
            .b.branch(.b.compare(.LtU, .I64, turn, turns), head, after)
        }

        .b.enter(after)
        .steps(.dice.below(2))
        .b.jump(skip)
        .b.enter(skip)
    }
}

#test
{
    let seeds = seedCount(300)
    var regions, stores, floats, exits, skipped: u64
    for seed in seeds
    {
        var writer: CrowdWriter
        writer.write(seed)
        let source = ref writer.b.module
        Swag.require(verifyModule(source).isValid(), verifyModule(source).message)
        var module = deref source
        optimizeModule(ref module, .Full)
        Swag.require(checkModule(source) and checkModule(ref module, source), Format.toString("seed %", seed).toString())

        // Some loops must have places of their own.
        var body:      X64.Body
        var allocator: X64.Allocator
        let abi = X64.abiOf(.SystemV)
        body.build(ref module, cast(u32, module.functions.count - 1))
        allocator.run(ref module, cast(u32, module.functions.count - 1), ref body, ref abi, ref abi)
        regions += allocator.regions.count
        exits   += allocator.leavings.count
        for ref transfer in allocator.transfers
        {
            stores += transfer.isLoad ? 0 : 1
        }

        for ref local in allocator.locals
        {
            floats += X64.isXmm(local.reg) ? 1 : 0
        }

        // The blocks that only jump are left out there too.
        var emitter = X64.Emitter{module: ref module, abi: X64.abiOf(.SystemV)}
        emitter.prepare(cast(u32, module.functions.count - 1))
        skipped += emitter.hasRegions() ? emitter.skippedCount() : 0
    }

    Swag.require(regions > seeds / 8 and stores > seeds / 15 and floats > 0 and exits > seeds / 30, Format.toString("% % % %", regions, stores, floats, exits).toString())
    Swag.require(skipped > seeds / 10, Format.toString("%", skipped).toString())
}

// The loop bounds start on the stack under pressure. The entry
// condition can use the same register as the loop, even if the
// branch skips the loop entirely.
#test
{
    var module: IrModule
    var b    = IrWriter.start(ref module, "bounds", .I64, [.I64, .I64, .I64, .I64])
    var limits: [24]u32
    let mask = b.integer(.I64, 15)
    let one  = b.integer(.I64, 1)
    let sum  = b.value(.I64)
    b.copy(sum, 0)
    for i in 24_u32
    {
        let shifted = b.op(.ShrU, .I64, i & 3, b.integer(.I64, cast(s64, i)))
        limits[i] = b.op(.And, .I64, shifted, mask)
    }

    for limit in limits
    {
        let index = b.value(.I64)
        b.copy(index, b.op(.And, .I64, sum, mask))
        let loop = b.addBlock()
        let next = b.addBlock()
        b.branch(b.op(.LtU, .I64, index, limit), loop, next)
        b.begin(loop)
        b.copy(sum, b.op(.Add, .I64, sum, index))
        b.copy(index, b.op(.Add, .I64, index, one))
        b.branch(b.op(.LtU, .I64, index, limit), loop, next)
        b.begin(next)
    }

    b.ret(sum)
    Swag.require(verifyModule(ref module).isValid())
    Swag.require(checkModule(ref module))
    var body:      X64.Body
    var allocator: X64.Allocator
    let abi = X64.abiOf(.SystemV)
    body.build(ref module, 0)
    allocator.run(ref module, 0, ref body, ref abi, ref abi)
    var loaded = false
    for transfer in allocator.transfers where transfer.isLoad
    {
        for limit in limits where limit == transfer.value
        {
            loaded = true
        }
    }

    Swag.require(loaded)
}
