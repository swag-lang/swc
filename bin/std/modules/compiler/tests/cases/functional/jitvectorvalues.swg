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

// A constant that an inner loop holds in a register keeps all its bytes in memory during the calls around.
#test
{
    for type in [IrType.V128, .V256]
    {
        for hasCall in [false, true]
        {
            for bits in [0xFFFF_FFFF_FFFF_FFFF_u64, 3, 0x8000_0000, 0x1234_5678_9ABC_DEF0]
            {
                for count in [1_u32, 6, 20]
                {
                    let source = buildSpilledConstants(type, hasCall, bits, count)
                    Swag.require(verifyModule(ref source).isValid())
                    var interpreter: Interpreter
                    requireLoaded(ref interpreter, ref source)
                    let wanted = interpreter.call(1, [5, 77])
                    Swag.require(wanted.isFinished())
                    for v in VariantCount
                    {
                        let program = compileVariant(ref source, v)
                        Swag.require(program.call(1, 5, 77, 0, 0) == wanted.value, Format.toString("% % % %", type, hasCall, bits, count).toString())
                    }
                }
            }
        }
    }
}

// Writes two loops, one in the other, that mix each of `count` vectors with a constant of its own.
func buildSpilledConstants(type: IrType, hasCall: bool, bits: u64, count: u32)->IrModule
{
    var module: IrModule
    var leaf = IrWriter.start(ref module, "leaf", .I64, [.I64])
    leaf.ret(leaf.op(.Mul, .I64, 0, leaf.integer(.I64, 31)))

    var b     = IrWriter.start(ref module, "main", .I64, [.I64, .I64])
    let loop  = b.addBlock()
    let inner = b.addBlock()
    let after = b.addBlock()
    let end   = b.addBlock()
    let turn  = b.value(.I64)
    let from  = b.op(.SlotAddress, .I64, b.slot(sizeOf(type), 16))
    for k in sizeOf(type) / 8
    {
        b.store(.I64, from, b.op(.Mul, .I64, 1, b.integer(.I64, k * 977 + 3)), k * 8)
    }

    var constants, sums: Array!{u32}
    for i in count
    {
        constants.add(b.op(.Const, type, imm: bits - #wrap i))
        sums.add(b.value(type))
        b.copy(sums[i], b.op(.Load, type, from))
    }

    b.jump(loop)
    b.begin(loop)
    if hasCall
    {
        b.copy(1, b.call(.Call, .I64, 0, [1]))
    }

    b.copy(turn, b.integer(.I64, 4))
    b.jump(inner)
    b.begin(inner)
    for i in count
    {
        let mixed = b.value(type)
        b.emit({op: .Packed, type: type, dst: mixed, a: sums[i], b: constants[i], imm: sums[i], detail: packedDetail(.Add, .I32, type == .V256)})
        b.copy(sums[i], mixed)
    }

    b.copy(turn, b.op(.Sub, .I64, turn, b.integer(.I64, 1)))
    b.branch(b.op(.Ne, .I64, turn, b.integer(.I64, 0)), inner, after)
    b.begin(after)
    b.copy(0, b.op(.Sub, .I64, 0, b.integer(.I64, 1)))
    b.branch(b.op(.Ne, .I64, 0, b.integer(.I64, 0)), loop, end)
    b.begin(end)
    var hash = 1_u32
    for i in count
    {
        b.store(type, from, sums[i])
        for k in sizeOf(type) / 8
        {
            hash = b.op(.Add, .I64, b.op(.Mul, .I64, hash, b.integer(.I64, 31)), b.op(.Load, .I64, from, imm: k * 8))
        }
    }

    b.ret(hash)
    return module
}
