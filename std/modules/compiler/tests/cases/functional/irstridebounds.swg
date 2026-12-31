#global #[Swag.StrictSafety]
#global private

// The inner loop reads two columns. One stride varies with the input,
// the other is a fixed offset of sixteen bytes between records.
func writeColumns(module: *IrModule, growth: s64, compare: IrOp)->u32
{
    var b     = IrWriter.start(module, "columns", .I64, [.I64, .I64, .I64, .I64])
    let table = b.op(.SlotAddress, .I64, b.slot(256))
    for i in 32_u32
    {
        b.store(.I64, table, b.op(.Add, .I64, i & 3, b.integer(.I64, cast(s64, i))), i * 8)
    }

    let zero   = b.integer(.I64, 0)
    let one    = b.integer(.I64, 1)
    let four   = b.integer(.I64, 4)
    let eight  = b.integer(.I64, 8)
    let shift  = b.integer(.I64, growth)
    let stride = b.op(.Add, .I64, one, b.op(.And, .I64, 0, one))
    let width  = b.value(.I64)
    let i      = b.value(.I64)
    let sum    = b.value(.I64)
    b.copy(width, one)
    b.copy(sum, zero)

    let outer = b.addBlock()
    let inner = b.addBlock()
    let next  = b.addBlock()
    let done  = b.addBlock()
    b.jump(outer)
    b.begin(outer)
    b.copy(i, zero)
    b.jump(inner)
    b.begin(inner)
    let product = b.op(.Mul, .I64, i, stride)
    let x       = b.op(.Load, .I64, b.op(.Add, .I64, table, b.op(.Shl, .I64, product, four)))
    let y       = b.op(.Load, .I64, b.op(.Add, .I64, table, b.op(.Shl, .I64, i, four)))
    b.copy(sum, b.op(.Add, .I64, sum, b.op(.Xor, .I64, x, y)))
    let grown = b.op(.Add, .I64, i, one)
    b.copy(i, grown)
    b.branch(b.op(compare, .I64, grown, width), inner, next)
    b.begin(next)
    let doubled = b.op(.Shl, .I64, width, shift)
    b.copy(width, doubled)
    b.branch(b.op(compare, .I64, doubled, eight), outer, done)
    b.begin(done)
    b.ret(sum)
    return grown
}

// A large shift can put the scaled limit past the end of the range.
// Keep the original test when the bound cannot exclude that.
#test
{
    for compare in [IrOp.LtS, .LtU]
    {
        for growth in [1_s64, 62]
        {
            var source:  IrModule
            let grown  = writeColumns(ref source, growth, compare)
            var module = source
            let f      = ref module.functions[0]
            var graph:   FlowGraph
            var indices: IndexSimplifier
            var strides: StrideReducer
            graph.build(f)
            graph.findLoops()
            Swag.require(strides.run(f, ref graph, ref indices))
            Swag.require(verifyModule(ref module).isValid())
            var kept = false
            for inst in f.code where inst.op == compare and inst.a == grown
            {
                kept = true
            }

            Swag.require(kept == (growth == 62))
            Swag.require(checkModule(ref module, ref source))
        }
    }
}

// An invariant base and a shared address of four fields can advance
// together. A record base selected inside the loop cannot.
func writeRecords(module: *IrModule, fields: u32, moving, useIndex: bool)
{
    var b     = IrWriter.start(module, "records", .I64, [.I64, .I64, .I64, .I64])
    let table = b.op(.SlotAddress, .I64, b.slot(256))
    for i in 32_u32
    {
        b.store(.I64, table, b.op(.Add, .I64, i & 3, b.integer(.I64, cast(s64, i))), i * 8)
    }

    let one  = b.integer(.I64, 1)
    let five = b.integer(.I64, 5)
    let end  = b.integer(.I64, 7)
    let i    = b.value(.I64)
    let sum  = b.value(.I64)
    b.copy(i, one)
    b.copy(sum, 0)
    let loop = b.addBlock()
    let done = b.addBlock()
    b.jump(loop)
    b.begin(loop)
    var base = table
    if moving
    {
        base = b.op(.Add, .I64, table, b.op(.Shl, .I64, b.op(.And, .I64, i, one), five))
    }

    if useIndex
    {
        b.copy(sum, b.op(.Add, .I64, sum, i))
    }

    let record = b.op(.Add, .I64, base, b.op(.Shl, .I64, i, five))
    for field in fields
    {
        let value = b.op(.Load, .I64, record, NoValue, field * 8)
        b.copy(sum, b.op(.Xor, .I64, sum, value))
    }

    let next = b.op(.Add, .I64, i, one)
    b.copy(i, next)
    b.branch(b.op(.LtU, .I64, next, end), loop, done)
    b.begin(done)
    b.ret(sum)
}

#test
{
    for useIndex in [false, true]
    {
        for fields in [3_u32, 4]
        {
            for moving in [false, true]
            {
                var source: IrModule
                writeRecords(ref source, fields, moving, useIndex)
                var module = source
                let f      = ref module.functions[0]
                var graph:   FlowGraph
                var indices: IndexSimplifier
                var strides: StrideReducer
                graph.build(f)
                graph.findLoops()
                Swag.require(strides.run(f, ref graph, ref indices) == (fields == 4 and not moving))
                Swag.require(verifyModule(ref module).isValid())
                Swag.require(checkModule(ref module, ref source))
            }
        }
    }
}
