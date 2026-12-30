#global private

using Core

enum Form
{
    Basic
    Start
    Shift
    Step
    Swap
    Changed
    OtherSign
}

// For an upper endpoint large enough to wrap, stop on the first
// negative midpoint. The final upper endpoint then shows its rounding.
func makeInterval(module: *IrModule, type: IrType, form: Form)
{
    var b     = IrWriter.start(module, "bisect", .I64, [.I64])
    let zero  = b.integer(type, 0)
    let one   = b.integer(type, 1)
    let step  = form == .Step ? b.integer(type, 2) : one
    let shift = form == .Shift ? b.integer(type, 2) : one
    let sign  = b.integer(type, type == .I32 ? 31 : 63)
    let low   = b.value(type)
    let high  = b.value(type)
    let loop  = b.addBlock()
    let done  = b.addBlock()
    b.copy(low, form == .Start ? one : zero)
    b.copy(high, type == .I32 ? b.op(.Truncate, type, 0) : 0_u32)
    b.branch(b.op(form == .OtherSign ? .LtU : .LtS, type, zero, high), loop, done)
    b.begin(loop)
    let sum  = b.op(.Add, type, low, high)
    let mask = b.op(.ShrS, type, sum, sign)
    let bias = b.op(.ShrU, type, mask, sign)
    let mid  = b.op(.ShrS, type, b.op(.Add, type, sum, bias), shift)
    let take = b.op(.LtS, type, zero, mid)
    if form == .Changed
    {
        b.copy(low, one)
    }

    let next = b.op(.Add, type, mid, step)
    b.emit({op: .Select, type: type, dst: low, a: next, b: low, imm: take})
    b.emit({op: .Select, type: type, dst: high, a: high, b: form == .Swap ? low : mid, imm: take})
    b.branch(b.op(.LtS, type, low, high), loop, done)
    b.begin(done)
    b.ret(type == .I32 ? b.op(.ExtendS, .I64, high) : high)
}

#test
{
    for type in [IrType.I32, .I64]
    {
        for form in Form
        {
            var module: IrModule
            makeInterval(ref module, type, form)
            Swag.require(verifyModule(ref module).isValid())
            let old   = module
            var graph = loopsOf(ref module.functions[0])
            var pass: Bisection
            Swag.require(pass.run(ref module.functions[0], ref graph) == (form == .Basic))
            Swag.require(verifyModule(ref module).isValid())
            if form != .Basic
            {
                continue
            }

            optimizeModule(ref module, .Full)
            let limit   = type == .I32 ? 1_u64 << 30 : 1_u64 << 62
            let program = expect JitProgram.compile(ref module)
            #[Swag.CallingConvention(.C)]
            alias SearchCall = func(u64)->u64
            let call = cast(SearchCall, program.address(0))
            for n in [0_u64, 1, 2, 3, 5, 10, limit - 1, limit, limit + 1, limit + 3, limit * 2 - 1, limit * 2, Swag.U64.Max]
            {
                let before = runOnce(ref old, 0, [n])
                let after  = runOnce(ref module, 0, [n])
                Swag.require(before.isFinished() and after.isFinished() and before.value == after.value)
                Swag.require(call(n) == after.value)
            }
        }
    }
}
