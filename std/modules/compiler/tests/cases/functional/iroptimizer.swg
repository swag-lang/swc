#global private

using Core

#test
{
    // Simplifying the control flow: jumps to jumps, unreachable blocks, blocks out of order.
    var module:    IrModule
    var optimizer: Optimizer
    var b    = IrWriter.start(ref module, "flow", .I64, [.I64, .I8])
    let last = b.addBlock()
    let yes  = b.addBlock()
    let no   = b.addBlock()
    let dead = b.addBlock()
    let only = b.addBlock()
    b.branch(1, yes, no)
    b.begin(yes)
    b.jump(only)
    b.begin(dead)
    b.copy(0, b.integer(.I64, 1))
    b.jump(last)
    b.begin(no)
    b.jump(last)
    b.begin(only)
    b.copy(0, b.op(.Neg, .I64, 0))
    b.jump(last)
    b.begin(last)
    b.copy(0, b.op(.Not, .I64, 0))
    b.ret(0)
    Swag.require(optimizer.cfg.run(b.function()))
    const Expected = """
        func flow(v0: I64, v1: I8)->I64
        {
            b0:
                Branch v1, b1, b2
            b1:
                v3 = Neg.I64 v0
                v0 = Copy.I64 v3
                Jump b2
            b2:
                v4 = Not.I64 v0
                v0 = Copy.I64 v4
                Return.I64 v0
        }

        """
    requireFunction(ref module, 0, Expected)
}

#test
{
    // An aggregate becomes its fields, also through a copy; a slot whose address escapes stays.
    var module:    IrModule
    var optimizer: Optimizer
    var b      = IrWriter.start(ref module, "slots", .I64, [.I64, .I32])
    let first  = b.op(.SlotAddress, .I64, b.slot(16))
    let second = b.op(.SlotAddress, .I64, b.slot(16))
    let kept   = b.op(.SlotAddress, .I64, b.slot(8))
    b.emit({op: .MemZero, dst: NoValue, a: first, imm: 16})
    b.store(.I64, first, 0)
    b.store(.I32, first, 1, 8)
    b.emit({op: .MemCopy, dst: NoValue, a: second, b: first, imm: 16})
    let field = b.op(.Load, .I32, b.op(.Add, .I64, second, b.integer(.I64, 8)))
    b.store(.I64, kept, kept)
    b.ret(b.op(.Add, .I64, b.op(.Load, .I64, second), b.op(.ExtendS, .I64, field)))
    Swag.require(optimizer.slots.run(b.function()))
    optimizer.deadCode.run(ref module, b.function())
    optimizer.deadCode.compact(b.function())
    const Expected = """
        func slots(v0: I64, v1: I32)->I64
        {
            slot 0 size 8 align 8
            b0:
                v2 = SlotAddress.I64 slot 0 + 0
                v3 = Const.I32 0
                v4 = Const.I64 0
                v4 = Copy.I64 v0
                v3 = Copy.I32 v1
                v5 = Copy.I64 v4
                v6 = Copy.I32 v3
                v7 = Copy.I32 v6
                Store.I64 [v2], v2
                v8 = Copy.I64 v5
                v9 = ExtendS.I64 v7.I32
                v10 = Add.I64 v8, v9
                Return.I64 v10
        }

        """
    requireFunction(ref module, 0, Expected)
}

#test
{
    // The two lives of a variable become two values, and a loop keeps one.
    var module:    IrModule
    var optimizer: Optimizer
    var b    = IrWriter.start(ref module, "webs", .I64, [.I64])
    let x    = b.value(.I64)
    let loop = b.addBlock()
    let end  = b.addBlock()
    b.copy(x, b.op(.Neg, .I64, 0))
    b.store(.I64, 0, x)
    b.copy(x, b.integer(.I64, 0))
    b.jump(loop)
    b.begin(loop)
    b.copy(x, b.op(.Add, .I64, x, 0))
    b.branch(b.op(.LtS, .I64, x, 0), loop, end)
    b.begin(end)
    b.ret(x)
    optimizer.graph.build(b.function())
    optimizer.webs.run(b.function(), ref optimizer.graph)
    const Expected = """
        func webs(v0: I64)->I64
        {
            b0:
                v2 = Neg.I64 v0
                v1 = Copy.I64 v2
                Store.I64 [v0], v1
                v3 = Const.I64 0
                v6 = Copy.I64 v3
                Jump b1
            b1:
                v4 = Add.I64 v6, v0
                v6 = Copy.I64 v4
                v5 = LtS.I64 v6, v0
                Branch v5, b1, b2
            b2:
                Return.I64 v6
        }

        """
    requireFunction(ref module, 0, Expected)
}

#test
{
    // Common computations, constants, identities and memory that is known.
    var module:     IrModule
    var signatures: Signatures
    var optimizer:  Optimizer
    var b   = IrWriter.start(ref module, "numbers", .I64, [.I64, .I64])
    let yes = b.addBlock()
    let no  = b.addBlock()
    let sum = b.op(.Add, .I64, 0, 1)
    b.store(.I64, 0, sum, 8)
    let four  = b.op(.Mul, .I64, b.integer(.I64, 2), b.integer(.I64, 2))
    let twice = b.op(.Mul, .I64, b.op(.Load, .I64, 0, imm: 8), four)
    b.branch(b.op(.Ne, .I64, b.op(.Xor, .I64, 1, 1), b.integer(.I64, 0)), yes, no)
    b.begin(yes)
    b.ret(0)
    b.begin(no)
    let again = b.op(.Add, .I64, 1, 0)
    let shift = b.op(.DivU, .I64, b.op(.Sub, .I64, again, sum), again)
    b.ret(b.op(.Add, .I64, b.op(.DivU, .I64, twice, b.integer(.I64, 8)), b.op(.Or, .I64, shift, b.op(.Mul, .I64, 0, b.integer(.I64, 0)))))
    optimizer.graph.build(b.function())
    optimizer.webs.definitions.build(b.function(), ref optimizer.graph)
    signatures.start(ref module)
    optimizer.numbers.run(ref module, b.function(), ref optimizer.graph, ref optimizer.webs.definitions, ref signatures)
    optimizer.deadCode.run(ref module, b.function())
    discard optimizer.cfg.run(b.function())
    optimizer.deadCode.compact(b.function())
    const Expected = """
        func numbers(v0: I64, v1: I64)->I64
        {
            b0:
                v2 = Add.I64 v0, v1
                Store.I64 [v0 + 8], v2
                v3 = Const.I64 2
                v4 = Shl.I64 v2, v3
                v5 = Const.I64 0
                v6 = DivU.I64 v5, v2
                v7 = Const.I64 3
                v8 = ShrU.I64 v4, v7
                v9 = Add.I64 v8, v6
                Return.I64 v9
        }

        """
    requireFunction(ref module, 0, Expected)
}

#test
{
    // What nothing uses goes, even in a cycle; what can trap stays.
    var module:    IrModule
    var optimizer: Optimizer
    var b    = IrWriter.start(ref module, "dead", .I64, [.I64, .I64])
    let x    = b.value(.I64)
    let loop = b.addBlock()
    let end  = b.addBlock()
    b.copy(x, b.integer(.I64, 0))
    discard b.op(.DivS, .I64, 0, 1)
    discard b.op(.DivS, .I64, 0, b.integer(.I64, 3))
    discard b.op(.DivS, .I64, 0, b.integer(.I64, 0))
    discard b.op(.Load, .I64, 0)
    b.jump(loop)
    b.begin(loop)
    b.copy(x, b.op(.Add, .I64, x, 0))
    b.copy(0, b.op(.Sub, .I64, 0, 1))
    b.branch(b.op(.LtS, .I64, 0, 1), end, loop)
    b.begin(end)
    b.ret(0)
    optimizer.deadCode.run(ref module, b.function())
    optimizer.deadCode.compact(b.function())
    const Expected = """
        func dead(v0: I64, v1: I64)->I64
        {
            b0:
                v2 = DivS.I64 v0, v1
                v3 = Const.I64 0
                v4 = DivS.I64 v0, v3
                Jump b1
            b1:
                v5 = Sub.I64 v0, v1
                v0 = Copy.I64 v5
                v6 = LtS.I64 v0, v1
                Branch v6, b2, b1
            b2:
                Return.I64 v0
        }

        """
    requireFunction(ref module, 0, Expected)
}

#test
{
    // A loop ends with its test, does not repeat what does not change, and updates in place.
    var module: IrModule
    var b    = IrWriter.start(ref module, "loop", .I64, [.I64, .I64])
    let i    = b.value(.I64)
    let sum  = b.value(.I64)
    let head = b.addBlock()
    let body = b.addBlock()
    let end  = b.addBlock()
    b.copy(i, b.integer(.I64, 0))
    b.copy(sum, b.integer(.I64, 0))
    b.jump(head)
    b.begin(head)
    b.branch(b.op(.LtS, .I64, i, 0), body, end)
    b.begin(body)
    let step = b.op(.Mul, .I64, b.op(.Load, .I64, 1), 0)
    b.copy(sum, b.op(.Add, .I64, sum, step))
    b.copy(i, b.op(.Add, .I64, i, b.integer(.I64, 1)))
    b.jump(head)
    b.begin(end)
    b.ret(sum)
    optimizeModule(ref module)
    const Expected = """
        func loop(v0: I64, v1: I64)->I64
        {
            b0:
                v2 = Const.I64 0
                v3 = Copy.I64 v2
                v4 = LtS.I64 v2, v0
                Branch v4, b1, b3
            b1:
                v5 = Load.I64 [v1]
                v6 = Mul.I64 v5, v0
                v7 = Const.I64 1
                Jump b2
            b2:
                v3 = Add.I64 v3, v6
                v2 = Add.I64 v2, v7
                v8 = LtS.I64 v2, v0
                Branch v8, b2, b3
            b3:
                Return.I64 v3
        }

        """
    requireFunction(ref module, 0, Expected)
}

#test
{
    // Nothing that can trap or that a write can change leaves a loop.
    var module: IrModule
    var b    = IrWriter.start(ref module, "stays", .I64, [.I64, .I64])
    let i    = b.value(.I64)
    let head = b.addBlock()
    let body = b.addBlock()
    let end  = b.addBlock()
    b.copy(i, b.integer(.I64, 0))
    b.jump(head)
    b.begin(head)
    b.branch(b.op(.LtS, .I64, i, 0), body, end)
    b.begin(body)
    let old = b.op(.Load, .I64, 1)
    b.store(.I64, 1, i, 8)
    b.copy(i, b.op(.Add, .I64, old, b.op(.DivU, .I64, 0, 1)))
    b.jump(head)
    b.begin(end)
    b.ret(i)
    optimizeModule(ref module)
    const Expected = """
        func stays(v0: I64, v1: I64)->I64
        {
            b0:
                v2 = Const.I64 0
                v3 = LtS.I64 v2, v0
                Branch v3, b1, b2
            b1:
                v4 = Load.I64 [v1]
                Store.I64 [v1 + 8], v2
                v5 = DivU.I64 v0, v1
                v2 = Add.I64 v4, v5
                v6 = LtS.I64 v2, v0
                Branch v6, b1, b2
            b2:
                Return.I64 v2
        }

        """
    requireFunction(ref module, 0, Expected)
}

#test
{
    // A load that only some turns of a loop reach stays behind its test: its address can be wrong.
    var module: IrModule
    var b    = IrWriter.start(ref module, "guarded", .I64, [.I64, .I64])
    let i    = b.value(.I64)
    let sum  = b.value(.I64)
    let head = b.addBlock()
    let read = b.addBlock()
    let next = b.addBlock()
    let end  = b.addBlock()
    b.copy(i, b.integer(.I64, 0))
    b.copy(sum, b.integer(.I64, 0))
    b.jump(head)
    b.begin(head)
    b.branch(b.op(.Ne, .I64, 1, b.integer(.I64, 0)), read, next)
    b.begin(read)
    b.copy(sum, b.op(.Add, .I64, sum, b.op(.Load, .I64, 1)))
    b.jump(next)
    b.begin(next)
    b.copy(i, b.op(.Add, .I64, i, b.integer(.I64, 1)))
    b.branch(b.op(.LtS, .I64, i, 0), head, end)
    b.begin(end)
    b.ret(sum)
    optimizeModule(ref module)
    let result = runOnce(ref module, 0, [3, 0])
    Swag.require(result.isFinished() and result.value == 0)
    Swag.require(countOf(ref module, 0, .Load) == 1)
}

#test
{
    // Copying a part of a slot to another part of it leaves it in memory.
    var module:    IrModule
    var optimizer: Optimizer
    var b    = IrWriter.start(ref module, "within", .I64, [.I64])
    let slot = b.slot(16)
    let low  = b.op(.SlotAddress, .I64, slot)
    let high = b.op(.SlotAddress, .I64, slot, imm: 8)
    b.store(.I64, low, 0)
    b.emit({op: .MemCopy, dst: NoValue, a: high, b: low, imm: 8})
    b.ret(b.op(.Load, .I64, high))
    Swag.require(not optimizer.slots.run(b.function()))
    optimizeModule(ref module)
    Swag.require(runOnce(ref module, 0, [42]).value == 42)
}

#test
{
    // A result is not computed in its variable while the variable is still in use.
    var module:    IrModule
    var optimizer: Optimizer
    var b = IrWriter.start(ref module, "coalesce", .I64, [.I64, .I64])
    let x = b.value(.I64)
    let y = b.value(.I64)
    b.copy(x, 0)
    b.copy(y, 0)
    let read = b.op(.Add, .I64, x, 1)
    b.store(.I64, 0, x)
    b.copy(x, read)
    let product = b.op(.Mul, .I64, 0, 1)
    b.copy(y, 1)
    b.copy(y, product)
    b.copy(x, b.op(.Xor, .I64, x, y))
    b.ret(x)
    optimizer.graph.build(b.function())
    discard optimizer.copies.run(b.function(), ref optimizer.graph)
    const Expected = """
        func coalesce(v0: I64, v1: I64)->I64
        {
            b0:
                v2 = Copy.I64 v0
                v3 = Copy.I64 v0
                v4 = Add.I64 v2, v1
                Store.I64 [v0], v2
                v2 = Copy.I64 v4
                v5 = Mul.I64 v0, v1
                v3 = Copy.I64 v1
                v3 = Copy.I64 v5
                v2 = Xor.I64 v2, v3
                v2 = Copy.I64 v2
                Return.I64 v2
        }

        """
    requireFunction(ref module, 0, Expected)
}

#test
{
    // Small functions are inlined, recursive ones are not, and a known address gives a direct call.
    var module: IrModule
    var caller = IrWriter.start(ref module, "caller", .I64, [.I64])
    let known  = caller.op(.FuncAddress, .I64, 1)
    let first  = caller.call(.Call, .I64, 1, [0])
    let second = caller.call(.CallIndirect, .I64, known, [first])
    caller.ret(caller.call(.Call, .I64, 2, [second]))

    var small = IrWriter.start(ref module, "small", .I64, [.I64])
    let yes   = small.addBlock()
    let no    = small.addBlock()
    small.branch(small.op(.LtS, .I64, 0, small.integer(.I64, 0)), yes, no)
    small.begin(yes)
    small.ret(small.op(.Neg, .I64, 0))
    small.begin(no)
    small.ret(0)
    discard addFib(ref module)

    var fast = module
    optimizeModule(ref fast, .Fast)
    Swag.require(countOf(ref fast, 0, .Call) == 3)

    optimizeModule(ref module)
    const Expected = """
        func caller(v0: I64)->I64
        {
            b0:
                v1 = Const.I64 0
                v2 = LtS.I64 v0, v1
                v3 = Neg.I64 v0
                v4 = Select.I64 v2 ? v3 : v0
                v5 = Call.I64 small(v4)
                v6 = Call.I64 fib(v5)
                Return.I64 v6
        }

        """
    requireFunction(ref module, 0, Expected)
    Swag.require(runOnce(ref module, 0, [cast #bit (u64, -10_s64)]).value == 55)
}

#test
{
    // Out of a loop, a function that makes calls is copied when it is really short only.
    for makesCall in [false, true]
    {
        var module: IrModule
        var caller = IrWriter.start(ref module, "caller", .I64, [.I64])
        caller.ret(caller.call(.Call, .I64, 1, [caller.call(.Call, .I64, 1, [0])]))

        var small  = IrWriter.start(ref module, "small", .I64, [.I64])
        var result = makesCall ? small.call(.Call, .I64, 2, [0]) : 0
        for i in 8
        {
            result = small.op(i & 1 ? .Mul : .Xor, .I64, result, 0)
        }

        small.ret(result)
        discard addFib(ref module)
        optimizeModule(ref module)
        Swag.require(countOf(ref module, 0, .Call) == (makesCall ? 2 : 0))
    }
}

// The calls of a loop are copied before the ones around it, which come first in the code and could use all that the
// caller can gain.
#test
{
    var module: IrModule
    var caller  = IrWriter.start(ref module, "caller", .I64, [.I64])
    let total   = caller.value(.I64)
    let counter = caller.value(.I64)
    caller.copy(total, 0)
    caller.copy(counter, caller.integer(.I64, 0))
    for _ in 15
    {
        caller.copy(total, caller.call(.Call, .I64, 1, [total]))
    }

    let loop = caller.addBlock()
    let done = caller.addBlock()
    caller.jump(loop)
    caller.begin(loop)
    for _ in 3
    {
        caller.copy(total, caller.call(.Call, .I64, 2, [total]))
    }

    caller.nextTurnBelow(counter, 100, loop, done)
    caller.ret(total)

    for f in 2
    {
        var callee = IrWriter.start(ref module, f ? "often" : "once", .I64, [.I64])
        var result = 0_u32
        for i in 18
        {
            result = callee.op(i & 1 ? .Mul : f ? .Add : .Xor, .I64, result, 0)
        }

        callee.ret(result)
    }

    let source = module
    optimizeModule(ref module)
    var calls: [2] u32
    for ref inst in module.functions[0].code where inst.op == .Call
    {
        calls[inst.a - 1] += 1
    }

    // The others get what is left of the 200 instructions that a short function can gain.
    let gained = (15 - calls[0]) * module.functions[1].code.count + (3 - calls[1]) * module.functions[2].code.count
    Swag.require(calls[0] < 15 and calls[1] == 0 and gained <= 200, Format.toString("% %", calls[0], calls[1]).toString())
    Swag.require(runOnce(ref module, 0, [7]).value == runOnce(ref source, 0, [7]).value)
}

#test
{
    // A trap stays where it is, with its position, and mutual recursion ends.
    var module: IrModule
    var even = IrWriter.start(ref module, "even", .I64, [.I64])
    var next = even.addBlock()
    var end  = even.addBlock()
    even.branch(even.op(.Eq, .I64, 0, even.integer(.I64, 0)), end, next)
    even.begin(next)
    even.ret(even.call(.Call, .I64, 1, [even.op(.Sub, .I64, 0, even.integer(.I64, 1))]))
    even.begin(end)
    even.ret(even.integer(.I64, 1))

    var odd = IrWriter.start(ref module, "odd", .I64, [.I64])
    next = odd.addBlock()
    end  = odd.addBlock()
    odd.branch(odd.op(.Eq, .I64, 0, odd.integer(.I64, 0)), end, next)
    odd.begin(next)
    odd.ret(odd.call(.Call, .I64, 0, [odd.op(.Sub, .I64, 0, odd.integer(.I64, 1))]))
    odd.begin(end)
    odd.ret(odd.integer(.I64, 0))

    var divide = IrWriter.start(ref module, "divide", .I64, [.I64, .I64])
    divide.emit({op: .DivS, type: .I64, dst: divide.value(.I64), a: 0, b: 1, position: 77})
    divide.ret(0)

    optimizeModule(ref module)
    Swag.require(runOnce(ref module, 0, [10]).value == 1)
    Swag.require(runOnce(ref module, 0, [7]).value == 0)
    let result = runOnce(ref module, 2, [1, 0])
    Swag.require(result.status == .Trapped and result.trap == .DivideByZero and result.position == 77)
}

// Writes `if a < b { side }`, where `side` gives a new value to a variable that holds `a`.
func addShortBranch(module: *IrModule, name: string, op: IrOp)
{
    var b      = IrWriter.start(module, name, .I64, [.I64, .I64])
    let result = b.value(.I64)
    let side   = b.addBlock()
    let after  = b.addBlock()
    b.copy(result, 0)
    b.branch(b.op(.LtS, .I64, 0, 1), side, after)
    b.begin(side)
    b.copy(result, b.op(op, .I64, 1, 0))
    b.jump(after)
    b.begin(after)
    b.ret(result)
}

#test
{
    // A short side becomes a selection, unless it reads memory or can trap.
    var module: IrModule
    addShortBranch(ref module, "sum", .Add)
    addShortBranch(ref module, "load", .Load)
    addShortBranch(ref module, "divide", .DivS)
    var fast = module
    optimizeModule(ref fast, .Fast)
    Swag.require(countOf(ref fast, 0, .Select) == 0)

    optimizeModule(ref module)
    const Expected = """
        func sum(v0: I64, v1: I64)->I64
        {
            b0:
                v2 = LtS.I64 v0, v1
                v3 = Add.I64 v1, v0
                v4 = Select.I64 v2 ? v3 : v0
                Return.I64 v4
        }

        """
    requireFunction(ref module, 0, Expected)
    Swag.require(countOf(ref module, 1, .Select) == 0)
    Swag.require(countOf(ref module, 2, .Select) == 0)
    Swag.require(runOnce(ref module, 0, [1, 2]).value == 3)
    Swag.require(runOnce(ref module, 0, [2, 1]).value == 2)
    Swag.require(runOnce(ref module, 2, [0, 5]).status == .Trapped)
    Swag.require(runOnce(ref module, 2, [5, 0]).value == 5)
}

#test
{
    // Both sides exchange two variables: each selection reads what they were before.
    var module: IrModule
    var b     = IrWriter.start(ref module, "exchange", .I64, [.I64, .I64])
    let x     = b.value(.I64)
    let y     = b.value(.I64)
    let yes   = b.addBlock()
    let no    = b.addBlock()
    let after = b.addBlock()
    b.copy(x, 0)
    b.copy(y, 1)
    b.branch(b.op(.LtS, .I64, 0, 1), yes, no)
    b.begin(yes)
    let saved = b.value(.I64)
    b.copy(saved, x)
    b.copy(x, y)
    b.copy(y, saved)
    b.jump(after)
    b.begin(no)
    b.copy(x, b.op(.Add, .I64, x, y))
    b.jump(after)
    b.begin(after)
    b.ret(b.op(.Sub, .I64, x, y))

    optimizeModule(ref module)
    Swag.require(module.functions[0].blocks.count == 1)
    Swag.require(runOnce(ref module, 0, [3, 10]).value == 7)
    Swag.require(runOnce(ref module, 0, [10, 3]).value == 10)
}

#test
{
    // A long chain of branches ends, and still counts right.
    const Length = 2000
    var module: IrModule
    var b     = IrWriter.start(ref module, "chain", .I64, [.I64])
    let count = b.value(.I64)
    b.copy(count, b.integer(.I64, 0))
    for i in Length
    {
        let side = b.addBlock()
        let next = b.addBlock()
        b.branch(b.op(.LtS, .I64, b.integer(.I64, cast(s64, i)), 0), side, next)
        b.begin(side)
        b.copy(count, b.op(.Add, .I64, count, b.integer(.I64, 1)))
        b.jump(next)
        b.begin(next)
    }

    b.ret(count)
    optimizeModule(ref module)
    Swag.require(module.functions[0].blocks.count == 1)
    Swag.require(runOnce(ref module, 0, [700]).value == 700)
}

#test
{
    // Random programs do the same thing once optimized.
    const Levels: [2] OptimizationLevel = [.Fast, .Full]
    for seed in 200
    {
        for level in Levels
        {
            if not checkRandomModule(seed, level)
            {
                Console.println(seed)
                Swag.require(false)
            }
        }
    }
}

// Writes a function of three parameters that calls itself, then its result merged with something by `odd` or `even`.
//
// `Nop` returns the call alone. The second call of `both` stays.
private func addRecursion(module: *IrModule, odd, even: IrOp, type: IrType, both: bool)
{
    var b    = IrWriter.start(module, "walk", type, [.I32, type, type])
    let stop = b.addBlock()
    let next = b.addBlock()
    b.branch(b.op(.Eq, .I32, 0, b.integer(.I32, 0)), stop, next)
    b.begin(stop)
    b.ret(b.op(.Sub, type, 1, 2))

    b.begin(next)
    let sides = [b.addBlock(), b.addBlock()]
    let bit   = b.op(.And, .I32, 0, b.integer(.I32, 1))
    b.branch(b.op(.Ne, .I32, bit, b.integer(.I32, 0)), sides[0], sides[1])
    for side, i in sides
    {
        b.begin(side)
        let op   = i ? even : odd
        let less = b.op(.Sub, .I32, 0, b.integer(.I32, 1))
        var x    = b.op(.Add, type, b.op(.Mul, type, 1, b.integer(type, 5)), 2)
        if both
        {
            x = b.op(.Xor, type, x, b.call(.Call, type, 0, [b.op(.ShrU, .I32, 0, b.integer(.I32, 1)), 2, 1]))
        }

        // The parameters change places.
        let found = b.call(.Call, type, 0, [less, 2, b.op(.Add, type, 1, b.integer(type, 3))])
        b.ret(op == .Nop ? found : b.op(op, type, i ? x : found, i ? found : x))
    }
}

#test
{
    // A call whose result is returned, alone or merged with something, becomes a loop.
    const Merges: [7] IrOp = [.Nop, .Add, .Mul, .And, .Or, .Xor, .Sub]
    for type in [IrType.I8, .I32, .I64]
    {
        for odd in Merges
        {
            for even in Merges
            {
                for both in [false, true]
                {
                    var source: IrModule
                    addRecursion(ref source, odd, even, type, both)
                    Swag.require(verifyModule(ref source).isValid())
                    var module = source
                    optimizeSafely(ref module)

                    let isMerged = odd != .Nop and even != .Nop and odd != even
                    let isLoop   = odd != .Sub and even != .Sub and not isMerged and not both
                    Swag.require(not isLoop or countOf(ref module, 0, .Call) == 0)

                    let program = expect JitProgram.compile(ref module)
                    #[Swag.CallingConvention(.C)]
                    alias Walk = func(u32, u64, u64)->u64
                    for n in 13_u32
                    {
                        let args   = [cast(u64, n), 0x5A & maskOf(type), 0x33]
                        let wanted = runOnce(ref source, 0, args)
                        Swag.require(wanted.isFinished())
                        Swag.require(runOnce(ref module, 0, args).value == wanted.value)
                        Swag.require(cast(Walk, program.address(0))(n, args[1], args[2]) & maskOf(type) == wanted.value)
                    }
                }
            }
        }
    }
}

#test
{
    // `(32 - x) & 31` is `-x & 31` only while something holds what `x` was.
    for isWritten in [false, true]
    {
        var module: IrModule
        var b     = IrWriter.start(ref module, "masked", .I64, [.I64])
        let first = b.addBlock()
        let other = b.addBlock()
        let after = b.addBlock()
        let left  = b.op(.Sub, .I64, b.integer(.I64, 32), 0)
        b.branch(b.op(.LtS, .I64, 0, b.integer(.I64, 100)), first, other)
        b.begin(other)
        b.copy(0, b.integer(.I64, 5))
        b.jump(first)
        b.begin(first)
        if isWritten
        {
            b.copy(0, b.integer(.I64, 7))
        }

        b.jump(after)
        b.begin(after)
        b.ret(b.op(.Add, .I64, b.op(.And, .I64, left, b.integer(.I64, 31)), 0))
        let source = module
        for level in [OptimizationLevel.Fast, .Full]
        {
            var copy = source
            optimizeModule(ref copy, level)
            for input in [0_u64, 3, 5, 100, 1000]
            {
                Swag.require(runOnce(ref copy, 0, [input]).value == runOnce(ref source, 0, [input]).value)
            }
        }
    }
}

// Small functions that call each other through a rare path are still copied in their callers, those of the
// cycle included.
#test
{
    var module: IrModule

    // append -> grow -> reserve -> append
    for name, f in ["grow", "append", "reserve"]
    {
        var b    = IrWriter.start(ref module, name, .I64, [.I64])
        let rare = b.addBlock()
        let end  = b.addBlock()
        b.branch(b.op(.LtU, .I64, 0, b.integer(.I64, f == 2 ? 50 : 100)), rare, end)
        b.begin(rare)
        b.ret(b.call(.Call, .I64, f == 0 ? 2_u32 : f == 1 ? 0_u32 : 1_u32, [b.op(.Add, .I64, 0, b.integer(.I64, 30))]))
        b.begin(end)
        b.ret(b.op(.Mul, .I64, 0, b.integer(.I64, cast(s64, f) + 3)))
        module.functions[f].isInlined = f != 2
        module.functions[f].isKept    = f == 2
    }

    var b = IrWriter.start(ref module, "main", .I64, [.I64])
    b.ret(b.call(.Call, .I64, 1, [0]))
    let original = module
    optimizeSafely(ref module)
    for index in [1_u32, 3]
    {
        for ref inst in module.functions[index].code
        {
            Swag.require(inst.op != .Call or inst.a == 2)
        }
    }

    for value in [0_u64, 25, 49, 60, 99, 100, 1000]
    {
        Swag.require(runOnce(ref module, 3, [value]).value == runOnce(ref original, 3, [value]).value)
    }
}

#test
{
    // The context of the thread is looked for once until another call, and not at all when nothing uses it.
    var module:     IrModule
    var signatures: Signatures
    var optimizer:  Optimizer
    var other = IrWriter.start(ref module, "other", .Void)
    other.emit({op: .Return, type: .Void, dst: NoValue, a: NoValue})
    var find = IrWriter.start(ref module, "find", .I64)
    find.ret(find.integer(.I64, 0))
    find.function().findsContext = true

    var b     = IrWriter.start(ref module, "caller", .I64, [.I64])
    let left  = b.addBlock()
    let end   = b.addBlock()
    let first = b.call(.Call, .I64, 1)
    b.store(.I64, first, 0)
    let second = b.call(.Call, .I64, 1)
    b.branch(b.op(.Ne, .I64, first, second), end, left)
    b.begin(left)
    let third = b.call(.Call, .I64, 1)
    discard b.call(.Call, .Void, 0)
    let fourth = b.call(.Call, .I64, 1)
    b.store(.I64, fourth, third)
    b.jump(end)
    b.begin(end)
    discard b.call(.Call, .I64, 1)
    let last = b.call(.Call, .I64, 1)
    b.ret(last)
    optimizer.graph.build(b.function())
    optimizer.webs.definitions.build(b.function(), ref optimizer.graph)
    signatures.start(ref module)
    optimizer.numbers.run(ref module, b.function(), ref optimizer.graph, ref optimizer.webs.definitions, ref signatures)
    optimizer.deadCode.run(ref module, b.function())
    optimizer.deadCode.compact(b.function())
    const Expected = """
        func caller(v0: I64)->I64
        {
            b0:
                v1 = Call.I64 find()
                Store.I64 [v1], v0
                Jump b1
            b1:
                Call other()
                v2 = Call.I64 find()
                Store.I64 [v2], v1
                Jump b2
            b2:
                v3 = Call.I64 find()
                Return.I64 v3
        }

        """
    requireFunction(ref module, 2, Expected)
}

#test
{
    var module:    IrModule
    var optimizer: Optimizer
    var find = IrWriter.start(ref module, "find", .I64)
    find.ret(find.integer(.I64, 0))
    find.function().findsContext = true

    var b = IrWriter.start(ref module, "caller", .I64, [.I64])
    discard b.call(.Call, .I64, 0)
    b.ret(0)
    optimizer.deadCode.run(ref module, b.function())
    Swag.require(b.function().code.count == 1)
}

#test
{
    // A function that asks to be copied stays one when it calls others and is long, except in a loop.
    for isInLoop in [false, true]
    {
        var module: IrModule
        var other = IrWriter.start(ref module, "other", .Void)
        other.function().isKept = true
        other.store(.I64, other.integer(.I64, 4096), other.integer(.I64, 1))
        other.emit({op: .Return, type: .Void, dst: NoValue, a: NoValue})

        var long = IrWriter.start(ref module, "long", .I64, [.I64])
        long.function().isInlined = true
        var value = 0_u32
        for i in 30
        {
            value = long.op(.Mul, .I64, value, long.op(.Xor, .I64, value, long.integer(.I64, i + 3)))
        }

        discard long.call(.Call, .Void, 0)
        long.ret(value)

        // Two calls: the copy of the only one would replace the function.
        var b    = IrWriter.start(ref module, "main", .I64, [.I64])
        let x    = b.value(.I64)
        let loop = b.addBlock()
        let end  = b.addBlock()
        b.copy(x, b.integer(.I64, 0))
        if not isInLoop
        {
            b.copy(x, b.call(.Call, .I64, 1, [0]))
            b.copy(x, b.call(.Call, .I64, 1, [x]))
        }

        b.jump(loop)
        b.begin(loop)
        if isInLoop
        {
            b.copy(x, b.call(.Call, .I64, 1, [x]))
            b.copy(x, b.call(.Call, .I64, 1, [x]))
        }

        b.copy(0, b.op(.Sub, .I64, 0, b.integer(.I64, 1)))
        b.branch(b.op(.LtS, .I64, b.integer(.I64, 0), 0), loop, end)
        b.begin(end)
        b.ret(x)
        optimizeModule(ref module)
        Swag.require((countOf(ref module, 2, .Mul) == 0) != isInLoop)
    }
}

#test
{
    // The address of a variable is never null, but an address that comes from elsewhere can be.
    for op in [IrOp.Eq, .Ne]
    {
        var module: IrModule
        var b = IrWriter.start(ref module, "own", .I8, [.I64])
        b.ret(b.op(op, .I64, b.op(.SlotAddress, .I64, b.slot(8)), b.integer(.I64, 0)))
        var c = IrWriter.start(ref module, "other", .I8, [.I64])
        c.ret(c.op(op, .I64, 0, c.integer(.I64, 0)))
        optimizeModule(ref module)
        let code = ref module.functions[0].code
        Swag.require(code.count == 2 and code[0].op == .Const and code[0].imm == (op == .Ne ? 1_u64 : 0_u64))
        Swag.require(module.functions[1].code.count > 2)
    }
}

// A selection above a loop takes a constant value if the loop has a single guarded entry.
#test
{
    for hasOtherEntry in [false, true]
    {
        var module:     IrModule
        var signatures: Signatures
        var optimizer:  Optimizer
        var b       = IrWriter.start(ref module, "guardedMask", .I64, [.I64, .I8])
        let loop    = b.addBlock()
        let other   = b.addBlock()
        let done    = b.addBlock()
        let zero    = b.integer(.I64, 0)
        let mask    = b.op(.Select, .I64, zero, b.integer(.I64, -1), imm: 1)
        let counter = b.value(.I64)
        let result  = b.value(.I64)
        b.copy(counter, zero)
        b.branch(1, loop, other)
        b.begin(other)
        if hasOtherEntry
        {
            b.jump(loop)
        }
        else
        {
            b.ret(0)
        }

        b.begin(loop)
        let kept = b.op(.And, .I64, 0, mask)
        b.copy(result, b.op(.Add, .I64, kept, counter))
        b.copy(counter, b.op(.Add, .I64, counter, b.integer(.I64, 1)))
        b.branch(b.op(.LtU, .I64, counter, b.integer(.I64, 4)), loop, done)
        b.begin(done)
        b.ret(result)

        optimizer.graph.build(b.function())
        optimizer.webs.definitions.build(b.function(), ref optimizer.graph)
        signatures.start(ref module)
        optimizer.numbers.run(ref module, b.function(), ref optimizer.graph, ref optimizer.webs.definitions, ref signatures, learnsGuardedMasks: true)
        optimizer.deadCode.run(ref module, b.function())
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(countOf(ref module, 0, .And) == (hasOtherEntry ? 1 : 0))
        Swag.require(runOnce(ref module, 0, [73_u64, 1]).value == 3)
        Swag.require(runOnce(ref module, 0, [73_u64, 0]).value == (hasOtherEntry ? 76 : 73))
    }
}
