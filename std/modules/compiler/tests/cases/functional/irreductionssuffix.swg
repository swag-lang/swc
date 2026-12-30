#global #[Swag.StrictSafety]
#global private

using Core

enum Form
{
    Plain
    WholeArray
    WritesBefore
    ExtraUse
    Doubles
}

func makeReduction(module: *IrModule, form: Form)
{
    var initial: Array!{u8}
    initial.resize(8192)
    let data = initial.toSlice()
    for i in 512_u32
    {
        let v = (0x8dab48f1_u32 * #wrap i) ^ 0x83862fc1_u32
        let u = (0x37a5eef5_u32 * #wrap i) ^ 0x28128d3d_u32
        for byte in 4_u32
        {
            data[16 + i * 4 + byte] = cast(u8, (v >> (byte * 8)) & 255)
            data[4096 + i * 4 + byte] = cast(u8, (u >> (byte * 8)) & 255)
        }
    }

    var b           = IrWriter.start(module, "reduce", .I64, [])
    let values      = b.op(.GlobalAddress, .I64, imm: 16)
    let other       = b.op(.GlobalAddress, .I64, imm: 4096)
    let zero        = b.integer(.I64, 0)
    let one         = b.integer(.I64, 1)
    let two         = b.integer(.I64, 2)
    let size        = b.integer(.I64, 512)
    let turns       = b.integer(.I64, 9)
    let mask        = b.integer(.I64, form == .WholeArray ? 511 : 7)
    let sumSeed     = b.integer(.I32, 0x1234)
    let initialHigh = b.integer(.I32, 0xffff)
    let sum         = b.value(.I32)
    let low         = b.value(.I32)
    let high        = b.value(.I32)
    let index       = b.value(.I64)
    let round       = b.value(.I64)
    let result      = b.value(.I64)
    let first       = b.addBlock()
    let scan        = b.addBlock()
    let again       = b.addBlock()
    let done        = b.addBlock()
    b.copy(round, zero)
    b.copy(result, zero)
    b.jump(first)

    b.begin(first)
    if form == .WritesBefore
    {
        b.store(.I32, values, sumSeed, 128)
    }

    b.copy(index, zero)
    b.copy(sum, sumSeed)
    b.copy(low, b.op(.Load, .I32, values))
    b.copy(high, initialHigh)
    b.jump(scan)

    b.begin(scan)
    let shift = b.op(.Shl, .I64, index, two)
    let a     = b.op(.Load, .I32, b.op(.Add, .I64, values, shift))
    let total = b.op(.Add, .I32, sum, form == .Doubles ? sum : a)
    b.copy(sum, total)
    b.emit({op: .Select, type: .I32, dst: low, a: a, b: low, imm: b.op(.LtS, .I32, a, low)})
    let u     = b.op(.Load, .I32, b.op(.Add, .I64, other, shift))
    b.emit({op: .Select, type: .I32, dst: high, a: u, b: high, imm: b.op(.LtU, .I32, high, u)})
    b.emit({op: .Add, type: .I64, dst: index, a: index, b: one})
    b.branch(b.op(.LtU, .I64, index, size), scan, again)

    b.begin(again)
    let offset = b.op(.Shl, .I64, b.op(.And, .I64, round, mask), two)
    b.store(.I32, b.op(.Add, .I64, values, offset), b.op(.Truncate, .I32, round))
    let folded = b.op(.Add, .I64, b.op(.ExtendU, .I64, total), b.op(.ExtendU, .I64, high))
    let next   = b.op(.Add, .I64, folded, b.op(.ExtendU, .I64, form == .ExtraUse ? a : low))
    b.emit({op: .Add, type: .I64, dst: result, a: result, b: next})
    b.emit({op: .Add, type: .I64, dst: round, a: round, b: one})
    b.branch(b.op(.LtU, .I64, round, turns), first, done)

    b.begin(done)
    b.ret(result)
    module.data = #move initial
}

#test
{
    for form in [Form.Plain, .WholeArray, .WritesBefore, .ExtraUse, .Doubles]
    {
        var module: IrModule
        makeReduction(ref module, form)
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        let old      = module
        let function = ref module.functions[0]
        var graph    = loopsOf(function)
        var pass: ReductionSuffix
        let places   = [KeptPlace{16, 2049}, {4096, 2049}]
        let changed  = pass.run(function, ref graph, places)
        Swag.require(changed == (form == .Plain))
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        if changed
        {
            let before = runOnce(ref old, 0, [])
            let after  = runOnce(ref module, 0, [])
            Swag.require(before.isFinished() and after.isFinished() and before.value == after.value)
            let program = expect JitProgram.compile(ref module)
            #[Swag.CallingConvention(.C)]
            alias RunReduction = func()->u64
            var call: maybe RunReduction
            #[Swag.Trusted("The fixture emits this C signature as function zero, and the program lives through the call")]
            {
                call = cast(RunReduction, program.address(0))
            }
            Swag.require(call() == before.value)
        }
    }
}
