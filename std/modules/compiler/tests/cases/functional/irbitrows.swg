#global private

using Core

// Four independent shift counts, including the greatest and the two ends of a byte.
func makeRows(b: *IrBuilder, reduce: IrOp, extra = false, variable = false, changeMask = false)
{
    discard b.begin("reduce", .I64, [.I64, .I64, .I64, .I64])
    var result = NoValue
    var kept   = NoValue
    for count, i in [1_u64, 8, 15, 63]
    {
        let step = variable and i == 2 ? 3_u32 : b.constant(.I64, count)
        var a    = b.binary(.Shl, .I64, 0, step)
        var c    = b.binary(.ShrU, .I64, 1, step)
        if i == 0
        {
            kept = a
        }

        for j in 4
        {
            let mask = changeMask and j == 2 ? 0_u32 : 2
            a = b.binary(.Xor, .I64, b.binary(.Shl, .I64, a, step), mask)
            c = b.binary(.And, .I64, 3, b.binary(.ShrU, .I64, c, step))
        }

        let term = b.binary(.Or, .I64, a, c)
        result = i == 0 ? term : b.binary(reduce, .I64, result, term)
    }

    b.ret(.I64, extra ? b.binary(.Sub, .I64, result, kept) : result)
}

func shiftsIn(f: *IrFunction, op: IrVector)->u32
{
    var n: u32
    for inst in f.code where inst.op == .Packed and vectorOpOf(inst.detail) == op
    {
        n += 1
    }

    return n
}

// Include the conventions where all vector registers spill.
#test
{
    var dice = IrDice{239}
    for op in [IrOp.Or, .Xor, .Add, .And]
    {
        var b: IrBuilder
        makeRows(ref b, op)
        let plain    = compileVariant(ref b.module, 0)
        var packer: BitRows
        var dead:   DeadCodeEliminator
        let function = ref b.module.functions[0]
        Swag.require(packer.run(function))
        dead.run(ref b.module, function)
        dead.compact(function)
        Swag.require(verifyModule(ref b.module).isValid(), verifyModule(ref b.module).message)

        // The first shift, two shifts to build a mask and one by four strides.
        Swag.require(shiftsIn(function, .ShiftEachLeft) == 4)
        Swag.require(shiftsIn(function, .ShiftEachU) == 4)
        for v in VariantCount
        {
            let packed = compileVariant(ref b.module, v)
            for _ in 256
            {
                let x = dice.next()
                let y = dice.next()
                let z = dice.next()
                let w = dice.next()
                Swag.require(packed.call(0, x, y, z, w) == plain.call(0, x, y, z, w))
            }
        }
    }
}

// A scalar result needed elsewhere would duplicate the computation. A
// variable count might exceed the lane width, where the shifts disagree.
#test
{
    for extra in [false, true]
    {
        var b: IrBuilder
        makeRows(ref b, .Or, extra: extra, variable: not extra)
        var packer: BitRows
        Swag.require(not packer.run(ref b.module.functions[0]))
    }
}

// A change of mask interrupts one recurrence but leaves the other intact.
#test
{
    var b: IrBuilder
    makeRows(ref b, .Or, changeMask: true)
    var packer: BitRows
    var dead:   DeadCodeEliminator
    let function = ref b.module.functions[0]
    Swag.require(packer.run(function))
    dead.run(ref b.module, function)
    dead.compact(function)
    Swag.require(shiftsIn(function, .ShiftEachLeft) == 5)
    Swag.require(shiftsIn(function, .ShiftEachU) == 4)
}
