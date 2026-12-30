#global private

// The first byte is ready before the loop. Each following byte is
// fetched before checking the next destination position.
private func canAppend(source, capacity: u64, escapes = false, skip = 0_s64)->bool
{
    var module: IrModule
    var b        = IrWriter.start(ref module, "append", .I64, [.I64])
    let from     = b.op(.GlobalAddress, .I64, imm: source)
    let into     = b.op(.GlobalAddress, .I64, imm: 64)
    let index    = b.value(.I64)
    let position = b.value(.I64)
    let byte     = b.value(.I8)
    let one      = b.integer(.I64, 1)
    let length   = b.integer(.I64, 16)
    let end      = b.integer(.I64, 32)
    let header   = b.addBlock()
    let next     = b.addBlock()
    let done     = b.addBlock()
    let stop     = b.addBlock()
    b.copy(index, b.integer(.I64, skip))
    b.copy(position, 0)
    b.copy(byte, b.integer(.I8, 42))
    b.branch(b.op(.LeU, .I64, end, position), stop, header)
    b.begin(header)
    b.store(.I8, b.op(.Add, .I64, into, position), byte)
    b.emit({op: .Add, type: .I64, dst: position, a: position, b: one})
    b.emit({op: .Add, type: .I64, dst: index, a: index, b: one})
    b.branch(b.op(.LtU, .I64, index, length), next, done)
    b.begin(next)
    b.emit({op: .Load, type: .I8, dst: byte, a: b.op(.Add, .I64, from, index)})
    b.branch(b.op(.LeU, .I64, end, position), stop, header)
    b.begin(done)
    b.ret(escapes ? index : position)
    b.begin(stop)
    b.trap(.Bounds)

    var graph: FlowGraph
    graph.build(ref module.functions[0])
    graph.findLoops()
    var appends: CheckedAppend
    let places  = [KeptPlace{16, 16}, KeptPlace{64, capacity}]
    let changed = appends.run(ref module.functions[0], ref graph, places)
    Swag.require(countOf(ref module, 0, .MemCopy) == (changed ? 1 : 0))
    return changed
}

#test
{
    Swag.require(canAppend(16, 32))
    Swag.require(not canAppend(16, 31))
    Swag.require(not canAppend(64, 32))
    Swag.require(not canAppend(16, 32, escapes: true))
    Swag.require(not canAppend(16, 32, skip: 1))
}
