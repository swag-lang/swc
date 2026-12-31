#global #[Swag.StrictSafety]
#global private

using Core

// Adds a function that calls the ones in `callees` and adds `value` to the sum of their results.
func addSum(module: *IrModule, name: string, callees: [..] const u32, value: s64)
{
    var b   = IrWriter.start(module, name, .I64)
    var sum = b.integer(.I64, value)
    for callee in callees
    {
        sum = b.op(.Add, .I64, sum, b.call(.Call, .I64, callee))
    }

    b.ret(sum)
}

// Returns the names of the functions of `module`, in order.
func namesOf(module: *const IrModule)->String
{
    var result: String
    for ref function in module.functions
    {
        result.appendFormat("% ", function.name)
    }

    return result
}

#test
{
    var module: IrModule
    addSum(ref module, "unused", [2], 1)
    addSum(ref module, "main", [5, 2], 2)
    addSum(ref module, "shared", [], 4)
    addSum(ref module, "ping", [4], 8)
    addSum(ref module, "pong", [3, 0], 16)
    addSum(ref module, "leaf", [2], 32)
    let source = module
    let moved  = removeUnusedFunctions(ref module, [1])
    Swag.require(namesOf(ref module) == "main shared leaf ")
    Swag.require(moved.toSlice() == [NoValue, 0, 1, NoValue, NoValue, 2])
    Swag.require(verifyModule(ref module).isValid())
    var before = IrInterpreter{module: ref source}
    var after  = IrInterpreter{module: ref module}
    let wanted = before.run(1, [])
    let found  = after.run(0, [])
    Swag.require(wanted == 42 and found == 42)

    // Nothing more leaves, and the code is not touched.
    let again = removeUnusedFunctions(ref module, [0])
    Swag.require(again.toSlice() == [0, 1, 2])

    // The calls to small functions are gone, and the functions with them.
    optimizeModule(ref module, .Full)
    let last = removeUnusedFunctions(ref module, [0])
    Swag.require(last.toSlice() == [0, NoValue, NoValue])
    Swag.require(module.functions.count == 1)
}

#test
{
    // An address in the code or in the data keeps a function, and what it calls.
    var module: IrModule
    addSum(ref module, "unused", [], 1)
    addSum(ref module, "called", [], 2)
    addSum(ref module, "stored", [1], 4)
    addSum(ref module, "taken", [], 8)
    var b = IrWriter.start(ref module, "main", .I64)
    b.ret(b.call(.CallIndirect, .I64, b.op(.FuncAddress, .I64, 3)))
    module.data.resize(16)
    module.relocations.add(IrRelocation{0, true, 2})
    module.relocations.add(IrRelocation{8, false, 0})

    let moved = removeUnusedFunctions(ref module, [4])
    Swag.require(moved.toSlice() == [NoValue, 0, 1, 2, 3])
    Swag.require(namesOf(ref module) == "called stored taken main ")
    Swag.require(module.relocations[0].target == 1 and module.relocations[1].target == 0)
    Swag.require(verifyModule(ref module).isValid())
    let variant = compileVariant(ref module, 0)
    Swag.require(variant.call(3, 0, 0, 0, 0) == 8)
}

#test
{
    // A long chain is followed without recursion, and a whole module can leave.
    const Count = 20_000_u32
    var module: IrModule
    for i in Count
    {
        addSum(ref module, "link", i + 1 < Count ? [i + 1] : [], 1)
    }

    let whole = removeUnusedFunctions(ref module, [0])
    Swag.require(whole[Count - 1] == Count - 1)
    let half = removeUnusedFunctions(ref module, [Count / 2])
    Swag.require(module.functions.count == Count / 2 and half[Count / 2] == 0)
    let none = removeUnusedFunctions(ref module, [])
    Swag.require(module.functions.count == 0 and none.count == Count / 2)
}

// Random programs do the same without the functions that their last one does not reach.
#test
{
    var removed: u64
    for seed in 0_u64 until 300
    {
        var fuzzer = IrFuzzer{size: 12}
        fuzzer.build(seed)
        var module = fuzzer.builder.module
        let source = module
        discard removeUnusedFunctions(ref module, [cast(u32, module.functions.count - 1)])
        optimizeModule(ref module, .Full)
        discard removeUnusedFunctions(ref module, [cast(u32, module.functions.count - 1)])
        removed += source.functions.count - module.functions.count
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(checkModule(ref module, ref source))
    }

    Swag.require(removed != 0)
}
