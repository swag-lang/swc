#global private

using Core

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
