#global internal

using Core

// Keeps the tests of a program with errors that nothing wrong is reached from, so that the others still run.
//
// The functions that are not used any more leave the module, and those whose code is not whole with them.
func keepWholeTests(lowered: *LoweredProgram)
{
    let module = ref lowered.module
    var broken: Array!{bool}
    broken.resize(module.functions.count)
    for function in lowered.broken
    {
        broken[function] = true
    }

    // Each turn goes one call further.
    var isAgain = true
    while isAgain
    {
        isAgain = false
        for ref function, i in module.functions where not broken[i]
        {
            for ref inst in function.code where (inst.op == .Call or inst.op == .FuncAddress) and broken[inst.a]
            {
                broken[i] = true
                isAgain   = true
                break
            }
        }
    }

    let entries = #move lowered.entries
    var kept: Array!{u32}
    for entry in entries where not broken[entry.function]
    {
        lowered.entries.add(entry)
        kept.add(entry.function)
    }

    // The data can hold the address of a function that is not whole.
    for i in module.functions.count where broken[i]
    {
        let function = ref module.functions[i]
        var builder  = Semantic.FunctionBuilder{}
        builder.start(function.name, .Void)
        builder.trap(.Unreachable)
        builder.finish()
        function.code   = #move builder.target.code
        function.blocks = #move builder.target.blocks
    }

    // What asks whether to run the tests has no entry.
    if lowered.testGuard != NoValue
    {
        kept.add(lowered.testGuard)
    }

    lowered.forgetProofs()
    let moved = removeUnusedFunctions(module, kept.toSlice())
    lowered.testGuard = lowered.testGuard == NoValue ? NoValue : moved[lowered.testGuard]
    for ref entry in lowered.entries
    {
        entry.function = moved[entry.function]
    }
}
