#global #[Swag.StrictSafety]
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Writes a function that works on `count` words of the stack `turns` times, and calls another one with each when
// `hasCalls` is set.
private func addWords(module: *IrModule, count, turns: u32, hasCalls: bool)
{
    var mix = IrWriter.start(module, "mix", .I64, [.I64, .I64])
    mix.function().isKept = true
    mix.ret(mix.op(.Add, .I64, mix.op(.Mul, .I64, 0, mix.integer(.I64, 31)), 1))

    var b    = IrWriter.start(module, "words", .I64, [.I64, .I64, .I64, .I64])
    let slot = b.slot(count * 8)
    for i in count
    {
        b.store(.I64, b.op(.SlotAddress, .I64, slot), b.op(.Add, .I64, i & 3, b.integer(.I64, i)), i * 8_u64)
    }

    // The index is not known, so that the words stay in memory.
    let index = b.op(.Shl, .I64, b.op(.RemU, .I64, 3, b.integer(.I64, count)), b.integer(.I64, 3))
    b.store(.I64, b.op(.Add, .I64, b.op(.SlotAddress, .I64, slot), index), 0)
    var sum = 1_u32
    for _ in turns
    {
        for i in count
        {
            let place = b.op(.SlotAddress, .I64, slot)
            let word  = b.op(.Load, .I64, place, imm: i * 8_u64)
            sum = hasCalls ? b.call(.Call, .I64, 0, [sum, word]) : b.op(.Xor, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 7)), word)
            b.store(.I64, place, sum, ((i * 5 + 3) % count) * 8_u64)
        }

        b.store(.I64, b.op(.Add, .I64, b.op(.SlotAddress, .I64, slot), index), sum)
    }

    b.ret(sum)
}

// Reads and writes places of the frame at every distance, with and without a register for the far ones.
#test
{
    for i in 10_u32
    {
        const Counts = [8_u32, 20, 40, 70, 300]
        let count = Counts[i / 2]
        var module: IrModule
        addWords(ref module, count, 2, i % 2 == 1)
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(checkModule(ref module), Format.toString("% words", count).toString())
    }
}

// The far places of a frame take about as many bytes as the near ones: a register reaches them.
#test
{
    var sizes: Array!{u32}
    for count in [12_u32, 40]
    {
        var module: IrModule
        addWords(ref module, count, 6, true)
        var emitter = X64.Emitter{module: ref module, abi: X64.abiOf(.SystemV), isNative: true}
        emitter.begin()
        emitter.emit(1)
        sizes.add(emitter.sizes[1] / count)
    }

    Swag.require(sizes[1] <= sizes[0] + 2, Format.toString("% %", sizes[0], sizes[1]).toString())
}
