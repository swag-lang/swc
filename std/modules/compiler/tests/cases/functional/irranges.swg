#global private

using Core

// Writes a function of a count and a float: calls, then nested loops that add to the float and can end
// in two ways, then a call and a loop with a call inside, whose result also needs the float.
private func addLoops(module: *IrModule, type: IrType, hasCall: bool)->u32
{
    var b      = IrWriter.start(module, "loops", .F64, [.I64, type])
    let outer  = b.addBlock()
    let inner  = b.addBlock()
    let next   = b.addBlock()
    let early  = b.addBlock()
    let normal = b.addBlock()
    let again  = b.addBlock()
    let end    = b.addBlock()
    let i      = b.value(.I64)
    let j      = b.value(.I64)
    let sum    = b.value(type)
    let add    = type == .F64 ? IrOp.AddF : .Add
    let mul    = type == .F64 ? IrOp.MulF : .Mul

    func work(b: *IrWriter, hasCall: bool, type: IrType, value: u32)->u32
    {
        return hasCall ? b.call(.Call, type, 0, [value]) : value
    }

    b.copy(sum, work(ref b, hasCall, type, 1))
    b.copy(i, b.integer(.I64, 0))
    b.jump(outer)

    b.begin(outer)
    b.copy(j, b.integer(.I64, 0))
    b.jump(inner)

    b.begin(inner)
    b.copy(sum, b.op(add, type, b.op(mul, type, sum, 1), 1))
    b.copy(j, b.op(.Add, .I64, j, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, j, 0), inner, next)

    b.begin(next)
    b.copy(i, b.op(.Add, .I64, i, b.integer(.I64, 1)))
    let isDone = b.addBlock()
    b.branch(b.op(.Eq, .I64, i, b.integer(.I64, 3)), early, isDone)
    b.begin(isDone)
    b.branch(b.op(.LtU, .I64, i, 0), outer, normal)

    b.begin(early)
    b.copy(sum, b.op(add, type, sum, work(ref b, hasCall, type, sum)))
    b.jump(end)

    b.begin(normal)
    b.copy(i, b.integer(.I64, 0))
    b.jump(again)

    b.begin(again)
    b.copy(sum, b.op(add, type, sum, work(ref b, hasCall, type, sum)))
    b.copy(i, b.op(.Add, .I64, i, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, i, 0), again, end)

    b.begin(end)
    b.ret(type == .F64 ? sum : b.op(.IntToFloatS, .F64, sum))
    return b.index
}

// Returns the number of values of type `type` that `function` writes.
private func countValues(function: *const IrFunction, type: IrType)->u32
{
    var count = 0_u32
    for it in function.values where it == type
    {
        count += 1
    }

    return count
}

#test
{
    // Loops without calls update a copy of the float, and nothing else changes.
    for type in [IrType.F64, .I64]
    {
        for hasCall in [false, true]
        {
            var module: IrModule
            var b = IrWriter.start(ref module, "work", type, [type])
            b.ret(b.op(type == .F64 ? .AddF : .Add, type, 0, 0))
            module.functions[0].isKept = true
            let index    = addLoops(ref module, type, hasCall)
            let original = module
            let function = ref module.functions[index]

            var cfg:    CfgSimplifier
            var graph:  FlowGraph
            var ranges: RangeSplitter
            discard cfg.run(function)
            graph.build(function)
            graph.findLoops()
            let isSplit = ranges.run(function, ref graph)
            Swag.require(isSplit == (hasCall and type == .F64))
            Swag.require(verifyModule(ref module).isValid())
            let added = countValues(function, type) - countValues(ref original.functions[index], type)
            Swag.require(added == (isSplit ? 1_u32 : 0))

            var optimized = original
            optimizeModule(ref optimized)
            Swag.require(verifyModule(ref optimized).isValid())
            for count in 1_u64 until 7
            {
                let seed     = type == .F64 ? cast #bit(u64, 1.125_f64) : 5
                let expected = runOnce(ref original, index, [count, seed]).value
                Swag.require(runOnce(ref module, index, [count, seed]).value == expected)
                Swag.require(runOnce(ref optimized, index, [count, seed]).value == expected)
            }
        }
    }
}

// A float that a call replaces on another path covers this call all the same, so the loop has its copy.
#test
{
    var module: IrModule
    var b = IrWriter.start(ref module, "work", .F64, [.F64])
    b.ret(b.op(.AddF, .F64, 0, 0))
    module.functions[0].isKept = true

    b = IrWriter.start(ref module, "loops", .F64, [.I64, .F64])
    let rare = b.addBlock()
    let loop = b.addBlock()
    let end  = b.addBlock()
    let i    = b.value(.I64)
    let sum  = b.value(.F64)
    b.copy(sum, 1)
    b.copy(i, b.integer(.I64, 0))
    b.branch(b.op(.Eq, .I64, 0, b.integer(.I64, 3)), rare, loop)
    b.begin(rare)
    b.copy(sum, b.call(.Call, .F64, 0, [sum]))
    b.jump(loop)
    b.begin(loop)
    b.copy(sum, b.op(.AddF, .F64, b.op(.MulF, .F64, sum, 1), 1))
    b.copy(i, b.op(.Add, .I64, i, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, i, 0), loop, end)
    b.begin(end)
    b.ret(sum)

    let original = module
    let function = ref module.functions[1]
    var graph:  FlowGraph
    var ranges: RangeSplitter
    graph.build(function)
    graph.findLoops()
    Swag.require(ranges.run(function, ref graph) and verifyModule(ref module).isValid())
    for count in 1_u64 until 6
    {
        let seed = cast #bit(u64, 1.125_f64)
        Swag.require(runOnce(ref module, 1, [count, seed]).value == runOnce(ref original, 1, [count, seed]).value)
    }
}
