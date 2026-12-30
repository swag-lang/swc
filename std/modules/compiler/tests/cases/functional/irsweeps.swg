#global private

using Core

enum Form
{
    Repeated
    Reordered
    Copy
    Alias
    External
    Carried
    Modified
    Observer
    Partial
    ReadFirst
    Short
    Offset
    WrongStride
    Skip
    Fault
    Strict
}

// Initialize a buffer from a source, then add one to each element. The last
// block accumulates the first element and the caller also sees the last one.
func makeSweeps(module: *IrModule, form: Form)
{
    module.data.resize(256)
    var b = IrWriter.start(module, "sweeps", .I64, [.I64])
    b.function().isStrictFloat = form == .Strict
    let zero    = b.integer(.I64, 0)
    let one     = b.integer(.I64, 1)
    let limit   = b.integer(.I64, 6)
    let initial = form == .Partial ? b.integer(.I64, 3) : limit
    let turns   = b.integer(.I64, 4)
    let scale   = b.integer(.I64, 3)
    let shift   = form == .WrongStride ? b.integer(.I64, 2) : scale
    let source  = b.op(.GlobalAddress, .I64, imm: 16)
    let output  = b.op(.GlobalAddress, .I64, imm: form == .Alias ? 16 : 128)
    b.store(.I64, source, one)
    b.store(.I64, source, limit, 40)
    let round = b.value(.I64)
    let sum   = b.value(.I64)
    let i     = b.value(.I64)
    let j     = b.value(.I64)
    let reset = b.addBlock()
    let fill  = b.addBlock()
    let begin = b.addBlock()
    let apply = b.addBlock()
    let use   = b.addBlock()
    let done  = b.addBlock()
    let trap  = form == .Fault ? b.addBlock() : NoValue
    b.copy(round, zero)
    b.copy(sum, zero)
    if form == .Skip
    {
        b.branch(b.op(.Eq, .I64, zero, one), begin, reset)
    }
    else
    {
        b.jump(reset)
    }

    b.begin(reset)
    b.copy(i, zero)
    b.jump(fill)
    b.begin(fill)
    let disp   = b.op(.Shl, .I64, i, shift)
    let from   = b.op(.Add, .I64, form == .External ? 0 : source, disp)
    let target = b.op(.Add, .I64, output, disp)
    let value  = b.op(.Load, .I64, from)
    let inc    = form == .ReadFirst ? b.op(.Load, .I64, target) : (form == .Carried or form == .Reordered) ? round : one
    b.store(.I64, target, b.op(.Add, .I64, value, inc), form == .Offset ? 8 : 0)
    let next = form == .Copy ? b.value(.I64) : i
    b.emit({op: .Add, type: .I64, dst: next, a: i, b: one})
    if form == .Copy
    {
        b.copy(i, next)
    }

    b.branch(b.op(.LtU, .I64, next, initial), fill, begin)

    b.begin(begin)
    b.copy(j, zero)
    if form == .Fault
    {
        b.branch(b.op(.Eq, .I64, round, one), trap, apply)
    }
    else
    {
        b.jump(apply)
    }

    b.begin(apply)
    let cell    = b.op(.Add, .I64, output, b.op(.Shl, .I64, j, scale))
    let changed = b.op(.Add, .I64, b.op(.Load, .I64, cell), one)
    b.store(.I64, cell, changed)
    b.emit({op: .Add, type: .I64, dst: j, a: j, b: one})
    b.branch(b.op(.LtS, .I64, j, limit), apply, use)

    b.begin(use)
    let first = b.op(.Load, .I64, output)
    b.emit({op: .Add, type: .I64, dst: sum, a: sum, b: first})
    if form == .Modified
    {
        b.store(.I64, source, sum)
    }

    if form == .Observer
    {
        discard b.call(.Call, .Void, 1, [output])
    }

    b.emit({op: .Add, type: .I64, dst: round, a: round, b: one})
    b.branch(b.op(.LtU, .I64, round, turns), reset, done)
    b.begin(done)
    b.ret(b.addTo(sum, b.op(.Load, .I64, output, imm: 40)))
    if form == .Fault
    {
        b.begin(trap)
        b.trap(.Bounds)
    }

    if form == .Observer
    {
        var observer = IrWriter.start(module, "observe", .Void, [.I64])
        observer.store(.I64, 0, observer.integer(.I64, 5))
        observer.retVoid()
    }
}

#test
{
    for form in [Form.Repeated, .Reordered, .Copy, .Alias, .Carried, .Modified, .Observer, .Partial, .ReadFirst, .Short, .Offset, .WrongStride, .Skip, .Fault, .Strict, .External]
    {
        var module: IrModule
        makeSweeps(ref module, form)
        if form == .Reordered
        {
            // The final block writes the counter used by the fill. Store its
            // instructions first without changing the order of execution.
            let function = ref module.functions[0]
            var code: Array!{IrInst}
            for i in [0_u32, 5, 1, 2, 3, 4, 6]
            {
                let block = ref function.blocks[i]
                let start = cast(u32, code.count)
                code.add(function.code[block.first until block.first + block.count])
                block.first = start
            }

            function.code = #move code
        }

        Swag.require(verifyModule(ref module).isValid())
        let old      = module
        var graph    = loopsOf(ref module.functions[0])
        var mover: SweepMover
        let capacity = form == .Short ? 48_u64 : 57_u64
        let places   = [KeptPlace{16, 49}, {128, capacity}]
        let moved    = mover.run(ref module.functions[0], ref graph, places)
        Swag.require(moved == (form == .Repeated or form == .Copy))
        Swag.require(verifyModule(ref module).isValid())
        if form == .External or form == .WrongStride
        {
            continue
        }

        let before = runOnce(ref old, 0, [0])
        let after  = runOnce(ref module, 0, [0])
        if form == .Fault
        {
            Swag.require(before.status == .Trapped and before.trap == .Bounds)
            Swag.require(after.status == .Trapped and after.trap == .Bounds)
            continue
        }

        Swag.require(before.isFinished() and after.isFinished() and before.value == after.value)
        if moved
        {
            Swag.require(after.value == 12 * 31 + 8)
            let program = expect JitProgram.compile(ref module)
            #[Swag.CallingConvention(.C)]
            alias SweepCall = func(u64)->u64
            let call = cast(SweepCall, program.address(0))
            Swag.require(call(0) == after.value)
        }
    }
}
