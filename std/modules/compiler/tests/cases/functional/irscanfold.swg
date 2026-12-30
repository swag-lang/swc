#global private

using Core

enum Form
{
    Number
    Empty
    Prefix
    Only
    Twice
    Hash
    Quoted
    Plain
    Trap
    Fast
    Fallback
    LengthTrap
    LiveIndex
    Write
    GuardWrite
    WrongLength
    Side
    Aliased
    Modified
    Escape
    Offset
    Wrong
    Seed
    Step
}

func makeScan(module: *IrModule, form: Form)
{
    module.data.resize(32)
    let guarded = form == .Fast or
                  form == .Fallback or
                  form == .LengthTrap or
                  form == .LiveIndex or
                  form == .WrongLength or
                  form == .GuardWrite
    let prefix = guarded or form == .Prefix or form == .Only or form == .Twice
    module.data[1] = form == .Empty ? 0 : prefix ? 45 : 50
    module.data[2] = form == .Twice ? 45 : form == .Only ? 0 : 55
    module.data[3] = 51
    let pair = form == .Quoted or form == .Plain or form == .Side
    if form == .Quoted
    {
        module.data[1] = 45
    }

    var b      = IrWriter.start(module, "scan", .I64)
    let base   = b.op(.GlobalAddress, .I64, imm: 0)
    let zero   = b.integer(.I64, 0)
    let one    = b.integer(.I64, 1)
    let delta  = b.integer(.I64, form == .Step ? 2 : 1)
    let stop   = b.integer(.I8, 0)
    let sign   = b.integer(.I8, 45)
    let factor = b.integer(.I64, form == .Hash ? 33 : 10)
    let bias   = b.integer(.I64, -48)
    let limit  = b.integer(.I64, form == .Fallback ? 2 : 4)
    let cursor = b.value(.I64)
    let data   = b.value(.I64)
    let index  = b.value(.I64)
    let sum    = b.value(.I64)
    let init   = b.addBlock()
    let quoted = pair ? b.addBlock() : NoValue
    let inner  = pair ? b.addBlock() : NoValue
    let exit   = pair ? b.addBlock() : NoValue
    let fork   = form == .Side ? b.addBlock() : NoValue
    let check  = pair ? b.addBlock() : NoValue
    let scan   = b.addBlock()
    let end    = b.addBlock()
    let copy   = guarded ? b.addBlock() : NoValue
    let pre    = b.addBlock()
    let choose = guarded ? b.addBlock() : NoValue
    let slow   = guarded ? b.addBlock() : NoValue
    let fold   = b.addBlock()
    let done   = b.addBlock()
    let trap   = guarded or form == .Trap ? b.addBlock() : NoValue
    let size   = b.value(.I64)
    b.jump(init)
    b.begin(init)
    let start = b.op(.Add, .I64, base, one)
    b.copy(cursor, start)
    b.copy(data, form == .Wrong ? base : start)
    let first = b.op(.Load, .I8, base, imm: form == .Offset ? 2 : 1)
    if form == .Modified
    {
        b.copy(first, sign)
    }

    if pair
    {
        b.branch(b.op(.Eq, .I8, first, sign), quoted, form == .Side ? fork : check)
        b.begin(quoted)
        let inside  = b.op(.Add, .I64, start, one)
        let current = b.value(.I64)
        b.copy(current, inside)
        b.copy(data, inside)
        let initial = b.op(.Load, .I8, inside)
        b.branch(b.op(.Ne, .I8, initial, stop), inner, exit)
        b.begin(inner)
        b.emit({op: .Add, type: .I64, dst: current, a: current, b: one})
        let nextByte = b.op(.Load, .I8, current)
        b.branch(b.op(.Ne, .I8, nextByte, stop), inner, exit)
        b.begin(exit)
        b.emit({op: .Sub, type: .I64, dst: size, a: current, b: inside})
        b.jump(pre)
        if form == .Side
        {
            b.begin(fork)
            b.branch(b.op(.Eq, .I64, zero, one), scan, check)
        }

        b.begin(check)
    }

    b.branch(b.op(.Ne, .I8, first, stop), scan, end)
    b.begin(scan)
    b.emit({op: .Add, type: .I64, dst: cursor, a: cursor, b: delta})
    let next = b.op(.Load, .I8, cursor)
    b.branch(b.op(.Ne, .I8, next, stop), scan, end)
    b.begin(end)
    if guarded
    {
        let span = b.op(.Sub, .I64, cursor, start)
        b.branch(b.op(form == .LengthTrap ? .Ne : .LtS, .I64, span, zero), trap, copy)
        b.begin(copy)
        b.copy(size, form == .WrongLength ? zero : span)
    }
    else
    {
        b.emit({op: .Sub, type: .I64, dst: size, a: cursor, b: start})
    }

    if form == .Write
    {
        b.store(.I8, data, sign)
    }

    b.jump(pre)
    b.begin(pre)
    if form == .Aliased
    {
        b.store(.I8, base, sign, 1)
    }

    b.copy(sum, form == .Seed ? one : zero)
    if prefix
    {
        let skip = b.op(.Eq, .I8, b.op(.Load, .I8, data), sign)
        b.emit({op: .ExtendU, type: .I64, dst: index, a: skip})
        b.branch(b.op(.LtU, .I64, index, size), guarded ? choose : fold, done)
    }
    else
    {
        b.copy(index, zero)
        b.branch(b.op(.Ne, .I64, size, zero), fold, done)
    }

    if guarded
    {
        b.begin(choose)
        if form == .GuardWrite
        {
            b.store(.I8, data, stop)
        }

        b.branch(b.op(.LtU, .I64, size, limit), fold, slow)
        b.begin(slow)
        b.copy(sum, one)
        b.copy(index, zero)
        b.jump(trap)
    }

    b.begin(fold)
    let product = b.op(.Mul, .I64, sum, factor)
    let byte    = b.op(.Load, .I8, b.op(.Add, .I64, data, index))
    let value   = b.op(.ExtendU, .I64, byte)
    let term    = form == .Hash ? value : b.op(.Add, .I64, value, bias)
    b.emit({op: .Add, type: .I64, dst: sum, a: product, b: term})
    b.emit({op: .Add, type: .I64, dst: index, a: index, b: one})
    b.branch(b.op(.LtU, .I64, index, size), fold, done)
    b.begin(done)
    if form == .Trap
    {
        b.jump(trap)
        b.begin(trap)
        b.trap(.Overflow)
    }
    else
    {
        b.ret(form == .Escape or form == .LiveIndex ? index : sum)
        if guarded
        {
            b.begin(trap)
            b.trap(.Overflow)
        }
    }
}

#test
{
    for form in [Form.Number, .Empty, .Prefix, .Only, .Twice, .Hash, .Plain, .Quoted, .Trap, .Fast, .Fallback, .LengthTrap, .LiveIndex, .Write, .WrongLength, .GuardWrite, .Side, .Aliased, .Modified, .Escape, .Offset, .Wrong, .Seed, .Step]
    {
        var module: IrModule
        makeScan(ref module, form)
        let check = verifyModule(ref module)
        Swag.require(check.isValid(), check.message.toString())
        let old   = module
        var graph = loopsOf(ref module.functions[0])
        var pass: ScanFold
        if not pass.run(ref module.functions[0], ref graph)
        {
            Swag.require(form >= .Write)
            continue
        }

        Swag.require(form < .Write)
        var cfg: CfgSimplifier
        discard cfg.run(ref module.functions[0])
        let after = verifyModule(ref module)
        Swag.require(after.isValid(), after.message.toString())
        let a = runOnce(ref old, 0, [])
        let b = runOnce(ref module, 0, [])
        if form == .Trap or form == .Fallback or form == .LengthTrap
        {
            Swag.require(a.status == .Trapped and
                         b.status == .Trapped and
                         a.trap == .Overflow and
                         b.trap == .Overflow)
            continue
        }

        Swag.require(a.isFinished() and b.isFinished() and a.value == b.value)
        let program = expect JitProgram.compile(ref module)
        #[Swag.CallingConvention(.C)]
        alias Scan = func()->u64
        let call = cast(Scan, program.address(0))
        Swag.require(call() == a.value)
    }
}
