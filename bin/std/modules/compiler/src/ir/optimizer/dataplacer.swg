#global public

using Core

// Moves the values of the module data to give the smallest file, and returns how many bytes at the start the
// program never writes, for [[Compiler.NativeOptions.constantSize]].
//
// The constants come first, then the variables, and at the end the ones that are all zeros, which a file does not
// hold. Two equal constants without an address in them become one. A value that is not in
// [[Compiler.IrModule.variables]] disappears: [[Compiler.removeUnusedFunctions]] takes the unused ones out of
// that list. When an address of the module is in no value of the list, everything stays and the result is zero.
//
// Call it before [[Compiler.optimizeModule]], which can compute an address outside of the value it comes from. The
// values cannot move any more afterwards, and the list is empty.
func placeData(module: *IrModule)->u64
{
    if module.variables.isEmpty()
    {
        return 0
    }

    var placer: DataPlacer
    return placer.run(module)
}

// Makes room for `size` bytes that the program never writes before the module data, and returns how many were
// added, a multiple of 64. Every address of the module moves by this number.
internal func addDataBefore(module: *IrModule, size: u64)->u64
{
    let shift = Memory.align(size, MaxAlignment)
    var data: Array!{u8}
    data.reserve(shift + module.data.count)
    data.resize(shift)
    data.add(module.data.toSlice())
    module.data = #move data
    for ref function in module.functions
    {
        for ref inst in function.code where inst.op == .GlobalAddress
        {
            inst.imm += #wrap shift
        }
    }

    for ref it in module.relocations
    {
        it.offset += shift
        it.target += it.isFunction ? 0 : shift
    }

    for i in module.distances.count
    {
        module.distances[i] += shift
    }

    for ref it in module.variables
    {
        it.offset += shift
    }

    module.interpreted += module.interpreted ? shift : 0
    module.sources     += module.sources ? shift : 0
    return shift
}

// Largest alignment of a value.
private const MaxAlignment = 64

// Order of the values in the data.
private enum DataPart: u8
{
    Linked       // Constants that hold an address
    Constant
    Text         // Constants that can start anywhere
    Variable
    Zero
}

private struct DataPlacer
{
    owners:   Array!{u32}           // The value that each address leads to, in the order of [[visit]]
    parts:    Array!{DataPart}      // Part of each value
    places:   Array!{u64}           // New offset of each value
    known:    HashTable!{u64, u32}     // By hash, the first constant without address that has it
    next:     u64                   // Address to move next
    isMoving: bool                  // The values have their places
    isWhole:  bool                  // An address belongs to no value
}

private impl DataPlacer
{
    mtd run(module: *IrModule)->u64
    {
        var targets = readDistances(module)
        .visitAll(module, ref targets)
        if .isWhole
        {
            return 0
        }

        .choose(module)
        var data: Array!{u8}
        var constantSize = 0_u64
        data.reserve(module.data.count)
        .places.resize(module.variables.count)
        for part in DataPart
        {
            if part == .Variable
            {
                // The file puts the end of the constants at the end of a page: what follows keeps its alignment.
                data.resize(Memory.align(data.count, MaxAlignment))
                constantSize = data.count
            }

            let canShare = part == .Constant or part == .Text
            for ref it, i in module.variables where .parts[i] == part
            {
                if canShare and .share(module, cast(u32, i))
                {
                    continue
                }

                let place = Memory.align(data.count, it.align)
                .places[i] = place
                data.resize(place)
                if part == .Zero
                {
                    // The byte after a variable keeps two large arrays from starting a power of two apart, where
                    // the processor takes the writes in one for writes in the other.
                    data.resize(place + it.size)
                }
                else
                {
                    data.add(module.data.toSlice()[it.offset until it.offset + it.size - 1])
                }
            }
        }

        .isMoving = true
        .visitAll(module, ref targets)
        module.variables.clear()
        module.data = #move data
        writeDistances(module, targets.toSlice())
        return constantSize
    }

    // Visits each number of the module that is the offset of a byte of the data, in the same order every time.
    mtd visitAll(module: *IrModule, targets: *Array!{u64})
    {
        for ref function in module.functions
        {
            for ref inst in function.code where inst.op == .GlobalAddress
            {
                .visit(module, ref inst.imm)
            }
        }

        for ref it in module.relocations
        {
            .visit(module, ref it.offset)
            if not it.isFunction
            {
                .visit(module, ref it.target)
            }
        }

        for i in targets.count
        {
            .visit(module, ref module.distances[i])
            .visit(module, ref (deref targets)[i])
        }

        // These two are offsets plus one.
        for place in [ref module.interpreted, ref module.sources] where deref place != 0
        {
            var offset = deref place - 1
            .visit(module, ref offset)
            deref place = offset + 1
        }
    }

    // Finds the value of an address, then moves the address with the value.
    mtd visit(module: *const IrModule, address: *u64)
    {
        if not .isMoving
        {
            let owner = findVariable(module, deref address)
            .owners.add(owner)
            .isWhole = .isWhole or owner == NoValue
            return
        }

        let owner = .owners[.next]
        .next += 1
        deref address = .places[owner] + (deref address - module.variables[owner].offset)
    }

    // Chooses the part of each value.
    mtd choose(module: *const IrModule)
    {
        const Block = 64_u64

        for ref it in module.variables
        {
            let isZeros = (it.size > Block or not it.isConstant) and isZero(module, it)
            .parts.add(isZeros ? DataPart.Zero : not it.isConstant ? DataPart.Variable : it.align < 8 ? DataPart.Text : DataPart.Constant)
        }

        for ref it in module.relocations
        {
            .keepLinked(module, it.offset)
        }

        for offset in module.distances
        {
            .keepLinked(module, offset)
        }
    }

    mtd keepLinked(module: *const IrModule, offset: u64)
    {
        let owner = findVariable(module, offset)
        .parts[owner] = module.variables[owner].isConstant ? .Linked : .Variable
    }

    // Gives a constant the place of an equal one, and returns whether there was one.
    mtd share(module: *const IrModule, index: u32)->bool
    {
        let it    = ref module.variables[index]
        let bytes = module.data.toSlice()[it.offset until it.offset + it.size - 1]
        var hash  = 0xCBF2_9CE4_8422_2325_u64 ^ it.size
        for byte in bytes
        {
            hash = (hash ^ byte) * #wrap 0x100_0000_01B3
        }

        let found = .known.tryFind(hash)
        if found == null
        {
            .known.add(hash, index)
            return false
        }

        let other = ref module.variables[found.value]
        if other.size != it.size or
           .places[found.value] & (it.align - 1) or
           Memory.compare(module.data.storage() + other.offset, bytes.buffer, bytes.count) != 0
        {
            return false
        }

        .places[index] = .places[found.value]
        return true
    }
}

// Number of bytes that [[Compiler.isZeroBlock]] reads.
internal const ZeroBlockSize = 64_u64

// Tells whether the 64 bytes at `bytes`, at any alignment, are all zero.
#[Swag.Inline]
internal func isZeroBlock(bytes: [*] const u8)->bool
{
    let all = Simd.load(bytes) | Simd.load(bytes + 16) | Simd.load(bytes + 32) | Simd.load(bytes + 48)
    return Simd.allTrue(all == Simd.splat(0_u8))
}

// Tells whether the bytes of a value are all zero.
private func isZero(module: *const IrModule, variable: *const IrVariable)->bool
{
    let bytes = module.data.storage()
    let end   = variable.offset + variable.size - 1
    var at    = variable.offset
    while end - at >= ZeroBlockSize and isZeroBlock(bytes + at)
    {
        at += ZeroBlockSize
    }

    while at < end
    {
        if bytes[at]
        {
            return false
        }

        at += 1
    }

    return true
}
