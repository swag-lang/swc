#global private

using Core

#[Swag.CallingConvention(.C)]
alias Copier = func(*void)

const LargestSize = 1600_u64
const PointedSize = 24_u64     // Size of the first constant, which addresses lead to

// Adds a constant and returns its offset.
func addConstant(module: *IrModule, size: u64, align: u32)->u64
{
    let offset = Memory.align(module.data.count, align)
    module.data.resize(offset + size + 1)
    module.variables.add(IrVariable{offset, size + 1, align, true})
    return offset
}

// Writes a program that copies random constants, most of their bytes zero, over a variable full of ones, and reads
// what it holds then. Some copies take a part of a constant only, and some constants are read in place too.
func buildCopies(seed: u64)->IrModule
{
    var dice    = IrDice{seed}
    var module: IrModule
    let pointed = addConstant(ref module, PointedSize, 8)
    let ones    = addConstant(ref module, LargestSize, 64)
    module.data[pointed] = 3
    for i in LargestSize
    {
        module.data[ones + i] = 0xFF
    }

    var b    = IrWriter.start(ref module, "main", .I64, [.I64, .I64, .I64, .I64])
    var sum  = b.integer(.I64, 0)
    let slot = b.slot(cast(u32, LargestSize), 16)

    #[Swag.Macro]
    func mix(b: *IrWriter, sum: *u32, value: u32)
    {
        deref sum = b.op(.Add, .I64, b.op(.Mul, .I64, deref sum, b.integer(.I64, 31)), value)
    }

    for _ in 1 + dice.below(4)
    {
        let size    = 1_u64 + dice.below(cast(u32, LargestSize))
        let offset  = addConstant(ref module, size, dice.chance(50) ? 64 : 8)
        let isWhole = not dice.chance(10)
        let isRead  = dice.chance(10)
        var links: Array!{u64}
        for _ in dice.below(5)
        {
            // Bytes that are not zeros come in groups.
            let first = dice.below(cast(u32, size))
            for i in 1 + dice.below(dice.chance(50) ? 12 : 200) where first + i < size
            {
                module.data[offset + first + i] = cast(u8, dice.below(256))
            }
        }

        if isWhole and size >= 16 and dice.chance(40)
        {
            let place = dice.below(cast(u32, size / 8)) * 8_u64
            links.add(place)
            for i in 8_u32
            {
                module.data[offset + place + i] = 0
            }

            module.relocations.add(IrRelocation{offset + place, false, pointed + dice.below(cast(u32, PointedSize))})
        }

        for _ in 1 + dice.below(3)
        {
            let target = b.op(.SlotAddress, .I64, slot)
            b.emit({op: .MemCopy, dst: NoValue, a: target, b: b.op(.GlobalAddress, .I64, imm: ones), imm: LargestSize})
            let source = b.op(.GlobalAddress, .I64, imm: offset)
            b.emit({op: .MemCopy, dst: NoValue, a: target, b: source, imm: isWhole ? size : Math.max(size / 2, 1)})
            var at = 0_u64
            while at + 8 <= LargestSize and at < size + 24
            {
                var word = b.op(.Load, .I64, target, imm: at)
                if links.contains(at)
                {
                    // An address is not the same in two programs, but its distance is.
                    word = b.op(.Sub, .I64, word, b.op(.GlobalAddress, .I64, imm: pointed))
                }

                mix(ref b, ref sum, word)
                at += 8
            }

            if isRead
            {
                mix(ref b, ref sum, b.op(.ExtendU, .I64, b.op(.Load, .I8, source)))
            }
        }
    }

    b.ret(sum)
    return module
}

// Runs random programs, and measures what leaves the data.
#test
{
    var before, after: u64
    for seed in seedCount(200)
    {
        let source = buildCopies(seed)
        var plain  = source
        var module = source
        Swag.require(verifyModule(ref source).isValid())
        splitConstants(ref module)
        let check = verifyModule(ref module)
        Swag.require(check.isValid(), check.message.toString())
        discard placeData(ref module)
        discard placeData(ref plain)
        before += plain.data.count
        after  += module.data.count
        let wanted = compileVariant(ref source, 0).call(0, 1, 2, 3, 4)
        Swag.require(compileVariant(ref module, 0).call(0, 1, 2, 3, 4) == wanted, Format.toString("seed %", seed).toString())
        optimizeModule(ref module)
        Swag.require(verifyModule(ref module).isValid())
        Swag.require(compileVariant(ref module, 0).call(0, 1, 2, 3, 4) == wanted, Format.toString("seed %", seed).toString())
    }

    Swag.require(after * 4 < before * 3)
}

// Returns the module of a function that copies a constant of 1000 bytes. The bytes at `places` are not zeros.
func copyOnce(places: [..] const u64)->IrModule
{
    var module: IrModule
    let offset = addConstant(ref module, 1000, 64)
    for place in places
    {
        module.data[offset + place] = 7
    }

    var b = IrWriter.start(ref module, "f", .Void, [.I64])
    b.emit({op: .MemCopy, dst: NoValue, a: 0, b: b.op(.GlobalAddress, .I64, imm: offset), imm: 1000})
    b.retVoid()
    return module
}

#test
{
    // A few words between long runs of zeros are written over the cleared bytes, and need no data.
    var module = copyOnce([8, 400, 404, 992])
    splitConstants(ref module)
    Swag.require(module.variables.isEmpty())
    Swag.require(countOf(ref module, 0, .MemZero) == 1 and
                 countOf(ref module, 0, .Store) == 3 and
                 countOf(ref module, 0, .MemCopy) == 0)
}

#test
{
    // What holds no long run of zeros is copied from the data, as before.
    var places: Array!{u64}
    for i in 10_u64
    {
        places.add(i * 100)
    }

    var module = copyOnce(places.toSlice())
    splitConstants(ref module)
    Swag.require(module.variables.count == 1 and module.variables[0].size == 1001)
    Swag.require(countOf(ref module, 0, .MemZero) == 0 and countOf(ref module, 0, .MemCopy) == 1)
}

#test
{
    // A constant that the program reaches in another way stays whole.
    for i in 3
    {
        var module = copyOnce([8])
        switch i
        {
        case 0:
            module.data.resize(1024)
            module.variables.add(IrVariable{1008, 8, 8, true})
            module.relocations.add(IrRelocation{1008, false, 16})

        case 1:
            var b = IrWriter.start(ref module, "g", .I64)
            b.ret(b.op(.Load, .I64, b.op(.GlobalAddress, .I64, imm: 8)))

        default:
            module.variables[0].isConstant = false
        }

        splitConstants(ref module)
        Swag.require(module.variables[0].size == 1001 and countOf(ref module, 0, .MemCopy) == 1)
    }
}

#test
{
    // The same words in each structure of an array become one run, which one function writes for all the constants.
    const Count  = 12_u64
    const Stride = 304_u64
    const Size   = Count * Stride + 24
    var module:  IrModule
    var offsets: [2] u64
    for ref offset, k in offsets
    {
        deref offset = addConstant(ref module, Size, 64)
        for i in Count
        {
            Math.writeLittleEndian(module.data.storage() + deref offset + i * Stride + 16, 0x0202_0202_0000_0001_u64 + k)
            Math.writeLittleEndian(module.data.storage() + deref offset + i * Stride + 40, 7_u64)
        }

        // One word of its own, over none of the runs.
        Math.writeLittleEndian(module.data.storage() + deref offset + Size - 8, 0xABCD_u64 + k)
    }

    let source = module
    for offset in offsets
    {
        var b = IrWriter.start(ref module, "f", .Void, [.I64])
        b.emit({op: .MemCopy, dst: NoValue, a: 0, b: b.op(.GlobalAddress, .I64, imm: offset), imm: Size})
        b.retVoid()
    }

    splitConstants(ref module)
    Swag.require(module.functions.count == 3 and module.variables.count == 2)
    for i in 2
    {
        Swag.require(countOf(ref module, i, .MemZero) == 1 and countOf(ref module, i, .Call) == 1)
        Swag.require(countOf(ref module, i, .Store) == 0 and countOf(ref module, i, .MemCopy) == 0)
        Swag.require(module.variables[i].size < 100)
    }

    discard placeData(ref module)
    optimizeModule(ref module)
    Swag.require(verifyModule(ref module).isValid(), verifyModule(ref module).message)
    let program = expect JitProgram.compile(ref module)
    for i in 2_u32
    {
        var into: Array!{u8}
        into.resize(Size)
        into.fill(0xFF)
        cast(Copier, program.address(i))(into.storage())
        Swag.require(into.toSlice() == source.data.toSlice()[offsets[i] until offsets[i] + Size])
    }
}
