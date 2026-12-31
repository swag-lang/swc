#global private

using Core

enum Form
{
    Basic
    Fused
    Rounded
    Uneven
    AllReachLimit
    Unordered
    Strict
    ReadsFloat
}

func makePackedTurns(module: *IrModule, form: Form)
{
    var b = IrWriter.start(module, "packedTurns", .I64, [])
    b.function().isStrictFloat = form == .Strict
    let zero      = b.integer(.I64, 0)
    let one       = b.integer(.I64, 1)
    let limit     = b.integer(.I64, 32)
    let turns     = b.integer(.I64, form == .Uneven ? 19 : 20)
    let mask      = b.integer(.I64, 7)
    let low       = b.op(.Const, .F64, imm: cast #bit(u64, 0.125_f64))
    let scale     = b.op(.Const, .F64, imm: cast #bit(u64, 1.125_f64))
    let threshold = b.op(.Const, .F64, imm: cast #bit(u64, form == .AllReachLimit ? 1e10_f64 : 1.375_f64))
    let nan       = b.op(.Const, .F64, imm: 0x7FF8_0000_0000_0000)
    let i         = b.value(.I64)
    let count     = b.value(.I64)
    let total     = b.value(.I64)
    let left      = b.value(.F64)
    let right     = b.value(.F64)
    let head      = b.addBlock()
    let inner     = b.addBlock()
    let check     = b.addBlock()
    let tail      = b.addBlock()
    let done      = b.addBlock()
    b.copy(i, zero)
    b.copy(total, zero)
    b.jump(head)

    b.begin(head)
    let rank = b.op(.IntToFloatS, .F64, b.op(.And, .I64, i, mask))
    let stop = form == .Unordered ? b.op(.Select, .F64, nan, threshold, imm: b.op(.Eq, .I64, i, one)) : threshold
    b.copy(left, low)
    b.copy(right, b.op(.MulF, .F64, rank, low))
    b.copy(count, zero)
    b.jump(inner)

    b.begin(inner)
    let added = b.op(.AddF, .F64, right, low)
    let first = form == .Fused ? b.op(.MulAddF, .F64, left, scale, imm: added) :
                                b.op(.AddF, .F64, b.op(.MulF, .F64, left, scale), added, imm: form == .Rounded ? RoundedFloat : 0)
    let next  = b.op(.SubF, .F64, added, b.op(.MulF, .F64, left, low))
    b.copy(left, first)
    b.copy(right, next)
    b.emit({op: .Add, type: .I64, dst: count, a: count, b: one})
    b.branch(b.op(.LtS, .I64, count, limit), check, tail)

    b.begin(check)
    let sum = b.op(.AddF, .F64, left, right)
    b.branch(b.op(.LeF, .F64, sum, stop), inner, tail)

    b.begin(tail)
    let result = form == .ReadsFloat ? b.op(.BitCast, .I64, left) : count
    b.copy(total, b.op(.Xor, .I64, total, b.op(.Add, .I64, result, b.op(.Shl, .I64, i, b.integer(.I64, 4)))))
    b.emit({op: .Add, type: .I64, dst: i, a: i, b: one})
    b.branch(b.op(.LtU, .I64, i, turns), head, done)
    b.begin(done)
    b.ret(total)
}

#test
{
    for form in [Form.Basic, .Fused, .Rounded, .Uneven, .AllReachLimit, .Unordered, .Strict, .ReadsFloat]
    {
        var module: IrModule
        makePackedTurns(ref module, form)
        Swag.require(verifyModule(ref module).isValid())
        let old      = module
        let function = ref module.functions[0]
        var graph    = loopsOf(function)
        var indices: IndexSimplifier
        var jammer: LoopJammer
        Swag.require(jammer.run(function, ref graph, ref indices))
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)

        var packed = false
        for ref inst in function.code where inst.op == .Packed and isWideVector(inst.detail)
        {
            packed = true
        }

        Swag.require(packed == (form != .Strict and form != .ReadsFloat))
        let before = runOnce(ref old, 0, [])
        let after  = runOnce(ref module, 0, [])
        Swag.require(before.isFinished() and after.isFinished() and before.value == after.value)
        let program = expect JitProgram.compile(ref module)
        #[Swag.CallingConvention(.C)]
        alias RunPacked = func()->u64
        let call = cast(RunPacked, program.address(0))
        Swag.require(call() == before.value)
    }
}
