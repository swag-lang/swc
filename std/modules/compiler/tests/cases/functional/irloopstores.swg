#global private
#global #[Swag.Safety(.Overflow, false)]

using Core

// What a loop reads again at each turn although it only writes elsewhere.

private enum Written
{
    Nothing
    Other       // Another variable
    Same        // The variable that the load reads, at another place
    Field       // The next eight bytes of each sixteen-byte record
    Overlap     // One byte in common with the field that the loop reads
    Both        // Two stores to the same table, one of them to the field that is read
    Unknown     // An address that comes from a parameter
    Called      // A function that has the address
}

// Writes `for i in 20 { item = table[at]; sum = sum * 31 + item + i; <write> }`, where `at` does not change.
private func buildLoads(module: *IrModule, written: Written, isNested: bool)
{
    var callee = IrWriter.start(module, "change", .Void, [.I64])
    callee.store(.I64, 0, callee.integer(.I64, 77), 8)
    callee.retVoid()
    module.functions[0].isKept = true

    var b     = IrWriter.start(module, "loads", .I64, [.I64, .I64, .I64, .I64])
    let table = b.op(.SlotAddress, .I64, b.slot(64))
    let other = b.op(.SlotAddress, .I64, b.slot(64))
    for i in 8_u64
    {
        b.store(.I64, table, b.op(.Mul, .I64, 0, b.integer(.I64, cast(s64, i) * 2 + 1)), i * 8)
        b.store(.I64, other, 1, i * 8)
    }

    // Either variable can be the one that the last address is in.
    let place = b.value(.I64)
    b.copy(place, table)
    let second = b.addBlock()
    let ready  = b.addBlock()
    b.branch(b.op(.LtS, .I64, 2, b.integer(.I64, 0)), second, ready)
    b.begin(second)
    b.copy(place, other)
    b.jump(ready)
    b.begin(ready)
    let records = written == .Field or written == .Overlap or written == .Both
    let mask    = b.integer(.I64, records ? 3 : 7)
    let stride  = b.integer(.I64, records ? 16 : 8)
    let at      = b.op(.Mul, .I64, b.op(.And, .I64, 3, mask), stride)
    let index   = b.value(.I64)
    let sum     = b.value(.I64)
    b.copy(index, b.integer(.I64, 0))
    b.copy(sum, b.integer(.I64, 5))
    let outer = b.addBlock()
    let loop  = b.addBlock()
    let next  = b.addBlock()
    let done  = b.addBlock()
    let round = b.value(.I64)
    b.copy(round, b.integer(.I64, 0))
    b.jump(outer)
    b.begin(outer)
    b.copy(index, b.integer(.I64, 0))
    b.jump(loop)
    b.begin(loop)
    let item = b.op(.Load, .I64, b.op(.Add, .I64, table, at))
    b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 31)), b.op(.Xor, .I64, item, index)))
    let moved = b.op(.Mul, .I64, b.op(.And, .I64, index, mask), stride)
    if not isNested
    {
        addWrite(ref b, written, table, other, place, moved, sum)
    }

    b.copy(index, b.op(.Add, .I64, index, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, index, b.integer(.I64, 20)), loop, next)
    b.begin(next)
    if isNested
    {
        addWrite(ref b, written, table, other, place, moved, sum)
    }

    b.copy(round, b.op(.Add, .I64, round, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, round, b.integer(.I64, 9)), outer, done)
    b.begin(done)
    for i in 8_u64
    {
        b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 7)), b.op(.Load, .I64, table, imm: i * 8)))
        b.copy(sum, b.op(.Xor, .I64, sum, b.op(.Load, .I64, other, imm: i * 8)))
    }

    b.ret(sum)
}

private func addWrite(b: *IrWriter, written: Written, table, other, place, moved, sum: u32)
{
    switch written
    {
    case .Nothing:
        break

    case .Other:
        b.store(.I64, b.op(.Add, .I64, other, moved), sum)

    case .Same:
        b.store(.I64, b.op(.Add, .I64, table, moved), sum)

    case .Field, .Overlap, .Both:
        let address = b.op(.Add, .I64, table, moved)
        b.store(.I64, address, sum, written == .Overlap ? 7 : 8)
        if written == .Both
        {
            b.store(.I64, address, sum)
        }

    case .Unknown:
        b.store(.I64, b.op(.Add, .I64, place, moved), sum)

    case .Called:
        discard b.call(.Call, .Void, 0, [table])
    }
}

// Returns how many loads the inner loop contains.
private func loadsInInner(function: *IrFunction)->u32
{
    var graph: FlowGraph
    graph.build(function)
    graph.findLoops()
    var result: u32
    for ref block, i in function.blocks where graph.loopOf[i] != NoValue and graph.loops[graph.loopOf[i]].parent != NoValue
    {
        for at in block.first until block.first + block.count where function.code[at].op == .Load
        {
            result += 1
        }
    }

    return result
}

#test
{
    for written in Written
    {
        for isNested in [false, true]
        {
            var source: IrModule
            buildLoads(ref source, written, isNested)
            let place = Format.toString("% %", written, isNested)
            let check = verifyModule(ref source)
            Swag.require(check.isValid(), check.message.toString())
            var module   = source
            let function = ref module.functions[1]
            var graph: FlowGraph
            graph.build(function)
            graph.findLoops()
            var mover: LoopInvariantMover
            discard mover.run(function, [], ref graph)
            Swag.require(verifyModule(ref module).isValid(), place.toString())

            // The load leaves the inner loop unless this one can change what it reads.
            let canChange = written == .Same or
                            written == .Overlap or
                            written == .Both or
                            written == .Unknown or
                            written == .Called
            Swag.require(loadsInInner(function) == (canChange and not isNested ? 1_u32 : 0), place.toString())
            Swag.require(checkModule(ref module, ref source), place.toString())
            optimizeModule(ref module, .Full)
            Swag.require(checkModule(ref module, ref source), place.toString())
        }
    }
}
