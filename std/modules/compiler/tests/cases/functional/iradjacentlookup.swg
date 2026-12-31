#global private

using Core

enum Form
{
    Basic
    Tail
    Cross
    Table
    Output
    Short
    Wrong
    Limit
    Visible
    Written
    Change
    Earlier
}

const Count  = 129_u64
const Source = 536_u64
const Field  = 1060_u64

func buildPairs(module: *IrModule, form: Form)
{
    module.data.resize(3072)
    for i in Count
    {
        module.data[Source + 4 * i] = cast(u8, (17 * i + 13) % Count)
        module.data[Field + 4 * i]  = cast(u8, (7 * i + 35) % 241)
    }

    // One invalid index makes the store hit the element just read.
    // The following turn must read its new value, not the saved pair.
    if form == .Cross
    {
        module.data[Source + 4 * 3] = 133
    }

    var b        = IrWriter.start(module, "pairs", .I64, [.I64])
    let indices  = b.op(.GlobalAddress, .I64, imm: Source)
    let table    = b.op(.GlobalAddress, .I64, imm: Field)
    let out      = b.op(.GlobalAddress, .I64, imm: form == .Table ? Field : form == .Output ? Source : 16)
    let limit    = b.integer(.I32, cast(s64, Count))
    let max      = b.integer(.I64, cast(s64, Count) + (form == .Limit ? 1 : 0))
    let delta    = b.value(.I32)
    let alt      = b.integer(.I32, 2)
    let minus    = b.integer(.I32, -1)
    let step     = b.integer(.I64, 1)
    let mask     = b.integer(.I32, 127)
    let two      = b.integer(.I64, 2)
    let back     = b.integer(.I64, form == .Earlier ? -2 : -1)
    let x        = b.value(.I32)
    let y        = b.value(.I32)
    let i        = b.value(.I64)
    let first    = b.addBlock()
    let loadX    = b.addBlock()
    let defaultX = b.addBlock()
    let second   = b.addBlock()
    let loadY    = b.addBlock()
    let defaultY = b.addBlock()
    let tail     = b.addBlock()
    let done     = b.addBlock()
    b.copy(delta, b.integer(.I32, form == .Tail ? 91 : 1))
    b.copy(i, step)
    b.jump(first)

    b.begin(first)
    let left = b.op(.Add, .I64, i, back)
    let old  = b.op(.Load, .I32, b.op(.Add, .I64, indices, b.op(.Shl, .I64, left, two)))
    let key  = b.op(.Load, .I32, b.op(.Add, .I64, indices, b.op(.Shl, .I64, i, two)))
    let a    = b.op(.Add, .I32, old, delta)
    b.branch(b.op(.LtS, .I32, a, limit), loadX, defaultX)

    b.begin(loadX)
    let ax = b.op(.Shl, .I64, b.op(.ExtendU, .I64, a), two)
    b.emit({op: .Load, type: .I32, dst: x, a: b.op(.Add, .I64, table, ax)})
    b.jump(second)
    b.begin(defaultX)
    b.copy(x, minus)
    b.jump(second)

    b.begin(second)
    let c = b.op(.Add, .I32, key, form == .Wrong ? alt : delta)
    b.branch(b.op(.LtS, .I32, c, limit), loadY, defaultY)
    b.begin(loadY)
    let cy = b.op(.Shl, .I64, b.op(.ExtendU, .I64, c), two)
    b.emit({op: .Load, type: .I32, dst: y, a: b.op(.Add, .I64, table, cy)})
    b.jump(tail)
    b.begin(defaultY)
    b.copy(y, minus)
    b.jump(tail)

    b.begin(tail)
    let lx      = b.op(.Shl, .I64, b.op(.ExtendU, .I64, old), two)
    let prev    = b.op(.Load, .I32, b.op(.Add, .I64, table, lx))
    let rx      = b.op(.Shl, .I64, b.op(.ExtendU, .I64, key), two)
    let current = b.op(.Load, .I32, b.op(.Add, .I64, table, rx))
    let both    = b.op(.Xor, .I32, b.op(.Xor, .I32, prev, current), b.op(.Xor, .I32, x, y))
    let sum     = b.op(.And, .I32, both, mask)
    if form == .Written
    {
        b.store(.I32, table, sum)
    }

    if form == .Change
    {
        b.copy(delta, alt)
    }

    b.store(.I32, b.op(.Add, .I64, out, rx), sum)
    b.emit({op: .Add, type: .I64, dst: i, a: i, b: step})
    b.branch(b.op(.LtS, .I64, i, max), first, done)
    b.begin(done)
    b.ret(b.op(.ExtendU, .I64, form == .Visible ? old : sum))
}

#test
{
    for form in Form
    {
        var module: IrModule
        buildPairs(ref module, form)
        Swag.require(verifyModule(ref module).isValid())
        let old     = module
        var graph   = loopsOf(ref module.functions[0])
        var pass: AdjacentLookup
        let places  = [KeptPlace{16, form == .Short ? 513 : 517}, {Source, 517}, {Field, 517}]
        let changed = pass.run(ref module.functions[0], ref graph, places)
        Swag.require(changed == (form == .Basic or form == .Tail or form == .Cross))
        Swag.require(verifyModule(ref module).isValid())
        if not changed
        {
            continue
        }

        optimizeModule(ref module, .Full)
        var before, after: Interpreter
        requireLoaded(ref before, ref old)
        requireLoaded(ref after, ref module)
        let x = before.call(0, [0])
        let y = after.call(0, [0])
        Swag.require(x.isFinished() and y.isFinished() and x.value == y.value)
        let program = expect JitProgram.compile(ref module)
        #[Swag.CallingConvention(.C)]
        alias PairCall = func(u64)->u64
        let call = cast(PairCall, program.address(0))
        Swag.require(call(0) == x.value)
        let a = Swag.makeSlice(cast(*u8, before.dataAddress(0)), 3072)
        let b = Swag.makeSlice(cast(*u8, after.dataAddress(0)), 3072)
        let c = Swag.makeSlice(cast(*u8, program.dataAddress(0)), 3072)
        for i in 3072
        {
            Swag.require(a[i] == b[i] and a[i] == c[i])
        }
    }
}
