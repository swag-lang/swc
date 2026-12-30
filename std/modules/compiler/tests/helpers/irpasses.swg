#global internal

using Core

// Checks that a module is valid, and shows it otherwise.
func requireValid(module: *const IrModule, caller = #callerlocation)
{
    let check = verifyModule(module)
    if not check.isValid()
    {
        Swag.panic(Format.toString("%\n%", check.message, printModule(module)), caller)
    }
}

// Checks that a module that a number gave does in every variant what interpreting it does, and tells the number otherwise.
func requireRight(module: *const IrModule, seed: u64, caller = #callerlocation) => requireAlike(module, module, seed, caller)

// Checks that a module that a number gave does what `reference` does in every variant, and tells the number otherwise.
func requireAlike(module, reference: *const IrModule, seed: u64, caller = #callerlocation)
{
    Swag.require(checkModule(module, reference), Format.toString("seed %", seed).toString(), caller)
}

// Does the same for what a module does in every variant, once it is improved as much as possible.
func requireOptimized(module: *IrModule, reference: *const IrModule, seed: u64, caller = #callerlocation)
{
    optimizeModule(module, .Full)
    Swag.require(checkModule(module, reference), Format.toString("optimized seed %", seed).toString(), caller)
}

// Improves a module as much as possible, and checks it before and after.
func optimizeSafely(module: *IrModule, caller = #callerlocation)
{
    requireValid(module, caller)
    optimizeModule(module, .Full)
    requireValid(module, caller)
}

// Returns the graph of a function, with its loops.
func loopsOf(function: *IrFunction)->FlowGraph
{
    var result: FlowGraph
    result.build(function)
    result.findLoops()
    return result
}

// Returns the module that a seed gave once optimized, which must do what it did as it was written.
func optimizedLike(source: *const IrModule, seed: u64, caller = #callerlocation)->IrModule
{
    var module = deref source
    optimizeSafely(ref module, caller)
    Swag.require(checkModule(source) and checkModule(ref module, source), Format.toString("seed %", seed).toString(), caller)
    return module
}

// Checks the text of function `index`, and that it still is valid.
func requireFunction(module: *const IrModule, index: u32, expected: string)
{
    requireValid(module)

    var found = printFunction(module, index)
    if found.toString() != expected
    {
        Console.println(found)
        Swag.require(false)
    }
}

// Returns how many instructions of function `index` do `op`.
func countOf(module: *const IrModule, index: u32, op: IrOp)->u32
{
    var count = 0_u32
    for ref inst in module.functions[index].code where inst.op == op
    {
        count += 1
    }

    return count
}

// Returns how many places in memory `block` reads.
func countLoads(function: *const IrFunction, block: u32)->u32
{
    let range = function.blocks[block]
    var count = 0_u32
    for ref inst in function.code[range.first until range.first + range.count] where inst.op == .Load
    {
        count += 1
    }

    return count
}

// Runs the packer of lanes alone on the first function of `module`.
func packLanes(module: *IrModule)->bool
{
    var graph: FlowGraph
    graph.build(ref module.functions[0])
    graph.findLoops()
    var packer: LanePacker
    return packer.run(ref module.functions[0], [], ref graph)
}

// Returns the instructions of the machine that a function becomes.
func bodyOf(module: *const IrModule, index = 0_u32)->X64.Body
{
    var result: X64.Body
    result.build(module, index)
    return result
}

// Returns the number of loops of the first function of `module` whose machine code works on vectors.
func countVectorLoops(module: *const IrModule)->u64
{
    let body = bodyOf(module)
    return body.vectorLoops.count
}
