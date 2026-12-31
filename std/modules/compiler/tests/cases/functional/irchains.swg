#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Writes loops of one block, with long chains of operations whose terms change from one turn to the next.
struct ChainWriter
{
    dice:  IrDice
    b:     IrWriter
    pool:  Array!{u32}
    state: [5] u32
}

impl ChainWriter
{
    mtd term()->u32
    {
        return .dice.chance(50) ? .dice.pick(.state) : .pool[.pool.count - 1 - .dice.below(Math.min(.pool.count, 6))]
    }

    mtd write()
    {
        let b    = ref .b
        let head = b.addBlock()
        let done = b.addBlock()
        let turn = b.value(.I32)
        b.copy(turn, b.integer(.I32, 0))
        for i in .state.count
        {
            .state[i] = b.value(.I32)
            b.copy(.state[i], b.op(.Truncate, .I32, b.op(.Mul, .I64, i & 1, b.integer(.I64, i * 0x1234_5677 + 3))))
        }

        b.jump(head)
        b.begin(head)
        .pool.add(turn)
        for _ in 4 + .dice.below(12)
        {
            const Links: [4] IrOp = [.Add, .Add, .Xor, .Or]
            let op    = .dice.pick(Links)
            var chain = .term()
            for _ in 1 + .dice.below(5)
            {
                if .dice.chance(15)
                {
                    // A term of the chain changes before its end.
                    b.copy(.dice.pick(.state), .term())
                }

                if .dice.chance(10)
                {
                    // Something else reads the start of the chain.
                    .pool.add(chain)
                }

                let other = .dice.chance(30) ? b.op(.dice.chance(50) ? .Mul : .ShrU, .I32, .term(), b.integer(.I32, 3 + .dice.below(9))) : .term()
                chain = .dice.chance(50) ? b.op(op, .I32, chain, other) : b.op(op, .I32, other, chain)
            }

            if .dice.chance(30)
            {
                // Takes the lowest of two numbers, plus one.
                let test   = b.op(.LtU, .I32, chain, .pool[.pool.count - 1])
                let choice = b.op(.Select, .I32, chain, .term(), imm: test)
                if .dice.chance(20)
                {
                    b.copy(.dice.pick(.state), choice)
                }

                chain = b.op(.Add, .I32, choice, .dice.chance(80) ? b.integer(.I32, 1) : .term())
            }

            .pool.add(chain)
            if .dice.chance(60)
            {
                b.copy(.dice.pick(.state), chain)
            }
        }

        b.copy(turn, b.op(.Add, .I32, turn, b.integer(.I32, 1)))
        b.branch(b.op(.LtU, .I32, turn, b.integer(.I32, 9)), head, done)
        b.begin(done)
        var sum = b.integer(.I64, 7)
        for value in .state
        {
            sum = b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 31)), b.op(.ExtendU, .I64, value))
        }

        b.ret(sum)
    }
}

// The new chains give the same numbers.
#test
{
    let seeds   = seedCount(300)
    var changed = 0_u32
    for seed in seeds
    {
        var module: IrModule
        var writer = ChainWriter{dice: IrDice{seed}, b: IrWriter.start(ref module, "main", .I64, [.I64, .I64, .I64, .I64]), pool: {}, state: [0, 0, 0, 0, 0]}
        writer.write()
        let source = module
        requireValid(ref module)

        var chains: ChainShortener
        changed += chains.run(ref module.functions[0]) ? 1 : 0
        requireValid(ref module)
        requireAlike(ref module, ref source, seed)
        requireOptimized(ref module, ref source, seed)
    }

    Swag.require(changed > seeds / 8, Format.toString("%", changed).toString())
}

// What comes from the turn before is added last, and a loop whose turns do not wait for each other stays the same.
#test
{
    for isCarried in [true, false]
    {
        var module: IrModule
        var b      = IrWriter.start(ref module, "sums", .I64, [.I64, .I64, .I64])
        let turn   = b.value(.I64)
        let result = b.value(.I64)
        let head   = b.addBlock()
        let done   = b.addBlock()
        b.copy(turn, b.integer(.I64, 0))
        b.copy(result, 1)
        b.jump(head)
        b.begin(head)
        let last  = b.op(.Xor, .I64, isCarried ? result : turn, b.integer(.I64, 5))
        let one   = b.op(.Add, .I64, last, turn)
        let two   = b.op(.Add, .I64, one, 2)
        let three = b.op(.Add, .I64, two, b.op(.Shl, .I64, turn, b.integer(.I64, 2)))
        b.copy(result, three)
        b.nextTurn(turn, 0, head, done)
        b.ret(result)

        let source = module
        var chains: ChainShortener
        Swag.require(chains.run(ref module.functions[0]) == isCarried)
        Swag.require(checkModule(ref module, ref source))
        if not isCarried
        {
            continue
        }

        // Only the end of the chain reads the value.
        for ref inst in module.functions[0].code where inst.op == .Add and (inst.a == last or inst.b == last)
        {
            Swag.require(inst.dst == three)
        }
    }
}

// A constant is added to both sides of a choice when the turn is then done sooner, and only when it can be.
#test
{
    for shape in 4
    {
        var module: IrModule
        var b      = IrWriter.start(ref module, "lowest", .I64, [.I64, .I64, .I64])
        let turn   = b.value(.I64)
        let result = b.value(.I64)
        let head   = b.addBlock()
        let done   = b.addBlock()
        let one    = b.integer(.I64, 1)
        b.copy(turn, b.integer(.I64, 0))
        b.copy(result, 1)
        b.jump(head)
        b.begin(head)

        // The other side takes longer, and does not come from the turn before.
        let other  = b.op(.Add, .I64, b.op(.Mul, .I64, turn, 2), one)
        let last   = b.op(.Add, .I64, result, one)
        let choice = b.op(.Select, .I64, last, other, imm: b.op(.LtU, .I64, last, other))
        let sum    = b.op(.Add, .I64, choice, shape == 1 ? turn : one)
        b.copy(result, shape == 2 ? b.op(.Xor, .I64, sum, choice) : sum)
        if shape == 3
        {
            b.copy(result, b.op(.Xor, .I64, turn, 2))
        }

        b.copy(turn, b.op(.Add, .I64, turn, one))
        b.branch(b.op(.LtU, .I64, turn, 0), head, done)
        b.begin(done)
        b.ret(result)

        let source = module
        var chains: ChainShortener
        discard chains.run(ref module.functions[0])
        requireValid(ref module)
        Swag.require(checkModule(ref module, ref source))
        var isLast = false
        for ref inst in module.functions[0].code
        {
            isLast = inst.op == .Select ? true : inst.op == .Add and inst.a == choice ? false : isLast
        }

        Swag.require(isLast == (shape == 0), Format.toString("%", shape).toString())
    }
}

// In a running sum of products, the shift and the adjustment can start together.
// Keep a product if the value it read has changed before the addition.
#test
{
    for type in [IrType.I32, .I64]
    {
        for factor in [7_s64, 9, 15, 17, 31, 32, 33, 35, 0x7FFF_FFFF, 0xFFFF_FFFF]
        {
            for shape in 5
            {
                var module: IrModule
                var b      = IrWriter.start(ref module, "steps", .I64, [.I64, .I64, .I64, .I64])
                let head   = b.addBlock()
                let done   = b.addBlock()
                let i      = b.value(.I64)
                let sum    = b.value(type)
                let last   = b.op(.And, .I64, 0, b.integer(.I64, 31))
                let scale  = b.integer(type, factor)
                let start  = type == .I32 ? b.op(.Truncate, .I32, 1) : 1_u32
                let term   = shape == 4 ? b.integer(type, 3) : type == .I32 ? b.op(.Truncate, .I32, 2) : 2_u32
                b.copy(sum, start)
                b.copy(i, b.integer(.I64, 0))
                b.jump(head)
                b.begin(head)
                let input   = shape == 3 ? start : sum
                let product = type == .I32 ? b.op(.Mul, type, input, scale) : b.op(.Mul, type, scale, input)
                if shape == 1
                {
                    b.copy(sum, term)
                }
                else if shape == 2
                {
                    discard b.op(.Xor, type, product, term)
                }

                b.copy(sum, type == .I32 ? b.op(.Add, type, product, term) : b.op(.Add, type, term, product))
                b.nextTurn(i, last, head, done)
                b.ret(type == .I32 ? b.op(.ExtendU, .I64, sum) : sum)
                let plain  = module
                let fits   = type == .I64 or factor != 0xFFFF_FFFF
                let splits = fits and shape == 0 and factor != 9 and factor != 32 and factor != 35
                var chains: ChainShortener
                Swag.require(chains.run(ref module.functions[0]) == splits, printModule(ref module).toString())
                Swag.require(splits or module.functions[0].values.count == plain.functions[0].values.count)
                Swag.require(verifyModule(ref module).isValid())
                Swag.require(checkModule(ref module, ref plain))
            }
        }
    }
}

// A bit may advance by two only if it can pass through the intermediate
// position. A changing mask or an observed intermediate result prevents it.
#test
{
    for type in [IrType.I32, IrType.I64]
    {
        for op in [IrOp.Shl, IrOp.ShrU]
        {
            for shape in 5
            {
                var module: IrModule
                var b     = IrWriter.start(ref module, "spread", .I64, [.I64, .I64, .I64, .I64])
                var value = type == .I32 ? b.op(.Truncate, .I32, 0) : 0_u32
                let mask  = b.value(type)
                b.copy(mask, type == .I32 ? b.op(.Truncate, .I32, 1) : 1_u32)
                let step   = b.integer(type, shape == 3 ? 16 : shape == 4 ? 1 : 7)
                var middle = NoValue
                for i in 5
                {
                    if i == 2 and shape == 1
                    {
                        b.copy(mask, type == .I32 ? b.op(.Truncate, .I32, 2) : 2_u32)
                    }

                    let shifted = b.op(op, type, value, step)
                    value = b.op(.Or, type, value, b.op(.And, type, mask, shifted))
                    if i == 1
                    {
                        middle = value
                    }
                }

                if shape == 2
                {
                    value = b.op(.Xor, type, value, middle)
                }

                b.ret(type == .I32 ? b.op(.ExtendU, .I64, value) : value)
                let plain   = module
                var chains: ChainShortener
                let changed = chains.run(ref module.functions[0])
                Swag.require(changed == (shape == 0 or shape == 4 or shape == 3 and type == .I64))
                Swag.require(verifyModule(ref module).isValid())
                Swag.require(checkModule(ref module, ref plain))
            }
        }
    }
}

// Two equalities must both hold. Two inequalities need only one differing
// bit, even when both pairs differ by exactly the same high bit.
#test
{
    for type in [IrType.I32, IrType.I64]
    {
        for test in [IrOp.Eq, IrOp.Ne]
        {
            for shape in 7
            {
                var module: IrModule
                var b = IrWriter.start(ref module, "pairs", .I64, [.I64, .I64, .I64, .I64])
                var inputs: [4] u32
                for i in 4_u32
                {
                    inputs[i] = type == .I32 ? b.op(.Truncate, .I32, i) : i
                }

                let commuted = shape == 1
                let rhs      = shape == 3 ? inputs[0] : shape == 4 ? b.integer(type, 0) : inputs[3]
                let a        = b.op(test, type, inputs[0], inputs[1])
                let other    = shape == 2 ? (test == .Eq ? IrOp.Ne : IrOp.Eq) : test
                let c        = b.op(other, type, inputs[2], rhs)
                let op       = (test == .Eq) != (shape == 5) ? IrOp.And : IrOp.Or
                let joined   = b.op(op, .I8, commuted ? c : a, commuted ? a : c)
                b.ret(b.op(.ExtendU, .I64, shape == 6 ? b.op(.Xor, .I8, joined, a) : joined))

                let plain   = module
                var chains: ChainShortener
                let changed = chains.run(ref module.functions[0])
                Swag.require(changed == (shape <= 1))
                Swag.require(verifyModule(ref module).isValid())
                Swag.require(checkModule(ref module, ref plain))
                if changed
                {
                    let jit = expect JitProgram.compile(ref module)
                    #[Swag.CallingConvention(.C)]
                    alias Pairs = func(u64, u64, u64, u64)->u64
                    let call = cast(Pairs, jit.address(0))
                    let high = type == .I32 ? 1_u64 << 31 : 1_u64 << 63
                    let same = test == .Eq ? 1_u64 : 0_u64
                    Swag.require(call(3, 3, 7, 7) == same)
                    Swag.require(call(high, 0, high, 0) != same)
                    Swag.require(call(3, 3, high, 0) != same)
                }
            }
        }
    }
}

// Two vector comparisons already give masks. Leave the simple loop for
// the vectorizer instead of inserting a full-width OR before the test.
#test
{
    var module: IrModule
    var b     = IrWriter.start(ref module, "masks", .I64, [.I64, .I64, .I64, .I64])
    let i     = b.value(.I64)
    let one   = b.integer(.I64, 1)
    let limit = b.integer(.I64, 8)
    let head  = b.addBlock()
    let done  = b.addBlock()
    b.copy(i, one)
    b.jump(head)
    b.begin(head)
    let a      = b.op(.Ne, .I64, 0, 1)
    let c      = b.op(.Ne, .I64, 2, 3)
    let joined = b.op(.Or, .I8, a, c)
    b.emit({op: .Add, type: .I64, dst: i, a: i, b: one})
    b.branch(b.op(.LtU, .I64, i, limit), head, done)
    b.begin(done)
    b.ret(b.op(.ExtendU, .I64, joined))
    var chains: ChainShortener
    Swag.require(not chains.run(ref module.functions[0]))
    Swag.require(verifyModule(ref module).isValid())
}
