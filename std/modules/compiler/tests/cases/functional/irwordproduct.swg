#global private

using Core

enum Form
{
    Basic
    Zero
    Overflow
    Wider
    Advance
    Short
    Stride
    Shift
    Offset
    Mutable
    Visible
    Other
}

func makeWords(module: *IrModule, form: Form, n: u64)
{
    module.data.resize(1024)
    for i in 1024
    {
        module.data[i] = cast(u8, (i * 17 + 3) % 256)
    }

    // The first double word overflows the low part on adding the
    // initial carry, even with both operands inside the bound.
    for i in 8
    {
        module.data[16 + i] = 255
    }

    var b      = IrWriter.start(module, "words", .I64, [.I64])
    let row    = b.op(.GlobalAddress, .I64, imm: 16)
    let factor = b.integer(.I64, form == .Zero ? 0 : form == .Wider ? 0x100000001 : 0xFFFFFFFF)
    let first  = b.integer(.I64, form == .Overflow ? -1 : 0xFFFFFFFF)
    let one    = b.integer(.I64, form == .Stride ? 2 : 1)
    let two    = b.integer(.I64, 2)
    let shift  = b.integer(.I64, form == .Shift ? 31 : 32)
    let limit  = b.integer(.I64, cast(s64, n))
    let i      = b.value(.I64)
    let carry  = b.value(.I64)
    let body   = b.addBlock()
    let done   = b.addBlock()
    b.copy(i, b.integer(.I64, form == .Advance ? 1 : 0))
    b.copy(carry, first)
    b.jump(body)

    b.begin(body)
    let addr    = b.op(.Add, .I64, row, b.op(.Shl, .I64, i, two))
    let word    = b.op(.Load, .I32, addr, imm: form == .Offset ? 4 : 0)
    let full    = b.op(.ExtendU, .I64, word)
    let product = b.op(.Mul, .I64, full, form == .Mutable ? i : factor)
    let sum     = b.op(.Add, .I64, carry, product)
    let low     = b.op(.Truncate, .I32, form == .Other ? product : sum)
    b.store(.I32, addr, low)
    b.emit({op: .ShrU, type: .I64, dst: carry, a: sum, b: shift})
    b.emit({op: .Add, type: .I64, dst: i, a: i, b: one})
    b.branch(b.op(.LtU, .I64, i, limit), body, done)
    b.begin(done)
    b.ret(b.op(.Xor, .I64, i, form == .Visible ? sum : carry))
}

#test
{
    for form in Form
    {
        for n in [1_u64, 2, 3, 32, 63, 64]
        {
            var module: IrModule
            makeWords(ref module, form, n)
            Swag.require(verifyModule(ref module).isValid())
            let old     = module
            var graph   = loopsOf(ref module.functions[0])
            var pass: WordProduct
            let places  = [KeptPlace{16, form == .Short ? 9 : 257}]
            let changed = pass.run(ref module.functions[0], ref graph, places)
            Swag.require(changed == (form == .Basic or
                                     form == .Zero or
                                     form == .Overflow or
                                     form == .Wider or
                                     form == .Advance or
                                     form == .Short))
            Swag.require(verifyModule(ref module).isValid())
            if not changed
            {
                continue
            }

            graph.forgetValues()
            Swag.require(not pass.run(ref module.functions[0], ref graph, places))
            optimizeModule(ref module, .Full)
            var before, after: Interpreter
            requireLoaded(ref before, ref old)
            requireLoaded(ref after, ref module)
            let x = before.call(0, [0])
            let y = after.call(0, [0])
            Swag.require(x.isFinished() and y.isFinished() and x.value == y.value)
            let program = expect JitProgram.compile(ref module)
            #[Swag.CallingConvention(.C)]
            alias WordCall = func(u64)->u64
            let call = cast(WordCall, program.address(0))
            Swag.require(call(0) == x.value)
            let a = Swag.makeSlice(cast(*u8, before.dataAddress(0)), 1024)
            let b = Swag.makeSlice(cast(*u8, after.dataAddress(0)), 1024)
            let c = Swag.makeSlice(cast(*u8, program.dataAddress(0)), 1024)
            for i in 1024
            {
                Swag.require(a[i] == b[i] and a[i] == c[i])
            }
        }
    }
}
