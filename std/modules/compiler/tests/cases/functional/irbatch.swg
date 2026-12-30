#global private

using Core

enum Form
{
    Basic
    Empty
    Short
    Tail
    Small
    Smaller
    Divide
    Partial
    Observed
    Dependency
    Reverse
    Writes
    Hidden
    Early
    Guarded
    Trapped
    Strict
}

// The state and the bytes beyond the current terminator are both read
// every turn. Shorter strings must retain the previous suffix.
func makeBatch(module: *IrModule, form: Form)
{
    module.data.resize(64)
    var b = IrWriter.start(module, "batch", .I64, [.I64])
    b.function().isStrictFloat = form == .Strict
    let zero        = b.integer(.I64, 0)
    let one         = b.integer(.I64, 1)
    let start       = b.integer(.I32, 0)
    let step        = b.integer(.I32, 1)
    let mod         = b.integer(.I32, form == .Divide ? 0 : (form == .Small ? 5 : 7))
    let limit       = b.integer(.I32, form == .Tail ? 257 : 256)
    let term        = b.integer(.I8, 0)
    let extra       = form == .Empty ? zero : one
    let globalState = b.op(.GlobalAddress, .I64, imm: 16)
    let base        = b.op(.SlotAddress, .I64, b.slot(form == .Short ? 7 : 8))
    b.emit({op: .MemZero, dst: NoValue, a: base, imm: form == .Short or form == .Partial ? 7 : 8})
    if form == .Hidden
    {
        b.store(.I64, globalState, base)
    }

    let head  = b.addBlock()
    let body  = b.addBlock()
    let last  = b.addBlock()
    let read  = b.addBlock()
    let use   = b.addBlock()
    let tail  = b.addBlock()
    let done  = b.addBlock()
    let state = b.value(.I32)
    let round = b.value(.I32)
    let i     = b.value(.I64)
    let sum   = b.value(.I64)
    b.copy(round, start)
    b.copy(state, form == .Empty ? b.integer(.I32, 6) : step)
    b.copy(sum, zero)
    b.jump(head)

    b.begin(head)
    b.emit({op: .Add, type: .I32, dst: state, a: state, b: form == .Reverse ? round : step})
    b.store(.I32, globalState, state)
    let n      = b.op(.RemU, .I32, state, mod)
    let length = b.op(.Add, .I64, b.op(.ExtendU, .I64, n), extra)
    b.copy(i, zero)
    b.branch(b.op(.LtU, .I64, zero, length), body, read)
    b.begin(body)
    let ptr = b.op(.Add, .I64, base, i)
    b.emit({op: .Add, type: .I32, dst: state, a: state, b: step})
    b.store(.I8, ptr, b.op(.Truncate, .I8, state))
    b.emit({op: .Add, type: .I64, dst: i, a: i, b: one})
    b.branch(b.op(.LtU, .I64, i, length), body, last)
    b.begin(last)
    b.store(.I32, globalState, state)
    b.jump(read)

    b.begin(read)
    b.store(.I8, b.op(.Add, .I64, base, length), term)
    let word    = b.op(.Load, .I64, base)
    let current = form == .Dependency ? state : b.op(.Load, .I32, globalState)
    if form == .Writes
    {
        b.store(.I32, globalState, start)
    }

    if form == .Observed
    {
        b.emit({op: .MemZero, dst: NoValue, a: base, imm: 2})
    }

    let guard = form == .Guarded or form == .Trapped
    let bad   = guard ? b.addBlock() : NoValue
    if guard
    {
        let maximum = b.integer(.I32, form == .Trapped ? 6 : 4096)
        b.branch(b.op(.LeU, .I32, maximum, current), bad, use)
    }
    else if form == .Early
    {
        b.branch(b.op(.Eq, .I32, current, step), done, use)
    }
    else
    {
        b.jump(use)
    }

    b.begin(use)
    let key = b.op(.Add, .I64, word, b.op(.ExtendU, .I64, current))
    b.emit({op: .Add, type: .I64, dst: sum, a: sum, b: key})
    b.jump(tail)
    b.begin(tail)
    b.emit({op: .Add, type: .I32, dst: round, a: round, b: step})
    b.branch(b.op(.LtS, .I32, round, limit), head, done)
    b.begin(done)
    b.ret(b.addTo(sum, b.op(.ExtendU, .I64, state)))
    if guard
    {
        b.begin(bad)
        b.trap(.Bounds)
    }
}

#test
{
    for form in [Form.Basic, .Empty, .Short, .Tail, .Small, .Smaller, .Divide, .Partial, .Observed, .Dependency, .Reverse, .Writes, .Hidden, .Early, .Guarded, .Trapped, .Strict]
    {
        var module: IrModule
        makeBatch(ref module, form)
        Swag.require(verifyModule(ref module).isValid())
        let old      = module
        let capacity = form == .Smaller ? 4_u64 : 5_u64
        let places   = [KeptPlace{16, capacity}]
        var graph    = loopsOf(ref module.functions[0])
        var batch: OutputBatch
        let moved    = batch.run(ref module.functions[0], ref graph, places)
        Swag.require(moved == (form == .Basic or form == .Empty or form == .Guarded or form == .Trapped))
        Swag.require(verifyModule(ref module).isValid())
        if form == .Short
        {
            continue
        }

        let before = runOnce(ref old, 0, [0])
        let after  = runOnce(ref module, 0, [0])
        if form == .Trapped
        {
            Swag.require(before.status == .Trapped and before.trap == after.trap and after.status == .Trapped)
            var observer: Interpreter
            requireLoaded(ref observer, ref module)
            let result = observer.call(0, [0])
            Swag.require(result.status == .Trapped and deref cast(*u32, observer.dataAddress(16)) == 13)
            continue
        }

        if form == .Divide
        {
            Swag.require(before.status == .Trapped and before.trap == after.trap and after.status == .Trapped)
            continue
        }

        Swag.require(before.isFinished() and after.isFinished() and before.value == after.value)
        if moved
        {
            let program = expect JitProgram.compile(ref module)
            #[Swag.CallingConvention(.C)]
            alias BatchCall = func(u64)->u64
            let call = cast(BatchCall, program.address(0))
            Swag.require(call(0) == after.value)
        }
    }
}
