#global private

using Core

#test
{
    enum Case { Loop, Outside, Double, TooLarge, NotLocal, Recursive }
    for kind in Case
    {
        var module: IrModule
        var caller = IrWriter.start(ref module, "caller", .I64, [.I64])
        if kind == .Recursive
        {
            let recursive = caller.addBlock()
            let start     = caller.addBlock()
            caller.branch(caller.op(.Eq, .I64, 0, caller.integer(.I64, 0)), recursive, start)
            caller.begin(recursive)
            caller.ret(caller.call(.Call, .I64, 0, [caller.integer(.I64, 1)]))
            caller.begin(start)
        }

        if kind == .Outside
        {
            caller.ret(caller.call(.Call, .I64, 1, [0]))
        }
        else
        {
            let result  = caller.value(.I64)
            let counter = caller.value(.I64)
            let loop    = caller.addBlock()
            let done    = caller.addBlock()
            caller.copy(result, 0)
            caller.copy(counter, caller.integer(.I64, 0))
            caller.jump(loop)
            caller.begin(loop)
            var value = caller.call(.Call, .I64, 1, [0])
            if kind == .Double
            {
                value = caller.call(.Call, .I64, 1, [value])
            }

            caller.copy(result, value)
            caller.nextTurnBelow(counter, 3, loop, done)
            caller.ret(result)
        }

        var callee = IrWriter.start(ref module, "callee", .I64, [.I64])
        callee.function().isLocal = kind != .NotLocal
        var value = 0_u32
        for _ in kind == .TooLarge ? 1001 : 500
        {
            value = callee.op(.Add, .I64, value, 0)
        }

        callee.ret(value)
        let inputs = [0_u64, 1, 7, 0x1234]
        var expected: [4] u64
        for input, i in inputs
        {
            let execution = runOnce(ref module, 0, [input])
            Swag.require(execution.isFinished())
            expected[i] = execution.value
        }

        var calls, links: CallOrder
        var copies:       CycleCopies
        var names:        ModuleNames
        var inliner:      Inliner
        var reads:        Array!{u32}
        names.read(ref module)
        calls.build(ref module, ref names)
        links.build(ref module, ref names, hasAddresses: true)
        copies.start(ref module, ref calls)
        let changed = inliner.run(ref module, 0, ref calls, ref links, ref copies, ref reads)
        Swag.require(changed == (kind == .Loop))
        var expectedCalls = 1_u32
        if kind == .Loop
        {
            expectedCalls = 0
        }
        else if kind == .Double or kind == .Recursive
        {
            expectedCalls = 2
        }

        Swag.require(countOf(ref module, 0, .Call) == expectedCalls)
        for input, i in inputs
        {
            let execution = runOnce(ref module, 0, [input])
            Swag.require(execution.isFinished())
            Swag.require(execution.value == expected[i])
        }
    }
}
