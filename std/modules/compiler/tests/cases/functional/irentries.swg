#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Writes functions that return early for some arguments, and that call another one for the other ones.
struct EarlyWriter
{
    dice:    IrDice
    b:       IrBuilder
    values:  Array!{u32}
    shared:  u32     // Block that returns `result`
    result:  u32
    total:   u32     // Starts by a constant, and changes later
    hasLoop: bool
}

impl EarlyWriter
{
    mtd write(seed: u64)
    {
        .dice = IrDice{seed}
        let touch = .b.begin("touch", .I64, [.I64, .I64])
        .b.ret(.I64, .b.binary(.Add, .I64, .b.binary(.Mul, .I64, 0, .b.constant(.I64, 31)), 1))
        .b.module.functions[touch].isKept = true

        let count = 1 + .dice.below(3)
        var types: Array!{IrType}
        for _ in count
        {
            types.add(.dice.pick([IrType.I64, .I64, .I32, .I8, .F64]))
        }

        discard .b.begin("early", .I64, types.toSlice())
        .b.current().isKept = true
        for i in cast(u32, count)
        {
            .values.add(i)
        }

        .result = .b.value(.I64)
        .shared = .b.newBlock()
        .total  = .b.value(.I64)
        .start(7)
        let slot = .b.slot(16)
        if .dice.chance(30)
        {
            .values.add(.b.constant(.I64, 0x1234_5678_9ABC_DEF1))
        }

        // The start can be the first turn of a loop, that the rest closes.
        let hasLoop = .hasLoop
        let loop    = .b.newBlock()
        let turn    = .b.value(.I64)
        if hasLoop
        {
            .compute()
            if .dice.chance(50)
            {
                .b.copy(turn, .b.constant(.I64, 0))
            }
            else
            {
                .b.raw(.Const, .I64, turn, NoValue, NoValue, 0)
            }

            // A copy of the variable, of a parameter, or of what a parameter gives.
            for _ in .dice.below(3)
            {
                let name = .b.value(.I64)
                .b.copy(name, .dice.chance(50) ? .total : .wide(.pick()))
                .values.add(name)
            }
        }

        .b.jump(loop)
        .b.enter(loop)
        let kept = .values.count
        let others: [2] u32 = [.b.newBlock(), .b.newBlock()]
        for _ in 1 + .dice.below(4)
        {
            .compute()
            if .dice.chance(15)
            {
                .start(11)
            }

            let next  = .b.newBlock()
            let away  = .dice.chance(60) ? .b.newBlock() : others[.dice.below(2)]
            let isYes = .dice.chance(50)
            .b.branch(.condition(), isYes ? next : away, isYes ? away : next)
            if away != others[0] and away != others[1]
            {
                .b.enter(away)
                .leave()
            }

            .b.enter(next)
        }

        // Few of the values computed on the short way are used after it.
        if .dice.chance(75)
        {
            .values.resize(hasLoop and .dice.chance(50) ? kept : count)
        }

        let seen = .values.count

        for i in 3
        {
            // The rest: it calls, it has a variable in memory, and it goes to a common end.
            let memory = .b.emit(.SlotAddress, .I64, .I64, slot, NoValue)
            .b.store(.I64, memory, .wide(.pick()))
            for _ in 1 + .dice.below(3)
            {
                .compute()
                .b.copy(.total, .b.binary(.Add, .I64, .b.binary(.Mul, .I64, .total, .b.constant(.I64, 31)), .wide(.pick())))
                .values.add(.b.call(.Call, .I64, 0, [.wide(.pick()), .total]))
            }

            .b.copy(.result, .b.binary(.Xor, .I64, .b.load(.I64, memory), .wide(.pick())))
            if hasLoop and .dice.chance(70)
            {
                let last = .b.newBlock()
                for k in Math.min(seen, kept) where .dice.chance(50) and .b.current().values[.values[k]] == .I64
                {
                    .b.copy(.values[k], .wide(.pick()))
                }

                .b.copy(turn, .b.binary(.Add, .I64, turn, .b.constant(.I64, 1)))
                .b.branch(.b.compare(.LtU, .I64, turn, .b.constant(.I64, 3)), loop, last)
                .b.enter(last)
            }

            .values.resize(Math.min(seen, kept))
            .b.jump(.shared)
            if i < 2
            {
                .b.enter(others[i])
            }
        }

        .b.enter(.shared)
        .b.ret(.I64, .result)

        // Everything that runs a module gives four integers to the last function.
        discard .b.begin("main", .I64, [.I64, .I64, .I64, .I64])
        var args: Array!{IrValue}
        for type, i in types
        {
            let value = cast(u32, i) & 3
            switch type
            {
            case .I64: args.add(i < 4 ? value : .b.binary(.Add, .I64, value, .b.constant(.I64, i)))
            case .F64: args.add(.b.emit(.IntToFloatS, .F64, .F64, .b.binary(.And, .I64, value, .b.constant(.I64, 0xFFFF))))
            default:   args.add(.b.emit(.Truncate, type, type, value))
            }
        }

        .b.ret(.I64, .b.call(.Call, .I64, 1, args.toSlice()))
    }

    // Writes a constant in the variable, or a copy of one.
    mtd start(number: u64)
    {
        if .dice.chance(50)
        {
            .b.raw(.Const, .I64, .total, NoValue, NoValue, number)
        }
        else
        {
            .b.copy(.total, .b.constant(.I64, number))
        }
    }

    mtd pick()->u32 => .dice.pick(.values.toSlice())

    // Returns `value` as an integer of 64 bits.
    mtd wide(value: u32)->u32
    {
        let type = .b.current().values[value]
        switch type
        {
        case .I64: return value
        case .F64: return .b.emit(.BitCast, .I64, .I64, value)
        default:   return .b.emit(.ExtendU, .I64, .I64, value)
        }
    }

    mtd compute()
    {
        for _ in .dice.below(2)
        {
            .values.add(.b.binary(.dice.pick([IrOp.Add, .Xor, .Mul]), .I64, .wide(.pick()), .wide(.pick())))
        }
    }

    mtd condition()->u32
    {
        let left = .wide(.pick())
        return .dice.chance(50) ? .b.compare(.Eq, .I64, .b.binary(.And, .I64, left, .b.constant(.I64, 1)), .b.constant(.I64, 0))
               : .b.compare(.LtU, .I64, left, .wide(.pick()))
    }

    // Returns at once, or through the common end.
    mtd leave()
    {
        let value = .wide(.pick())
        if .dice.chance(50)
        {
            .b.ret(.I64, value)
            return
        }

        .b.copy(.result, value)
        .b.jump(.shared)
    }
}

// Cutting functions in two keeps their results, for both numbers of registers.
#test
{
    for isWindows in [false, true]
    {
        let seeds = seedCount(300)
        var cuts: [2] u32     // Without a loop, then with one
        for seed in seeds * 2
        {
            var writer: EarlyWriter
            writer.hasLoop = seed >= seeds
            writer.write(seed)
            let source = ref writer.b.module
            let state  = verifyModule(source)
            Swag.require(state.isValid(), state.message.toString())

            // The main function stays the last one.
            var module = deref source
            var main   = module.functions.popBack()
            if seed & 1
            {
                optimizeModule(ref module, .Full)
            }

            let count = module.functions.count
            splitEntries(ref module, isWindows)
            cuts[seed / seeds] += cast(u32, module.functions.count - count)
            module.functions.add(#move main)
            let after = verifyModule(ref module)
            Swag.require(after.isValid(), after.message.toString())
            Swag.require(checkModule(ref module, source), Format.toString("seed %", seed).toString())
        }

        Swag.require(cuts[0] > seeds / 3 and cuts[1] > seeds / 8, Format.toString("% % of %", cuts[0], cuts[1], seeds).toString())
    }
}

// A function that only gives the result of another one jumps there, and needs no frame.
#test
{
    var b: IrBuilder
    discard b.begin("double", .I64, [.I64, .I64])
    b.ret(.I64, b.binary(.Add, .I64, b.binary(.Mul, .I64, 0, b.constant(.I64, 5)), 1))
    b.module.functions[0].isKept = true

    // The result goes through a common end, under another name.
    discard b.begin("last", .I64, [.I64, .I64, .I64, .I64])
    let other = b.newBlock()
    let next  = b.newBlock()
    let end   = b.newBlock()
    let value = b.value(.I64)
    b.branch(b.compare(.LtU, .I64, 0, 1), next, other)
    b.enter(next)
    b.copy(value, b.call(.Call, .I64, 0, [1, 0]))
    b.jump(end)
    b.enter(other)
    b.copy(value, b.call(.Call, .I64, 0, [2, 3]))
    b.jump(end)
    b.enter(end)
    b.ret(.I64, value)
    Swag.require(verifyModule(ref b.module).isValid())
    Swag.require(checkModule(ref b.module))

    var emitter = X64.Emitter{module: ref b.module, abi: X64.abiOf(.SystemV), isNative: true}
    emitter.begin()
    emitter.emit(1)
    Swag.require(emitter.map.frames.count == 0, Format.toString("% rows", emitter.map.frames.count).toString())
}

// The function that comes next must not lose a variable of the one before, nor its arguments on the stack.
#test
{
    var b: IrBuilder
    discard b.begin("read", .I64, [.I64, .I64])
    b.ret(.I64, b.binary(.Add, .I64, b.load(.I64, 0), 1))
    b.module.functions[0].isKept = true

    let many: [8] IrType = [.I64, .I64, .I64, .I64, .I64, .I64, .I64, .I64]
    discard b.begin("sum", .I64, many)
    var sum = 0_u32
    for i in 1_u32 until 8
    {
        sum = b.binary(.Add, .I64, b.binary(.Mul, .I64, sum, b.constant(.I64, 3)), i)
    }

    b.ret(.I64, sum)
    b.module.functions[1].isKept = true

    discard b.begin("variable", .I64, [.I64, .I64])
    let memory = b.emit(.SlotAddress, .I64, .I64, b.slot(64), NoValue)
    b.store(.I64, memory, 0)
    b.ret(.I64, b.call(.Call, .I64, 0, [memory, 1]))
    b.module.functions[2].isKept = true

    discard b.begin("main", .I64, [.I64, .I64, .I64, .I64])
    b.ret(.I64, b.call(.Call, .I64, 1, [0, 1, 2, 3, b.call(.Call, .I64, 2, [0, 3]), 3, 2, 1]))
    Swag.require(verifyModule(ref b.module).isValid())
    Swag.require(checkModule(ref b.module))
}

// What a variable holds first is written again after the cut, and takes no place among what is given to the rest.
#test
{
    for writes in 1_u32 until 3
    {
        var b: IrBuilder
        discard b.begin("sums", .I64, [.I64, .I64, .I64])
        b.current().isKept = true
        let total = b.value(.I64)
        let left  = b.value(.I64)
        let loop  = b.newBlock()
        let done  = b.newBlock()
        for i in writes
        {
            b.copy(total, b.constant(.I64, i * 5))
        }

        b.copy(left, b.binary(.Xor, .I64, 0, 1))
        b.branch(b.compare(.LtU, .I64, left, 2), loop, done)
        b.enter(loop)
        b.copy(total, b.binary(.Add, .I64, total, b.call(.Call, .I64, 0, [2, left, 1])))
        b.copy(left, b.binary(.Add, .I64, left, b.constant(.I64, 3)))
        b.branch(b.compare(.LtU, .I64, left, 2), loop, done)
        b.enter(done)
        b.ret(.I64, total)

        discard b.begin("main", .I64, [.I64, .I64, .I64, .I64])
        let low = b.binary(.And, .I64, 2, b.constant(.I64, 7))
        b.ret(.I64, b.call(.Call, .I64, 0, [b.binary(.And, .I64, 0, b.constant(.I64, 3)), b.binary(.And, .I64, 1, b.constant(.I64, 3)), low]))
        Swag.require(verifyModule(ref b.module).isValid(), verifyModule(ref b.module).message)

        var module = b.module
        let main   = module.functions.popBack()
        splitEntries(ref module, false)
        Swag.require(module.functions.count == (writes == 1 ? 2 : 1), Format.toString("%", writes).toString())
        module.functions.add(main)
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        Swag.require(checkModule(ref module, ref b.module))
    }
}

// A test goes straight to a function that gives the result when its arguments are ready, with any condition.
#test
{
    for type in [IrType.I64, .F64]
    {
        for isYes in [false, true]
        {
            for op in type == .I64 ? [IrOp.Eq, .LtS] : [IrOp.EqF, .NeF]
            {
                var b: IrBuilder
                discard b.begin("rest", .I64, [type, .I64])
                let bits = type == .I64 ? 0 : b.emit(.BitCast, .I64, .I64, 0)
                b.ret(.I64, b.binary(.Add, .I64, b.binary(.Mul, .I64, bits, b.constant(.I64, 5)), 1))
                b.module.functions[0].isKept = true

                discard b.begin("start", .I64, [type, .I64])
                b.module.functions[1].isKept = true
                let calls = b.newBlock()
                let ends  = b.newBlock()
                let zero  = type == .I64 ? b.constant(.I64, 0) : b.emit(.IntToFloatS, .F64, .F64, b.constant(.I64, 0))
                b.branch(b.compare(op, type, 0, zero), isYes ? calls : ends, isYes ? ends : calls)
                b.enter(ends)
                b.ret(.I64, 1)
                b.enter(calls)
                b.ret(.I64, b.call(.Call, .I64, 0, [0, 1]))

                discard b.begin("main", .I64, [.I64, .I64, .I64, .I64])
                let numbers = [0_u32, b.constant(.I64, 0), b.constant(.I64, 0x7FF8_0000_0000_0000), b.constant(.I64, 0xBFF0_0000_0000_0000)]
                var sum     = b.constant(.I64, 1)
                for number in numbers
                {
                    let value = type == .I64 ? number : b.emit(.BitCast, .F64, .F64, number)
                    sum = b.binary(.Mul, .I64, b.binary(.Add, .I64, sum, b.call(.Call, .I64, 1, [value, 1])), b.constant(.I64, 31))
                }

                b.ret(.I64, sum)
                Swag.require(verifyModule(ref b.module).isValid())
                Swag.require(checkModule(ref b.module), Format.toString("% % %", type, isYes, op).toString())

                var emitter = X64.Emitter{module: ref b.module, abi: X64.abiOf(.SystemV), isNative: true}
                emitter.begin()
                emitter.emit(1)
                var count = 0_u32
                for ref fixup in emitter.asm.fixups where fixup.kind == .Function
                {
                    count += 1
                    let code = emitter.asm.code.storage() + fixup.at - 2
                    Swag.require(code[0] == 0x0F and code[1] & 0xF0 == 0x80)
                }

                Swag.require(count != 0)
            }
        }
    }
}

// The registers that a function saved come back before it jumps to another one, and a table only holds places of its own.
#test
{
    var b: IrBuilder
    discard b.begin("none", .I64, [])
    b.ret(.I64, b.constant(.I64, 7))
    discard b.begin("one", .I64, [.I64])
    b.ret(.I64, b.binary(.Mul, .I64, 0, b.constant(.I64, 5)))

    discard b.begin("saves", .I64, [.I64])
    var calls = b.newBlock()
    let ends  = b.newBlock()
    b.branch(b.compare(.Eq, .I64, b.call(.Call, .I64, 0, []), 0), ends, calls)
    b.enter(ends)
    b.ret(.I64, 0)
    b.enter(calls)
    b.ret(.I64, b.call(.Call, .I64, 0, []))

    discard b.begin("switch", .I64, [.I64])
    calls = b.newBlock()
    for i in 6_u64
    {
        let own   = b.newBlock()
        let other = b.newBlock()
        b.branch(b.compare(.Eq, .I64, 0, b.constant(.I64, i)), i & 1 ? own : calls, other)
        b.enter(own)
        b.ret(.I64, b.constant(.I64, i * i + 11))
        b.enter(other)
    }

    b.ret(.I64, 0)
    b.enter(calls)
    b.ret(.I64, b.call(.Call, .I64, 1, [0]))
    for ref function in b.module.functions
    {
        function.isKept = true
    }

    discard b.begin("main", .I64, [.I64, .I64, .I64, .I64])
    var sum = 1_u32
    for i in 9_u64
    {
        let number = b.constant(.I64, i)
        sum = b.binary(.Add, .I64, b.binary(.Mul, .I64, sum, b.constant(.I64, 31)), b.call(.Call, .I64, 2, [number]))
        sum = b.binary(.Xor, .I64, sum, b.call(.Call, .I64, 3, [number]))
    }

    b.ret(.I64, sum)
    Swag.require(verifyModule(ref b.module).isValid())
    Swag.require(checkModule(ref b.module))
}
