#global private

using Core

// Tells what stands between the last computation of an address and its use.
private enum AddressShape
{
    Plain
    Unscaled         // The index is a number of bytes
    SharedScale      // The loop carries a scaled index instead of the address
    StoredBelow      // The access after the loop is a store
    OtherIndex       // Something writes the index before the use, which keeps the address
    OtherSum         // One of the definitions is another sum
    ChangedScale     // The unscaled index changes after computing the offset
    Escaping         // The address itself is needed
}

private const FirstKept = AddressShape.OtherIndex

// Writes `while a[i] < limit { i += 1 }` with its test at both ends, then an access to `a[i]`.
//
// The parameters are the array and the limit.
private func addSearch(module: *IrModule, shape: AddressShape)
{
    var b       = IrWriter.start(module, "search", .I64, [.I64, .I64])
    let loop    = b.addBlock()
    let end     = b.addBlock()
    let index   = b.value(.I64)
    let address = b.value(.I64)
    let one     = b.integer(.I64, shape == .Unscaled ? 8 : 1)
    let three   = b.integer(.I64, 3)

    func computeAddress(b: *IrWriter, shape: AddressShape, address, index, three: u32, isOther: bool)
    {
        let scaled = shape == .Unscaled ? index : b.op(.Shl, .I64, index, three)
        b.emit({op: .Add, type: .I64, dst: address, a: 0, b: scaled})
        if isOther
        {
            b.emit({op: .Add, type: .I64, dst: address, a: address, b: b.integer(.I64, 0)})
        }
    }

    if shape == .SharedScale or shape == .ChangedScale
    {
        let start  = b.integer(.I64, 0)
        let bytes  = b.op(.Shl, .I64, start, three)
        let scaled = b.value(.I64)
        b.copy(index, start)
        b.copy(scaled, bytes)
        b.branch(b.op(.LtU, .I64, b.op(.Load, .I64, b.op(.Add, .I64, 0, scaled)), 1), loop, end)
        b.begin(loop)
        b.copy(index, b.op(.Add, .I64, index, one))
        b.emit({op: .Shl, type: .I64, dst: scaled, a: index, b: three})
        b.branch(b.op(.LtU, .I64, b.op(.Load, .I64, b.op(.Add, .I64, 0, scaled)), 1), loop, end)
        b.begin(end)
        if shape == .ChangedScale
        {
            b.copy(index, b.op(.Add, .I64, index, one))
        }

        let cell = b.op(.Load, .I64, b.op(.Add, .I64, 0, scaled))
        b.ret(b.op(.Add, .I64, cell, index))
        return
    }

    b.copy(index, b.integer(.I64, 0))
    computeAddress(ref b, shape, address, index, three, false)
    b.branch(b.op(.LtU, .I64, b.op(.Load, .I64, address), 1), loop, end)

    b.begin(loop)
    b.copy(index, b.op(.Add, .I64, index, one))
    computeAddress(ref b, shape, address, index, three, shape == .OtherSum)
    b.branch(b.op(.LtU, .I64, b.op(.Load, .I64, address), 1), loop, end)

    b.begin(end)
    if shape == .OtherIndex
    {
        b.copy(index, b.op(.Add, .I64, index, one))
    }

    if shape == .StoredBelow
    {
        b.store(.I64, address, index)
    }

    let result = b.op(.Load, .I64, address)
    b.ret(shape == .Escaping ? b.op(.Sub, .I64, b.op(.Add, .I64, result, address), 0) : b.op(.Add, .I64, result, index))
}

#test
{
    // The address goes back in the accesses only when it still is the same sum there.
    for shape in AddressShape
    {
        var module: IrModule
        addSearch(ref module, shape)
        let original = module
        let function = ref module.functions[0]
        var graph:  FlowGraph
        var sinker: AddressSinker
        graph.build(function)
        let isSunk = sinker.run(function, ref graph)
        Swag.require(isSunk == (shape < FirstKept))
        Swag.require(verifyModule(ref module).isValid())
        if isSunk
        {
            // Each access has a sum of its own, and nothing reads the old one.
            var writes: Array!{u32}
            writes.resize(function.values.count)
            for ref inst in function.code where inst.op == .Add
            {
                writes[inst.dst] += 1
            }

            for ref inst in function.code where inst.op == .Load or inst.op == .Store
            {
                Swag.require(writes[inst.a] == 1)
            }
        }

        var optimized = original
        optimizeModule(ref optimized)
        for limit in 0_u64 until 9
        {
            func runOn(module: *const IrModule, place: *[10] u64, limit: u64)->u64
            {
                var interpreter: Interpreter
                requireLoaded(ref interpreter, module)
                interpreter.allowMemory(cast([*] const void, place), #sizeof(#type [10] u64))
                let result = interpreter.call(0, [cast(u64, place), limit])
                Swag.require(result.isFinished())
                return result.value
            }

            var expected = 0_u64
            let variants: [3] *const IrModule = [ref original, ref module, ref optimized]
            for variant, i in variants
            {
                var cells: [10] u64
                for k in 10
                {
                    cells[k] = k
                }

                let result = runOn(variant, ref cells, limit)
                if i == 0
                {
                    expected = result
                }

                Swag.require(result == expected)
                Swag.require(cells[limit] == limit)
            }
        }
    }
}
