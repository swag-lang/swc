#global private

using Core

enum Form
{
    Basic
    Mutable
    Updated
    SharedOpcode
    Distance
    Checked          // A test leads to a stop before the dispatch, and each comparison has its constant
    CheckedShared    // The same, with a constant of a later comparison that an arm also reads
}

func makeDispatch(module: *IrModule, form: Form)
{
    module.data.resize(160)
    for i in 16
    {
        module.data[16 + i * 8]     = cast(u8, i < 8 ? i & 3 : 4)
        module.data[16 + i * 8 + 1] = cast(u8, i * 17)
    }

    if form == .Distance
    {
        module.distances.add(20)
    }

    var b = IrWriter.start(module, "dispatch", .I64, [.I64, .I64])
    let zero  = b.integer(.I64, 0)
    let one   = b.integer(.I64, 1)
    let shift = b.integer(.I64, 3)
    let mask  = b.integer(.I64, 15)
    var ops: [4] u32
    for i in ops.count
    {
        ops[i] = b.integer(.I8, cast(s64, i))
    }

    let base = b.value(.I64)
    b.emit({op: .GlobalAddress, dst: base, type: .I64, imm: 16, detail: form == .Mutable ? 0_u32 : 1_u32})
    let pc    = b.value(.I64)
    let total = b.value(.I64)
    let left  = b.value(.I64)
    let checked = form == .Checked or form == .CheckedShared
    let head    = b.addBlock()
    var steps, arms: [4] u32
    steps[0] = checked ? b.addBlock() : head
    let stop = checked ? b.addBlock() : NoValue
    for i in arms.count
    {
        if i
        {
            steps[i] = b.addBlock()
        }

        arms[i] = b.addBlock()
    }

    let other = b.addBlock()
    let tail  = b.addBlock()
    let done  = b.addBlock()
    b.copy(pc, 0)
    b.copy(left, 1)
    b.copy(total, zero)
    b.jump(head)
    b.begin(head)
    if checked
    {
        b.branch(b.op(.LtU, .I64, pc, b.integer(.I64, 16)), steps[0], stop)
        b.begin(stop)
        b.trap(.Bounds)
        b.begin(steps[0])
    }

    var shared = NoValue
    if form == .Updated
    {
        b.copy(pc, b.op(.Add, .I64, pc, one))
    }

    let addr   = b.op(.Add, .I64, base, b.op(.Shl, .I64, pc, shift))
    let opcode = b.op(.Load, .I8, addr)
    b.copy(pc, b.op(.And, .I64, b.op(.Add, .I64, pc, one), mask))
    for i in steps.count
    {
        if i
        {
            b.begin(steps[i])
        }

        var op = ops[i]
        if checked and i
        {
            op = b.integer(.I8, cast(s64, i))
            if form == .CheckedShared and i == 1
            {
                shared = op
            }
        }

        b.branch(b.op(.Eq, .I8, opcode, op), arms[i], i + 1 == steps.count ? other : steps[i + 1])
        b.begin(arms[i])
        if form == .CheckedShared and i == 1
        {
            b.copy(total, b.op(.Add, .I64, total, b.op(.ExtendU, .I64, shared, imm: cast(u64, IrType.I8))))
        }
        let field = b.op(.ExtendU, .I64, b.op(.Load, .I8, addr, imm: 1), imm: cast(u64, IrType.I8))
        b.copy(total, b.op(.Add, .I64, total, field))
        b.jump(tail)
    }

    b.begin(other)
    let input = form == .SharedOpcode ? b.op(.ExtendU, .I64, opcode, imm: cast(u64, IrType.I8)) : total
    b.copy(total, b.call(.Call, .I64, 1, [input, one]))
    b.jump(tail)
    b.begin(tail)
    b.copy(left, b.op(.Sub, .I64, left, one))
    b.branch(b.op(.Ne, .I64, left, zero), head, done)
    b.begin(done)
    b.ret(total)

    var called = IrWriter.start(module, "result", .I64, [.I64, .I64])
    called.ret(called.op(.Add, .I64, 0, 1))
}

#test
{
    for form in [Form.Basic, .Mutable, .Updated, .SharedOpcode, .Distance, .Checked, .CheckedShared]
    {
        var module: IrModule
        makeDispatch(ref module, form)
        Swag.require(verifyModule(ref module).isValid())
        let old      = module
        let function = ref module.functions[0]
        var graph    = loopsOf(function)
        var dispatch: RecordDispatch
        let places = [KeptPlace{16, 65}]
        let moved  = dispatch.run(function, ref graph, ref module, places)
        Swag.require(moved == (form == .Basic or form == .Checked))
        Swag.require(verifyModule(ref module).isValid())
        if form == .Distance
        {
            continue
        }

        let program = expect JitProgram.compile(ref module)
        #[Swag.CallingConvention(.C)]
        alias DispatchCall = func(u64, u64)->u64
        let call    = cast(DispatchCall, program.address(0))
        let checked = form == .Checked or form == .CheckedShared
        if checked
        {
            // An index outside of the table still stops, before the dispatch reads it.
            for index in [16_u64, 100, 1_u64 << 61]
            {
                Swag.require(not runOnce(ref old, 0, [index, 1]).isFinished())
                Swag.require(not runOnce(ref module, 0, [index, 1]).isFinished())
            }
        }

        for index in [0_u64, 1, 3, 5, 7, 8, 12, 1_u64 << 61]
        {
            if checked and index >= 16
            {
                continue
            }

            for turns in [1_u64, 3, 18]
            {
                let before = runOnce(ref old, 0, [index, turns])
                let after  = runOnce(ref module, 0, [index, turns])
                Swag.require(before.isFinished() and after.isFinished())
                Swag.require(before.value == after.value and call(index, turns) == before.value)
            }
        }
    }
}
