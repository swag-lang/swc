#global private

using Core

// Properties that no single program shows: the C++ compiler lost each of them once.

// Optimizes `module` with `optimizer`, and returns it as text.
private func optimizedText(optimizer: *Optimizer, module: *IrModule)->String
{
    optimizer.calls.build(module)
    for function in optimizer.calls.order
    {
        optimizer.optimizeFunction(module, function, .Full)
    }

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
