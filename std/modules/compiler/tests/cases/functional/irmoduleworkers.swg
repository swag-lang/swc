#global private

using Core

// Returns a module that is large enough for the passes on a whole module to use threads.
//
// Many of its functions are equal, copy a constant with long runs of zeros, pass the same numbers to others, end several blocks in the
// same way, or leave at once most of the time. Some are not used, as well as some of its data.
func buildLargeModule()->IrModule
{
    const Count     = 2000_u32
    const ValueSize = 1000_u64
    var module: IrModule
    var dice = IrDice{7}
    for i in Count
    {
        // The function `i` calls earlier ones, and uses the value `i` or the one of another function.
        let offset = i * (ValueSize + 24)
        module.data.resize(offset + ValueSize + 24)
        module.variables.add(IrVariable{offset, ValueSize + 1, 8, i % 5 != 0})
        module.data[offset + 16 * (1 + dice.below(3))] = cast(u8, 1 + dice.below(3))
        if i % 3 == 0
        {
            let isFunction = i % 2 == 0 and i != 0
            module.relocations.add(IrRelocation{offset + 512, isFunction, isFunction ? dice.below(i) : dice.below(i + 1) * (ValueSize + 24)})
        }

        var b     = IrWriter.start(ref module, Format.toString("f%", i), .I64, [.I64, .I64])
        let slot  = b.op(.SlotAddress, .I64, b.slot(cast(u32, ValueSize)))
        let used  = dice.chance(50) ? i : dice.below(Math.min(i + 1, 4))
        let short = b.addBlock()
        let long  = b.addBlock()
        let left  = b.addBlock()
        let right = b.addBlock()
        b.branch(b.op(.Eq, .I64, 0, b.integer(.I64, 0)), short, long)
        b.begin(short)
        b.ret(1)
        b.begin(long)
        b.emit({op: .MemCopy, dst: NoValue, a: slot, b: b.op(.GlobalAddress, .I64, imm: used * (ValueSize + 24)), imm: ValueSize})
        var sum  = b.op(.Load, .I64, slot, imm: 16)
        let kind = dice.below(4)
        for k in 40_u32
        {
            sum = b.op(k % 2 ? .Xor : .Mul, .I64, sum, b.integer(.I64, kind * 100 + k + 3))
        }

        b.branch(b.op(.Eq, .I64, sum, 1), left, right)
        for block in [left, right]
        {
            b.begin(block)
            var total = b.op(block == left ? .Add : .Sub, .I64, sum, 1)
            for 2 where i > 10 and i % 2 != 0
            {
                total = b.op(.Add, .I64, total, b.call(.Call, .I64, i - 1 - dice.below(10), [total, b.integer(.I64, 9)]))
            }

            b.ret(total)
        }
    }

    return module
}

// The threads change nothing in what the passes on a whole module do.
#test
{
    const Workers = [1_u32, 4]
    let source = buildLargeModule()
    Swag.require(verifyModule(ref source).isValid())
    var modules: [2] IrModule
    for workers, i in Workers
    {
        let module = ref modules[i]
        deref module = source
        var names: ModuleNames
        names.read(module, workers)
        let last  = cast(u32, module.functions.count - 1)
        var moved = orderModule(module, ref names, [last])
        Swag.require(moved[last] == 0 and module.functions.count < source.functions.count)
        splitConstants(module, workers)
        discard placeData(module, workers)
        Swag.require(mergeFunctions(module, workers: workers) != 0)
        moved = removeUnusedFunctions(module, [0], workers: workers)
        optimizeModule(module, .Fast, workers)
        mergeTails(module, workers)
        splitEntries(module, isWindows: false, workers: workers)
        carryCopies(module, workers)
        copyLatches(module, workers)
        shareSlots(module, workers)
        let check = verifyModule(module)
        Swag.require(check.isValid(), check.message.toString())
        discard addDataBefore(module, 100, workers)
    }

    Swag.require(printModule(ref modules[0]) == printModule(ref modules[1]))
    Swag.require(modules[0].data.toSlice() == modules[1].data.toSlice())
}
