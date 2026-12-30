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
