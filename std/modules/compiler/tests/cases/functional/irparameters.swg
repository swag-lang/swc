#global private

using Core

// Writes a function of two parameters that returns the first one times 100 plus the second one, and
// calls the function before it when there is one.
private func addChain(module: *IrModule, isWriting: bool)->u32
{
    var b = IrWriter.start(module, "chain", .I64, [.I64, .I64])
    if isWriting
    {
        b.copy(0, b.op(.Add, .I64, 0, 1))
    }

    if b.index != 0
    {
        b.copy(1, b.op(.Add, .I64, 1, b.call(.Call, .I64, b.index - 1, [0, b.integer(.I64, 3)])))
    }

    b.ret(b.op(.Add, .I64, b.op(.Mul, .I64, 0, b.integer(.I64, 100)), 1))
    return b.index
}

#test
{
    // What all the callers give is a constant of the function, and of the ones it calls.
    for isWriting in [false, true]
    {
        var module: IrModule
        for _ in 3
        {
            discard addChain(ref module, isWriting)
        }

        var main = IrWriter.start(ref module, "main", .I64, [.I64])
        let x    = main.call(.Call, .I64, 2, [main.integer(.I64, 7), 0])
        let y    = main.call(.Call, .I64, 2, [main.integer(.I64, 7), x])
        main.ret(y)
        discard removeUnusedFunctions(ref module, [main.index])
        let original = module

        var calls:      CallOrder
        var parameters: ParameterPropagator
        var names:      ModuleNames
        names.read(ref module)
        calls.build(ref module, ref names)
        parameters.run(ref module, ref names, ref calls)
        Swag.require(verifyModule(ref module).isValid())

        // The second parameter of the last one changes, and the others receive 7 and 3. A parameter that
        // the function writes is no longer known for what it calls.
        const Added: [2] [3] u32 = [[2, 2, 1], [1, 1, 1]]
        for i in 3_u32
        {
            let added = module.functions[i].code.count - original.functions[i].code.count
            Swag.require(added == Added[isWriting ? 1 : 0][i])
        }

        Swag.require(module.functions[3].code.count == original.functions[3].code.count)
        Swag.require(runOnce(ref module, 3, [5]).value == runOnce(ref original, 3, [5]).value)
        optimizeModule(ref module)
        Swag.require(runOnce(ref module, 3, [5]).value == runOnce(ref original, 3, [5]).value)
    }
}

#test
{
    // A function that something else can call receives anything, and a recursive call can pass a different value.
    enum Reach { Kept, Address, Data, Recursive, Different }
    for reach in Reach
    {
        var module: IrModule
        var b = IrWriter.start(ref module, "used", .I64, [.I64])
        if reach == .Recursive
        {
            let more = b.addBlock()
            let end  = b.addBlock()
            b.branch(b.op(.Eq, .I64, 0, b.integer(.I64, 9)), more, end)
            b.begin(more)
            b.ret(b.call(.Call, .I64, 0, [b.integer(.I64, 1)]))
            b.begin(end)
        }

        b.ret(b.op(.Mul, .I64, 0, 0))
        var main = IrWriter.start(ref module, "main", .I64)
        var sum  = main.call(.Call, .I64, 0, [main.integer(.I64, 9)])
        switch reach
        {
        case .Address:
            main.store(.I64, main.op(.SlotAddress, .I64, main.slot(8)), main.op(.FuncAddress, .I64, 0))

        case .Data:
            module.data.resize(16)
            module.relocations.add({offset: 0, isFunction: true, target: 0})

        case .Different:
            sum = main.op(.Add, .I64, sum, main.call(.Call, .I64, 0, [main.integer(.I64, 8)]))

        default:
            break
        }

        main.ret(sum)
        let kept = [1_u32, 0]
        discard removeUnusedFunctions(ref module, kept[0 until (reach == .Kept ? 2 : 1)])
        Swag.require(not module.functions[1].isLocal)
        Swag.require(module.functions[0].isLocal == (reach == .Recursive or reach == .Different))
        let size = module.functions[0].code.count
        var calls:      CallOrder
        var parameters: ParameterPropagator
        var names:      ModuleNames
        names.read(ref module)
        calls.build(ref module, ref names)
        parameters.run(ref module, ref names, ref calls)
        Swag.require(module.functions[0].code.count == size)
    }
}

#test
{
    // A recursive walk calls a closure before passing it on. The recursive call can change
    // the closure that the next step sees, even when it follows the only call to the reader.
    enum Case { Same, Different, Rewritten, Mutable, Partial }
    for kind in Case
    {
        var module: IrModule
        module.data.resize(16)
        module.variables.add({offset: 0, size: 8, align: 8, isConstant: kind != .Mutable})
        module.variables.add({offset: 8, size: 8, align: 8})
        module.relocations.add({offset: 0, isFunction: true, target: 0, parts: kind == .Partial ? 0x0F_u8 : 0xFF_u8})
        module.relocations.add({offset: 8, isFunction: true, target: 1})
        for i in 2_u64
        {
            var target = IrWriter.start(ref module, "target", .I64)
            target.ret(target.integer(.I64, i + 1))
        }

        var reader = IrWriter.start(ref module, "reader", .I64, [.I64])
        if kind == .Rewritten
        {
            reader.copy(0, reader.op(.GlobalAddress, .I64, imm: 8))
        }

        reader.ret(reader.call(.CallIndirect, .I64, reader.op(.Load, .I64, 0), []))
        var walk = IrWriter.start(ref module, "walk", .I64, [.I64, .I64])
        let more = walk.addBlock()
        let end  = walk.addBlock()
        let item = walk.call(.Call, .I64, reader.index, [0])
        walk.branch(walk.op(.Ne, .I64, 1, walk.integer(.I64, 0)), more, end)
        walk.begin(more)
        let next = kind == .Different ? walk.op(.GlobalAddress, .I64, imm: 8) : 0
        let rest = walk.call(.Call, .I64, walk.index, [next, walk.op(.Sub, .I64, 1, walk.integer(.I64, 1))])
        walk.ret(walk.op(.Add, .I64, item, rest))
        walk.begin(end)
        walk.ret(item)
        var main = IrWriter.start(ref module, "main", .I64, [.I64])
        main.ret(main.call(.Call, .I64, walk.index, [main.op(.GlobalAddress, .I64), 0]))
        discard removeUnusedFunctions(ref module, [main.index])
        markConstants(ref module)
        optimizeModule(ref module)
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(countOf(ref module, reader.index, .CallIndirect) == (kind == .Same ? 0 : 1))
        if kind != .Partial
        {
            let expected = kind == .Different ? 7_u64 : kind == .Rewritten ? 8 : 4
            Swag.require(runOnce(ref module, main.index, [3]).value == expected)
        }
    }
}

#test
{
    // One callback parameter receives two different constants. After copying the caller,
    // the two calls name their own targets, even through the address of the capture.
    var module: IrModule
    module.data.resize(32)
    for i in 2_u64
    {
        module.variables.add({offset: i * 16, size: 16, align: 8, isConstant: true})
        module.relocations.add({offset: i * 16, isFunction: true, target: i})
        var target = IrWriter.start(ref module, "target", .I64, [.I64])
        target.ret(target.op(.Mul, .I64, 0, target.integer(.I64, i + 2)))
    }

    var apply   = IrWriter.start(ref module, "apply", .I64, [.I64, .I64])
    let capture = apply.op(.Add, .I64, 0, apply.integer(.I64, 8))
    let address = apply.op(.Load, .I64, capture, imm: Swag.U64.Max - 7)
    apply.ret(apply.call(.CallIndirect, .I64, address, [1, capture]))
    apply.function().isInlined = true
    var main  = IrWriter.start(ref module, "main", .I64, [.I64])
    let left  = main.call(.Call, .I64, apply.index, [main.op(.GlobalAddress, .I64), 0])
    let right = main.call(.Call, .I64, apply.index, [main.op(.GlobalAddress, .I64, imm: 16), 0])
    main.ret(main.op(.Sub, .I64, right, left))
    discard removeUnusedFunctions(ref module, [main.index])
    markConstants(ref module)
    optimizeModule(ref module)
    Swag.require(verifyModule(ref module).isValid())
    Swag.require(countOf(ref module, apply.index, .CallIndirect) == 1)
    Swag.require(countOf(ref module, main.index, .CallIndirect) == 0)
    Swag.require(runOnce(ref module, main.index, [7]).value == 7)
}

#test
{
    // An interface table starts with a type descriptor. Only the complete second method
    // of an immutable table can replace the call, even when both targets are known.
    enum Case { Fixed, Mutable, Partial }
    for kind in Case
    {
        var module: IrModule
        module.data.resize(32)
        module.variables.add({offset: 0, size: 24, align: 8, isConstant: kind != .Mutable})
        module.variables.add({offset: 24, size: 8, align: 8})
        module.relocations.add({offset: 0, target: 24})
        module.relocations.add({offset: 8, isFunction: true, target: 0})
        module.relocations.add({offset: 16, isFunction: true, target: 1, parts: kind == .Partial ? 0x0F_u8 : 0xFF_u8})
        for i in 2_u64
        {
            var target = IrWriter.start(ref module, "method", .I64, [.I64])
            target.ret(target.op(.Add, .I64, 0, target.integer(.I64, i + 1)))
        }

        var apply  = IrWriter.start(ref module, "apply", .I64, [.I64, .I64])
        let method = apply.op(.Load, .I64, 0, imm: 16)
        apply.ret(apply.call(.CallIndirect, .I64, method, [1]))
        apply.function().isInlined = true
        var main = IrWriter.start(ref module, "main", .I64, [.I64])
        main.ret(main.call(.Call, .I64, apply.index, [main.op(.GlobalAddress, .I64), 0]))
        discard removeUnusedFunctions(ref module, [main.index])
        markConstants(ref module)
        optimizeModule(ref module)
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(countOf(ref module, main.index, .CallIndirect) == (kind == .Fixed ? 0 : 1))
        Swag.require(countOf(ref module, main.index, .Call) == 0)
        if kind != .Partial
        {
            Swag.require(runOnce(ref module, main.index, [5]).value == 7)
        }
    }
}

#test
{
    // The size of a function that is copied depends on how its calls are.
    enum Site { Several, Loop, Only, Asked, Refused }
    const Sizes: [5] u32 = [24, 48, 400, 400, 0]
    for site in Site
    {
        for isOver in [false, true]
        {
            var module: IrModule
            var b     = IrWriter.start(ref module, "work", .I64, [.I64])
            var count = Sizes[cast(s32, site)] + (isOver ? 8_u32 : 0)
            var value = 0_u32
            while b.function().code.count + 2 < count
            {
                value = b.op(b.function().code.count % 2 ? .DivS : .Xor, .I64, value, 0)
            }

            b.ret(value)
            b.function().isInlined = site == .Asked
            b.function().isKept    = site == .Refused
            var main = IrWriter.start(ref module, "main", .I64, [.I64])
            let loop = main.addBlock()
            let end  = main.addBlock()
            let sum  = main.value(.I64)
            main.copy(sum, 0)
            main.jump(loop)
            main.begin(loop)
            if site == .Loop or site == .Refused
            {
                main.copy(sum, main.call(.Call, .I64, 0, [sum]))
            }

            main.copy(0, main.op(.ShrU, .I64, 0, main.integer(.I64, 1)))
            main.branch(main.op(.Ne, .I64, 0, main.integer(.I64, 0)), loop, end)
            main.begin(end)
            for _ in site == .Several ? 2_u32 : site == .Loop ? 0 : 1
            {
                main.copy(sum, main.call(.Call, .I64, 0, [sum]))
            }

            main.ret(sum)
            discard removeUnusedFunctions(ref module, [1])

            // The loop case also needs another caller, or its only call would be copied anyway.
            module.functions[0].isLocal = site == .Only
            optimizeModule(ref module)
            Swag.require((countOf(ref module, 1, .Call) == 0) == (not isOver and site != .Refused))
        }
    }
}

// A function that is too large to be copied in a small one is copied in the loop that the small one ends in.
#test
{
    for isLoop in [false, true]
    {
        for isLarge in [false, true]
        {
            var module: IrModule
            var b     = IrWriter.start(ref module, "work", .I64, [.I64])
            var value = 0_u32
            while b.function().code.count < (isLarge ? 60 : 36)
            {
                value = b.op(b.function().code.count % 2 ? .DivS : .Xor, .I64, value, 0)
            }

            b.ret(value)
            var small = IrWriter.start(ref module, "small", .I64, [.I64])
            small.ret(small.op(.Add, .I64, small.call(.Call, .I64, 0, [0_u32]), small.integer(.I64, 1)))
            var main = IrWriter.start(ref module, "main", .I64, [.I64])
            let loop = main.addBlock()
            let end  = main.addBlock()
            let sum  = main.value(.I64)
            main.copy(sum, 0)
            main.jump(loop)
            main.begin(loop)
            main.copy(sum, main.call(.Call, .I64, 1, [sum]))
            main.copy(sum, main.call(.Call, .I64, 1, [sum]))
            main.copy(0, main.op(.ShrU, .I64, 0, main.integer(.I64, 1)))
            if isLoop
            {
                main.branch(main.op(.Ne, .I64, 0, main.integer(.I64, 0)), loop, end)
            }
            else
            {
                main.jump(end)
            }

            main.begin(end)
            main.ret(sum)
            let source = module
            optimizeModule(ref module)
            Swag.require(countOf(ref module, 1, .Call) == 1)
            Swag.require(countOf(ref module, 2, .Call) == (isLoop and not isLarge ? 0_u32 : 2))
            Swag.require(checkModule(ref module, ref source))
        }
    }
}

// Writes functions that call each other at random, some of which are never copied, with constants for some
// arguments. The first parameter counts the calls that can still nest.
func buildCycles(seed: u64)->IrModule
{
    const Count = 6_u32
    var module: IrModule
    var dice = IrDice{seed}
    for i in Count
    {
        var b     = IrWriter.start(ref module, Format.toString("f%", i).toString(), .I64, [.I64, .I64, .I64])
        let ends  = b.addBlock()
        let calls = b.addBlock()
        b.branch(b.op(.Eq, .I64, 0, b.integer(.I64, 0)), ends, calls)
        b.begin(ends)
        b.ret(b.op(.Add, .I64, b.op(.Mul, .I64, 1, b.integer(.I64, 7)), b.op(.Xor, .I64, 2, b.integer(.I64, i))))
        b.begin(calls)
        let left  = b.op(.Sub, .I64, 0, b.integer(.I64, 1))
        var total = b.op(.Add, .I64, 1, b.op(.Mul, .I64, 2, b.integer(.I64, 3)))
        for _ in 1 + dice.below(3)
        {
            // A constant depends on the function called, for all its calls to give the same one now and then.
            let callee = dice.below(Count)
            let first  = dice.chance(80) ? b.integer(.I64, 10 + callee) : 1
            let second = dice.chance(80) ? b.integer(.I64, 20 + dice.below(2)) : total
            total = b.op(.Add, .I64, b.op(.Mul, .I64, total, b.integer(.I64, 31)), b.call(.Call, .I64, callee, [left, first, second]))
        }

        b.ret(total)
        module.functions[i].isKept  = dice.chance(50)
        module.functions[i].isLocal = i != 0
    }

    return module
}

#test
{
    for seed in seedCount(400)
    {
        let source = buildCycles(seed)
        var module = source
        Swag.require(verifyModule(ref source).isValid())
        optimizeModule(ref module, .Full)
        Swag.require(verifyModule(ref module).isValid())
        var before, after: Interpreter
        requireLoaded(ref before, ref source)
        requireLoaded(ref after, ref module)
        let wanted = before.call(0, [5, seed, 3])
        let found  = after.call(0, [5, seed, 3])
        Swag.require(wanted.isFinished() and found.isFinished() and wanted.value == found.value, Format.toString("seed %", seed).toString())
    }
}

// The constants of a call in a loop make a longer function worth a copy, when they shorten it enough.
#test
{
    for isConstant in [false, true]
    {
        for isLarge in [false, true]
        {
            var module: IrModule
            var b    = IrWriter.start(ref module, "work", .I64, [.I64, .I64])
            var size = 1_u32
            while size < 20
            {
                size = b.op(.Add, .I64, b.op(.Xor, .I64, size, 1), b.integer(.I64, size + 3))
            }

            var value = 0_u32
            while b.function().code.count < (isLarge ? 110 : 64)
            {
                value = b.op(b.function().code.count % 2 ? .DivS : .Xor, .I64, value, 0)
            }

            b.ret(b.op(.Add, .I64, value, size))
            var main = IrWriter.start(ref module, "main", .I64, [.I64, .I64])
            let loop = main.addBlock()
            let end  = main.addBlock()
            let sum  = main.value(.I64)
            main.copy(sum, 0)
            main.jump(loop)
            main.begin(loop)
            for i in 2_u64
            {
                main.copy(sum, main.call(.Call, .I64, 0, [sum, isConstant ? main.integer(.I64, i + 5) : 1_u32]))
            }

            main.copy(0, main.op(.ShrU, .I64, 0, main.integer(.I64, 1)))
            main.branch(main.op(.Ne, .I64, 0, main.integer(.I64, 0)), loop, end)
            main.begin(end)
            main.ret(sum)
            optimizeModule(ref module)
            Swag.require((countOf(ref module, 1, .Call) == 0) == (isConstant and not isLarge))
        }
    }
}

// The address of a stack variable does the same: the loads and the stores of the function go away with the
// call. One that works in the module data, or through another address, stays.
#test
{
    enum Given { Slot, Data, Passed }

    for given in Given
    {
        // Two accesses of the state, and work that is too long to be copied for itself.
        var module: IrModule
        module.data.resize(64)
        var w     = IrWriter.start(ref module, "work", .Void, [.I64, .I64])
        let first = w.op(.Load, .I64, 0)
        let next  = w.op(.Add, .I64, 0, w.op(.And, .I64, 1, w.integer(.I64, 8)))
        let other = w.op(.Load, .I64, given == .Passed ? next : 0, 0, given == .Passed ? 0_u64 : 8)
        var value = w.op(.Add, .I64, first, 1)
        while w.function().code.count < 51
        {
            value = w.op(w.function().code.count % 2 ? .Xor : .Mul, .I64, value, other)
        }

        w.store(.I64, 0, value)
        w.emit({op: .Store, type: .I64, dst: NoValue, a: given == .Passed ? next : 0, b: first, imm: given == .Passed ? 0_u64 : 8})
        w.retVoid()
        var b     = IrWriter.start(ref module, "main", .I64, [.I64, .I64, .I64, .I64])
        let state = given == .Data ? b.op(.GlobalAddress, .I64) : b.op(.SlotAddress, .I64, b.slot(16))
        let index = b.value(.I64)
        b.copy(index, b.integer(.I64, 0))
        b.store(.I64, state, 0)
        b.emit({op: .Store, type: .I64, dst: NoValue, a: state, b: 1, imm: 8})
        let loop = b.addBlock()
        let end  = b.addBlock()
        b.jump(loop)
        b.begin(loop)
        for _ in 2
        {
            discard b.call(.Call, .Void, 0, [state, index])
        }

        b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
        b.branch(b.op(.LtU, .I64, index, b.integer(.I64, 9)), loop, end)
        b.begin(end)
        b.ret(b.op(.Xor, .I64, b.op(.Load, .I64, state), b.op(.Load, .I64, state, 0, 8)))
        if given != .Data
        {
            Swag.require(checkModule(ref module))
        }

        optimizeModule(ref module)
        Swag.require((countOf(ref module, 1, .Call) == 0) == (given == .Slot), Format.toString("%", given).toString())
    }
}
