#global #[Swag.StrictSafety]
#global private

using Core

enum Form
{
    Plain
    Repeated
    NoClear
    WideMask
    ExtraRead
    KeepsAddress
    ReusedValue
}

func makeMasks(module: *IrModule, form: Form)
{
    var b = IrWriter.start(module, "masks", .I32, [.I64])
    let memory = b.op(.SlotAddress, .I64, b.slot(16))
    let two    = b.integer(.I64, 2)
    let mask   = b.integer(.I64, form == .WideMask ? 7 : 3)
    let step   = b.integer(.I64, 1)
    let index  = b.value(.I64)
    let head   = b.addBlock()
    let done   = b.addBlock()
    b.copy(index, 0)
    b.jump(head)

    b.begin(head)
    if form != .NoClear
    {
        b.emit({op: .MemZero, dst: NoValue, a: memory, imm: 16})
    }

    var saved = NoValue
    for lane in 4
    {
        let start = b.op(.Add, .I64, index, b.integer(.I64, cast(s64, lane)))
        let i     = b.op(.And, .I64, start, mask)
        let addr  = b.op(.Add, .I64, memory, b.op(.Shl, .I64, i, two))
        let bits  = b.integer(.I32, cast(s64, 3 << (lane * 2)))
        let old   = b.op(.Load, .I32, addr)
        let mixed = b.op(.Or, .I32, old, bits)
        b.store(.I32, addr, mixed)
        if form == .ExtraRead and lane == 0
        {
            saved = old
        }

        if form == .ReusedValue and lane == 0
        {
            b.copy(old, bits)
        }
    }

    if form == .Repeated
    {
        b.emit({op: .Add, type: .I64, dst: index, a: index, b: step})
        b.branch(b.op(.LtU, .I64, index, b.integer(.I64, 7)), head, done)
    }
    else
    {
        b.jump(done)
    }

    b.begin(done)
    let low   = b.op(.Load, .I32, memory)
    let high  = b.op(.Load, .I32, memory, imm: 12)
    var value = b.op(.Add, .I32, low, b.op(.Shl, .I32, high, b.integer(.I32, 8)))
    if form == .ExtraRead
    {
        value = b.op(.Or, .I32, value, saved)
    }

    if form == .KeepsAddress
    {
        value = b.op(.Select, .I32, value, low, imm: b.op(.Eq, .I64, memory, 0))
    }

    b.ret(value)
}

#test
{
    for form in [Form.Plain, .Repeated, .NoClear, .WideMask, .ExtraRead, .KeepsAddress, .ReusedValue]
    {
        var module: IrModule
        makeMasks(ref module, form)
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        let old      = module
        let function = ref module.functions[0]
        var graph    = loopsOf(function)
        var pass: SlotForwarder
        let changed  = pass.packMaskSlot(ref module, function, ref graph)
        Swag.require(changed == (form == .Plain or form == .Repeated))
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        if changed
        {
            let program = expect JitProgram.compile(ref module)
            #[Swag.CallingConvention(.C)]
            alias RunMasks = func(u64)->u32
            var call: maybe RunMasks
            #[Swag.Trusted("The fixture emits this C signature as function zero, and the program lives through the call")]
            {
                call = cast(RunMasks, program.address(0))
            }
            for i in 12_u64
            {
                let before = runOnce(ref old, 0, [i])
                let after  = runOnce(ref module, 0, [i])
                Swag.require(before.isFinished() and after.isFinished() and before.value == after.value)
                Swag.require(call(i) == before.value)
            }
        }
    }
}
