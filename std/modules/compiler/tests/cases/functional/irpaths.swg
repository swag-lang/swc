#global #[Swag.StrictSafety]
#global private

using Core

// Gives every way through the few bits that the conditions read.
private func inputsOf(i: u64)->[4] u64 => [i & 3, i >> 2 & 3, (i * 5 + 1) >> 1 & 3, (i * 7) >> 2 & 3]

// Checks that a function of [[buildPaths]] gives the same results once optimized, whatever the path.
private func checkPaths(seed: u64, level: OptimizationLevel)->bool
{
    var module: IrModule
    buildPaths(ref module, seed)
    if not verifyModule(ref module).isValid()
    {
        return false
    }

    const Inputs = 24
    var wanted: [Inputs] u64
    for i in Inputs
    {
        var reference = IrInterpreter{module: ref module}
        wanted[i] = reference.run(0, inputsOf(i))
    }

    optimizeModule(ref module, level)
    if not verifyModule(ref module).isValid()
    {
        return false
    }

    let program = compileVariant(ref module, cast(u32, seed % VariantCount))
    for i in Inputs
    {
        let x = inputsOf(i)
        if program.call(0, x[0], x[1], x[2], x[3]) != wanted[i]
        {
            return false
        }
    }

    return true
}

// Variables that only some paths write, with the same few constants.
#test
{
    for seed in seedCount(1500)
    {
        Swag.require(checkPaths(seed, .Full), Format.toString("seed %", seed).toString())
        Swag.require(checkPaths(seed, .Fast), Format.toString("seed %", seed).toString())
    }
}

// A narrow constant with bits beyond its type on a path that a jump skips, and a constant that a selection
// reads before the only way that writes it.
#test
{
    Swag.require(checkPaths(17187, .Full))
    Swag.require(checkPaths(22312, .Full))
}
