#global private

using Core

enum Form
{
    Basic
    Single
    Shift
    Aligned
    Last
    Empty
    Alias
    Overlap
    Trap
    Small
    Strict
    Offset
    Gap
    Twice
    Partial
    Guard
}

func makePrefix(module: *IrModule, form: Form)
{
    let single = form == .Single
    let type   = single ? IrType.F32 : IrType.F64
    module.data.resize(8192)
    for i in 512
    {
        if single
        {
            cast([*] f32, module.data.storage())[i] = cast(f32, i % 31)
        }
        else
        {
            cast([*] f64, module.data.storage())[i] = cast(f64, i % 31)
        }
    }

    var b      = IrWriter.start(module, "prefix", .I64)
    let root   = b.op(.GlobalAddress, .I64, imm: form == .Offset ? 136 : 128)
    let factor = single ? b.float32(0.125) : b.float(0.125)
    let scalar = b.integer(.I64, single ? 2 : 3)
    let limit  = b.integer(.I64, form == .Small ? 64 : form == .Partial ? 129 : 128)
    let first  = b.integer(.I64, form == .Last ? 127 : form == .Empty ? 128 : form == .Aligned ? 8 : 3)
    let by     = b.integer(.I64, form == .Twice ? 2 : 1)
    let zero   = b.integer(.I64, 0)
    let row    = b.integer(.I64, form == .Alias ? 0 : 1)
    let stride = b.integer(.I64, form == .Shift ? 10 : form == .Gap ? 1032 : form == .Overlap ? 32 : 1024)
    let op     = form == .Shift ? IrOp.Shl : IrOp.Mul
    let source = b.op(.Add, .I64, root, b.op(op, .I64, zero, stride))
    let dest   = b.op(.Add, .I64, root, b.op(op, .I64, row, stride))
    let i      = b.value(.I64)
    let setup  = b.addBlock()
    let body   = b.addBlock()
    let done   = b.addBlock()
    b.copy(i, first)
    b.branch(b.op(.LtS, .I64, first, limit), setup, done)
    b.begin(setup)
    b.jump(body)

    b.begin(body)
    let offset = b.op(.Shl, .I64, i, scalar)
    let dst    = b.op(.Add, .I64, dest, offset)
    let src    = b.op(.Add, .I64, source, offset)
    if form == .Guard
    {
        let allowed  = b.addBlock()
        let rejected = b.addBlock()
        b.branch(b.op(.LtU, .I64, i, limit), allowed, rejected)
        b.begin(rejected)
        b.trap(.Bounds)
        b.begin(allowed)
    }

    let a      = b.op(.Load, type, src)
    let old    = b.op(.Load, type, dst)
    let result = b.op(.MulAddF, type, factor, a, old)
    b.store(type, dst, result)
    b.emit({op: .Add, type: .I64, dst: i, a: i, b: by})

    b.branch(b.op(.LtS, .I64, i, limit), body, done)
    b.begin(done)
    if form == .Trap
    {
        b.trap(.Bounds)
        return
    }

    var sum = i
    for j in (single ? 64_u64 : 128_u64)
    {
        sum = b.addTo(sum, b.op(.Load, .I64, dest, imm: j * 8))
    }

    b.ret(sum)
}

func rowResult(module: *const IrModule)->u64
{
    let program = expect JitProgram.compile(module)
    #[Swag.CallingConvention(.C)]
    alias CallRow = func()->u64
    let call = cast(CallRow, program.address(0))
    return call()
}

#test
{
    for form in [Form.Basic, .Single, .Shift, .Aligned, .Last, .Empty, .Alias, .Overlap, .Trap, .Small, .Strict, .Offset, .Gap, .Twice, .Partial, .Guard]
    {
        var module: IrModule
        makePrefix(ref module, form)
        module.functions[0].isStrictFloat = form == .Strict
        let check = verifyModule(ref module)
        Swag.require(check.isValid(), check.message.toString())
        let old     = module
        var graph   = loopsOf(ref module.functions[0])
        var pass: RowPrefix
        let changed = pass.run(ref module.functions[0], ref graph)
        Swag.require(changed == (form <= .Trap))
        if changed
        {
            var cfg: CfgSimplifier
            discard cfg.run(ref module.functions[0])
            let after = verifyModule(ref module)
            Swag.require(after.isValid(), after.message.toString())
            let a = runOnce(ref old, 0, [])
            let b = runOnce(ref module, 0, [])
            if form == .Trap
            {
                Swag.require(a.status == .Trapped and
                             b.status == .Trapped and
                             a.trap == .Bounds and
                             b.trap == .Bounds)
                continue
            }

            Swag.require(a.isFinished() and b.isFinished() and a.value == b.value)
            Swag.require(rowResult(ref old) == rowResult(ref module))
        }
    }
}
