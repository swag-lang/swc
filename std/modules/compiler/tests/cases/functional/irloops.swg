#global internal

using Core

// What else the loop does with the operands of a test that never changes.
private enum Operand
{
    Constant     // The limit is a constant
    Used         // The loop reads both
    Alone        // Nothing else reads them
    Twice        // The loop also adds the truth value
}

// Writes `loop { if a < b { sum /= i | 1 }; ... }`, where `a` and `b` do not change.
private func buildTest(module: *IrModule, operand: Operand)
{
    var b     = IrWriter.start(module, "main", .I64, [.I64, .I64, .I64, .I64])
    let sum   = b.value(.I64)
    let index = b.value(.I64)
    b.copy(sum, 2)
    b.copy(index, b.integer(.I64, 0))
    let left  = b.op(.Xor, .I64, 0, 3)
    let right = operand == .Constant ? b.integer(.I64, 7) : b.op(.Xor, .I64, 1, 3)
    let loop  = b.addBlock()
    let side  = b.addBlock()
    let join  = b.addBlock()
    let end   = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    let test = b.op(.LtS, .I64, left, right)
    b.branch(test, side, join)
    b.begin(side)

    // A division keeps the branch from becoming a selection.
    b.copy(sum, b.op(.DivU, .I64, sum, b.op(.Or, .I64, index, b.integer(.I64, 1))))
    b.jump(join)
    b.begin(join)
    b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 7)), index))
    if operand == .Used
    {
        b.copy(sum, b.op(.Xor, .I64, b.op(.Add, .I64, sum, left), b.op(.Mul, .I64, right, index)))
    }
    else if operand == .Twice
    {
        b.copy(sum, b.op(.Add, .I64, sum, b.op(.ExtendU, .I64, test)))
    }

    b.nextTurnBelow(index, 50, loop, end)
    b.ret(sum)
}

// A test stays in the loop when its result would hold one more register before it.
#test
{
    for operand in Operand
    {
        var module: IrModule
        buildTest(ref module, operand)
        Swag.require(checkModule(ref module), Format.toString("%", operand).toString())
        let function = ref module.functions[0]
        var graph = loopsOf(function)
        var mover: LoopInvariantMover
        discard mover.run(function, [], ref graph)
        graph.forgetValues()
        graph.build(function)
        graph.findLoops()
        var isInLoop: bool
        for ref block, i in function.blocks where graph.loopOf[i] != NoValue
        {
            for at in block.first until block.first + block.count where function.code[at].op == .LtS
            {
                isInLoop = true
            }
        }

        Swag.require(isInLoop == (operand == .Constant or operand == .Used), Format.toString("%", operand).toString())
    }
}

// A possible trap may leave only when it is reached before any effect on entry to the loop.
#test
{
    enum Before
    {
        Nothing
        Store
        Division
        Branch
    }

    for before in Before
    {
        var module: IrModule
        var b     = IrWriter.start(ref module, "divide", .I64, [.I64, .I64, .I64])
        let sum   = b.value(.I64)
        let index = b.value(.I64)
        let one   = b.integer(.I64, 1)
        let limit = b.integer(.I64, 20)
        b.copy(index, one)
        b.copy(sum, one)
        let loop = b.addBlock()
        let next = b.addBlock()
        let end  = b.addBlock()
        b.jump(loop)
        b.begin(loop)
        switch before
        {
        case .Store:
            b.store(.I64, 2, sum)
        case .Division:
            b.copy(sum, b.op(.DivS, .I64, sum, 1))
        case .Branch:
            let side = b.addBlock()
            b.branch(b.op(.LtU, .I64, sum, limit), side, next)
            b.begin(side)
        default:
            break
        }

        let quotient = b.op(.DivU, .I64, limit, 0)
        b.copy(sum, b.op(.Add, .I64, sum, quotient))
        b.jump(next)
        b.begin(next)
        b.copy(index, b.op(.Add, .I64, index, one))
        b.branch(b.op(.LtU, .I64, index, limit), loop, end)
        b.begin(end)
        b.ret(sum)

        Swag.require(checkModule(ref module))
        let function = ref module.functions[0]
        var graph = loopsOf(function)
        var mover: LoopInvariantMover
        discard mover.run(function, [], ref graph)
        Swag.require(checkModule(ref module))
        graph.forgetValues()
        graph.build(function)
        graph.findLoops()
        var found = false
        for ref block, i in function.blocks
        {
            for at in block.first until block.first + block.count where function.code[at].op == .DivU
            {
                found = true
                Swag.require((graph.loopOf[i] == NoValue) == (before == .Nothing), Format.toString("%", before).toString())
            }
        }

        Swag.require(found)
    }
}

// Both parts of a mask can first leave a short loop. Reassociating the
// final AND then needs both definitions before the enclosing long loop.
#test
{
    var source: IrModule
    var b = IrWriter.start(ref source, "mask", .I64, [.I64, .I64, .I64, .I64])
    let index = b.value(.I64)
    let round = b.value(.I64)
    let sum   = b.value(.I64)
    let zero  = b.integer(.I64, 0)
    let one   = b.integer(.I64, 1)
    let limit = b.integer(.I64, 3)
    let outer = b.addBlock()
    let inner = b.addBlock()
    let next  = b.addBlock()
    let done  = b.addBlock()
    b.copy(round, zero)
    b.copy(sum, zero)
    b.jump(outer)
    b.begin(outer)
    // Keep the outer loop above the device's register-pressure threshold.
    for _ in 130
    {
        b.copy(sum, b.op(.Add, .I64, sum, one))
    }

    b.copy(index, zero)
    b.jump(inner)
    b.begin(inner)
    let bits  = b.op(.Xor, .I64, 0, 1)
    let mask  = b.op(.Mul, .I64, bits, 2)
    let value = b.op(.Add, .I64, index, one)
    let part  = b.op(.And, .I64, value, mask)
    b.copy(sum, b.op(.Add, .I64, sum, b.op(.And, .I64, part, 3)))
    b.copy(index, value)
    b.branch(b.op(.LtU, .I64, index, limit), inner, next)
    b.begin(next)
    b.copy(round, b.op(.Add, .I64, round, one))
    b.branch(b.op(.LtU, .I64, round, limit), outer, done)
    b.begin(done)
    b.ret(sum)

    Swag.require(verifyModule(ref source).isValid())
    var module   = source
    let function = ref module.functions[0]
    var graph = loopsOf(function)
    var mover = LoopInvariantMover{isForDevice: true}
    Swag.require(mover.run(function, [], ref graph))
    Swag.require(verifyModule(ref module).isValid())
    graph.forgetValues()
    graph.build(function)
    graph.findLoops()
    var seen: [2] u32
    for ref block, i in function.blocks
    {
        for at in block.first until block.first + block.count
        {
            let inst = function.code[at]
            if writesValue(ref inst) and (inst.dst == bits or inst.dst == mask)
            {
                Swag.require(graph.loopOf[i] == NoValue)
                seen[inst.dst == bits ? 0 : 1] += 1
            }
        }
    }

    Swag.require(seen[0] == 1 and seen[1] == 1 and checkModule(ref module, ref source))
}

// A short loop can have enough arithmetic to exceed the budget for a search.
// A check must still stop on the first invalid turn after unrolling.
#test
{
    for size in [26, 48]
    {
        for reason in [NoValue, cast(u32, IrTrap.Bounds), cast(u32, IrTrap.Overflow)]
        {
            let isCheck = reason != NoValue
            var source: IrModule
            var b       = IrWriter.start(ref source, "short", .I64, [.I64, .I64])
            let index   = b.value(.I64)
            let total   = b.value(.I64)
            let loop    = b.addBlock()
            let next    = b.addBlock()
            let stop    = b.addBlock()
            let done    = b.addBlock()
            b.copy(index, b.integer(.I64, 0))
            b.copy(total, 1)
            b.jump(loop)
            b.begin(loop)
            b.branch(b.op(.LtU, .I64, index, 0), next, stop)
            b.begin(next)
            for _ in size
            {
                b.copy(total, b.op(.Add, .I64, total, 1))
            }

            b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
            b.branch(b.op(.LtU, .I64, index, b.integer(.I64, 4)), loop, done)
            b.begin(stop)
            if isCheck
            {
                b.emit(IrInst{op: .Trap, dst: NoValue, imm: reason})
            }
            else
            {
                b.ret(total)
            }

            b.begin(done)
            b.ret(total)
            Swag.require(verifyModule(ref source).isValid())
            var module   = source
            let function = ref module.functions[0]
            var graph = loopsOf(function)
            var unroller: LoopUnroller
            let expected = isCheck and (size == 26 or reason == cast(u32, IrTrap.Bounds))
            Swag.require(unroller.run(function, ref graph) == expected)
            Swag.require(verifyModule(ref module).isValid())
            for n in 6_u64
            {
                var before = IrInterpreter{module: ref source, steps: 1000}
                var after  = IrInterpreter{module: ref module, steps: 1000}
                let wanted = before.run(0, [n, 3])
                let found  = after.run(0, [n, 3])
                let trap   = n < 4 ? reason : NoValue
                Swag.require(wanted == found and before.trap == trap and after.trap == trap)
            }
        }
    }
}

// The block after the test must run once between turns and never after the last one.
#test
{
    for inverted in [false, true]
    {
        for limit in [1, 5, 8, 9, 17]
        {
            var module: IrModule
            var b     = IrWriter.start(ref module, "between", .I64, [.I64])
            let index = b.value(.I64)
            let total = b.value(.I64)
            let loop  = b.addBlock()
            let next  = b.addBlock()
            let done  = b.addBlock()
            b.copy(index, b.integer(.I64, 0))
            b.copy(total, 0)
            b.jump(loop)
            b.begin(loop)
            b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
            let end = b.integer(.I64, limit)
            if inverted
            {
                b.branch(b.op(.LeU, .I64, end, index), done, next)
            }
            else
            {
                b.branch(b.op(.LtU, .I64, index, end), next, done)
            }

            b.begin(next)
            b.copy(total, b.op(.Add, .I64, total, index))
            b.jump(loop)
            b.begin(done)
            b.ret(total)
            Swag.require(verifyModule(ref module).isValid())
            let function = ref module.functions[0]
            var graph = loopsOf(function)
            var unroller: LoopUnroller
            Swag.require(unroller.run(function, ref graph) == (limit <= 8))
            Swag.require(verifyModule(ref module).isValid())
            var after = IrInterpreter{module: ref module, steps: 1000}
            Swag.require(after.run(0, [7]) == cast(u64, 7 + limit * (limit - 1) / 2))
        }
    }
}

// A full window of byte samples must fit the scan. Any extra store may invalidate it.
#test
{
    enum Window
    {
        Fits
        Short
        ExtraStore
        Far
        Wide
        WrongGuard
        Before
    }

    for kind in Window
    {
        var module: IrModule
        module.data.resize(256)
        var b     = IrWriter.start(ref module, "sum", .I64, [.I64, .I64])
        let base  = b.op(.GlobalAddress, .I64, imm: 16)
        let line  = b.op(.Add, .I64, base, 0)
        let out   = b.op(.Add, .I64, base, 1)
        let one   = b.integer(.I64, 1)
        let end   = b.integer(.I64, 65)
        let index = b.value(.I64)
        b.copy(index, one)
        let prior  = b.op(.Add, .I64, line, index)
        let header = b.addBlock()
        let stop   = b.addBlock()
        let done   = b.addBlock()
        b.jump(header)
        b.begin(header)
        let next  = b.op(.Add, .I64, index, one)
        let at    = kind == .Far ? b.op(.Add, .I64, index, b.integer(.I64, 2)) : next
        let first = kind == .Before ? prior : b.op(.Add, .I64, line, index)
        var sum   = b.op(.Load, .I8, first)
        if kind == .ExtraStore
        {
            b.store(.I8, line, sum)
        }

        for i in (kind == .Wide ? 8 : 3)
        {
            let term  = b.op(.Load, .I8, b.op(.Add, .I64, line, at))
            let total = b.op(.Add, .I8, sum, term)
            let guard = b.op(.LtU, .I8, total, kind == .WrongGuard and i == 1 ? total : sum)
            let after = b.addBlock()
            b.branch(guard, stop, after)
            b.begin(after)
            sum = total
        }

        b.store(.I8, b.op(.Add, .I64, out, index), sum)
        b.copy(index, next)
        b.branch(b.op(.LtS, .I64, next, end), header, done)
        b.begin(done)
        b.ret(index)
        b.begin(stop)
        b.trap(.Overflow)
        Swag.require(checkModule(ref module))
        var graph: FlowGraph
        let f = ref module.functions[0]
        graph.build(f)
        graph.findLoops()
        var mover: LoopGuardMover
        let changed = mover.run(f, ref graph, [KeptPlace{16, kind == .Short ? 65 : 66}])
        // The eighth guard stays in the copy when there are nine terms.
        Swag.require(changed == (kind == .Fits or kind == .Wide), Format.toString("%", kind).toString())
        Swag.require(checkModule(ref module))
    }
}

// A search may leave before the counted test. Its preparation block
// cannot be copied if another path enters it without advancing the index.
#test
{
    for bypass in [false, true]
    {
        var module: IrModule
        var b     = IrWriter.start(ref module, "search", .I64, [.I64])
        let index = b.value(.I64)
        let total = b.value(.I64)
        let loop  = b.addBlock()
        let check = b.addBlock()
        let next  = b.addBlock()
        let done  = b.addBlock()
        b.copy(index, b.integer(.I64, 0))
        b.copy(total, b.integer(.I64, 0))
        b.jump(loop)
        b.begin(loop)
        b.branch(b.op(.Eq, .I64, index, 0), bypass ? next : done, check)
        b.begin(check)
        b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
        b.branch(b.op(.LtU, .I64, index, b.integer(.I64, 5)), next, done)
        b.begin(next)
        b.copy(total, b.op(.Add, .I64, total, index))
        b.jump(loop)
        b.begin(done)
        b.ret(total)
        Swag.require(verifyModule(ref module).isValid())
        let function = ref module.functions[0]
        var graph = loopsOf(function)
        var unroller: LoopUnroller
        Swag.require(unroller.run(function, ref graph) == not bypass)
        Swag.require(verifyModule(ref module).isValid())
        if not bypass
        {
            for i in 7_u64
            {
                var after = IrInterpreter{module: ref module, steps: 1000}
                let last = Swag.min(i, 4)
                Swag.require(after.run(0, [i]) == last * (last + 1) / 2)
            }
        }
    }
}

// The only call of a turn is skipped on zero. Each copy needs its own argument list
// when the counter and the accumulated value acquire new names.
#test
{
    for limit in [17_u32, 32, 33]
    {
        for skip in [false, true]
        {
            var module: IrModule
            var fold = IrWriter.start(ref module, "fold", .I64, [.I64, .I64, .I64])
            fold.ret(fold.addTo(fold.addTo(0, 1), 2))
            var b     = IrWriter.start(ref module, "visit", .I64, [.I64])
            let index = b.value(.I64)
            let sum   = b.value(.I64)
            let loop  = b.addBlock()
            let next  = b.addBlock()
            let step  = b.addBlock()
            let done  = b.addBlock()
            let zero  = b.integer(.I64, 0)
            let count = b.integer(.I64, limit)
            b.copy(index, zero)
            b.copy(sum, zero)
            b.jump(loop)
            b.begin(loop)
            let item = b.op(.Load, .I8, b.op(.Add, .I64, 0, index))
            b.branch(b.op(skip ? .Ne : .Eq, .I8, item, b.integer(.I8, 0)), next, step)
            b.begin(next)
            let wide = b.op(.ExtendU, .I64, item)
            b.copy(sum, b.call(.Call, .I64, fold.index, [sum, wide, index]))
            b.jump(step)
            b.begin(step)
            b.nextTurn(index, count, loop, done)
            b.ret(sum)
            Swag.require(verifyModule(ref module).isValid())
            let source   = module
            let function = ref module.functions[1]
            var graph: FlowGraph
            graph.build(function)
            graph.findLoops()
            var unroller: LoopUnroller
            let changed = unroller.run(function, ref graph)
            Swag.require(changed == (skip and limit <= 32))
            Swag.require(verifyModule(ref module).isValid())
            var calls = 0_u32
            for ref inst in function.code where inst.op == .Call
            {
                Swag.require(inst.b == calls * 3)
                calls += 1
            }

            Swag.require(calls == (changed ? limit : 1))
            var cells: [5] u64
            for i in cells.count
            {
                cells[i] = 0xFE00_0001_0020_0004_u64 << i
            }

            let args   = [cast(u64, ref cells[0])]
            let wanted = runOver(ref source, 1, cells, args)
            Swag.require(runOver(ref module, 1, cells, args) == wanted)
            let program = expect JitProgram.compile(ref module)
            #[Swag.CallingConvention(.C)]
            alias Visit = func(*u64)->u64
            let call = cast(Visit, program.address(1))
            Swag.require(call(ref cells[0]) == wanted)
        }
    }
}

// An inner loop runs once for each set bit, for a number of turns known only at run time.
// Testing the same bit on every turn does not warrant copying the loop.
#test
{
    for varying in [false, true]
    {
        var source: IrModule
        var b     = IrWriter.start(ref source, "bits", .I64, [.I64, .I64, .I64])
        let index = b.value(.I64)
        let total = b.value(.I64)
        let left  = b.value(.I64)
        let loop  = b.addBlock()
        let check = b.addBlock()
        let inner = b.addBlock()
        let step  = b.addBlock()
        let done  = b.addBlock()
        let stop  = b.addBlock()
        let zero  = b.integer(.I64, 0)
        let one   = b.integer(.I64, 1)
        let limit = b.integer(.I64, 8)
        b.copy(index, zero)
        b.copy(total, zero)
        b.jump(loop)
        b.begin(loop)
        b.branch(b.op(.LtU, .I64, index, 2), check, stop)
        b.begin(check)
        let shifted = b.op(.ShrU, .I64, 0, varying ? index : one)
        let bit     = b.op(.And, .I64, shifted, one)
        b.copy(left, 1)
        b.branch(b.op(.Ne, .I64, bit, zero), inner, step)
        b.begin(inner)
        b.copy(total, b.op(.Add, .I64, total, left))
        b.copy(left, b.op(.Sub, .I64, left, one))
        b.branch(b.op(.Ne, .I64, left, zero), inner, step)
        b.begin(step)
        b.nextTurn(index, limit, loop, done)
        b.ret(total)
        b.begin(stop)
        b.emit(IrInst{op: .Trap, dst: NoValue, imm: cast(u32, IrTrap.Bounds)})
        Swag.require(verifyModule(ref source).isValid())
        var module   = source
        let function = ref module.functions[0]
        var graph: FlowGraph
        graph.build(function)
        graph.findLoops()
        var unroller: LoopUnroller
        Swag.require(unroller.run(function, ref graph) == varying)
        Swag.require(verifyModule(ref module).isValid())
        for bits in [0_u64, 1, 128, 173, 255]
        {
            for n in 9_u64
            {
                var before = IrInterpreter{module: ref source, steps: 1000}
                var after  = IrInterpreter{module: ref module, steps: 1000}
                let wanted = before.run(0, [bits, 3, n])
                let found  = after.run(0, [bits, 3, n])
                let trap   = n < 8 ? cast(u32, IrTrap.Bounds) : NoValue
                Swag.require(wanted == found and before.trap == trap and after.trap == trap)
            }
        }
    }
}
