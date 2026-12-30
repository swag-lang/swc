#global private

using Core

enum Form
{
    Split
    Copy
    Signed
    OtherFactor
    Step
    ExtraWrite
    Outside
}

func trial(start, limit, bound: u64, form: Form, change: bool, visits = 0_u64)
{
    var module: IrModule
    var b          = IrWriter.start(ref module, "squares", .I64)
    let zero       = b.integer(.I64, 0)
    let one        = b.integer(.I64, 1)
    let two        = b.integer(.I64, 2)
    let from       = b.integer(.I64, cast #bit(s64, start))
    let end        = b.integer(.I64, cast #bit(s64, limit))
    let maximum    = b.integer(.I64, cast #bit(s64, bound))
    let i          = b.value(.I64)
    let count      = b.value(.I64)
    let seen       = b.value(.I64)
    let remembered = b.value(.I64)
    let enter      = b.addBlock()
    let check      = b.addBlock()
    let nested     = b.addBlock()
    let advance    = b.addBlock()
    let done       = b.addBlock()

    b.copy(i, from)
    b.copy(count, zero)
    b.copy(seen, zero)
    b.copy(remembered, zero)
    if form == .Outside
    {
        b.branch(b.op(.Eq, .I64, zero, zero), enter, nested)
    }
    else
    {
        b.jump(enter)
    }

    b.begin(enter)
    b.branch(b.op(.LtU, .I64, i, end), check, advance)
    b.begin(check)
    b.emit({op: .Add, type: .I64, dst: seen, a: seen, b: one})
    let value = b.op(.Mul, .I64, i, form == .OtherFactor ? one : i)
    b.copy(remembered, value)
    b.branch(b.op(form == .Signed ? .LtS : .LtU, .I64, value, maximum), nested, advance)
    b.begin(nested)
    b.emit({op: .Add, type: .I64, dst: count, a: count, b: one})
    if form == .ExtraWrite
    {
        b.copy(i, i)
    }

    b.branch(b.op(.Ne, .I64, zero, zero), nested, advance)
    b.begin(advance)
    let next = form == .Copy ? b.value(.I64) : i
    b.emit({op: .Add, type: .I64, dst: next, a: i, b: form == .Step ? two : one})
    if form == .Copy
    {
        b.copy(i, next)
    }

    b.branch(b.op(.LtU, .I64, next, end), enter, done)
    b.begin(done)
    b.ret(b.addTo(b.addTo(count, seen), remembered))

    Swag.require(verifyModule(ref module).isValid())
    let original = module
    var graph    = loopsOf(ref module.functions[0])
    var tail: SquareTail
    Swag.require(tail.run(ref module.functions[0], ref graph) == change)
    Swag.require(verifyModule(ref module).isValid())
    if change or visits != 0
    {
        let expected = (visits * 31 + limit - start) * 31 + #wrap ((limit - 1) * #wrap (limit - 1))
        let old      = runOnce(ref original, 0, [])
        let got      = runOnce(ref module, 0, [])
        Swag.require(old.isFinished() and old.value == expected)
        Swag.require(got.isFinished() and got.value == expected)
        let program = expect JitProgram.compile(ref module)
        #[Swag.CallingConvention(.C)]
        alias Squares = func()->u64
        let call = cast(Squares, program.address(0))
        Swag.require(call() == expected)
    }
}

#test
{
    trial(3, 500, 399, .Split, true, 17)
    trial(3, 500, 400, .Copy, true, 17)
    trial(3, 500, 401, .Copy, true, 18)
    trial(0, 130, 1, .Split, true, 1)

    const End   = 1_u64 << 32
    const Start = End - 300
    const Cut   = (Start + 64) * (Start + 64)
    trial(Start, End - 1, Cut, .Split, true, 64)
    trial(Start, End, Cut, .Copy, true, 64)

    // One more turn would take the square back to zero.
    trial(Start, End + 1, Cut, .Split, false, 65)
}

#test
{
    for form in [Form.Signed, .OtherFactor, .Step, .ExtraWrite, .Outside]
    {
        trial(2, 500, 400, form, false)
    }

    trial(20, 500, 400, .Split, false)
    trial(3, 500, 0, .Split, false)
    trial(3, 500, 250000, .Split, false)
}
