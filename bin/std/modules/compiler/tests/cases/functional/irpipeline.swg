#global private

using Core

// Checks that a random program does the same thing once optimized, in the interpreter and in the
// JIT, as its original form in the reference interpreter of the tests.
private func checkPipeline(seed: u64, level: OptimizationLevel)->bool
{
    var fuzzer = IrFuzzer{size: 60}
    fuzzer.build(seed)
    let module = ref fuzzer.builder.module
    let main   = cast(u32, module.functions.count - 1)

    var wanted: [FuzzInputs.count] u64
    var traps:  [FuzzInputs.count] u32
    for i in FuzzInputs.count
    {
        var reference = IrInterpreter{module: module}
        wanted[i] = reference.run(main, inputsOf(i))
        traps[i]  = reference.trap
        if traps[i] == GaveUp
        {
            return true
        }
    }

    if not verifyModule(module).isValid()
    {
        return false
    }

    optimizeModule(module, level)
    if not verifyModule(module).isValid()
    {
        return false
    }

    for v in VariantCount
    {
        let variant = compileVariant(module, v)
        for i in FuzzInputs.count
        {
            let args   = inputsOf(i)
            let result = variant.call(main, args[0], args[1], args[2], args[3])
            let trap   = variant.program.trap()
            if (trap.reason != .None) != (traps[i] != NoValue) or result != wanted[i]
            {
                return false
            }
        }
    }

    return true
}

#test
{
    for seed in 200
    {
        Swag.require(checkPipeline(seed, .Fast))
        Swag.require(checkPipeline(seed, .Full))
    }
}
