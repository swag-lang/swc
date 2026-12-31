#global #[Swag.StrictSafety]
#global private

using Core

#[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results
private struct Dice
{
    state: u64
}

private impl Dice
{
    mtd next(count: u64)->u64
    {
        .state = .state * #wrap 6364136223846793005 + #wrap 1442695040888963407
        return (.state >> 33) % count
    }
}

private func registersOf(function: *const IrFunction)->u32
{
    var result = 0_u32
    for parameter, i in function.carried where parameter != 0
    {
        result |= 1_u32 << i
    }

    return result
}

// Returns the registers that function `index` receives something in, and never writes.
private func heldBy(module: *const IrModule, index: u32)->u32
{
    var body = bodyOf(module, index)
    body.findHeld(module)
    return body.held
}

// Writes a function of `count` parameters that stops when the first one is zero, and else calls `callees` with one less and
// the other parameters, one of which can change.
private func addWalk(module: *IrModule, count: u32, callees: [..] const u32, changed = NoValue, isLarge = false)->u32
{
    var types: [8] IrType
    for i in count
    {
        types[i] = .I64
    }

    var b    = IrWriter.start(module, "walk", .I64, types[0 until count])
    let stop = b.addBlock()
    let next = b.addBlock()
    b.branch(b.op(.Eq, .I64, 0, b.integer(.I64, 0)), stop, next)
    b.begin(stop)
    var last = b.integer(.I64, 7)
    for i in 1 until count
    {
        last = b.op(.Add, .I64, b.op(.Mul, .I64, last, b.integer(.I64, 5)), i)
    }

    b.ret(last)
    b.begin(next)
    var sum = b.op(.Xor, .I64, 1, 0)

    // Enough uses of the far places of the frame for a register to reach them, and not for the allocator to leave it one.
    const FarUses = 8_u32
    let slot = isLarge ? b.op(.SlotAddress, .I64, b.slot(1024)) : NoValue
    for i in isLarge ? FarUses : 0
    {
        b.store(.I64, b.op(.Add, .I64, slot, b.integer(.I64, 600 + i * 24)), sum)
    }

    for callee, k in callees
    {
        var arguments: [8] u32
        for i in count
        {
            arguments[i] = i == 0 ? b.op(.Sub, .I64, 0, b.integer(.I64, 1)) : i == changed ? b.op(.Add, .I64, i, b.integer(.I64, cast(s64, k) + 1)) : i
        }

        sum = b.op(.Sub, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 3)), b.call(.Call, .I64, callee, arguments[0 until count]))
    }

    for i in isLarge ? 2_u32 : 0
    {
        sum = b.op(.Add, .I64, sum, b.op(.Load, .I64, b.op(.Add, .I64, slot, b.integer(.I64, 600 + i * 24))))
    }

    b.ret(sum)
    return b.index
}

private func addMain(module: *IrModule, callee, count: u32)
{
    var b = IrWriter.start(module, "main", .I64, [.I64, .I64, .I64, .I64])
    var arguments: [8] u32
    for i in count
    {
        arguments[i] = i == 0 ? 0 : i % 4
    }

    let first = b.call(.Call, .I64, callee, arguments[0 until count])
    b.ret(b.op(.Xor, .I64, first, b.op(.Add, .I64, b.op(.Mul, .I64, 1, 2), 3)))
    discard removeUnusedFunctions(module, [b.index])
}

private func requireSame(original, module: *const IrModule, index: u32, arguments: [4] u64)
{
    let wanted = runOnce(original, index, arguments)
    Swag.require(wanted.isFinished())
    Swag.require(runOnce(module, index, arguments).value == wanted.value)
    for i in VariantCount
    {
        let variant = compileVariant(module, i)
        let found   = variant.call(index, arguments[0], arguments[1], arguments[2], arguments[3])
        Swag.require(found == wanted.value, Format.toString("variant %: % and not %", i, found, wanted.value).toString())
    }
}

#test
{
    // What the recursion never changes stays in the same registers, three of them at most, and no function saves them.
    for count in 2 to 7_u32
    {
        for changed in [NoValue, 2]
        {
            for isPair in [false, true]
            {
                var module: IrModule
                discard addWalk(ref module, count, isPair ? [1_u32, 0] : [0_u32, 0], changed)
                if isPair
                {
                    discard addWalk(ref module, count, [0, 0], changed)
                }

                addMain(ref module, 0, count)
                let original = module
                keepArguments(ref module)
                let kept = Math.min(count - 1 - (changed < count ? 1 : 0), 3)
                for i in isPair ? 2_u32 : 1
                {
                    Swag.require(registersOf(ref module.functions[i]) == (1_u32 << kept) - 1)
                    Swag.require(Swag.countOnes(heldBy(ref module, i)) == kept)
                }

                let main = isPair ? 2_u32 : 1
                Swag.require(registersOf(ref module.functions[main]) == 0)
                requireSame(ref original, ref module, main, [4, 1234567, 0xFEDC_BA98_7654, 99])
            }
        }
    }
}

#test
{
    // A recursion that calls another one uses other registers, and a function that anything can call keeps the convention.
    for isOpen in [false, true]
    {
        var module: IrModule
        discard addWalk(ref module, 4, [0, 0, 0, 0, 0], isLarge: true)
        discard addWalk(ref module, 4, [1, 0, 1])
        addMain(ref module, 1, 4)
        if isOpen
        {
            module.functions[0].isLocal = false
        }

        let original = module
        keepArguments(ref module)
        let inner = registersOf(ref module.functions[0])
        let outer = registersOf(ref module.functions[1])
        Swag.require((inner == 0) == isOpen)
        Swag.require(outer != 0 and (inner & outer) == 0)
        Swag.require(heldBy(ref module, 1) != 0)
        requireSame(ref original, ref module, 2, [3, 55, 0x1234_5678_9ABC, 3])
    }
}

#test
{
    // A function that does not follow the choice saves the registers itself.
    for isWritten in [false, true]
    {
        var module: IrModule
        discard addWalk(ref module, 5, [0, 0], isWritten ? NoValue : 3)
        addMain(ref module, 0, 5)
        if isWritten
        {
            // The parameter changes, whatever the calls give.
            let function = ref module.functions[0]
            function.code.insertAt(function.blocks[2].first, IrInst{op: .Not, type: .I64, dst: 3, a: 3})
            function.blocks[2].count += 1
        }

        let original = module
        var chosen   = module
        keepArguments(ref chosen)
        for parameter in chosen.functions[0].carried
        {
            Swag.require(parameter != 4)
        }

        module.functions[0].carried = [2, 3, 4, 5, 0]
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(Swag.countOnes(heldBy(ref module, 0)) == 3)
        requireSame(ref original, ref module, 1, [5, 0x0102_0304_0506, 77, 0xFFFF_FFFF_FFFF])
    }
}

// Writes functions that call each other with some of their own parameters, in any order.
private func addRandomGroup(module: *IrModule, dice: *Dice)->u32
{
    let size  = cast(u32, dice.next(3)) + 1
    let count = cast(u32, dice.next(6)) + 2
    var types: [8] IrType
    for i in count
    {
        types[i] = i != 0 and dice.next(8) == 0 ? .F64 : i != 0 and dice.next(5) == 0 ? .I32 : .I64
    }

    for function in size
    {
        var b = IrWriter.start(module, "random", .I64, types[0 until count])

        func add(b: *IrWriter, sum, value: u32, type: IrType)->u32
        {
            let wide = type == .I64 ? value : type == .I32 ? b.op(.ExtendS, .I64, value) : b.op(.ExtendU, .I64, b.op(.LtF, .F64, value, value))
            return b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 31)), wide)
        }

        let stop = b.addBlock()
        let next = b.addBlock()
        b.branch(b.op(.LtS, .I64, 0, b.integer(.I64, 1)), stop, next)
        b.begin(stop)
        var last = b.integer(.I64, cast(s64, function) + 1)
        for i in 1 until count
        {
            last = add(ref b, last, i, types[i])
        }

        b.ret(last)
        b.begin(next)
        let calls = cast(u32, dice.next(3)) + 1
        var sum   = b.integer(.I64, 3)
        for call in calls
        {
            if dice.next(6) == 0
            {
                let written = cast(u32, dice.next(count - 1)) + 1
                if types[written] != .F64
                {
                    b.copy(written, b.op(.Add, types[written], written, b.integer(types[written], 9)))
                }
            }

            var arguments: [8] u32
            arguments[0] = b.op(.Sub, .I64, 0, b.integer(.I64, cast(s64, dice.next(2)) + 1))
            for i in 1 until count
            {
                arguments[i] = i
                let other = cast(u32, dice.next(count - 1)) + 1
                if dice.next(6) == 0 and types[other] == types[i]
                {
                    arguments[i] = other
                }
            }

            let result = b.call(.Call, .I64, b.index - function + cast(u32, dice.next(size)), arguments[0 until count])
            sum = call + 1 == calls and dice.next(3) == 0 ? result : add(ref b, sum, result, .I64)
            if dice.next(3) == 0
            {
                let read = cast(u32, dice.next(count - 1)) + 1
                sum = add(ref b, sum, read, types[read])
            }
        }

        b.ret(sum)
    }

    var main = IrWriter.start(module, "main", .I64, [.I64, .I64, .I64, .I64])
    var sum: u32
    for turn in 2_u32
    {
        var arguments: [8] u32
        for i in count
        {
            let from = i == 0 ? 0 : (i + turn) % 4
            arguments[i] = types[i] == .I64 ? from : main.op(types[i] == .F64 ? .IntToFloatS : .Truncate, types[i], from)
        }

        let result = main.call(.Call, .I64, turn % size, arguments[0 until count])
        sum = turn == 0 ? result : main.op(.Xor, .I64, sum, main.op(.Mul, .I64, result, 2))
    }

    main.ret(main.op(.Sub, .I64, sum, 3))
    discard removeUnusedFunctions(module, [main.index])
    return cast(u32, module.functions.count) - 1
}

#test
{
    var kept  = 0_u64
    let count = seedCount(60)
    for seed in count
    {
        var dice = Dice{seed * 977 + 5}
        var module: IrModule
        discard addRandomGroup(ref module, ref dice)
        Swag.require(verifyModule(ref module).isValid())
        if seed & 1
        {
            optimizeModule(ref module)
            splitEntries(ref module, isWindows: false)
            carryCopies(ref module)
        }

        var main = 0_u32
        for ref function, i in module.functions where not function.isLocal
        {
            main = cast(u32, i)
        }

        let original = module
        keepArguments(ref module)
        for ref function in module.functions where registersOf(function) != 0
        {
            kept += 1
        }

        requireSame(ref original, ref module, main, [5, 0x0102_0304_0506_0708 * seed, seed, 0xFFFF_0000_1111])
    }

    Swag.require(kept > count / 2)
}
