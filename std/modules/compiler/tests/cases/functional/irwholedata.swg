#global private

using Core

// Writes a function that reads the first value of the data by its own address, writes it by the start of all the data, or
// the other way round, and reads it again.
func addAccesses(module: *IrModule, startsWhole: bool)
{
    var b     = IrWriter.start(module, "access", .I64, [.I64])
    let first = b.value(.I64)
    let other = b.value(.I64)
    b.emit({op: .GlobalAddress, type: .I64, dst: first, a: startsWhole ? WholeData : NoValue})
    b.emit({op: .GlobalAddress, type: .I64, dst: other, a: startsWhole ? NoValue : WholeData})
    let before = b.op(.Load, .I64, first)
    b.store(.I64, other, 0)
    let after = b.op(.Load, .I64, first)
    b.ret(b.op(.Sub, .I64, before, after))
}

// The two addresses are equal, but only one of them can move with the variable: none stands for the other. A write through
// one is still seen by the reads through the other.
#test
{
    for startsWhole in [false, true]
    {
        var module: IrModule
        module.data.resize(8)
        addAccesses(ref module, startsWhole)
        optimizeModule(ref module, .Full)
        var whole, plain, loads: u32
        for ref inst in module.functions[0].code
        {
            if inst.op == .GlobalAddress
            {
                whole += inst.a == WholeData ? 1 : 0
                plain += inst.a == WholeData ? 0 : 1
            }

            loads += inst.op == .Load ? 1 : 0
        }

        Swag.require(whole == 1 and plain == 1)
        Swag.require(loads == 2)
    }
}
