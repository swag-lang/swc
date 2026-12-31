#global private

using Core

enum Form
{
    Plain
    Stops
    MixedSigns
    WideCosts
    Ties
    Escapes
}

func makeScan(module: *IrModule, form: Form)
{
    module.data.resize(8192)
    for i in 600_u32
    {
        let edge = form == .Stops ? i : form == .MixedSigns and i % 11 == 3 ? 0xFFFF_FFFF_u32 : 4 + i % 9
        let cost = form == .WideCosts and i % 19 == 3 ? 0xFF00_0000_u32 - i :
                   form == .WideCosts and i % 23 == 2 ? 0x007F_FFFF_u32 :
                   form == .Ties ? 19_u32 : i * 31 % 59
        for byte in 4_u32
        {
            module.data[16 + i * 4 + byte] = cast(u8, (edge >> (byte * 8)) & 255)
            module.data[4096 + i * 4 + byte] = cast(u8, (cost >> (byte * 8)) & 255)
        }
    }

    var b       = IrWriter.start(module, "scan", .I64, [.I64, .I32, .I32])
    let edges   = b.op(.GlobalAddress, .I64, imm: 16)
    let costs   = b.op(.GlobalAddress, .I64, imm: 4096)
    let zero    = b.integer(.I64, 0)
    let zero32  = b.integer(.I32, 0)
    let two     = b.integer(.I64, 2)
    let minus   = b.integer(.I64, -1)
    let initial = b.integer(.I32, 0x7FFF_FFFF)
    let weight  = b.integer(.I32, form == .Ties ? 0 : -1)
    let index   = b.value(.I64)
    let price   = b.value(.I32)
    let source  = b.value(.I32)
    let check   = b.addBlock()
    let update  = b.addBlock()
    let done    = b.addBlock()
    b.copy(index, 0)
    b.copy(price, initial)
    b.copy(source, 2)
    b.jump(check)

    b.begin(check)
    let next   = b.op(.Add, .I64, index, minus)
    b.copy(index, next)
    let offset = b.op(.Shl, .I64, next, two)
    let edge   = b.op(.Add, .I64, edges, offset)
    let size   = b.op(.Load, .I32, edge)
    let free   = b.op(.Add, .I32, size, 1)
    b.branch(b.op(.LtS, .I32, free, zero32), done, update)

    b.begin(update)
    let at     = b.op(.Add, .I64, costs, offset)
    let square = b.op(.Mul, .I32, free, free)
    let extra  = b.op(.And, .I32, square, weight)
    let old    = b.op(.Load, .I32, at)
    let total  = b.op(.Add, .I32, old, extra)
    let lower  = b.op(.LtS, .I32, total, price)
    let oldAt  = b.op(.Truncate, .I32, next)
    b.emit({op: .Select, type: .I32, dst: price, a: total, b: price, imm: lower})
    b.emit({op: .Select, type: .I32, dst: source, a: oldAt, b: source, imm: lower})
    b.branch(b.op(.LtS, .I64, zero, next), check, done)

    b.begin(done)
    let amount = b.op(.Shl, .I64, b.op(.ExtendU, .I64, price), b.integer(.I64, 16))
    let origin = b.op(.ExtendU, .I64, source)
    let cursor = b.op(.Shl, .I64, form == .Escapes ? next : index, b.integer(.I64, 48))
    b.ret(b.op(.Or, .I64, b.op(.Or, .I64, amount, origin), cursor))
}

#test
{
    for form in [Form.Plain, .Stops, .MixedSigns, .WideCosts, .Ties, .Escapes]
    {
        var module: IrModule
        makeScan(ref module, form)
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        let old      = module
        let function = ref module.functions[0]
        var graph    = loopsOf(function)
        var pass: BackwardMinimum
        let places   = [KeptPlace{16, 2049}, {4096, 2049}]
        let changed  = pass.run(function, ref graph, places)
        Swag.require(changed == (form != .Escapes))
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        if changed
        {
            let program = expect JitProgram.compile(ref module)
            #[Swag.CallingConvention(.C)]
            alias RunScan = func(u64, u32, u32)->u64
            let call = cast(RunScan, program.address(0))
            for n in [1_u64, 7, 8, 9, 15, 16, 63, 255, 256, 257, 512, 520]
            {
                for bias in [0_u32, 0xffff_fffc, 0xffff_ffe0, 0x7fff_fffc]
                {
                    let before = runOnce(ref old, 0, [n, bias, 511_u64])
                    let after  = runOnce(ref module, 0, [n, bias, 511_u64])
                    Swag.require(before.isFinished() and after.isFinished() and before.value == after.value)
                    Swag.require(call(n, bias, 511) == before.value)
                }
            }
        }
    }
}

func makeCheckedScan(module: *IrModule, overflowing: bool)
{
    module.data.resize(8192)
    for i in 512_u32
    {
        let edge = i % 23
        let cost = overflowing and i % 13 == 3 ? 0x7FFF_FFFF_u32 : 4 + i % 19
        for byte in 4_u32
        {
            module.data[16 + i * 4 + byte] = cast(u8, (edge >> (byte * 8)) & 255)
            module.data[4096 + i * 4 + byte] = cast(u8, (cost >> (byte * 8)) & 255)
        }
    }

    var b       = IrWriter.start(module, "checkedScan", .I64, [.I64, .I32, .I64])
    let edges   = b.op(.GlobalAddress, .I64, imm: 16)
    let costs   = b.op(.GlobalAddress, .I64, imm: 4096)
    let zero    = b.integer(.I64, 0)
    let zero32  = b.integer(.I32, 0)
    let two     = b.integer(.I64, 2)
    let minus   = b.integer(.I64, -1)
    let initial = b.integer(.I32, 0x7FFF_FFFF)
    let index   = b.value(.I64)
    let price   = b.value(.I32)
    let source  = b.value(.I32)
    let extra   = b.value(.I32)
    let check   = b.addBlock()
    let choose  = b.addBlock()
    let squared = b.addBlock()
    let unused  = b.addBlock()
    let guarded = b.addBlock()
    let test    = b.addBlock()
    let update  = b.addBlock()
    let repeat  = b.addBlock()
    let done    = b.addBlock()
    let trap    = b.addBlock()
    b.copy(index, 0)
    b.copy(price, initial)
    b.copy(source, zero32)
    b.jump(check)

    b.begin(check)
    let next   = b.op(.Add, .I64, index, minus)
    b.copy(index, next)
    let offset = b.op(.Shl, .I64, next, two)
    let edge   = b.op(.Add, .I64, edges, offset)
    let size   = b.op(.Load, .I32, edge)
    let free   = b.op(.Add, .I32, size, 1)
    b.branch(b.op(.LtS, .I32, free, zero32), done, choose)

    b.begin(choose)
    let at = b.op(.Add, .I64, costs, offset)
    b.branch(b.op(.Eq, .I64, 0, 2), unused, squared)

    b.begin(squared)
    b.copy(extra, b.op(.Mul, .I32, free, free))
    b.jump(guarded)
    b.begin(unused)
    b.copy(extra, zero32)
    b.jump(guarded)

    b.begin(guarded)
    let old     = b.op(.Load, .I32, at)
    let total   = b.op(.Add, .I32, old, extra)
    let first   = b.op(.Xor, .I32, old, total)
    let second  = b.op(.Xor, .I32, extra, total)
    let changed = b.op(.And, .I32, first, second)
    b.branch(b.op(.LtS, .I32, changed, zero32), trap, test)

    b.begin(test)
    b.branch(b.op(.LtS, .I32, total, price), update, repeat)
    b.begin(update)
    b.copy(price, total)
    b.copy(source, b.op(.Truncate, .I32, next))
    b.jump(repeat)
    b.begin(repeat)
    b.branch(b.op(.LtS, .I64, zero, next), check, done)

    b.begin(done)
    let amount = b.op(.Shl, .I64, b.op(.ExtendU, .I64, price), b.integer(.I64, 16))
    let origin = b.op(.ExtendU, .I64, source)
    let cursor = b.op(.Shl, .I64, index, b.integer(.I64, 48))
    b.ret(b.op(.Or, .I64, b.op(.Or, .I64, amount, origin), cursor))

    b.begin(trap)
    b.trap(.Overflow)
}

#test
{
    for overflowing in [false, true]
    {
        var module: IrModule
        makeCheckedScan(ref module, overflowing)
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
        let old      = module
        let function = ref module.functions[0]
        var graph    = loopsOf(function)
        var pass: BackwardMinimum
        let places   = [KeptPlace{16, 2049}, {4096, 2049}]
        Swag.require(pass.run(function, ref graph, places))
        Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)

        let program = expect JitProgram.compile(ref module)
        #[Swag.CallingConvention(.C)]
        alias RunChecked = func(u64, u32, u64)->u64
        let call = cast(RunChecked, program.address(0))
        var sawOverflow = false
        for n in [7_u64, 8, 9, 15, 16, 63, 255, 256, 257, 512]
        {
            for bias in [0_u32, 0xffff_fffc, 22]
            {
                for last in [0_u64, n]
                {
                    let before = runOnce(ref old, 0, [n, bias, last])
                    let after  = runOnce(ref module, 0, [n, bias, last])
                    Swag.require(before.status == after.status and before.trap == after.trap and before.position == after.position)
                    if before.isFinished()
                    {
                        Swag.require(before.value == after.value and call(n, bias, last) == before.value)
                    }
                    else
                    {
                        Swag.require(before.status == .Trapped and before.trap == .Overflow)
                        sawOverflow = true
                    }
                }
            }
        }

        Swag.require(sawOverflow == overflowing)
    }
}
