#global private

using Core

enum Form
{
    Rows
    Empty
    Descending
    Payload
    Strict
    TooShort
    Alias
    Starts
    Modified
    Escape
    Shift
    Order
    Step
    Extra
}

func makeRows(module: *IrModule, form: Form)
{
    module.data.resize(8192)
    var b       = IrWriter.start(module, "rows", .I64)
    let starts  = b.op(.GlobalAddress, .I64, imm: 16)
    let input   = b.op(.GlobalAddress, .I64, imm: 1024)
    let output  = b.op(.GlobalAddress, .I64, imm: form == .Alias ? 1024 : form == .Starts ? 16 : 2048)
    let zero    = b.integer(.I64, 0)
    let one     = b.integer(.I64, 1)
    let step    = b.integer(.I64, form == .Step ? 2 : 1)
    let inc     = b.integer(.I32, 1)
    let word    = b.integer(.I64, form == .Shift ? 1 : 2)
    let wide    = b.integer(.I64, 3)
    let limit   = b.integer(.I64, 64)
    let seed    = b.float(0)
    let value   = b.float(form == .Payload ? cast #bit(f64, 0x7FF8_0000_0000_0011_u64) : 3.0)
    let initial = form == .Payload ? b.float(cast #bit(f64, 0x7FF8_0000_0000_0022_u64)) : seed
    let unit    = b.float(1)
    for i in 65
    {
        let start = form == .Empty ? 0 : form == .Descending ? 64 - i : i / 2
        b.store(.I32, starts, b.integer(.I32, cast(s64, start)), cast(u64, i) * 4)
        if i != 64
        {
            b.store(.F64, input, value, cast(u64, i) * 8)
        }
    }

    let entry  = b.addBlock()
    let row    = b.addBlock()
    let inner  = b.addBlock()
    let write  = b.addBlock()
    let init   = b.addBlock()
    let dot    = b.addBlock()
    let done   = b.addBlock()
    let i      = b.value(.I64)
    let j      = b.value(.I64)
    let rowSum = b.value(.F64)
    let total  = b.value(.F64)
    b.jump(entry)
    b.begin(entry)
    b.copy(i, zero)
    b.jump(row)
    b.begin(row)
    b.copy(rowSum, initial)
    let cursor = b.op(.Load, .I32, b.op(.Add, .I64, starts, b.op(.Shl, .I64, i, word)))
    let next   = b.op(.Add, .I64, i, step)
    let stop   = b.op(.Load, .I32, b.op(.Add, .I64, starts, b.op(.Shl, .I64, next, word)))
    b.branch(b.op(.LtS, .I32, cursor, stop), inner, write)

    b.begin(inner)
    b.emit({op: .AddF, type: .F64, dst: rowSum, a: rowSum, b: unit})
    if form == .Modified
    {
        b.store(.F64, input, unit)
    }

    b.emit({op: .Add, type: .I32, dst: cursor, a: cursor, b: inc})
    b.branch(b.op(.LtS, .I32, cursor, stop), inner, write)

    b.begin(write)
    let address = b.op(.Add, .I64, output, b.op(.Shl, .I64, i, wide))
    b.store(.F64, address, rowSum, form == .Extra ? 8 : 0)
    b.copy(i, next)
    b.branch(b.op(.LtS, .I64, next, limit), row, init)

    b.begin(init)
    b.copy(total, seed)
    b.copy(j, zero)
    b.jump(dot)
    b.begin(dot)
    let scaled  = b.op(.Shl, .I64, j, wide)
    let x       = b.op(.Load, .F64, b.op(.Add, .I64, input, scaled))
    let y       = b.op(.Load, .F64, b.op(.Add, .I64, output, scaled))
    let product = b.op(.MulF, .F64, form == .Order ? y : x, form == .Order ? x : y, imm: RoundedFloat)
    b.emit({op: .AddF, type: .F64, dst: total, a: total, b: product, imm: RoundedFloat})
    b.emit({op: .Add, type: .I64, dst: j, a: j, b: one})
    b.branch(b.op(.LtS, .I64, j, limit), dot, done)
    b.begin(done)
    b.ret(b.op(.BitCast, .I64, form == .Escape ? product : total))
}

func bitsOfRows(module: *const IrModule)->u64
{
    let program = expect JitProgram.compile(module)
    #[Swag.CallingConvention(.C)]
    alias CallRows = func()->u64
    let call = cast(CallRows, program.address(0))
    return call()
}

#test
{
    for form in [Form.Rows, .Empty, .Descending, .Payload, .Strict, .TooShort, .Alias, .Starts, .Modified, .Escape, .Shift, .Order, .Step, .Extra]
    {
        var module: IrModule
        makeRows(ref module, form)
        module.functions[0].isStrictFloat = form == .Strict
        let check = verifyModule(ref module)
        Swag.require(check.isValid(), check.message.toString())
        let old     = module
        var graph   = loopsOf(ref module.functions[0])
        var pass: RowDot
        let places  = [KeptPlace{16, 261}, {1024, form == .TooShort ? 512 : 513}, {2048, 513}]
        let changed = pass.run(ref module.functions[0], ref graph, places)
        Swag.require(changed == (form <= .Payload))
        if changed
        {
            var cfg: CfgSimplifier
            discard cfg.run(ref module.functions[0])
            let after = verifyModule(ref module)
            Swag.require(after.isValid(), after.message.toString())
            let a = runOnce(ref old, 0, [])
            let b = runOnce(ref module, 0, [])
            Swag.require(a.isFinished() and b.isFinished() and a.value == b.value)
            Swag.require(bitsOfRows(ref old) == bitsOfRows(ref module))
            if form != .Payload
            {
                Swag.require(b.value == cast #bit(u64, form == .Rows ? 96.0_f64 : 0.0_f64))
            }
        }
    }
}
