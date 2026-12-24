#global private

using Core

// Comparisons of the order of two values, `(y < x) - (x < y)`, with a constant.

// Writes a function that tells what `op` says of the order of its two arguments and of `limit`.
func buildOrder(type: IrType, less, op: IrOp, limit: s64, isLeft, isTwin: bool)->IrModule
{
    var module: IrModule
    var b       = IrWriter.start(ref module, "f", .I64, [.I64, .I64, .I64, .I64])
    let isFloat = less == .LtF
    let x       = isFloat ? b.op(.BitCast, .F64, 0) : type == .I64 ? 0_u32 : b.op(.Truncate, type, 0)
    let y       = isFloat ? b.op(.BitCast, .F64, 1) : type == .I64 ? 1_u32 : b.op(.Truncate, type, 1)
    let above   = b.op(.ExtendU, .I32, b.op(less, type, y, x))
    let below   = b.op(.ExtendU, .I32, isTwin ? b.op(less, type, x, y) : b.op(less, type, y, y))
    let order   = b.op(.Sub, .I32, above, below)
    let bound   = b.integer(.I32, limit)
    b.ret(b.op(.ExtendU, .I64, isLeft ? b.op(op, .I32, bound, order) : b.op(op, .I32, order, bound)))
    return module
}

func hasOrder(module: *const IrModule)->bool
{
    for ref inst in module.functions[0].code where inst.op == .Sub
    {
        return true
    }

    return false
}

#test
{
    const Tests:  [6] IrOp   = [.Eq, .Ne, .LtS, .LeS, .LtU, .LeU]
    const Orders: [3] IrOp   = [.LtS, .LtU, .LtF]
    const Types:  [3] IrType = [.I8, .I32, .I64]
    const Values: [4] u64    = [0, 5, 0x7FFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FFFE]
    for less in Orders
    {
        for type in Types where less != .LtF or type == .I8
        {
            for op in Tests
            {
                for limit in -2_s64 to 2
                {
                    for isLeft in [false, true]
                    {
                        let source = buildOrder(less == .LtF ? .F64 : type, less, op, limit, isLeft, true)
                        var module = source
                        optimizeModule(ref module, .Full)
                        Swag.require(verifyModule(ref module).isValid())
                        Swag.require(less == .LtF or not hasOrder(ref module))
                        var plain, better: Interpreter
                        requireLoaded(ref plain, ref source)
                        requireLoaded(ref better, ref module)
                        let compiled = compileVariant(ref module, 0)
                        for x in Values
                        {
                            for y in Values
                            {
                                // The last two are not numbers as floats.
                                let wanted = plain.call(0, [x, y, 0, 0]).value
                                Swag.require(better.call(0, [x, y, 0, 0]).value == wanted)
                                Swag.require(compiled.call(0, x, y, 0, 0) == wanted)
                            }
                        }
                    }
                }
            }
        }
    }
}

// Two comparisons that are not the opposite of each other tell no order.
#test
{
    var module = buildOrder(.I32, .LtS, .LtS, 1, false, false)
    optimizeModule(ref module, .Full)
    let compiled = compileVariant(ref module, 0)
    Swag.require(compiled.call(0, 5, 3, 0, 0) == 0 and compiled.call(0, 3, 5, 0, 0) == 1)
}
