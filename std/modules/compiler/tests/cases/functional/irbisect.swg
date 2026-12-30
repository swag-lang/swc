#global #[Swag.StrictSafety]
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
            var call: maybe SearchCall
            #[Swag.Trusted("The fixture emits this C signature as function zero, and the program lives through the call")]
            {
                call = cast(SearchCall, program.address(0))
            }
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

enum GuardForm
{
    Basic
    Signed
    Large
    NoBounds
    BadMask
    BadMid
    OtherEdge
}

func makeCheckedInterval(module: *IrModule, form: GuardForm)
{
    var b        = IrWriter.start(module, "checked", .I64, [.I64, .I64])
    let zero     = b.integer(.I32, 0)
    let one      = b.integer(.I32, 1)
    let sign     = b.integer(.I32, 31)
    let limit    = b.integer(.I64, form == .Large ? 0x40000001 : 31)
    let low      = b.op(.Truncate, .I32, 0)
    let high     = b.op(.Truncate, .I32, 1)
    let sumBlock = b.addBlock()
    let half     = b.addBlock()
    let step     = b.addBlock()
    let done     = b.addBlock()
    let overflow = b.addBlock()
    let bounds   = b.addBlock()
    b.branch(b.op(.LtS, .I32, low, high), sumBlock, form == .OtherEdge ? overflow : done)
    b.begin(sumBlock)
    let sum  = b.op(.Add, .I32, low, high)
    let x    = b.op(.Xor, .I32, low, sum)
    let y    = b.op(.Xor, .I32, high, sum)
    let test = b.op(form == .BadMask ? .Or : .And, .I32, x, y)
    b.branch(b.op(.LtS, .I32, test, zero), overflow, half)
    b.begin(half)
    let mask  = b.op(.ShrS, .I32, sum, sign)
    let bias  = b.op(.ShrU, .I32, mask, sign)
    let mid   = b.op(.ShrS, .I32, b.op(.Add, .I32, sum, bias), one)
    let index = b.op(form == .Signed ? .ExtendS : .ExtendU, .I64, form == .BadMid ? high : mid)
    b.branch(b.op(form == .NoBounds ? .LtU : .LeU, .I64, limit, index), bounds, step)
    b.begin(step)
    let take = b.op(.LtS, .I32, zero, mid)
    let next = b.op(.Add, .I32, mid, one)
    b.emit({op: .Select, type: .I32, dst: low, a: next, b: low, imm: take})
    b.emit({op: .Select, type: .I32, dst: high, a: high, b: mid, imm: take})
    b.branch(b.op(.LtS, .I32, low, high), sumBlock, done)
    b.begin(done)
    b.ret(b.op(.ExtendS, .I64, high))
    b.begin(overflow)
    b.trap(.Overflow)
    b.begin(bounds)
    b.trap(.Bounds)
}

#test
{
    for form in GuardForm
    {
        var module: IrModule
        makeCheckedInterval(ref module, form)
        Swag.require(verifyModule(ref module).isValid())
        let old     = module
        var graph   = loopsOf(ref module.functions[0])
        var pass: Bisection
        let changed = pass.run(ref module.functions[0], ref graph)
        Swag.require(changed == (form == .Basic or form == .Signed))
        Swag.require(verifyModule(ref module).isValid())
        if not changed
        {
            continue
        }

        optimizeModule(ref module, .Full)
        let program = expect JitProgram.compile(ref module)
        #[Swag.CallingConvention(.C)]
        alias CheckedCall = func(u64, u64)->u64
        var call: maybe CheckedCall
        #[Swag.Trusted("The fixture emits this C signature as function zero, and the program lives through the call")]
        {
            call = cast(CheckedCall, program.address(0))
        }
        for low in [0_u64, 1, 15, 29, 30, 31, 32, 0x50000000, 0xFFFFFFF5]
        {
            for high in [0_u64, 1, 10, 30, 31, 32, 62, 0x70000000]
            {
                let before = runOnce(ref old, 0, [low, high])
                let after  = runOnce(ref module, 0, [low, high])
                Swag.require(before.status == after.status and
                             before.trap == after.trap and
                             before.value == after.value)
                if before.isFinished()
                {
                    Swag.require(call(low, high) == before.value)
                }
                else
                {
                    Swag.require(before.status == .Trapped)
                }
            }
        }
    }
}
