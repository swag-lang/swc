#global private
#global #[Swag.StrictSafety]

using Core

enum Form
{
    Constant     // Every byte of the table is a valid amount
    TooLarge     // One byte is not
    Written      // The function writes an unknown byte first
    Shifted      // The high bits of any byte are a valid amount
}

// Shifts by an amount that comes from byte `argument & 7` of a table, with the check that release-safe adds.
func makeByteShiftData(form: Form)->IrModule
{
    var module: IrModule
    module.data.resize(64)
    for i in 8
    {
        module.data[16 + i] = cast(u8, form == .Shifted ? 255 - i : i)
    }

    if form == .TooLarge
    {
        module.data[20] = 8
    }
    return module
}

func makeByteShift(form: Form)->IrModule
{
    var module = makeByteShiftData(form)
    var b      = IrWriter.start(ref module, "byteshift", .I64, [.I64])
    let one    = b.integer(.I64, 1)
    let size   = b.integer(.I64, 8)
    let base   = b.op(.GlobalAddress, .I64, imm: 16)
    let done   = b.addBlock()
    let stop   = b.addBlock()
    let source = b.op(.Add, .I64, base, b.op(.And, .I64, 0, b.integer(.I64, 7)))
    if form == .Written
    {
        b.store(.I8, source, b.op(.Truncate, .I8, 0, imm: cast(u64, IrType.I64)))
    }

    let byte  = b.op(.Load, .I8, source)
    let wide  = b.op(.ExtendU, .I64, byte, imm: cast(u64, IrType.I8))
    let shift = form == .Shifted ? b.op(.ShrU, .I64, wide, b.integer(.I64, 5)) : wide
    b.branch(b.op(.LeU, .I64, size, shift), stop, done)
    b.begin(done)
    b.ret(b.op(.Shl, .I64, one, shift))
    b.begin(stop)
    b.trap(.BadShift)

    // As the compiler marks the address of data that nothing writes.
    if form != .Written
    {
        for ref inst in module.functions[0].code where inst.op == .GlobalAddress
        {
            inst.detail = 1
        }
    }

    return module
}

#test
{
    for form in [Form.Constant, .TooLarge, .Written, .Shifted]
    {
        var module = makeByteShift(form)
        Swag.require(verifyModule(ref module).isValid())
        let old      = module
        let function = ref module.functions[0]
        var graph: FlowGraph
        var proof: GuardProver
        let places  = [KeptPlace{16, 9}]
        let removed = proof.foldByteShifts(function, ref graph, module.data.toSlice(), places)
        Swag.require(removed == (form == .Constant or form == .Shifted), Format.toString("%", form).toString())
        Swag.require(verifyModule(ref module).isValid())
        for index in 16
        {
            let before = runOnce(ref old, 0, [index])
            let after  = runOnce(ref module, 0, [index])
            Swag.require(before.status == after.status and before.trap == after.trap and before.value == after.value)
        }
    }
}
