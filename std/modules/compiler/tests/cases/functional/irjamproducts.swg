#global private

using Core

enum Form
{
    Basic
    Reverse
    Remainder
    Unsigned
    Offset
    Twice
    Step
    Shift
    Gap
    Negative
    Large
    Wrap
    Different
}

func makeTriangle(module: *IrModule, form: Form)
{
    module.data.resize(512)
    var b      = IrWriter.start(module, "triangles", .I64, [])
    let zero   = b.integer(.I64, 0)
    let one    = b.integer(.I64, 1)
    let two    = b.integer(.I64, 2)
    let three  = b.integer(.I64, 3)
    let turns  = b.integer(.I64, form == .Remainder ? 11 : 16)
    let begin  = form == .Offset ? two : zero
    let shift  = form == .Shift ? two : one
    let offset = b.integer(.I64, form == .Negative ? -1_s64 : form == .Large ? 1_s64 << 31 : 1_s64 << 35)
    let output = b.op(.GlobalAddress, .I64, imm: 16)
    let blank  = b.op(.Const, .F64)
    let row    = b.value(.I64)
    let col    = b.value(.I64)
    let sum    = b.value(.F64)
    let head   = b.addBlock()
    let inner  = b.addBlock()
    let tail   = b.addBlock()
    let done   = b.addBlock()
    b.copy(row, begin)
    b.jump(head)
    b.begin(head)
    b.copy(col, zero)
    b.copy(sum, blank)
    b.jump(inner)

    b.begin(inner)
    let fixed    = form == .Large or form == .Negative or form == .Wrap
    let base     = fixed ? offset : form == .Twice ? row : col
    let x        = form == .Reverse ? b.op(.Add, .I64, base, row) : b.op(.Add, .I64, row, base)
    let high     = b.op(.Add, .I64, form == .Different ? row : x, form == .Gap ? two : one)
    let product  = b.op(.Mul, .I64, x, high)
    let triangle = b.op(form == .Unsigned ? .ShrU : .ShrS, .I64, product, shift)
    let value    = b.op(.IntToFloatS, .F64, triangle)
    b.emit({op: .AddF, type: .F64, dst: sum, a: sum, b: value})
    b.emit({op: .Add, type: .I64, dst: col, a: col, b: one})
    b.branch(b.op(.LtS, .I64, col, turns), inner, tail)

    b.begin(tail)
    let place = b.op(.Add, .I64, output, b.op(.Shl, .I64, row, three))
    b.store(.F64, place, sum)
    b.emit({op: .Add, type: .I64, dst: row, a: row, b: form == .Step ? two : one})
    b.branch(b.op(.LtS, .I64, row, turns), head, done)

    b.begin(done)
    let result = b.op(.Load, .F64, output, imm: 48)
    b.ret(b.op(.BitCast, .I64, result))
}

#test
{
    for form in [Form.Basic, .Reverse, .Remainder, .Unsigned, .Offset, .Twice, .Step, .Shift, .Gap, .Negative, .Large, .Wrap, .Different]
    {
        var module: IrModule
        makeTriangle(ref module, form)
        Swag.require(verifyModule(ref module).isValid())
        let old      = module
        let function = ref module.functions[0]
        var graph    = loopsOf(function)
        var indices: IndexSimplifier
        var jammer:  LoopJammer
        let jammed   = jammer.run(function, ref graph, ref indices)
        Swag.require(verifyModule(ref module).isValid())
        var shifts = 0
        for inst in function.code where inst.op == .ShrS or inst.op == .ShrU
        {
            shifts += 1
        }

        let reduced = form == .Basic or
                      form == .Reverse or
                      form == .Remainder or
                      form == .Unsigned or
                      form == .Offset

        // One shift survives in the original loop for the remaining rows.
        Swag.require(jammed and shifts == (reduced ? 2 : 5))
        let before = runOnce(ref old, 0, [])
        let after  = runOnce(ref module, 0, [])
        Swag.require(before.isFinished() and after.isFinished() and before.value == after.value)
        let program = expect JitProgram.compile(ref module)
        #[Swag.CallingConvention(.C)]
        alias SumCall = func()->u64
        let call = cast(SumCall, program.address(0))
        Swag.require(call() == before.value)
    }
}
