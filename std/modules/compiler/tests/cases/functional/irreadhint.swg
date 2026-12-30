#global private

using Core

enum Form
{
    Table
    Single
    Bounds
    Short
    Offset
    Mutable
    Late
    Zero
    Changed
    Scale
    Small
    Hot
    Compact
    Weak
}

func makeReads(module: *IrModule, form: Form)
{
    module.data.resize(4194560)
    var b       = IrWriter.start(module, "reads", .I64)
    let seed    = b.op(.GlobalAddress, .I64, imm: 8)
    let table   = b.op(.GlobalAddress, .I64, imm: form == .Offset ? 136 : 128)
    let zero    = b.integer(.I64, 0)
    let one     = b.integer(.I64, 1)
    let value   = b.integer(.I64, 217)
    let step    = b.integer(.I64, 23)
    let down    = b.integer(.I64, form == .Small ? 47 : form == .Compact ? 46 : 45)
    let scale   = b.integer(.I64, form == .Scale ? 4 : 3)
    let factor  = b.integer(.I64, form == .Weak ? 3 : -31624185391335491)
    let limit   = b.integer(.I64, form == .Single ? 1 : 511)
    let divisor = b.integer(.I64, form == .Zero ? 0 : form == .Hot ? 193 : 700001)
    let head    = b.addBlock()
    let done    = b.addBlock()
    let i       = b.value(.I64)
    let total   = b.value(.I64)
    b.copy(i, zero)
    b.copy(total, zero)
    b.store(.I64, seed, value)
    let state = b.op(.Load, .I64, seed)
    b.jump(head)
    b.begin(head)
    let mix = b.op(.Xor, .I64, state, b.op(.ShrU, .I64, state, step))
    b.emit({op: .Xor, type: .I64, dst: state, a: mix, b: b.op(.Shl, .I64, mix, step)})
    b.store(.I64, seed, state)
    let key     = b.op(.RemU, .I64, state, form == .Mutable ? i : divisor)
    let index   = b.op(.ShrU, .I64, b.op(.Mul, .I64, key, factor), down)
    let stride  = form == .Late ? b.integer(.I64, 3) : scale
    let address = b.op(.Add, .I64, table, b.op(.Shl, .I64, index, stride))
    let old     = b.op(.Load, .I64, address)
    b.store(.I64, address, state)
    b.emit({op: .Add, type: .I64, dst: total, a: total, b: old})
    if form == .Changed
    {
        b.copy(state, i)
    }

    b.emit({op: .Add, type: .I64, dst: i, a: i, b: one})
    b.branch(b.op(.LtU, .I64, i, limit), head, done)
    b.begin(done)
    if form == .Bounds
    {
        b.trap(.Bounds)
    }
    else
    {
        b.ret(b.op(.Add, .I64, total, state))
    }
}

func readResult(module: *const IrModule)->u64
{
    let program = expect JitProgram.compile(module)
    #[Swag.CallingConvention(.C)]
    alias CallReads = func()->u64
    let call = cast(CallReads, program.address(0))
    return call()
}

#test
{
    for form in [Form.Table, .Single, .Bounds, .Short, .Offset, .Mutable, .Late, .Zero, .Changed, .Scale, .Small, .Hot, .Compact, .Weak]
    {
        var module: IrModule
        makeReads(ref module, form)
        let check = verifyModule(ref module)
        Swag.require(check.isValid(), check.message.toString())
        let old     = module
        var graph   = loopsOf(ref module.functions[0])
        var pass: ReadHint
        let places  = [KeptPlace{128, form == .Short ? 4194304 : 4194305}]
        let changed = pass.run(ref module.functions[0], ref graph, places)
        Swag.require(changed == (form <= .Bounds))
        if changed
        {
            var cfg: CfgSimplifier
            discard cfg.run(ref module.functions[0])
            let after = verifyModule(ref module)
            Swag.require(after.isValid(), after.message.toString())
            let a = runOnce(ref old, 0, [])
            let b = runOnce(ref module, 0, [])
            if form == .Bounds
            {
                Swag.require(a.status == .Trapped and
                             b.status == .Trapped and
                             a.trap == .Bounds and
                             b.trap == .Bounds)
                continue
            }

            Swag.require(a.isFinished() and b.isFinished() and a.value == b.value)
            Swag.require(readResult(ref old) == readResult(ref module))
        }
    }
}
