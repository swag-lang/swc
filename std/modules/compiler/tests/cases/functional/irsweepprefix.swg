#global private

using Core

enum Form
{
    Basic
    Limit
    Late
    Suffix
    Alias
    Distant
    Output
    Turn
    Step
    Shift
    Guard
    Skip
    Short
    Single
    Brief
    Strict
}

// The first pass writes every element. Feedback through source[2] can
// change a result or cause a failure on a later pass.
func makePrefixSweep(module: *IrModule, form: Form)
{
    module.data.resize(8192)
    var b = IrWriter.start(module, "prefix", .I64, [])
    b.function().isStrictFloat = form == .Strict
    let zero    = b.integer(.I64, 0)
    let one     = b.integer(.I64, 1)
    let scale   = b.integer(.I64, 3)
    let limit   = b.integer(.I64, 256)
    let turns   = b.integer(.I64, form == .Single ? 1 : form == .Brief ? 31 : 40)
    let maximum = b.integer(.I64, form == .Late ? 2 : 64)
    let source  = b.op(.GlobalAddress, .I64, imm: 16)
    let output  = b.op(.GlobalAddress, .I64, imm: form == .Alias ? 16 : 4096)
    if form == .Suffix
    {
        b.store(.I64, source, limit, 1024)
    }

    let round   = b.value(.I64)
    let i       = b.value(.I64)
    let start   = b.addBlock()
    let check   = b.addBlock()
    let write   = b.addBlock()
    let use     = b.addBlock()
    let done    = b.addBlock()
    let failure = b.addBlock()
    b.copy(round, zero)
    if form == .Skip
    {
        b.branch(b.op(.Eq, .I64, zero, one), done, start)
    }
    else
    {
        b.jump(start)
    }

    b.begin(start)
    b.copy(i, zero)
    b.jump(check)

    b.begin(check)
    let offset  = b.op(.Shl, .I64, i, scale)
    let address = b.op(.Add, .I64, source, offset)
    let value   = b.op(.Load, .I64, address, imm: form == .Shift ? 8 : 0)
    let bad     = b.op(.LtU, .I64, maximum, form == .Guard ? round : value)
    b.branch(bad, failure, write)

    b.begin(write)
    let cell    = b.op(.Add, .I64, output, offset)
    let updated = b.op(.Add, .I64, value, form == .Step ? round : one)
    b.store(.I64, cell, form == .Turn ? round : updated)
    b.emit({op: .Add, type: .I64, dst: i, a: i, b: one})
    b.branch(b.op(.LtU, .I64, i, limit), check, use)

    b.begin(use)
    let offsetBytes = form == .Distant ? 64_u64 : form == .Limit ? 56_u64 : 16_u64
    let result      = b.op(.Load, .I64, output, imm: offsetBytes)
    b.store(.I64, form == .Output ? output : source, result, offsetBytes)
    b.emit({op: .Add, type: .I64, dst: round, a: round, b: one})
    b.branch(b.op(.LtU, .I64, round, turns), start, done)
    b.begin(done)
    let middle = b.op(.Load, .I64, output, imm: 1024)
    b.ret(form == .Skip ? middle : b.op(.Add, .I64, b.op(.Add, .I64, middle, updated), result))
    b.begin(failure)
    b.trap(.Overflow)
}

#test
{
    for form in [Form.Basic, .Limit, .Late, .Suffix, .Alias, .Distant, .Output, .Turn, .Step, .Shift, .Guard, .Skip, .Short, .Single, .Brief, .Strict]
    {
        var module: IrModule
        makePrefixSweep(ref module, form)
        Swag.require(verifyModule(ref module).isValid())
        let old      = module
        let capacity = form == .Short ? 2048_u64 : 2049_u64
        let places   = [KeptPlace{16, capacity}, {4096, 2049}]
        var graph    = loopsOf(ref module.functions[0])
        var mover: SweepMover
        let moved    = mover.repeatPrefix(ref module.functions[0], ref graph, places)
        Swag.require(moved == (form == .Basic or form == .Limit or form == .Late or form == .Suffix))
        Swag.require(verifyModule(ref module).isValid())
        if not moved
        {
            continue
        }

        let before = runOnce(ref old, 0, [])
        let after  = runOnce(ref module, 0, [])
        if form == .Late or form == .Suffix
        {
            Swag.require(before.status == .Trapped and before.trap == .Overflow)
            Swag.require(after.status == .Trapped and after.trap == .Overflow)
            continue
        }

        Swag.require(before.isFinished() and after.isFinished() and before.value == 42 and after.value == 42)
        let program = expect JitProgram.compile(ref module)
        #[Swag.CallingConvention(.C)]
        alias PrefixCall = func()->u64
        let call = cast(PrefixCall, program.address(0))
        Swag.require(call() == 42)
    }
}
