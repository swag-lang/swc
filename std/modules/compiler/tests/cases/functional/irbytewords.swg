#global private

// A reader leaves the final offset with its value. Checked reads may fail
// before any byte, during a continuation, or on an oversized shift.
func makeWordReader(module: *IrModule, checked: bool, offset, length: u32, changedStart = false, readsWidth = false, readsAddress = false)
{
    const Capacity = 16_u32
    module.data.resize(8 + Capacity)
    for i in length where offset + i < Capacity
    {
        let payload = cast(u8, (i * 43 + 11) & 127)
        module.data[8 + offset + i] = payload | (i + 1 == length ? 0_u8 : 128_u8)
    }

    var b        = IrWriter.start(module, "read", .I64, [.I64])
    let entry    = b.addBlock()
    let loop     = b.addBlock()
    let more     = checked ? b.addBlock() : NoValue
    let load     = checked ? b.addBlock() : NoValue
    let done     = b.addBlock()
    let last     = checked ? b.addBlock() : NoValue
    let outside  = checked ? b.addBlock() : NoValue
    let bigShift = checked ? b.addBlock() : NoValue
    let table    = b.op(.GlobalAddress, .I64, imm: 8)
    let one      = b.integer(.I64, 1)
    let zero     = b.integer(.I64, 0)
    let zero32   = b.integer(.I32, 0)
    let zero8    = b.integer(.I8, 0)
    let data     = b.integer(.I8, 127)
    let step     = b.integer(.I32, 7)
    let shiftMax = b.integer(.I64, 64)
    let wrap     = b.integer(.I64, 63)
    let bound    = b.integer(.I64, Capacity)
    let byte     = b.value(.I8)
    let sum      = b.value(.I64)
    let index    = b.value(.I64)
    let width    = b.value(.I32)
    if checked
    {
        b.branch(b.op(.LeU, .I64, bound, 0), outside, entry)
    }
    else
    {
        b.jump(entry)
    }

    b.begin(entry)
    b.copy(width, zero32)
    b.copy(sum, zero)
    b.copy(index, 0)
    if changedStart
    {
        b.copy(index, one)
    }

    let address = b.op(.Add, .I64, table, 0)
    b.emit({op: .Load, type: .I8, dst: byte, a: address})
    b.branch(b.op(.LtS, .I8, byte, zero8), loop, done)

    b.begin(loop)
    let part = b.op(.ExtendU, .I64, b.op(.And, .I8, byte, data))
    let bits = b.op(.ExtendU, .I64, width)
    if checked
    {
        b.branch(b.op(.LeU, .I64, shiftMax, bits), bigShift, more)
        b.begin(more)
    }

    let packed = b.op(.Shl, .I64, part, b.op(.And, .I64, bits, wrap))
    b.emit({op: .Or, type: .I64, dst: sum, a: sum, b: packed})
    b.emit({op: .Add, type: .I64, dst: index, a: index, b: one})
    b.emit({op: .Add, type: .I32, dst: width, a: width, b: step})
    if checked
    {
        b.branch(b.op(.LeU, .I64, bound, index), outside, load)
        b.begin(load)
    }

    let next = b.op(.Add, .I64, table, index)
    b.emit({op: .Load, type: .I8, dst: byte, a: next})
    b.branch(b.op(.LtS, .I8, byte, zero8), loop, done)
    b.begin(done)
    let end = b.op(.ExtendU, .I64, byte)
    let len = b.op(.ExtendU, .I64, width)
    if checked
    {
        b.branch(b.op(.LeU, .I64, shiftMax, len), bigShift, last)
        b.begin(last)
    }

    var value = b.op(.Or, .I64, sum, b.op(.Shl, .I64, end, b.op(.And, .I64, len, wrap)))
    if readsWidth
    {
        value = b.op(.Xor, .I64, value, len)
    }

    if readsAddress
    {
        value = b.op(.Xor, .I64, value, b.op(.ExtendU, .I64, b.op(.Load, .I8, address)))
    }

    b.ret(b.op(.Xor, .I64, value, b.op(.Mul, .I64, b.op(.Add, .I64, index, one), b.integer(.I64, 169))))
    if checked
    {
        b.begin(outside)
        b.trap(.Bounds)
        b.begin(bigShift)
        b.trap(.BadShift)
    }
}

#test
{
    for checked in [false, true]
    {
        for offset in [0_u32, 7, 8, 9, 15, 16]
        {
            for length in 1_u32 to 11
            {
                if not checked and offset + length > 16
                {
                    continue
                }

                var source: IrModule
                makeWordReader(ref source, checked, offset, length)
                Swag.require(verifyModule(ref source).isValid())
                var changed = source
                let f       = ref changed.functions[0]
                var graph   = loopsOf(f)
                var peeler: BytePeeler
                Swag.require(peeler.run(f, ref graph, [KeptPlace{8, 17}]))
                Swag.require(countOf(ref changed, 0, .TrailingZeros) == 1)
                Swag.require(verifyModule(ref changed).isValid())
                let a = runOnce(ref source, 0, [cast(u64, offset)])
                let b = runOnce(ref changed, 0, [cast(u64, offset)])
                Swag.require(a.status == b.status and a.trap == b.trap and a.value == b.value)
                if a.isFinished()
                {
                    let program = expect JitProgram.compile(ref changed)
                    #[Swag.CallingConvention(.C)]
                    alias Read = func(u64)->u64
                    let call = cast(Read, program.address(0))
                    Swag.require(call(cast(u64, offset)) == a.value)
                }
            }
        }
    }
}

// Peeling remains valid with a cursor that was reassigned. The word
// path requires the cursor and the initial byte to start at one index.
#test
{
    var module: IrModule
    makeWordReader(ref module, true, 0, 4, changedStart: true)
    let source = module
    let f      = ref module.functions[0]
    var graph  = loopsOf(f)
    var peeler: BytePeeler
    Swag.require(peeler.run(f, ref graph, [KeptPlace{8, 17}]))
    Swag.require(countOf(ref module, 0, .TrailingZeros) == 0)
    let a = runOnce(ref source, 0, [0_u64])
    let b = runOnce(ref module, 0, [0_u64])
    Swag.require(a.isFinished() and b.isFinished() and a.value == b.value)
}

// A later use of the first address or the running shift still sees its
// original value. The word path can skip only the corresponding dead work.
#test
{
    for readsWidth in [false, true]
    {
        for readsAddress in [false, true]
        {
            var source: IrModule
            makeWordReader(ref source, true, 0, 7, readsWidth: readsWidth, readsAddress: readsAddress)
            var module = source
            let f = ref module.functions[0]
            var graph = loopsOf(f)
            var peeler: BytePeeler
            Swag.require(peeler.run(f, ref graph, [KeptPlace{8, 17}]))
            Swag.require(verifyModule(ref module).isValid())
            Swag.require(countOf(ref module, 0, .TrailingZeros) == 1)
            Swag.require(countOf(ref module, 0, .Truncate) == (readsWidth ? 2 : 0))
            Swag.require(f.terminatorOf(1).op == (readsWidth or readsAddress ? IrOp.Branch : .Jump))
            let a = runOnce(ref source, 0, [0_u64])
            let b = runOnce(ref module, 0, [0_u64])
            Swag.require(a.isFinished() and b.isFinished() and a.value == b.value)
        }
    }
}
