#global private

enum Form
{
    Pairs
    Strict
    Slice
    Overflow
    First
    Odd
    Stride
    AliasLeft
    AliasRight
    Short
    Escape
    Tiny
    Partial
    Step
    ExtraStore
}

// Use two distinct output rows with nonzero addends at opposite corners.
func matrix(module: *IrModule, form: Form)
{
    module.data.resize(2_200_000)
    var b         = IrWriter.start(module, "product", .I64)
    let zero      = b.integer(.I64, 0)
    let one       = b.integer(.I64, 1)
    let rows      = b.integer(.I64, form == .Odd ? 3 : 2)
    let steps     = b.integer(.I64, form == .Tiny ? 8 : 512)
    let columns   = b.integer(.I64, form == .Partial ? 511 : 512)
    let scale     = b.integer(.I64, 3)
    let shift     = b.integer(.I64, 12)
    let stride    = form == .Stride ? scale : shift
    let increment = form == .Step ? rows : one
    let size      = form == .Overflow ? b.integer(.I64, -1) : columns
    let left      = b.op(.GlobalAddress, .I64, imm: 16)
    let right     = b.op(.GlobalAddress, .I64, imm: 16384)
    let output    = b.op(.GlobalAddress, .I64, imm: form == .AliasLeft ? 16 : form == .AliasRight ? 16384 : 2129920)
    b.store(.F64, left, b.float(2))
    b.store(.F64, left, b.float(7), 8192 - 8)
    b.store(.F64, right, b.float(3))
    b.store(.F64, right, b.float(5), 512 * 4096 - 8)
    b.store(.F64, output, b.float(11))
    b.store(.F64, output, b.float(13), 8192 - 8)

    let i       = b.value(.I64)
    let k       = b.value(.I64)
    let j       = b.value(.I64)
    let outer   = b.addBlock()
    let middle  = b.addBlock()
    let inner   = b.addBlock()
    let next    = b.addBlock()
    let advance = b.addBlock()
    let done    = b.addBlock()
    b.copy(i, form == .First ? one : zero)
    b.jump(outer)
    b.begin(outer)
    b.copy(k, zero)
    let a     = b.op(.Add, .I64, left, b.op(.Shl, .I64, i, shift))
    let c     = b.op(.Add, .I64, output, b.op(.Shl, .I64, i, stride))
    let start = b.op(.Mul, .I64, i, columns)
    let valid = b.op(.LeU, .I64, start, b.op(.Add, .I64, start, size))
    b.jump(middle)
    b.begin(middle)
    b.copy(j, zero)
    let x   = b.op(.Load, .F64, b.op(.Add, .I64, a, b.op(.Shl, .I64, k, scale)))
    let row = b.op(.Add, .I64, right, b.op(.Shl, .I64, k, shift))
    if form == .Slice or form == .Overflow
    {
        b.branch(valid, inner, next)
    }
    else
    {
        b.jump(inner)
    }

    b.begin(inner)
    let offset = b.op(.Shl, .I64, j, scale)
    let y      = b.op(.Load, .F64, b.op(.Add, .I64, row, offset))
    let dest   = b.op(.Add, .I64, c, offset)
    let value  = b.op(.Load, .F64, dest)
    if form == .ExtraStore
    {
        b.store(.F64, right, value)
    }

    b.store(.F64, dest, b.op(.MulAddF, .F64, x, y, value))
    b.emit({op: .Add, type: .I64, dst: j, a: j, b: one})
    b.branch(b.op(.LtU, .I64, j, columns), inner, next)
    b.begin(next)
    b.emit({op: .Add, type: .I64, dst: k, a: k, b: one})
    b.branch(b.op(.LtS, .I64, k, steps), middle, advance)
    b.begin(advance)
    let added = b.op(.Add, .I64, i, increment)
    b.copy(i, added)
    b.branch(b.op(.LtS, .I64, added, rows), outer, done)
    b.begin(done)
    let first = b.op(.Load, .F64, form == .Escape ? c : output)
    let last  = b.op(.Load, .F64, output, imm: 8192 - 8)
    b.ret(b.op(.FloatToIntS, .I64, b.op(.AddF, .F64, first, last)))
}

#test
{
    for form in [Form.Pairs, .Strict, .Slice, .Overflow, .Odd, .First, .Stride, .AliasLeft, .AliasRight, .Short, .Escape, .Tiny, .Partial, .Step, .ExtraStore]
    {
        var module: IrModule
        matrix(ref module, form)
        module.functions[0].isStrictFloat = form == .Strict
        Swag.require(verifyModule(ref module).isValid())
        var graph    = loopsOf(ref module.functions[0])
        var pairs: RowPairs
        let capacity = form == .Short ? 8192_u64 : 16385_u64
        let places   = [KeptPlace{16, 12289}, {16384, 2097153}, {2129920, capacity}]
        let changed  = pairs.run(ref module.functions[0], ref graph, places)
        Swag.require(changed == (form == .Pairs or form == .Slice))
        let check = verifyModule(ref module)
        Swag.require(check.isValid(), check.message.toString())
        if changed
        {
            let program = expect JitProgram.compile(ref module)
            #[Swag.CallingConvention(.C)]
            alias Product = func()->u64
            let call = cast(Product, program.address(0))
            Swag.require(call() == 65)
        }
    }
}
