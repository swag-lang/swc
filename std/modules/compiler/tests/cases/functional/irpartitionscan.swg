#global private

using Core

enum Form
{
    Basic
    Equal
    Sorted
    Reverse
    First
    Last
    Visible
    OtherKey
    Step
    OtherStore
    SameWord
    Weak
    Shift
    Short
    Checked
    NoLeftStop
    NoRightStop
    WrongLimit
    Observe
}

// Both scans stop at a word equal to the pivot. Some input windows
// contain no stops, others alternate stops on the two sides.
func makeScan(module: *IrModule, form: Form, n: u64)
{
    let checked = form == .Checked or
                  form == .NoLeftStop or
                  form == .NoRightStop or
                  form == .WrongLimit or
                  form == .Observe
    module.data.resize(1024)
    for k in n
    {
        let i = cast(u32, k)
        var v = (i * 13 + 19) % 31
        if form == .Equal
        {
            v = 15
        }

        if form == .Sorted
        {
            v = i * 31 / cast(u32, n)
        }

        if form == .Reverse
        {
            v = 30 - i * 31 / cast(u32, n)
        }

        if form == .First
        {
            v = k == 0 ? 15 : 30
        }

        if form == .Last
        {
            v = k == n - 1 ? 15 : 0
        }

        if form != .Last and form != .First and k == n / 2
        {
            v = 15
        }

        if form == .NoLeftStop
        {
            v = 1
        }

        if form == .NoRightStop
        {
            v = 30
        }

        module.data[16 + 4 * k] = cast(u8, v)
        if v >= 15
        {
            module.data[19 + 4 * k] = 128
        }
    }

    var b         = IrWriter.start(module, "scan", .I64, [.I64])
    let base      = b.op(.GlobalAddress, .I64, imm: 16)
    let key       = b.integer(.I32, 0x8000000F)
    let other     = b.integer(.I32, 0x80000010)
    let zero      = b.integer(.I64, 0)
    let one       = b.integer(.I64, 1)
    let minus     = b.integer(.I64, -1)
    let shift     = b.integer(.I64, form == .Shift ? 3 : 2)
    let limit     = b.integer(.I64, 252)
    let bound     = b.integer(.I64, form == .WrongLimit ? 251 : 252)
    let left      = b.value(.I64)
    let right     = b.value(.I64)
    let a         = b.value(.I64)
    let c         = b.value(.I64)
    let x         = b.value(.I32)
    let y         = b.value(.I32)
    let begin     = b.addBlock()
    let lowerRead = checked ? b.addBlock() : begin
    let next      = b.addBlock()
    let end       = b.addBlock()
    let upperRead = checked ? b.addBlock() : end
    let prev      = b.addBlock()
    let test      = b.addBlock()
    let change    = b.addBlock()
    let again     = b.addBlock()
    let done      = b.addBlock()
    let below     = checked ? b.addBlock() : NoValue
    let above     = checked ? b.addBlock() : NoValue

    if form == .Visible
    {
        b.copy(a, zero)
    }

    b.copy(left, zero)
    b.copy(right, 0)
    b.branch(b.op(.LeS, .I64, left, right), begin, done)
    b.begin(begin)
    if checked
    {
        b.branch(b.op(.LeU, .I64, limit, left), below, lowerRead)
        b.begin(lowerRead)
    }

    let head = b.op(.Shl, .I64, left, shift)
    b.emit({op: .Add, type: .I64, dst: a, a: base, b: head})
    b.emit({op: .Load, type: .I32, dst: x, a: a})
    b.branch(b.op(form == .Weak ? .LeU : .LtU, .I32, x, key), next, end)
    b.begin(next)
    let lo = b.op(.Add, .I64, left, one)
    b.copy(left, lo)
    if checked
    {
        b.branch(b.op(.LeU, .I64, limit, lo), below, lowerRead)
    }
    else
    {
        let lower = b.op(.Shl, .I64, lo, shift)
        b.emit({op: .Add, type: .I64, dst: a, a: base, b: lower})
        b.emit({op: .Load, type: .I32, dst: x, a: a})
        b.branch(b.op(.LtU, .I32, x, key), next, end)
    }

    b.begin(end)
    if checked
    {
        b.branch(b.op(.LeU, .I64, limit, right), above, upperRead)
        b.begin(upperRead)
    }

    let back = b.op(.Shl, .I64, right, shift)
    b.emit({op: .Add, type: .I64, dst: c, a: base, b: back})
    b.emit({op: .Load, type: .I32, dst: y, a: c})
    b.branch(b.op(.LtU, .I32, key, y), prev, test)
    b.begin(prev)
    let hi = b.op(.Add, .I64, right, minus)
    b.copy(right, hi)
    if checked
    {
        b.branch(b.op(.LeU, .I64, bound, hi), above, upperRead)
    }
    else
    {
        let upper = b.op(.Shl, .I64, hi, shift)
        b.emit({op: .Add, type: .I64, dst: c, a: base, b: upper})
        b.emit({op: .Load, type: .I32, dst: y, a: c})
        b.branch(b.op(.LtU, .I32, form == .OtherKey ? other : key, y), prev, test)
    }

    b.begin(test)
    b.branch(b.op(.LeS, .I64, left, right), change, again)
    b.begin(change)
    b.store(.I32, a, y)
    b.store(.I32, form == .OtherStore ? a : c, form == .SameWord ? y : x)
    b.copy(left, b.op(.Add, .I64, left, form == .Step ? minus : one))
    b.copy(right, b.op(.Add, .I64, right, minus))
    b.jump(again)
    b.begin(again)
    b.branch(b.op(.LeS, .I64, left, right), begin, done)
    b.begin(done)
    b.ret(b.op(.Sub, .I64, b.op(.Shl, .I64, form == .Visible ? a : left, b.integer(.I64, 32)), right))
    if checked
    {
        b.begin(below)
        if form == .Observe
        {
            b.store(.I64, base, right)
        }

        b.trap(.Bounds)
        b.begin(above)
        b.trap(.Bounds)
    }
}

#test
{
    for form in Form
    {
        for n in [2_u64, 16, 63, 64, 65, 66, 79, 80, 81, 143]
        {
            var module: IrModule
            makeScan(ref module, form, n)
            Swag.require(verifyModule(ref module).isValid())
            let old     = module
            var graph   = loopsOf(ref module.functions[0])
            var pass: PartitionScan
            let places  = [KeptPlace{16, form == .Short ? 257 : 1009}]
            let changed = pass.run(ref module.functions[0], ref graph, places)
            Swag.require(changed == (form == .Basic or
                                     form == .Equal or
                                     form == .Sorted or
                                     form == .Reverse or
                                     form == .First or
                                     form == .Last or
                                     form == .Checked or
                                     form == .NoLeftStop or
                                     form == .NoRightStop))
            Swag.require(verifyModule(ref module).isValid())
            if not changed
            {
                continue
            }

            optimizeModule(ref module, .Full)
            var before, after: Interpreter
            requireLoaded(ref before, ref old)
            requireLoaded(ref after, ref module)
            let x = before.call(0, [n - 1])
            let y = after.call(0, [n - 1])
            if form == .NoLeftStop or form == .NoRightStop
            {
                Swag.require(x.status == .Trapped and
                             y.status == .Trapped and
                             x.trap == .Bounds and
                             y.trap == .Bounds)
                continue
            }

            Swag.require(x.isFinished() and y.isFinished() and x.value == y.value)
            let program = expect JitProgram.compile(ref module)
            #[Swag.CallingConvention(.C)]
            alias ScanCall = func(u64)->u64
            let call = cast(ScanCall, program.address(0))
            Swag.require(call(n - 1) == x.value)
            let a = Swag.makeSlice(cast(*u8, before.dataAddress(0)), 1024)
            let b = Swag.makeSlice(cast(*u8, after.dataAddress(0)), 1024)
            let c = Swag.makeSlice(cast(*u8, program.dataAddress(0)), 1024)
            for i in 1024
            {
                Swag.require(a[i] == b[i] and a[i] == c[i])
            }
        }
    }
}
