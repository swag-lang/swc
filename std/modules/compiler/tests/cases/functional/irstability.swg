#global private

using Core

// Properties that no single program shows: each of them has been lost once.

// Optimizes `module` with `optimizer`, and returns it as text.
private func optimizedText(optimizer: *Optimizer, module: *IrModule)->String
{
    optimizer.optimize(module, .Full)
    return printModule(module)
}

#test
{
    // The result depends on the program alone, not on what the same optimizer did before.
    const Programs = 40
    var first:  [Programs] IrFuzzer
    var second: [Programs] IrFuzzer
    for seed in Programs
    {
        first[seed].build(seed)
        second[seed].build(seed)
    }

    var reused: Optimizer
    for seed in Programs
    {
        optimizeModule(ref first[seed].builder.module)
        let wanted = printModule(ref first[seed].builder.module)
        Swag.require(optimizedText(ref reused, ref second[seed].builder.module) == wanted)
    }
}

#test
{
    // A long chain of tests ends, on a bounded stack, with every test still there.
    const Tests = 3000
    var module: IrModule
    var b = IrWriter.start(ref module, "chain", .I64, [.I64, .I64, .I64, .I64])
    for i in Tests
    {
        let equal = b.op(.Eq, .I64, 0, b.integer(.I64, i * 3))
        let yes   = b.addBlock()
        let no    = b.addBlock()
        b.branch(equal, yes, no)
        b.begin(yes)
        b.ret(b.integer(.I64, i + 7))
        b.begin(no)
    }

    b.ret(b.integer(.I64, -1))
    Swag.require(verifyModule(ref module).isValid())
    optimizeModule(ref module)
    Swag.require(verifyModule(ref module).isValid())
    for v in VariantCount
    {
        let program = compileVariant(ref module, v)
        Swag.require(program.call(0, 0, 0, 0, 0) == 7)
        Swag.require(program.call(0, (Tests - 1) * 3, 0, 0, 0) == Tests + 6)
        Swag.require(program.call(0, 4, 0, 0, 0) == Swag.U64.Max)
    }
}

#test
{
    // Functions that reach each other, by calls and by addresses, give one result whatever the threads do.
    const Count = 600_u32
    var wanted: String
    for workers in [1_u32, 4, 8]
    {
        var module: IrModule
        for i in Count
        {
            // Two functions out of three call the others of the ring; the third is small, and takes an address.
            var b    = IrWriter.start(ref module, "ring", .I64, [.I64])
            let next = (i + 1) % Count
            if i % 3 == 0
            {
                b.ret(b.op(.Add, .I64, b.op(.FuncAddress, .I64, next), 0))
                continue
            }

            let more = b.addBlock()
            let done = b.addBlock()
            b.branch(b.op(.Ne, .I64, 0, b.integer(.I64, 0)), more, done)
            b.begin(more)
            let less  = b.op(.Sub, .I64, 0, b.integer(.I64, 1))
            let one   = b.call(.Call, .I64, next, [less])
            let two   = b.call(.Call, .I64, (i * 7 + 2) % Count, [b.integer(.I64, i % 5)])
            let three = b.call(.CallIndirect, .I64, b.op(.FuncAddress, .I64, (i * 5 + 1) % Count), [less])
            b.ret(b.op(.Xor, .I64, b.op(.Mul, .I64, one, two), three))
            b.begin(done)
            b.ret(b.integer(.I64, i))
        }

        let check = verifyModule(ref module)
        Swag.require(check.isValid(), check.message.toString())
        optimizeModule(ref module, .Full, workers)
        Swag.require(verifyModule(ref module).isValid())
        let text = printModule(ref module)
        if workers == 1
        {
            wanted = text
        }

        Swag.require(text == wanted)
    }
}

#test
{
    // `large` copies the first code of `back`, which calls it, so the calls of this code become its own. It comes
    // after `leaf`, that only `back` calls, although it is the one with the most work.
    var module: IrModule
    var large = IrWriter.start(ref module, "large", .I64, [.I64])
    var value = large.call(.Call, .I64, 1, [0])
    for _ in 100
    {
        value = large.op(.Xor, .I64, value, 0)
    }

    large.ret(value)
    var back = IrWriter.start(ref module, "back", .I64, [.I64])
    back.function().isInlined = true
    back.ret(back.call(.Call, .I64, 0, [back.call(.Call, .I64, 2, [0])]))
    var leaf = IrWriter.start(ref module, "leaf", .I64, [.I64])
    leaf.ret(leaf.op(.Add, .I64, 0, 0))

    var calls, links: CallOrder
    var copies:       CycleCopies
    var queue:        FunctionQueue
    var names:        ModuleNames
    names.read(ref module)
    calls.build(ref module, ref names)
    links.build(ref module, ref names, hasAddresses: true)
    copies.start(ref module, ref calls)
    queue.start(ref module, ref calls, ref links, ref copies)
    Swag.require(queue.next(NoValue) == 2)
}
