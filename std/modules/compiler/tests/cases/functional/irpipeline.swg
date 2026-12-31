#global #[Swag.StrictSafety]
#global private

// Checks that a random program does the same thing once optimized, in the interpreter and in the
// JIT, as its original form in the reference interpreter of the tests.
private func checkPipeline(seed: u64, level: OptimizationLevel)->bool
{
    var fuzzer = IrFuzzer{size: 60}
    fuzzer.build(seed)
    let source = ref fuzzer.builder.module
    if not verifyModule(source).isValid()
    {
        return false
    }

    var module = deref source
    optimizeModule(ref module, level)
    return verifyModule(ref module).isValid() and checkModule(ref module, source)
}

#test
{
    for seed in 200
    {
        Swag.require(checkPipeline(seed, .Fast))
        Swag.require(checkPipeline(seed, .Full))
    }
}
