#global private

using Core

// Adds a function whose loop has `size` operations that depend on each other, after `padding` other ones.
private func addLoop(module: *IrModule, name: string, size, padding: u32)
{
    var b = IrWriter.start(module, name, .I64, [.I64, .I64])
    var x = 1_u32
    for i in padding
    {
        x = b.op(.Xor, .I64, b.op(.ShrU, .I64, x, b.integer(.I64, cast(s64, i % 7) + 1)), 0)
    }

    let state = b.value(.I64)
    let i     = b.value(.I64)
    b.copy(state, x)
    b.copy(i, b.integer(.I64, 0))
    let body = b.addBlock()
    let done = b.addBlock()
    b.jump(body)
    b.begin(body)
    var y = state
    for k in size
    {
        y = b.op(k % 3 == 2 ? .Xor : .Add, .I64, b.op(.ShrU, .I64, y, b.integer(.I64, cast(s64, k % 5) + 1)), i)
    }

    b.copy(state, y)
    b.copy(i, b.op(.Add, .I64, i, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, i, 0), body, done)
    b.begin(done)
    b.ret(state)
}

// Returns the place and the size of the loop in the code of a function, from its short jump back.
private func loopOf(code: [..] const u8, first, size: u32)->{start, size: u32}
{
    var at = first + size - 2
    while at > first
    {
        let distance = cast #bit (s8, code[at + 1])
        let start    = cast(s64, at) + 2 + distance
        if (code[at] & 0xF0) == 0x70 and distance < 0 and start >= first and start % 16 == 0
        {
            return {cast(u32, start), at + 2 - cast(u32, start)}
        }

        at -= 1
    }

    return {0, 0}
}

// A short loop is in as few lines of 64 bytes as its size allows, wherever its function is.
#test
{
    var module: IrModule
    for size in 1_u32 to 5
    {
        for padding in 12_u32
        {
            addLoop(ref module, Format.toString("loop%x%", size, padding).toString(), size, padding)
        }
    }

    var emitter = X64.Emitter{module: ref module, abi: X64.abiOf(.SystemV), isNative: true}
    emitter.begin()
    X64.emitFunctions(ref emitter, 1)
    emitter.asm.finish()
    var checked: u32
    for i in module.functions.count
    {
        let loop = loopOf(emitter.asm.code.toSlice(), emitter.functions[i], emitter.sizes[i])
        if loop.size != 0 and loop.size <= 64
        {
            checked += 1
            Swag.require(loop.start / 64 == (loop.start + loop.size - 1) / 64, Format.toString("function % at %, % bytes", i, loop.start, loop.size).toString())
        }
    }

    Swag.require(checked > 40, Format.toString("%", checked).toString())

    // The parts that threads write give the same bytes.
    var parted = X64.Emitter{module: ref module, abi: X64.abiOf(.SystemV), isNative: true}
    var kept: X64.KeptPieces
    parted.begin()
    X64.emitFunctions(ref parted, 3, ref kept)
    parted.asm.finish()
    Swag.require(parted.asm.code.toSlice() == emitter.asm.code.toSlice(), "the parts have other bytes")
}
