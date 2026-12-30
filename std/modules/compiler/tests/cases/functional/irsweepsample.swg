#global private

using Core

enum Form
{
    Basic
    Narrow
    Copy
    Alias
    Stride
    Short
    Offset
    Mutable
    Indirect
    Carried
    Flag
    Trap
    Observer
    Many
    Skip
    Single
    Empty
    Strict
}

// Every turn changes the input through a selected result. After the last
// turn both the untouched middle and the last computed value are live.
func makeSample(module: *IrModule, form: Form)
{
    module.data.resize(8192)
    var b = IrWriter.start(module, "sample", .I64, [.I64])
    b.function().isStrictFloat = form == .Strict
    let type   = form == .Narrow ? IrType.I32 : IrType.I64
    let zero   = b.integer(.I64, 0)
    let one    = b.integer(.I64, 1)
    let scale  = b.integer(.I64, 3)
    let stride = form == .Stride ? b.integer(.I64, 2) : scale
    let limit  = b.integer(.I64, 256)
    let begin  = b.integer(type, 0)
    let step   = b.integer(type, 1)
    let turns  = b.integer(type, form == .Single ? 1 : 5)
    let source = b.op(.GlobalAddress, .I64, imm: 16)
    let output = b.op(.GlobalAddress, .I64, imm: form == .Alias ? 16 : 4096)
    b.store(.I64, source, one)
    let round = b.value(type)
    let i     = b.value(.I64)
    let sum   = b.value(.I64)
    let start = b.addBlock()
    let body  = b.addBlock()
    let use   = b.addBlock()
    let done  = b.addBlock()
    let more  = b.value(.I8)
    if form == .Flag
    {
        b.copy(more, b.integer(.I8, 0))
    }

    b.copy(round, begin)
    b.copy(sum, zero)
    if form == .Skip
    {
        b.branch(b.op(.Eq, .I64, zero, one), done, start)
    }
    else
    {
        b.jump(start)
    }

    b.begin(start)
    let key = type == .I64 ? round : b.op(.ExtendU, .I64, round)
    b.copy(i, zero)
    b.jump(body)

    b.begin(body)
    let offset = b.op(.Shl, .I64, i, scale)
    let slot   = b.op(.Add, .I64, output, b.op(.Shl, .I64, i, stride))
    let byte   = b.op(.Load, .I64, b.op(.Add, .I64, source, offset))
    let delta  = form == .Trap ? b.op(.DivU, .I64, key, b.op(.Sub, .I64, i, one)) : key
    let add    = form == .Flag ? b.op(.ExtendU, .I64, more) : delta
    let next   = b.op(.Add, .I64, b.op(.Add, .I64, byte, add), i)
    if form == .Carried
    {
        b.emit({op: .Add, type: .I64, dst: sum, a: sum, b: next})
    }

    b.store(.I64, slot, next)
    if form == .Copy
    {
        let added = b.op(.Add, .I64, i, one)
        b.copy(i, added)
        b.branch(b.op(.LtU, .I64, added, limit), body, use)
    }
    else
    {
        b.emit({op: .Add, type: .I64, dst: i, a: i, b: one})
        b.emit({op: .LtU, type: .I64, dst: more, a: i, b: limit})
        b.branch(more, body, use)
    }

    b.begin(use)
    if form != .Empty
    {
        let observed = b.op(.Load, .I64, form == .Indirect ? 0 : output, imm: form == .Offset ? 3 : 0)
        b.emit({op: .Add, type: .I64, dst: sum, a: sum, b: observed})
        b.store(.I64, form == .Mutable ? output : source, sum)
    }

    if form == .Many
    {
        for j in 4
        {
            let item = b.op(.Load, .I64, output, imm: cast(u64, j + 1) * 8)
            b.emit({op: .Add, type: .I64, dst: sum, a: sum, b: item})
        }
    }

    if form == .Observer
    {
        discard b.call(.Call, .Void, 1, [output])
    }

    b.emit({op: .Add, type: type, dst: round, a: round, b: step})
    b.branch(b.op(.LtS, type, round, turns), start, done)
    b.begin(done)
    let middle = b.op(.Load, .I64, output, imm: 48)
    b.ret(b.addTo(sum, b.op(.Add, .I64, middle, form == .Skip ? one : next)))

    if form == .Observer
    {
        var observer = IrWriter.start(module, "observe", .Void, [.I64])
        observer.store(.I64, 0, observer.integer(.I64, 5))
        observer.retVoid()
    }
}

#test
{
    for form in [Form.Basic, .Narrow, .Copy, .Alias, .Stride, .Short, .Offset, .Mutable, .Indirect, .Carried, .Flag, .Trap, .Observer, .Many, .Skip, .Single, .Empty, .Strict]
    {
        var module: IrModule
        makeSample(ref module, form)
        Swag.require(verifyModule(ref module).isValid())
        let old      = module
        let capacity = form == .Short ? 2048_u64 : 2049_u64
        let places   = [KeptPlace{16, 2049}, {4096, capacity}]
        var graph    = loopsOf(ref module.functions[0])
        var mover: SweepMover
        let moved    = mover.run(ref module.functions[0], ref graph, places)
        Swag.require(moved == (form == .Basic or form == .Narrow or form == .Copy or form == .Empty))
        Swag.require(verifyModule(ref module).isValid())
        if form == .Indirect or form == .Stride
        {
            continue
        }

        let before = runOnce(ref old, 0, [0])
        let after  = runOnce(ref module, 0, [0])
        if form == .Trap
        {
            Swag.require(before.status == .Trapped and before.trap == after.trap and after.status == .Trapped)
            continue
        }

        Swag.require(before.isFinished() and after.isFinished() and before.value == after.value)
        if moved
        {
            let program = expect JitProgram.compile(ref module)
            #[Swag.CallingConvention(.C)]
            alias SampleCall = func(u64)->u64
            let call = cast(SampleCall, program.address(0))
            Swag.require(call(0) == after.value)
        }
    }
}
