#global internal

using Core

// Checks the text of function `index`, and that it still is valid.
func requireFunction(module: *const IrModule, index: u32, expected: string)
{
    let check = verifyModule(module)
    if not check.isValid()
    {
        Console.println(check.message)
        Swag.require(false)
    }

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

// Returns the number of loops of the first function of `module` whose machine code works on vectors.
func countVectorLoops(module: *const IrModule)->u64
{
    var body: X64.Body
    body.build(module, 0)
    return body.vectorLoops.count
}
