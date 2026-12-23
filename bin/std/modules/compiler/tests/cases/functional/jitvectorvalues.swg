#global private
#global #[Swag.Safety(.Overflow, false)]     // The numbers wrap

using Core

// Vectors that stay in registers, where the front end puts them in memory.

func optimizedCopy(module: *const IrModule)->IrModule
{
    var result = deref module
    optimizeModule(ref result, .Full)
    Swag.require(verifyModule(ref result).isValid())
    return result
}

func countOps(function: *const IrFunction, op: IrOp)->u32
{
    var count = 0_u32
    for ref inst in function.code where inst.op == op
    {
        count += 1
    }

    return count
}

// Random work gives the same result in the interpreter, optimized or not, and as machine code.
#test
{
    for seed in seedCount(40)
    {
        Swag.require(checkVectorValues(seed))
    }
}

// An operation on lanes of a stack variable needs no memory at all.
#test
{
    var module: IrModule
    var b       = IrWriter.start(ref module, "f", .I64, [.I64])
    let first   = b.op(.SlotAddress, .I64, b.slot(16, 16))
    let second  = b.op(.SlotAddress, .I64, b.slot(16, 16))
    b.store(.I64, first, 0)
    b.store(.I64, first, 0, 8)
    b.emit({op: .Vector, type: .I32, dst: NoValue, a: second, b: first, imm: first, detail: vectorDetail(.Add, false)})
    b.ret(b.op(.Load, .I64, second, imm: 8))

    let result = optimizedCopy(ref module)
    let f      = ref result.functions[0]
    Swag.require(countOps(f, .Vector) == 0 and countOps(f, .Store) == 0 and countOps(f, .Load) == 0)
    Swag.require(countOps(f, .Packed) != 0)
}

// A read across two lanes, or an address that goes elsewhere, keeps the variable in memory.
#test
{
    for isShared in [false, true]
    {
        var module: IrModule
        var b      = IrWriter.start(ref module, "f", .I64, [.I64])
        let first  = b.op(.SlotAddress, .I64, b.slot(16, 16))
        let second = b.op(.SlotAddress, .I64, b.slot(16, 16))
        b.store(.I64, first, 0)
        b.store(.I64, first, 0, 8)
        b.emit({op: .Vector, type: .I32, dst: NoValue, a: second, b: first, imm: first, detail: vectorDetail(.Add, false)})
        if isShared
        {
            b.store(.I64, 0, second)
            b.ret(b.op(.Load, .I64, second, imm: 8))
        }
        else
        {
            b.ret(b.op(.Load, .I64, second, imm: 4))
        }

        let result = optimizedCopy(ref module)
        var stores = 0_u32
        for ref inst in result.functions[0].code where inst.op == .Store and inst.type == .V128
        {
            stores += 1
        }

        Swag.require(stores == 1)
    }
}

// What a constant holds is known when nothing can change it, and only then.
#test
{
    for isFixed in 2_u32
    {
        var module: IrModule
        module.data.resize(16)
        module.data[0] = 3
        module.data[8] = 3
        var b       = IrWriter.start(ref module, "f", .I64, [.I64])
        let slot    = b.op(.SlotAddress, .I64, b.slot(16, 16))
        let address = b.value(.I64)
        b.store(.I64, slot, 0)
        b.store(.I64, slot, 0, 8)
        b.emit({op: .GlobalAddress, type: .I64, dst: address, detail: isFixed})
        b.emit({op: .Vector, type: .I64, dst: NoValue, a: slot, b: slot, imm: address, detail: vectorDetail(.Add, false)})
        b.ret(b.op(.Load, .I64, slot))
        let result = optimizedCopy(ref module)
        Swag.require(countOps(ref result.functions[0], .Load) == 1 - isFixed)
    }
}

// The copy of a vector is a value too, but not the one of another variable of the same size.
#test
{
    for isVector in 2_u32
    {
        var module: IrModule
        var b    = IrWriter.start(ref module, "f", .Void, [.I64, .I64])
        let slot = b.op(.SlotAddress, .I64, b.slot(32, 16))
        b.emit({op: .MemCopy, dst: NoValue, a: slot, b: 0, imm: 32, detail: isVector})
        b.emit({op: .MemCopy, dst: NoValue, a: 1, b: slot, imm: 32, detail: isVector})
        b.retVoid()
        let result = optimizedCopy(ref module)
        let f      = ref result.functions[0]
        Swag.require(countOps(f, .MemCopy) == (isVector ? 0_u32 : 2))
        Swag.require(countOps(f, .Load) == isVector and countOps(f, .Store) == isVector)
    }
}
