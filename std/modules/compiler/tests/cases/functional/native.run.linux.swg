#global if #os == Swag.TargetOs.Linux
#global private

using Core

const SignalExit   = 128_s32
const IllegalInstr = 4_s32
const Segmentation = 11_s32

func program(entry: u32)->NativeOptions => NativeOptions{output: .Executable, entry: entry}

// The result of the entry is the exit code, whatever its type.
#test
{
    let directory = ElfDirectory.create()
    for type in [IrType.Void, IrType.I8, IrType.I16, IrType.I32, IrType.I64]
    {
        var module: IrModule
        let b = IrWriter.start(ref module, "main", type)
        if type == .Void
        {
            b.retVoid()
        }
        else
        {
            b.ret(b.integer(type, 42))
        }

        let process = directory.run(ref module, program(0))
        Swag.require(process.exitCode() == (type == .Void ? 0 : 42))
    }
}

// The entry receives the arguments of the process, and an aligned stack.
#test
{
    var module: IrModule
    let b        = IrWriter.start(ref module, "main", .I32, [.I32, .I64])
    let argument = b.op(.Load, .I64, 1, imm: 16)
    let letter   = b.op(.ExtendU, .I32, b.op(.Load, .I8, argument, imm: 1))
    let sum      = b.op(.Add, .I32, letter, 0)
    let slot     = b.op(.SlotAddress, .I64, b.slot(100, 16))
    let low      = b.op(.Truncate, .I32, b.op(.And, .I64, slot, b.integer(.I64, 15)))
    b.ret(b.op(.Add, .I32, sum, low))
    let process = runNative(ref module, program(0), ["first", "xA"])
    Swag.require(process.exitCode() == 3 + 0x41)
}

// Without a trap function, a trap is an invalid instruction.
#test
{
    let directory = ElfDirectory.create()
    var module: IrModule
    var b         = IrWriter.start(ref module, "stops", .Void)
    b.trap(.Assert)
    b = IrWriter.start(ref module, "divides", .I32, [.I32])
    b.ret(b.op(.DivS, .I32, b.integer(.I32, 10), b.op(.Sub, .I32, 0, b.integer(.I32, 1))))
    for entry in 2_u32
    {
        let process = directory.run(ref module, program(entry))
        Swag.require(process.exitCode() == SignalExit + IllegalInstr)
    }

    let process = directory.run(ref module, program(1), ["x", "x"])
    Swag.require(process.exitCode() == 5)
}

// The trap function receives the trap, the position and the function, on an aligned stack.
#test
{
    var module: IrModule
    addHost(ref module, "leave", null, .Void, [.I32])
    var b    = IrWriter.start(ref module, "stopped", .Void, [.I32, .I32, .I32])
    var sum  = b.op(.Add, .I32, b.op(.Add, .I32, 0, 1), 2)
    let slot = b.op(.SlotAddress, .I64, b.slot(8, 16))
    let low  = b.op(.Truncate, .I32, b.op(.And, .I64, slot, b.integer(.I64, 15)))
    sum = b.op(.Add, .I32, sum, low)
    discard b.call(.CallHost, .Void, 0, [sum])
    b.retVoid()

    b = IrWriter.start(ref module, "leaf", .I32, [.I32])
    b.emit({op: .Trap, dst: NoValue, position: 100, imm: cast(u8, IrTrap.Bounds)})
    b = IrWriter.start(ref module, "main", .I32, [.I32])
    b.ret(b.call(.Call, .I32, 1, [0_u32]))

    let imports = [NativeImport{"_exit", "libc.so.6"}]
    var options = program(2)
    options.trap    = 0
    options.imports = imports
    let process = runNative(ref module, options)
    Swag.require(process.exitCode() == 100 + 1 + cast(s32, cast(u8, IrTrap.Bounds)))
}

// The C library calls back a function of the program, and prints what it wrote in its streams.
#test
{
    var module: IrModule
    module.data.resize(64)
    let words: [4] u32 = [0x006C_6C65, 0x0048, 0x006F, 0x0021]     // "ell", "H", "o" and "!"
    Memory.copy(module.data.storage(), ref words, 16)
    addHost(ref module, "qsort", null, .Void, [.I64, .I64, .I64, .I64])
    addHost(ref module, "puts", null, .I32, [.I64])
    addHost(ref module, "exit", null, .Void, [.I32])
    addHost(ref module, "ldexp", null, .F64, [.F64, .I32])

    var b      = IrWriter.start(ref module, "compare", .I32, [.I64, .I64])
    let left   = b.op(.Load, .I32, 0)
    let right  = b.op(.Load, .I32, 1)
    let isLess = b.op(.ExtendU, .I32, b.op(.LtU, .I32, left, right))
    let isMore = b.op(.ExtendU, .I32, b.op(.LtU, .I32, right, left))
    b.ret(b.op(.Sub, .I32, isMore, isLess))

    b = IrWriter.start(ref module, "main", .I32)
    let table = b.op(.GlobalAddress, .I64)
    let four  = b.integer(.I64, 4)
    discard b.call(.CallHost, .Void, 0, [table, four, four, b.op(.FuncAddress, .I64, 0)])
    for i in 4
    {
        discard b.call(.CallHost, .I32, 1, [b.op(.GlobalAddress, .I64, imm: i * 4)])
    }

    let scaled = b.call(.CallHost, .F64, 3, [b.float(1.25), b.integer(.I32, 3)])
    b.ret(b.op(.FloatToIntS, .I32, scaled))

    let imports = [NativeImport{null, "libc.so.6"}, NativeImport{null, "libc.so.6"},
                   NativeImport{null, "libc.so.6"}, NativeImport{null, "libm.so.6"}]
    var options = program(1)
    options.imports = imports
    options.exit    = 2
    let process = runNative(ref module, options)
    Swag.require(process.exitCode() == 10)
    Swag.require(process.standardOutput() == "!\nH\no\nell\n")
}

// Constants, code and import slots cannot be written; variables can, and start with zeros.
#test
{
    const DataSize = 100_000_u32
    let directory = ElfDirectory.create()
    for offset in [0_u64, 16, 32, DataSize - 8]
    {
        var module: IrModule
        module.data.resize(DataSize)
        module.data[0]  = 1
        module.data[40] = 9
        let b     = IrWriter.start(ref module, "main", .I64)
        let place = b.op(.GlobalAddress, .I64, imm: offset)
        let old   = b.op(.Load, .I64, place)
        b.store(.I64, place, b.integer(.I64, 5))
        b.ret(b.op(.Add, .I64, old, b.op(.Load, .I64, place)))
        var options = program(0)
        options.constantSize = 32
        let process = directory.run(ref module, options)
        Swag.require(process.exitCode() == (offset < 32 ? SignalExit + Segmentation : 5))
    }

    var module: IrModule
    let b    = IrWriter.start(ref module, "main", .Void)
    let code = b.op(.FuncAddress, .I64, 0)
    b.store(.I8, code, b.integer(.I8, 0))
    b.retVoid()
    let process = directory.run(ref module, program(0))
    Swag.require(process.exitCode() == SignalExit + Segmentation)
}

// A program that can go anywhere finds its addresses, with a loader or alone. The ones in its constants
// are protected once they are written.
#test
{
    const Main = 1_u32
    let directory = ElfDirectory.create()
    for hasImport in 2
    {
        for offset in [8_u64, 40]
        {
            var module: IrModule
            module.data.resize(64)
            module.data[32] = 20
            module.data[56] = 1
            module.relocations.add(IrRelocation{8, false, 32})
            module.relocations.add(IrRelocation{16, true, 0})
            module.relocations.add(IrRelocation{40, false, 56})
            addHost(ref module, "_exit", null, .Void, [.I32])

            var b = IrWriter.start(ref module, "twice", .I64, [.I64])
            b.ret(b.op(.Add, .I64, 0, 0))

            // Doubles the first value through both addresses, then writes one of them.
            b = IrWriter.start(ref module, "main", .I64)
            let number = b.op(.Load, .I64, b.op(.Load, .I64, b.op(.GlobalAddress, .I64, imm: 8)))
            let twice  = b.op(.Load, .I64, b.op(.GlobalAddress, .I64, imm: 16))
            let result = b.call(.CallIndirect, .I64, twice, [number])
            let place  = b.op(.GlobalAddress, .I64, imm: offset)
            let one    = b.op(.Load, .I64, b.op(.Load, .I64, b.op(.GlobalAddress, .I64, imm: 40)))
            b.store(.I64, place, one)
            let sum = b.op(.Add, .I64, result, b.op(.Load, .I64, place))
            if hasImport
            {
                discard b.call(.CallHost, .Void, 0, [b.op(.Truncate, .I32, sum)])
            }

            b.ret(sum)
            let imports = [NativeImport{null, "libc.so.6"}]
            var options = program(Main)
            options.constantSize = 32
            options.imports      = imports
            options.isPositionIndependent = true
            let process = directory.run(ref module, options)
            Swag.require(process.exitCode() == (offset == 8 ? SignalExit + Segmentation : 41))
        }
    }
}

// The C library walks the stack from any function to the entry of the process, also after a trap.
#test
{
    const Main = 3_u32
    let directory = ElfDirectory.create()
    for isTrap in 2
    {
        var module: IrModule
        addHost(ref module, "backtrace", null, .I32, [.I64, .I32])
        addHost(ref module, "_exit", null, .Void, [.I32])
        var b     = IrWriter.start(ref module, "stopped", .Void, [.I32, .I32, .I32])
        let count = b.call(.CallHost, .I32, 0, [b.op(.SlotAddress, .I64, b.slot(800, 16)), b.integer(.I32, 100)])
        discard b.call(.CallHost, .Void, 1, [count])
        b.retVoid()

        // Without a frame, then with one of several pages.
        b = IrWriter.start(ref module, "small", .I32, [.I32])
        if isTrap
        {
            b.trap(.Assert)
        }
        else
        {
            discard b.call(.Call, .Void, 0, [0_u32, 0, 0])
            b.ret(0)
        }

        b = IrWriter.start(ref module, "large", .I32, [.I32])
        let place = b.op(.SlotAddress, .I64, b.slot(20_000, 16))
        b.store(.I32, place, 0)
        let result = b.call(.Call, .I32, 1, [0_u32])
        b.ret(b.op(.Add, .I32, result, b.op(.Load, .I32, place)))
        b = IrWriter.start(ref module, "main", .I32, [.I32])

        // Giving the result as it is would leave no frame to walk.
        b.ret(b.op(.Add, .I32, b.call(.Call, .I32, 2, [0_u32]), b.integer(.I32, 1)))

        let imports = [NativeImport{null, "libc.so.6"}, NativeImport{null, "libc.so.6"}]
        var options = program(Main)
        options.trap    = 0
        options.imports = imports

        // The four functions and the entry, with the call of the trap function.
        let process = directory.run(ref module, options)
        Swag.require(process.exitCode() == 5 + cast(s32, isTrap))
    }
}

// An endless recursion ends with a signal, also when each frame is larger than the guard pages.
#test
{
    let directory = ElfDirectory.create()
    for size in [16_u32, 1_000_000]
    {
        var module: IrModule
        let b    = IrWriter.start(ref module, "main", .I64)
        let slot = b.op(.SlotAddress, .I64, b.slot(size, 16))
        b.store(.I64, slot, slot)
        let result = b.call(.Call, .I64, 0)
        b.ret(b.op(.Add, .I64, result, b.op(.Load, .I64, slot)))
        let process = directory.run(ref module, program(0))
        Swag.require(process.exitCode() == SignalExit + Segmentation)
    }
}

// Each function finds its own table, wherever its code is, in a program that can move or not.
#test
{
    const FunctionCount = 500_u32
    const CaseCount     = 6_u32
    let directory = ElfDirectory.create()
    var module: IrModule
    for i in FunctionCount
    {
        var b = IrWriter.start(ref module, "switch", .I32, [.I32])
        for k in CaseCount
        {
            let own   = b.addBlock()
            let other = b.addBlock()
            b.branch(b.op(.Eq, .I32, 0, b.integer(.I32, k)), own, other)
            b.begin(own)
            b.ret(b.integer(.I32, (i * 7 + k * k * 3) % 101))
            b.begin(other)
        }

        b.ret(b.integer(.I32, 1))
    }

    var b      = IrWriter.start(ref module, "main", .I32, [.I32, .I64])
    let letter = b.op(.ExtendU, .I32, b.op(.Load, .I8, b.op(.Load, .I64, 1, imm: 8)))
    let number = b.op(.Sub, .I32, letter, b.integer(.I32, 'a'))
    var sum    = b.integer(.I32, 0)
    for i in FunctionCount
    {
        sum = b.op(.Add, .I32, b.op(.Mul, .I32, sum, b.integer(.I32, 31)), b.call(.Call, .I32, i, [number]))
    }

    b.ret(b.op(.And, .I32, sum, b.integer(.I32, 127)))
    for number in CaseCount + 1
    {
        var expected = 0_u32
        for i in FunctionCount
        {
            expected = expected * #wrap 31 + #wrap (number < CaseCount ? (i * 7 + number * number * 3) % 101 : 1)
        }

        let argument: [1] u8 = [cast(u8, 'a') + cast(u8, number)]
        for isMovable in [false, true]
        {
            var options = program(FunctionCount)
            options.isPositionIndependent = isMovable
            let process = directory.run(ref module, options, [cast(string, argument)])
            Swag.require(process.exitCode() == cast(s32, expected & 127))
        }
    }
}
