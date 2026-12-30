#global private

using Core

enum Form
{
    Direct
    Copied
    Escaped
    Product
    Partial
    Small
    Dynamic
    Carried
    Writes
    SharedExit
    Twice
    Even
    Previous
    Local
}

func makePolynomial(module: *IrModule, form: Form)
{
    module.data.resize(32)
    var b      = IrWriter.start(module, "polynomial", .I64, [.I64])
    let limit  = b.integer(.I64, form == .Small ? 16 : form == .Partial ? 1025 : 1024)
    let factor = b.integer(.I64, form == .Even ? 18 : -21)
    let zero   = b.integer(.I64, 0)
    let one    = b.integer(.I64, 1)
    let target = b.op(.GlobalAddress, .I64, imm: 16)
    let i      = b.value(.I64)
    let sum    = b.value(.I64)
    let begin  = b.addBlock()
    let head   = b.addBlock()
    let done   = b.addBlock()
    if form == .Local
    {
        b.function().isLocal = true
        for _ in 342
        {
            discard b.op(.Add, .I64, one, one)
        }
    }

    b.copy(sum, 0)
    if form == .SharedExit
    {
        b.branch(b.op(.Eq, .I64, zero, one), done, begin)
    }
    else
    {
        b.jump(begin)
    }

    b.begin(begin)
    b.copy(i, zero)
    let test = b.integer(.I8, 0)
    b.jump(head)
    b.begin(head)
    let product = b.op(.Mul, .I64, sum, form == .Dynamic ? 0 : factor)
    let term    = form == .Previous ? b.op(.ExtendU, .I64, test) : b.op(.Xor, .I64, i, form == .Carried ? sum : factor)
    if form == .Writes
    {
        b.store(.I64, target, term)
    }

    let added = form == .Direct ? sum : b.value(.I64)
    b.emit({op: .Add, type: .I64, a: product, b: form == .Twice ? product : term, dst: added})
    if added != sum
    {
        b.copy(sum, added)
    }

    let next = form == .Copied ? b.value(.I64) : i
    b.emit({op: .Add, type: .I64, a: i, b: one, dst: next})
    if next != i
    {
        b.copy(i, next)
    }

    if form == .Previous
    {
        b.emit({op: .LtU, type: .I64, dst: test, a: next, b: limit})
        b.branch(test, head, done)
    }
    else
    {
        b.branch(b.op(.LtU, .I64, next, limit), head, done)
    }

    b.begin(done)
    b.ret(form == .Product ? product : form == .Escaped ? added : sum)
}

#test
{
    for form in [Form.Direct, .Copied, .Escaped, .Product, .Partial, .Small, .Dynamic, .Carried, .Writes, .SharedExit, .Twice, .Even, .Previous, .Local]
    {
        var module: IrModule
        makePolynomial(ref module, form)
        Swag.require(verifyModule(ref module).isValid())
        let old     = module
        var graph   = loopsOf(ref module.functions[0])
        var split: PolynomialSplit
        let changed = split.run(ref module.functions[0], ref graph)
        Swag.require(changed == (form == .Direct or form == .Copied or form == .Escaped or form == .Local))
        Swag.require(verifyModule(ref module).isValid())
        if changed
        {
            let function = ref module.functions[0]
            let body     = function.blocks[2]
            var products = 0
            for at in body.first until body.first + body.count where function.code[at].op == .Mul
            {
                products += 1
            }

            Swag.require(products == (form == .Local ? 4 : 8))

            let program = expect JitProgram.compile(ref module)
            #[Swag.CallingConvention(.C)]
            alias SumCall = func(u64)->u64
            let call = cast(SumCall, program.address(0))
            for seed in [0_u64, 11, 0xFFFF_FFFF_FFFF_FFFF]
            {
                let before = runOnce(ref old, 0, [seed])
                let after  = runOnce(ref module, 0, [seed])
                Swag.require(before.isFinished() and after.isFinished() and before.value == after.value)
                Swag.require(call(seed) == after.value)
            }
        }
    }
}

private enum LengthForm
{
    Signed
    Unsigned
    Checked
    Counter
    Changed
    Offset
    Wrong
    Double
    Write
    Product
}

private func countedFold(module: *IrModule, form: LengthForm)
{
    module.data.resize(272)
    for i in 256
    {
        module.data[i + 16] = cast(u8, (i * 79 + 127) & 255)
    }

    var b      = IrWriter.start(module, "counted", .I64, [.I64, .I64])
    let zero   = b.integer(.I64, 0)
    let one    = b.integer(.I64, 1)
    let limit  = b.integer(.I64, 257)
    let stride = form == .Double ? b.integer(.I64, 2) : one
    let i      = b.value(.I64)
    let sum    = b.value(.I64)
    let start  = b.addBlock()
    let fault  = form == .Checked ? b.addBlock() : NoValue
    let head   = b.addBlock()
    let done   = b.addBlock()
    let op     = form == .Signed ? IrOp.LtS : IrOp.LtU
    b.copy(sum, 1)
    b.copy(i, zero)
    b.branch(b.op(form == .Wrong ? IrOp.LtS : op, .I64, zero, 0), start, done)

    b.begin(start)
    let k    = b.integer(.I64, -37)
    let base = b.op(.GlobalAddress, .I64, imm: 16)
    if form == .Changed
    {
        b.copy(0, one)
    }

    if form == .Offset
    {
        b.copy(i, one)
    }

    if form == .Checked
    {
        b.branch(b.op(.LtU, .I64, 0, limit), head, fault)
        b.begin(fault)
        b.copy(i, one)
        b.trap(.Bounds)
    }
    else
    {
        b.jump(head)
    }

    b.begin(head)
    let product = b.op(.Mul, .I64, sum, k)
    let p       = b.op(.Add, .I64, base, i)
    let byte    = b.op(.Load, .I8, p)
    let term    = b.op(.ExtendU, .I64, byte)
    if form == .Write
    {
        b.store(.I8, p, byte)
    }

    if form == .Product
    {
        discard b.op(.Xor, .I64, product, term)
    }

    b.copy(sum, b.op(.Add, .I64, product, term))
    let next = form == .Unsigned ? i : b.value(.I64)
    b.emit({op: .Add, type: .I64, dst: next, a: i, b: stride})
    if next != i
    {
        b.copy(i, next)
    }

    b.branch(b.op(op, .I64, next, 0), head, done)
    b.begin(done)
    b.ret(form == .Counter ? i : sum)
}

#test
{
    for form in [LengthForm.Signed, .Unsigned, .Checked, .Counter, .Changed, .Offset, .Wrong, .Double, .Write, .Product]
    {
        var module: IrModule
        countedFold(ref module, form)
        let check = verifyModule(ref module)
        Swag.require(check.isValid(), check.message.toString())
        let old     = module
        var graph   = loopsOf(ref module.functions[0])
        var split: PolynomialSplit
        let changed = split.run(ref module.functions[0], ref graph)
        Swag.require(changed == (form <= .Counter))
        if not changed
        {
            continue
        }

        let after = verifyModule(ref module)
        Swag.require(after.isValid(), after.message.toString())
        let program = expect JitProgram.compile(ref module)
        #[Swag.CallingConvention(.C)]
        alias Fold = func(u64, u64)->u64
        let call = cast(Fold, program.address(0))
        for n in [0_u64, 1, 3, 4, 7, 8, 15, 32, 63, 64, 65, 66, 67, 68, 127, 128, 255, 256]
        {
            for seed in [0_u64, 0xF123_4567_89AB_CDEF]
            {
                let a = runOnce(ref old, 0, [n, seed])
                let b = runOnce(ref module, 0, [n, seed])
                Swag.require(a.isFinished() and
                             b.isFinished() and
                             a.value == b.value and
                             call(n, seed) == a.value)
            }
        }

        if form == .Signed
        {
            Swag.require(call(0xFFFF_FFFF_FFFF_FFFF, 11) == 11)
        }

        if form == .Checked
        {
            for n in [257_u64, 0xFFFF_FFFF_FFFF_FFFF]
            {
                let a = runOnce(ref old, 0, [n, 0_u64])
                let b = runOnce(ref module, 0, [n, 0_u64])
                Swag.require(a.status == .Trapped and
                             b.status == .Trapped and
                             a.trap == .Bounds and
                             b.trap == .Bounds)
            }
        }
    }
}
