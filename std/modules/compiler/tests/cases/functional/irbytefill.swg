#global private

using Core

enum Form
{
    Basic
    Partial
    Foreign
    EarlyCall
    LateCall
}

func makeByteFill(module: *IrModule, form: Form)
{
    module.data.resize(64)
    module.data[24] = 128
    var b     = IrWriter.start(module, "bytefill", .I64, [.I64])
    let zero  = b.integer(.I64, 0)
    let one   = b.integer(.I64, 1)
    let size  = b.integer(.I64, 8)
    let count = form == .Partial ? b.integer(.I64, 7) : size
    let base  = b.op(.GlobalAddress, .I64, imm: 16)
    let i     = b.value(.I64)
    let head  = b.addBlock()
    let fill  = b.addBlock()
    let go    = b.addBlock()
    let read  = b.addBlock()
    let done  = b.addBlock()
    let stop  = b.addBlock()
    b.copy(i, zero)
    b.jump(head)
    b.begin(head)
    b.branch(b.op(.LtU, .I64, i, count), fill, go)
    b.begin(fill)
    let cell = b.op(.Add, .I64, base, i)
    b.store(.I8, cell, b.op(.Truncate, .I8, i, imm: cast(u64, IrType.I64)))
    b.copy(i, b.op(.Add, .I64, i, one))
    b.jump(head)

    b.begin(go)
    if form == .EarlyCall
    {
        discard b.call(.Call, .Void, 1, [base])
    }

    var source = b.op(.And, .I64, 0, b.integer(.I64, 7))
    if form == .Foreign
    {
        source = b.op(.And, .I64, 0, b.integer(.I64, 15))
    }

    let from  = b.op(.Add, .I64, base, source)
    let value = b.op(.Load, .I8, from)
    b.store(.I8, base, value)
    b.jump(read)
    b.begin(read)
    let at    = b.op(.Add, .I64, base, b.op(.And, .I64, 0, b.integer(.I64, 1)))
    let byte  = b.op(.Load, .I8, at)
    let shift = b.op(.ExtendU, .I64, byte, imm: cast(u64, IrType.I8))
    b.branch(b.op(.LeU, .I64, size, shift), stop, done)
    b.begin(done)
    if form == .LateCall
    {
        discard b.call(.Call, .Void, 1, [base])
    }

    b.ret(b.op(.Shl, .I64, one, shift))
    b.begin(stop)
    b.trap(.BadShift)

    var called = IrWriter.start(module, "change", .Void, [.I64])
    called.store(.I8, 0, called.integer(.I8, 128))
    called.retVoid()
}

#test
{
    for form in [Form.Basic, .Partial, .Foreign, .EarlyCall, .LateCall]
    {
        var module: IrModule
        makeByteFill(ref module, form)
        Swag.require(verifyModule(ref module).isValid())
        let old      = module
        let function = ref module.functions[0]
        var graph: FlowGraph
        var proof: GuardProver
        let places = [KeptPlace{16, 9}, {24, 9}]
        let removed = proof.foldByteShifts(function, ref graph, module.data.toSlice(), places)
        Swag.require(removed == (form == .Basic or form == .LateCall))
        Swag.require(verifyModule(ref module).isValid())
        for index in 16
        {
            let before = runOnce(ref old, 0, [index])
            let after  = runOnce(ref module, 0, [index])
            Swag.require(before.status == after.status and before.trap == after.trap and before.value == after.value)
        }
    }
}
