#global private

using Core

enum Callee
{
    Reads      // It reads what its first parameter points to
    Computes   // It only compares it
    Writes
    Keeps      // It writes the address where the second parameter points to
}

// Writes a function that receives the address of a variable, then one that calls it between a store and a load.
func writeCaller(callee: Callee)->IrModule
{
    var module: IrModule
    var used = IrWriter.start(ref module, "used", .I64, [.I64, .I64])
    module.functions[used.index].isKept = true
    switch callee
    {
    case .Reads:
        used.store(.I64, 1, used.integer(.I64, 5))
        used.ret(used.op(.Load, .I64, 0))

    case .Computes:
        used.store(.I64, 1, used.integer(.I64, 5))
        used.ret(used.op(.ExtendU, .I64, used.op(.Eq, .I64, 0, 1)))

    case .Writes:
        used.store(.I64, 0, used.op(.Load, .I64, 1))
        used.ret(used.integer(.I64, 3))

    case .Keeps:
        used.store(.I64, 1, 0)
        used.ret(used.integer(.I64, 3))
    }

    var b = IrWriter.start(ref module, "main", .I64, [.I64, .I64])
    let own   = b.op(.SlotAddress, .I64, b.slot(8))
    let other = b.op(.SlotAddress, .I64, b.slot(8))
    b.store(.I64, own, 0)
    b.store(.I64, other, 1)
    let result = b.call(.Call, .I64, used.index, [own, other])
    if callee == .Keeps
    {
        b.store(.I64, b.op(.Load, .I64, other), b.integer(.I64, 11))
    }

    b.ret(b.op(.Add, .I64, b.op(.Mul, .I64, result, b.integer(.I64, 100)), b.op(.Load, .I64, own)))
    return module
}

// A call that does not keep the address of a variable, nor writes there, leaves what the variable holds.
#test
{
    for callee in Callee
    {
        let source = writeCaller(callee)
        Swag.require(verifyModule(ref source).isValid(), verifyModule(ref source).message)
        var module = source
        optimizeModule(ref module)
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)

        const Loads:  [4] u32 = [0, 0, 1, 2]
        const Stores: [4] u32 = [1, 0, 2, 3]
        let main = 1_u32
        Swag.require(countOf(ref module, main, .Load) == Loads[cast(u32, callee)], Format.toString("%", callee).toString())
        Swag.require(countOf(ref module, main, .Store) == Stores[cast(u32, callee)], Format.toString("%", callee).toString())
        Swag.require(runOnce(ref module, main, [7, 9]).value == runOnce(ref source, main, [7, 9]).value)
    }
}
