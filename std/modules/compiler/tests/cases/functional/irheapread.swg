#global private

using Core

enum Form
{
    Basic
    Wide
    Tie
    NegativeZero
    Greater
    Unordered
    Edge
    Trap
    Small
    Strict
    Offset
    Twice
    Escape
    Changed
    Other
}

func makeHeap(module: *IrModule, form: Form)
{
    module.data.resize(1048832)
    var b       = IrWriter.start(module, "heap", .I64)
    let table   = b.op(.GlobalAddress, .I64, imm: form == .Offset ? 144 : 128)
    let next    = b.value(.I32)
    let one     = b.integer(.I32, 1)
    let two     = b.integer(.I32, 2)
    let shift   = b.integer(.I64, 4)
    let unit    = b.integer(.I64, 1)
    let initial = b.integer(.I32, form == .Edge ? 32765 : 0)
    let size    = b.integer(.I32, 65536)
    let bits    = b.op(.Const, .F64, imm: 0x7FF8000000006172)
    let key     = form == .Unordered ? bits : b.float(form == .Greater ? 1.0 : form == .Tie or form == .Trap ? 0.0 : form == .NegativeZero ? -0.0 : -1.0)
    let head    = b.addBlock()
    let pair    = b.addBlock()
    let check   = b.addBlock()
    let tie     = b.addBlock()
    let order   = b.addBlock()
    let move    = b.addBlock()
    let done    = b.addBlock()
    let wide    = form == .Wide
    let twice   = b.value(.I32)
    let left    = b.value(.I32)
    let parent  = b.value(wide ? .I64 : .I32)
    b.copy(parent, wide ? b.op(.ExtendU, .I64, initial) : initial)
    b.copy(twice, b.op(.Shl, .I32, initial, one))
    b.copy(left, b.op(.Add, .I32, twice, one))
    b.copy(next, left)
    b.jump(head)

    b.begin(head)
    let right = b.op(.Add, .I32, twice, form == .Twice ? one : two)
    b.branch(b.op(.LtS, .I32, right, size), pair, done)
    b.begin(pair)
    let a = b.op(.Add, .I64, table, b.op(.Shl, .I64, b.op(.ExtendU, .I64, left), shift))
    let c = b.op(.Add, .I64, table, b.op(.Shl, .I64, b.op(.ExtendU, .I64, right), shift))
    let x = b.op(.Load, .F64, a)
    let y = b.op(.Load, .F64, c)
    b.branch(b.op(.EqF, .F64, x, y), check, done)

    b.begin(check)
    let child  = b.op(.ExtendU, .I64, next)
    let source = b.op(.Add, .I64, table, b.op(.Shl, .I64, child, shift))
    let value  = b.op(.Load, .F64, source)
    let same   = b.op(.EqF, .F64, key, value)
    b.branch(same, tie, order)
    b.begin(tie)
    if form == .Escape
    {
        b.ret(b.op(.ExtendU, .I64, same))
    }
    else if form == .Trap
    {
        b.trap(.Bounds)
    }
    else
    {
        b.ret(b.integer(.I64, 42))
    }

    b.begin(order)
    let lower = b.op(.LtF, .F64, key, form == .Changed ? y : value)
    b.branch(lower, move, done)
    b.begin(move)
    let index = wide ? parent : b.op(.ExtendU, .I64, parent)
    let into  = b.op(.Add, .I64, table, b.op(.Shl, .I64, index, shift))
    b.emit({op: .MemCopy, dst: NoValue, a: into, b: source, imm: form == .Other ? 8 : 16})
    b.copy(parent, wide ? child : next)
    if wide
    {
        b.emit({op: .Truncate, type: .I32, dst: twice, a: b.op(.Shl, .I64, child, unit)})
    }
    else
    {
        b.emit({op: .Shl, type: .I32, dst: twice, a: next, b: one})
    }

    b.emit({op: .Add, type: .I32, dst: left, a: twice, b: one})
    b.copy(next, left)
    b.branch(b.op(.LeS, .I32, size, left), done, head)
    b.begin(done)
    b.ret(wide ? parent : b.op(.ExtendU, .I64, parent))
}

func heapResult(module: *const IrModule)->u64
{
    let program = expect JitProgram.compile(module)
    #[Swag.CallingConvention(.C)]
    alias CallHeap = func()->u64
    let call = cast(CallHeap, program.address(0))
    return call()
}

#test
{
    for form in [Form.Basic, .Wide, .Tie, .NegativeZero, .Greater, .Unordered, .Edge, .Trap, .Small, .Strict, .Offset, .Twice, .Escape, .Changed, .Other]
    {
        var module: IrModule
        makeHeap(ref module, form)
        module.functions[0].isStrictFloat = form == .Strict
        let check = verifyModule(ref module)
        Swag.require(check.isValid(), check.message.toString())
        let old     = module
        var graph   = loopsOf(ref module.functions[0])
        var pass: HeapRead
        let places  = [KeptPlace{128, form == .Small ? 524289 : 1048577}]
        let changed = pass.run(ref module.functions[0], ref graph, places)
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
            Swag.require(heapResult(ref old) == heapResult(ref module))
        }
    }
}
