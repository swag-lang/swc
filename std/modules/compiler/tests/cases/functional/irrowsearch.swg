#global private

using Core

enum Form
{
    Four
    Tail
    Last
    Ties
    Unordered
    Peeled
    ChangedFirst
    OtherPoint
    UnorderedFirst
    Product
    Rows
    Many
    Trap
    Narrow
    Strict
    Short
    Alias
    Stride
    Outside
    Carried
    Escape
    Changed
    Other
    Unknown
}

func makeSearch(module: *IrModule, form: Form)
{
    module.data.resize(8192)
    var b       = IrWriter.start(module, "search", .I64)
    let dims    = form == .Product ? 9 : form == .Narrow ? 4 : 8
    let choices = form == .Four ? 5 : form == .Many ? 17 : 6
    let table   = b.op(.GlobalAddress, .I64, imm: 16)
    let output  = b.op(.GlobalAddress, .I64, imm: 2048)
    let zero    = b.integer(.I64, 0)
    let start   = b.integer(.I32, form == .Outside ? 100 : 0)
    let one     = b.integer(.I64, 1)
    let count   = b.integer(.I64, 1024)
    let limit   = b.integer(.I64, choices)
    let scale   = b.integer(.I64, form == .Stride ? 3 : form == .Product ? 72 : form == .Narrow ? 5 : 6)
    let shift   = b.integer(.I64, 2)
    let target  = b.float(1)
    let far     = b.float(10000)
    for k in choices
    {
        var x = cast(f64, choices - k)
        if (form == .Peeled or form == .OtherPoint) and k == 0
        {
            x = 1
        }

        if form == .UnorderedFirst and k == 0
        {
            x = cast #bit(f64, 0x7FF8_0000_0000_0001_u64)
        }

        if form == .Tail and k == choices - 1
        {
            x = 12
        }

        if form == .Ties and k == 1
        {
            x = 1
        }

        if form == .Unordered and k == choices - 1
        {
            x = cast #bit(f64, 0x7FF8_0000_0000_0001_u64)
        }

        for column in dims
        {
            b.store(.F64, table, column == 0 ? b.float(x) : target, cast(u64, k * dims + column) * 8)
        }
    }

    var seed = far
    if form >= .Peeled and form <= .UnorderedFirst
    {
        let point = form == .OtherPoint ? far : target
        for d in dims
        {
            let diff = b.op(.SubF, .F64, point, b.op(.Load, .F64, table, imm: cast(u64, d * 8)))
            seed = d == 0 ? b.op(.MulF, .F64, diff, diff, imm: RoundedFloat) : b.op(.MulAddF, .F64, diff, diff, imm: seed)
        }

        if form == .ChangedFirst
        {
            b.store(.F64, table, target)
        }
    }

    let i      = b.value(.I64)
    let k      = b.value(.I64)
    let best   = b.value(.I32)
    let low    = b.value(.F64)
    let rows   = b.addBlock()
    let scan   = b.addBlock()
    let guard  = b.addBlock()
    let commit = b.addBlock()
    let done   = b.addBlock()
    let fault  = form == .Trap ? b.addBlock() : NoValue
    b.copy(i, zero)
    b.jump(rows)
    b.begin(rows)
    b.copy(best, start)
    b.copy(low, seed)
    b.copy(k, one)
    b.jump(scan)

    b.begin(scan)
    let row    = b.op(.Add, .I64, table, b.op(form == .Product ? .Mul : .Shl, .I64, k, scale))
    let x      = b.op(.SubF, .F64, form == .Carried ? low : target, b.op(.Load, .F64, row))
    let square = b.op(.MulF, .F64, x, x, imm: RoundedFloat)
    var sum    = square
    for column in 1 until dims
    {
        let y = b.op(.SubF, .F64, target, b.op(.Load, .F64, row, imm: cast(u64, column * 8)))
        sum = b.op(.MulAddF, .F64, y, y, imm: sum)
    }

    let win = b.op(.LtF, .F64, sum, low)
    b.emit({op: .Select, type: .F64, dst: low, a: sum, b: low, imm: win})
    let index = b.op(.Truncate, .I32, k)
    b.emit({op: .Select, type: .I32, dst: best, a: index, b: best, imm: win})
    b.emit({op: .Add, type: .I64, dst: k, a: k, b: one})
    b.branch(b.op(.LtU, .I64, k, limit), scan, guard)

    b.begin(guard)
    let selected = b.op(.ExtendU, .I64, best)
    if form == .Trap
    {
        b.branch(b.op(.Eq, .I64, i, one), fault, commit)
    }
    else
    {
        b.jump(commit)
    }

    b.begin(commit)
    let offset = form == .Unknown ? b.integer(.I64, 0) : b.op(.Shl, .I64, form == .Other ? k : form == .Rows ? i : selected, shift)
    let store  = b.op(.Add, .I64, form == .Alias ? table : output, offset)
    b.store(.I32, store, best)
    if form == .Changed
    {
        b.store(.F64, table, far, 32)
    }

    b.emit({op: .Add, type: .I64, dst: i, a: i, b: one})
    b.branch(b.op(.LtU, .I64, i, count), rows, done)

    b.begin(done)
    b.ret(form == .Escape ? k : selected)
    if form == .Trap
    {
        b.begin(fault)
        b.trap(.Overflow)
    }
}

#test
{
    for form in [Form.Four, .Tail, .Last, .Ties, .Unordered, .Trap, .Strict, .Short, .Alias, .Stride, .Outside, .Carried, .Escape, .Changed, .Other, .Unknown]
    {
        var module: IrModule
        makeSearch(ref module, form)
        module.functions[0].isStrictFloat = form == .Strict
        Swag.require(verifyModule(ref module).isValid())
        let old      = module
        var graph    = loopsOf(ref module.functions[0])
        var search: RowSearch
        let capacity = form == .Short ? 380_u64 : 1089_u64
        let places   = [KeptPlace{16, capacity}, {2048, 4097}]
        let changed  = search.run(ref module.functions[0], ref graph, places)
        Swag.require(changed == (form <= .Trap))
        let check = verifyModule(ref module)
        Swag.require(check.isValid(), check.message.toString())
        if changed
        {
            let before = runOnce(ref old, 0, [])
            let after  = runOnce(ref module, 0, [])
            if form == .Trap
            {
                Swag.require(before.status == .Trapped and before.trap == .Overflow)
                Swag.require(after.status == .Trapped and after.trap == .Overflow)
                continue
            }

            Swag.require(before.isFinished() and after.isFinished() and before.value == after.value)
            if form >= .Peeled and form <= .UnorderedFirst
            {
                var extracts = 0
                for inst in module.functions[0].code where inst.op == .Packed and vectorOpOf(inst.detail) == .Extract
                {
                    extracts += 1
                }

                Swag.require(extracts == ((form == .Peeled or form == .UnorderedFirst) ? 6 : 5))
            }

            let program = expect JitProgram.compile(ref module)
            #[Swag.CallingConvention(.C)]
            alias Search = func()->u64
            let call     = cast(Search, program.address(0))
            let expected = (form == .Peeled or form == .UnorderedFirst) ? 0_u64 : form == .Many ? 16_u64 : form == .Ties ? 1_u64 : (form == .Four or form == .Unordered or form == .Tail) ? 4_u64 : 5_u64
            Swag.require(call() == expected and after.value == expected)
        }
    }
}
