#global #[Swag.StrictSafety]
#global private

using Core

// Adds a loop that keeps `kept` numbers, and uses the low half of its index several times per turn while the whole of
// it stays needed.
func addNarrowUses(module: *IrModule, kept: u32)
{
    var b    = IrWriter.start(module, "narrow", .I64, [.I64, .I64])
    let loop = b.addBlock()
    let done = b.addBlock()
    let i    = b.value(.I64)
    let sum  = b.value(.I32)
    var values: Array!{u32}
    for k in kept
    {
        let value = b.value(.I64)
        b.copy(value, b.op(.Mul, .I64, 0, b.integer(.I64, k * 2 + 3)))
        values.add(value)
    }

    let last = b.op(.And, .I64, 1, b.integer(.I64, 15))
    b.copy(i, b.integer(.I64, 0))
    b.copy(sum, b.integer(.I32, 1))
    b.jump(loop)
    b.begin(loop)
    let low = b.op(.Truncate, .I32, i)
    b.copy(sum, b.op(.Add, .I32, b.op(.Mul, .I32, sum, low), low))
    for value in values
    {
        b.copy(value, b.op(.Add, .I64, b.op(.Mul, .I64, value, b.integer(.I64, 31)), i))
        b.copy(sum, b.op(.Xor, .I32, sum, b.op(.Truncate, .I32, value)))
    }

    b.copy(i, b.op(.Add, .I64, i, b.integer(.I64, 1)))
    b.branch(b.op(.LtU, .I64, i, last), loop, done)
    b.begin(done)
    var total = b.op(.ExtendU, .I64, sum)
    for value in values
    {
        total = b.op(.Add, .I64, b.op(.Mul, .I64, total, b.integer(.I64, 7)), value)
    }

    b.ret(total)
}

// Returns how many times `code` reads a place of the stack with a register, then writes the same bytes back at once.
func countUseless(code: [..] const u8)->u32
{
    // mov r32, [rsp + disp8], where REX.R is there or not, then the store of the same operand.
    var count = 0_u32
    for i in code.count
    {
        let size = code[i] == 0x44 ? 5_u64 : 4_u64
        let at   = i + size - 4
        if i + size * 2 > code.count or
           code[at] != 0x8B or
           code[at + 1] & 0xC7 != 0x44 or
           code[at + 2] != 0x24
        {
            continue
        }

        var isSame = code[at + size] == 0x89
        for k in size where i + k != at
        {
            isSame = isSame and code[i + k] == code[i + size + k]
        }

        count += isSame ? 1 : 0
    }

    return count
}

// The low half of a number on the stack is already there: writing it again would make the next read of the whole
// number wait.
#test
{
    for kept in 8_u32 until 20
    {
        var module: IrModule
        addNarrowUses(ref module, kept)
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        Swag.require(checkModule(ref module), Format.toString("%", kept).toString())

        var emitter = X64.Emitter{module: ref module, abi: X64.abiOf(.SystemV), isNative: true}
        emitter.begin()
        emitter.emit(0)
        emitter.asm.finish()
        let bytes = emitter.asm.code.toSlice()[emitter.functions[0] until emitter.functions[0] + emitter.sizes[0]]
        Swag.require(countUseless(bytes) == 0, Format.toString("%", kept).toString())
    }
}

// A function that ends by a jump to another one keeps nothing on the stack for after it.
#test
{
    var module: IrModule
    var b = IrWriter.start(ref module, "other", .I64, [.I64, .I64])
    b.ret(b.op(.Mul, .I64, b.op(.Add, .I64, 0, 1), 0))
    module.functions[0].isKept = true

    b = IrWriter.start(ref module, "short", .I64, [.I64, .I64])
    let small = b.addBlock()
    let large = b.addBlock()
    b.branch(b.op(.LtS, .I64, 0, b.integer(.I64, 2)), small, large)
    b.begin(small)
    b.ret(0)
    b.begin(large)
    b.ret(b.call(.Call, .I64, 0, [0, b.integer(.I64, 0)]))
    Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
    Swag.require(checkModule(ref module))

    var emitter = X64.Emitter{module: ref module, abi: X64.abiOf(.SystemV), isNative: true}
    emitter.begin()
    emitter.emit(1)
    emitter.asm.finish()

    // A place of the stack ends the operand by the SIB byte of `rsp`.
    let bytes = emitter.asm.code.toSlice()[emitter.functions[1] until emitter.functions[1] + emitter.sizes[1]]
    for i in bytes.count - 1 where bytes[i] == 0x89 or bytes[i] == 0x8B
    {
        Swag.require(i + 2 >= bytes.count or bytes[i + 1] & 0xC7 != 0x44 or bytes[i + 2] != 0x24)
    }
}
