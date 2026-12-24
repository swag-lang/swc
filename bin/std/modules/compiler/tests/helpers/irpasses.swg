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
