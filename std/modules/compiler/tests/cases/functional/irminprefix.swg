#global private

using Core

enum Form
{
    Basic
    Earlier
    Advanced
    High
    Left
    Corner
    Short
    Alias
    Start
    Shared
    Increment
    Visible
    OtherKey
    LateHigh
    LateLeft
    LateCorner
    LateEdge
}

// Keep the trailing bytes and all row elements visible to the test.
// A high word near the middle switches back after some full groups.
func makeRow(module: *IrModule, form: Form, n: u64)
{
    module.data.resize(1024)
    for i in n
    {
        module.data[16 + 4 * (i + 1)] = cast(u8, (i * 37 + 7) % 31)
        module.data[512 + i] = cast(u8, (i * 3 + 1) % 5)
    }

    if form == .High or form == .LateHigh
    {
        for j in 8
        {
            module.data[16 + 4 * 19 + j] = 255
        }
    }

    // The largest costs that the fast path takes: two words of 0x7FFFFFFF.
    if form == .LateEdge
    {
        for j in 8
        {
            module.data[16 + 4 * 19 + j] = j % 4 == 3 ? 127 : 255
        }
    }

    var b       = IrWriter.start(module, "costs", .I64, [.I64])
    let row     = b.op(.GlobalAddress, .I64, imm: 16)
    let chars   = b.op(.GlobalAddress, .I64, imm: form == .Alias ? 16 : 512)
    let key     = b.integer(.I8, 1)
    let limit   = b.integer(.I64, cast(s64, n) + 1)
    let one     = b.integer(.I64, 1)
    let two     = b.integer(.I64, 2)
    let minus   = b.integer(.I64, -1)
    let cost    = b.integer(.I32, form == .Increment ? 2 : 1)
    let isLate  = form == .Start or form == .Advanced or form >= .LateHigh
    let corner  = b.value(.I32)
    let left    = form == .Shared ? corner : b.value(.I32)
    let i       = b.value(.I64)
    let dynamic = form == .Earlier or form == .Advanced
    let before  = dynamic ? b.addBlock() : NoValue
    let body    = b.addBlock()
    let done    = b.addBlock()
    b.copy(i, isLate ? two : one)
    if dynamic
    {
        b.jump(before)
        b.begin(before)
    }

    b.copy(corner, b.integer(.I32, form == .Corner or form == .LateCorner ? -1 : 7))
    b.copy(left, b.integer(.I32, form == .Left or form == .LateLeft ? -1 : 9))
    b.jump(body)

    b.begin(body)
    let addr      = b.op(.Add, .I64, row, b.op(.Shl, .I64, i, two))
    let up        = b.op(.Load, .I32, addr)
    let p         = b.op(.Add, .I64, chars, b.op(.Add, .I64, i, minus))
    let x         = b.op(.Load, .I8, p)
    let different = b.op(.Ne, .I8, form == .OtherKey ? x : key, x)
    let change    = b.op(.Add, .I32, corner, b.op(.ExtendU, .I32, different))
    let smaller   = b.op(.LtU, .I32, up, left)
    let a         = b.op(.Add, .I32, up, cost)
    let c         = b.op(.Add, .I32, left, cost)
    let best      = b.op(.Select, .I32, a, c, imm: smaller)
    let takes     = b.op(.LtU, .I32, change, best)
    b.emit({op: .Select, type: .I32, dst: left, a: change, b: best, imm: takes})
    b.store(.I32, addr, left)
    b.copy(corner, up)
    b.emit({op: .Add, type: .I64, dst: i, a: i, b: one})
    b.branch(b.op(.LtU, .I64, i, limit), body, done)

    b.begin(done)
    let tail = b.op(.Xor, .I32, left, form == .Visible ? change : corner)
    b.ret(b.op(.Add, .I64, i, b.op(.ExtendU, .I64, tail)))
}

#test
{
    for form in Form
    {
        for n in [32_u64, 33, 38, 39, 40, 65]
        {
            var module: IrModule
            makeRow(ref module, form, n)
            Swag.require(verifyModule(ref module).isValid())
            let old     = module
            var graph   = loopsOf(ref module.functions[0])
            var pass: MinPrefix
            let places  = [KeptPlace{16, form == .Short ? 4 * n : 4 * (n + 1) + 1}, {512, n + 1}]
            let changed = pass.run(ref module.functions[0], ref graph, places)
            // A loop whose index starts later than one is taken when the block before it says where,
            // and then needs 32 elements from there.
            let fromTwo = form == .Start or form >= .LateHigh
            Swag.require(changed == (form == .Basic or
                                     form == .Earlier or
                                     form == .Advanced or
                                     form == .High or
                                     form == .Left or
                                     form == .Corner or
                                     (fromTwo and n >= 33)))
            Swag.require(verifyModule(ref module).isValid())
            if not changed
            {
                continue
            }

            optimizeModule(ref module, .Full)
            var before, after: Interpreter
            requireLoaded(ref before, ref old)
            requireLoaded(ref after, ref module)
            let x = before.call(0, [0])
            let y = after.call(0, [0])
            Swag.require(x.isFinished() and y.isFinished() and x.value == y.value)
            let program = expect JitProgram.compile(ref module)
            #[Swag.CallingConvention(.C)]
            alias RowCall = func(u64)->u64
            let call = cast(RowCall, program.address(0))
            Swag.require(call(0) == x.value)
            let a = Swag.makeSlice(cast(*u8, before.dataAddress(0)), 1024)
            let b = Swag.makeSlice(cast(*u8, after.dataAddress(0)), 1024)
            let c = Swag.makeSlice(cast(*u8, program.dataAddress(0)), 1024)
            for i in 1024
            {
                Swag.require(a[i] == b[i] and a[i] == c[i])
            }
        }
    }
}
