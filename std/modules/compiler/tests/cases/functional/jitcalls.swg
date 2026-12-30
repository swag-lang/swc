#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

#[Swag.CallingConvention(.C)]
{
    alias NativeMany  = func(s64, f64, s32, f32, s8, f64, s64, s64, f64, s64, s16, f64, f64, f64, f64, f64, s64, s64)->f64
    alias NativeVoid  = func()
    alias NativeOne   = func(s64)->s64
    alias NativeApply = func(*const void, s64)->s64
    alias NativeRoot  = func(f64)->f64

    func sumMany(a: s64, b: f64, c: s32, d: f32, e: s8, f: f64, g, h: s64, i: f64, j: s64, k: s16, l, m, n, o, p: f64, q, r: s64)->f64
    {
        return combine(a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r)
    }

    func applyTwice(callback: *const void, value: s64)->s64
    {
        let call = cast(NativeOne, callback)
        return call(call(value))
    }

    func stopProgram(program: *JitProgram)->s64
    {
        program.stop(.InvalidCast)
        return 5
    }

    func countDown(address: *s64)
    {
        deref address -= 1
    }
}

#[Swag.CallingConvention(.WindowsX64)]
{
    alias WindowsMany = func(s64, f64, s32, f32, s8, f64, s64, s64, f64, s64, s16, f64, f64, f64, f64, f64, s64, s64)->f64

    func sumManyWindows(a: s64, b: f64, c: s32, d: f32, e: s8, f: f64, g, h: s64, i: f64, j: s64, k: s16, l, m, n, o, p: f64, q, r: s64)->f64
    {
        return combine(a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r)
    }
}

func combine(a: s64, b: f64, c: s32, d: f32, e: s8, f: f64, g, h: s64, i: f64, j: s64, k: s16, l, m, n, o, p: f64, q, r: s64)->f64
{
    let ints   = a + 2 * cast(s64, c) + 3 * cast(s64, e) + 4 * g + 5 * h + 6 * j + 7 * cast(s64, k) + 8 * q + 9 * r
    let floats = b + 2 * cast(f64, d) + 3 * f + 4 * i + 5 * l + 6 * m + 7 * n + 8 * o + 9 * p
    return cast(f64, ints) + floats
}

const ManyTypes: [18] IrType = [
    .I64, .F64, .I32, .F32, .I8, .F64, .I64, .I64, .F64, .I64, .I16, .F64, .F64, .F64, .F64, .F64, .I64, .I64]

// Passes integers and floats past the registers of both conventions: from the host, between two
// functions, and to the host directly and through a pointer.
#test
{
    var b: IrBuilder
    let direct    = b.host("sumMany", cast(*const void, ref sumMany), .F64, ManyTypes)
    let windowsId = b.host("sumManyWindows", cast(*const void, ref sumManyWindows), .F64, ManyTypes)

    // sum(...) computes in IR what `combine` does.
    let sum = b.begin("sum", .F64, ManyTypes)
    var ints, floats: Array!{IrValue}
    for type, i in ManyTypes
    {
        let value = cast(u32, i)
        if IrType.isFloat(type)
        {
            floats.add(type == .F64 ? value : b.emit(.FloatToFloat, .F64, .F64, value))
        }
        else
        {
            ints.add(type == .I64 ? value : b.emit(.ExtendS, .I64, .I64, value))
        }
    }

    var total      = b.constant(.I64, 0)
    var floatTotal = b.float64(0)
    for i in 9_u64
    {
        total      = b.binary(.Add, .I64, total, b.binary(.Mul, .I64, ints[i], b.constant(.I64, i + 1)))
        floatTotal = b.binary(.AddF, .F64, floatTotal, b.binary(.MulF, .F64, floats[i], b.float64(cast(f64, i + 1))))
    }

    b.ret(.F64, b.binary(.AddF, .F64, b.emit(.IntToFloatS, .F64, .F64, total), floatTotal))

    // Each of these passes its own parameters on.
    var args: Array!{IrValue}
    for i in 18_u32
    {
        args.add(i)
    }

    let relays = b.begin("relay", .F64, ManyTypes)
    b.ret(.F64, b.call(.Call, .F64, sum, args.toSlice()))
    discard b.begin("relayHost", .F64, ManyTypes)
    b.ret(.F64, b.call(.CallHost, .F64, direct, args.toSlice()))
    discard b.begin("relayWindows", .F64, ManyTypes)
    b.ret(.F64, b.call(.CallHost, .F64, windowsId, args.toSlice()))
    discard b.begin("relayPointer", .F64, ManyTypes)
    let pointer = b.value(.I64)
    b.copy(pointer, b.emit(.FuncAddress, .I64, .I64, sum))
    let other = b.newBlock()
    let next  = b.newBlock()
    b.branch(b.compare(.Eq, .I64, 0, b.constant(.I64, 0)), other, next)
    b.enter(other)
    b.copy(pointer, b.constant(.I64, 0))
    b.jump(next)
    b.enter(next)
    b.ret(.F64, b.call(.CallIndirect, .F64, pointer, args.toSlice()))

    let wanted = combine(1, 2.5, -3, 4.25, -5, 6.5, 7, -8, 9.5, 10, -11, 12.5, 13.5, 14.5, 15.5, 16.5, 17, 18)
    for v in VariantCount
    {
        let variant   = compileVariant(ref b.module, v)
        let isWindows = variant.abi == .Windows
        for i in 5_u32 where i != (isWindows ? 2 : 3)
        {
            let address = variant.program.address(i ? relays + i - 1 : sum)
            let result  = isWindows ?
                          cast(WindowsMany, address)(1, 2.5, -3, 4.25, -5, 6.5, 7, -8, 9.5, 10, -11, 12.5, 13.5, 14.5, 15.5, 16.5, 17, 18) :
                          cast(NativeMany, address)(1, 2.5, -3, 4.25, -5, 6.5, 7, -8, 9.5, 10, -11, 12.5, 13.5, 14.5, 15.5, 16.5, 17, 18)
            Swag.require(result == wanted)
        }
    }
}

// Gives the host a function of the program to call, through an address computed by the code and one
// stored in the module data.
#test
{
    var b: IrBuilder
    let apply  = b.host("applyTwice", cast(*const void, ref applyTwice), .I64, [IrType.I64, IrType.I64])
    let triple = b.begin("triple", .I64, [IrType.I64])
    b.ret(.I64, b.binary(.Mul, .I64, 0, b.constant(.I64, 3)))

    let run = b.begin("run", .I64, [IrType.I64])
    b.ret(.I64, b.call(.CallHost, .I64, apply, [b.emit(.FuncAddress, .I64, .I64, triple), 0_u32]))

    b.module.data.resize(24)
    b.module.relocations.add(IrRelocation{8, true, triple})
    b.module.relocations.add(IrRelocation{16, false, 8})
    let table = b.begin("table", .I64, [IrType.I64])
    let place = b.load(.I64, b.emit(.GlobalAddress, .I64, .I64, imm: 16))
    b.ret(.I64, b.call(.CallIndirect, .I64, b.load(.I64, place), [0_u32]))

    // A host function can also be called through a value.
    let through = b.begin("through", .I64, [IrType.I64])
    b.store(.I64, b.emit(.GlobalAddress, .I64, .I64), b.emit(.HostAddress, .I64, .I64, apply))
    let loaded = b.load(.I64, b.emit(.GlobalAddress, .I64, .I64))
    b.ret(.I64, b.call(.CallIndirect, .I64, loaded, [b.emit(.FuncAddress, .I64, .I64, triple), 0_u32]))

    let program = expect JitProgram.compile(ref b.module)
    Swag.require(cast(NativeOne, program.address(run))(7) == 63)
    Swag.require(cast(NativeOne, program.address(table))(7) == 21)
    Swag.require(cast(NativeOne, program.address(through))(7) == 63)
    Swag.require(applyTwice(program.address(triple), 2) == 18)
    Swag.require(deref cast(*u64, program.dataAddress(8)) == cast(u64, program.address(triple)))
}

// Reports the trap of a direct call, and runs again after it.
#test
{
    var b: IrBuilder
    let check = b.begin("check", .I64, [IrType.I64])
    let bad   = b.newBlock()
    let good  = b.newBlock()
    b.branch(b.compare(.LtS, .I64, 0, b.constant(.I64, 0)), bad, good)
    b.enter(bad)
    b.trap(.Bounds)
    b.current().code.backPtr().position = 1234
    b.enter(good)
    b.ret(.I64, 0)

    // Traps three calls deep.
    let deep = b.begin("deep", .I64, [IrType.I64])
    let x    = b.call(.Call, .I64, check, [0_u32])
    b.ret(.I64, b.binary(.Add, .I64, x, b.constant(.I64, 1)))
    let deeper = b.begin("deeper", .I64, [IrType.I64])
    b.ret(.I64, b.binary(.Add, .I64, b.call(.Call, .I64, deep, [0_u32]), b.constant(.I64, 1)))

    let program = expect JitProgram.compile(ref b.module)
    let run     = cast(NativeOne, program.address(deeper))
    for _ in 3
    {
        Swag.require(run(5) == 7)
        Swag.require(program.trap().reason == .None)
        Swag.require(run(-5) == 0)
        let trap = program.trap()
        Swag.require(trap.reason == .Trap and trap.code == .Bounds)
        Swag.require(trap.function == check and trap.position == 1234)
    }
}

// Traps in a function called back by the host: the host function finishes, then the program stops.
#test
{
    var b: IrBuilder
    let apply = b.host("applyTwice", cast(*const void, ref applyTwice), .I64, [IrType.I64, IrType.I64])
    let count = b.host("countDown", cast(*const void, ref countDown), .Void, [IrType.I64])
    let bad   = b.begin("bad", .I64, [IrType.I64])
    b.raw(.Call, .Void, NoValue, bad + 1, 0, 0)
    b.trap(.Overflow)
    discard b.begin("nothing", .Void, [])
    b.retVoid()

    b.module.data.resize(8)
    let run = b.begin("run", .I64, [IrType.I64])
    let x   = b.call(.CallHost, .I64, apply, [b.emit(.FuncAddress, .I64, .I64, bad), 0_u32])
    discard b.call(.CallHost, .Void, count, [b.emit(.GlobalAddress, .I64, .I64)])
    b.ret(.I64, x)

    let program = expect JitProgram.compile(ref b.module)
    Swag.require(cast(NativeOne, program.address(run))(7) == 0)
    Swag.require(program.trap().code == .Overflow and program.trap().function == bad)

    // The code after the call did not run.
    Swag.require(deref cast(*s64, program.dataAddress(0)) == 0)
}

// Lets a host function stop the program.
#test
{
    var b: IrBuilder
    let stop = b.host("stopProgram", cast(*const void, ref stopProgram), .I64, [IrType.I64])
    let run  = b.begin("run", .I64, [IrType.I64])
    b.ret(.I64, b.call(.CallHost, .I64, stop, [0_u32]))

    var program = expect JitProgram.compile(ref b.module)
    Swag.require(cast(NativeOne, program.address(run))(cast(s64, ref program)) == 0)
    Swag.require(program.trap().reason == .Host and program.trap().code == .InvalidCast)

    // Outside of a call, there is nothing to stop.
    var other = expect JitProgram.compile(ref b.module)
    other.stop(.Assert)
    Swag.require(other.trap().reason == .None)
}

// Divides by zero without a check of its own, by every way to divide.
#test
{
    for op in [IrOp.DivS, IrOp.DivU, IrOp.RemS, IrOp.RemU]
    {
        for type in [IrType.I8, IrType.I16, IrType.I32, IrType.I64]
        {
            var b: IrBuilder
            let zero = 0_u64
            discard buildBinary(ref b, op, type, type, null, null)
            discard buildBinary(ref b, op, type, type, null, ref zero)

            // With its own check, the trap is the one of the IR.
            discard b.begin("checked", type, [type, type])
            let bad  = b.newBlock()
            let good = b.newBlock()
            b.branch(b.compare(.Eq, type, 1, b.constant(type, 0)), bad, good)
            b.enter(bad)
            b.trap(.Assert)
            b.enter(good)
            b.ret(type, b.binary(op, type, 0, 1))
            for v in VariantCount
            {
                let variant = compileVariant(ref b.module, v)
                for i in 3_u32
                {
                    Swag.require(variant.call(i, 10, 0, 0, 0) == 0)
                    let trap = variant.program.trap()
                    Swag.require(trap.reason == .Trap and trap.code == (i == 2 ? IrTrap.Assert : IrTrap.DivideByZero))
                }

                discard variant.call(0, 10, 3, 0, 0)
                Swag.require(variant.program.trap().reason == .None)
            }
        }
    }
}

// Recurses without end: the program stops before the stack of the host does.
#test
{
    var b: IrBuilder
    let run = b.begin("run", .I64, [IrType.I64])
    b.ret(.I64, b.binary(.Xor, .I64, b.call(.Call, .I64, run, [b.binary(.Add, .I64, 0, b.constant(.I64, 1))]), 0))

    // One frame larger than the limit, in a function that calls nothing.
    let large = b.begin("large", .I64, [IrType.I64])
    let slot  = b.slot(1024 * 1024)
    b.store(.I64, b.emit(.SlotAddress, .I64, .I64, slot), 0)
    b.ret(.I64, b.load(.I64, b.emit(.SlotAddress, .I64, .I64, slot)))

    let program = expect JitProgram.compile(ref b.module)
    Swag.require(cast(NativeOne, program.address(run))(1) == 0)
    Swag.require(program.trap().reason == .StackOverflow and program.trap().function == run)
    Swag.require(cast(NativeOne, program.address(large))(1) == 0)
    Swag.require(program.trap().reason == .StackOverflow and program.trap().function == large)

    // The same frame fits a larger limit, and every page of it can be reached.
    let deeper = expect JitProgram.compile(ref b.module, {stackSize: 2 * 1024 * 1024})
    Swag.require(cast(NativeOne, deeper.address(large))(123) == 123)
    let unlimited = expect JitProgram.compile(ref b.module, {stackSize: 0})
    Swag.require(cast(NativeOne, unlimited.address(large))(321) == 321)
}

// Refuses a host function without an address.
#test
{
    var b: IrBuilder
    discard b.host("missing", null, .Void, [])
    requireError(try JitProgram.compile(ref b.module), Swag.SystemError)
}

// Compiles an empty module.
#test
{
    let module: IrModule
    let program = expect JitProgram.compile(ref module)
    Swag.require(program.trap().reason == .None)
}

// Two arguments that the caller leaves on the stack, one written before it is read, then copied to the other:
// both can have one place, which must be the one of the argument that is read.
#test
{
    const Eleven: [11] IrType = [.I64, .I64, .I64, .I64, .I64, .I64, .I64, .I64, .I64, .I64, .I64]
    const Pairs:  [6] [2] u32 = [[9, 10], [10, 9], [4, 10], [10, 4], [0, 10], [10, 0]]
    for pair in Pairs
    {
        let (from, into) = (pair[0], pair[1])
        var b: IrBuilder
        let last         = b.begin("last", .I64, Eleven)
        b.copy(into, b.binary(.Add, .I64, from, b.constant(.I64, 1)))
        b.copy(from, into)
        b.ret(.I64, b.binary(.Add, .I64, b.binary(.Mul, .I64, into, b.constant(.I64, 100)), from))

        let main = b.begin("main", .I64, [IrType.I64, .I64, .I64, .I64])
        var args: Array!{IrValue}
        for i in 11_u64
        {
            args.add(b.constant(.I64, i + 1))
        }

        b.ret(.I64, b.call(.Call, .I64, last, args.toSlice()))
        for v in VariantCount
        {
            Swag.require(compileVariant(ref b.module, v).call(main, 0, 0, 0, 0) == (from + 2) * 101)
        }
    }
}

// A native call reads the address of the function from memory, unless an argument takes the register that the address
// is in.
#test
{
    for kind in [X64.AbiKind.SystemV, .Windows]
    {
        for isTaken in [false, true]
        {
            var module: IrModule
            var b    = IrWriter.start(ref module, "through", .I64, [.I64, .I64])
            let code = b.op(.Load, .I64, 0, imm: 24)

            // The first argument goes where the parameter is.
            b.ret(b.call(.CallIndirect, .I64, code, isTaken ? [1] : []))
            var emitter = X64.Emitter{module: ref module, abi: X64.abiOf(kind), isNative: true}
            emitter.begin()
            emitter.emit(0)
            emitter.asm.finish()

            // `call [reg + 24]`
            var found = false
            let bytes = emitter.asm.code.toSlice()[emitter.functions[0] until emitter.functions[0] + emitter.sizes[0]]
            for i in bytes.count - 2 where bytes[i] == 0xFF and bytes[i + 1] & 0xF8 == 0x50 and bytes[i + 2] == 24
            {
                found = true
            }

            Swag.require(found != isTaken, Format.toString("% %", kind, isTaken).toString())
        }
    }
}

// A loop gives the next value of its counter to a call, and also reads an address that the counter tells.
#test
{
    var module: IrModule
    var note = IrWriter.start(ref module, "note", .I64, [.I64, .I64])
    note.function().isKept = true
    note.ret(note.op(.Add, .I64, note.op(.Mul, .I64, 0, note.integer(.I64, 10)), 1))

    var b    = IrWriter.start(ref module, "main", .I64, [.I64])
    let slot = b.slot(24)
    let i    = b.value(.I64)
    let sum  = b.value(.I64)
    let loop = b.addBlock()
    let end  = b.addBlock()
    b.copy(i, b.integer(.I64, 0))
    b.copy(sum, 0)
    b.jump(loop)
    b.begin(loop)
    let place = b.op(.Add, .I64, b.op(.SlotAddress, .I64, slot), b.op(.Shl, .I64, i, b.integer(.I64, 3)))
    b.copy(i, b.op(.Add, .I64, i, b.integer(.I64, 1)))
    b.copy(sum, b.call(.Call, .I64, 0, [sum, i]))
    b.store(.I64, place, sum)
    b.branch(b.op(.LtU, .I64, i, b.integer(.I64, 3)), loop, end)
    b.begin(end)
    b.ret(b.op(.Load, .I64, b.op(.SlotAddress, .I64, slot), imm: 16))
    Swag.require(checkModule(ref module))
    Swag.require(runOnce(ref module, 1, [0]).value == 123)
}

// A constant that goes on the stack has the bits that a register would give, whatever its type and its sign.
#test
{
    const Types: [11] IrType = [.I64, .I64, .I64, .I64, .I64, .I64, .I8, .I16, .I32, .I64, .I64]
    for given in [0_s64, 1, -1, -5, 0x7FFF_FFFF, 0x8000_0000, 0x1234_5678_9ABC]
    {
        var b     = IrBuilder{}
        let mixed = b.begin("mixed", .I64, Types)
        b.module.functions[mixed].isKept = true
        var total = b.constant(.I64, 0)
        for i in 6_u32 until 11
        {
            let value = Types[i] == .I64 ? i : b.emit(.ExtendU, .I64, .I64, i)
            total = b.emit(.Add, .I64, .I64, b.emit(.Mul, .I64, .I64, total, b.constant(.I64, 31)), value)
        }

        b.ret(.I64, total)
        let main = b.begin("main", .I64, [])
        var args: Array!{IrValue}
        for type in Types
        {
            args.add(b.constant(type, given))
        }

        b.ret(.I64, b.call(.Call, .I64, mixed, args.toSlice()))
        var expected = 0_u64
        for i in 6 until 11
        {
            let mask = i == 6 ? 0xFF_u64 : i == 7 ? 0xFFFF : i == 8 ? 0xFFFF_FFFF : Swag.U64.Max
            expected = expected * #wrap 31 + #wrap (cast #bit(u64, given) & mask)
        }

        for v in VariantCount
        {
            Swag.require(compileVariant(ref b.module, v).call(main, 0, 0, 0, 0) == expected)
        }
    }
}
