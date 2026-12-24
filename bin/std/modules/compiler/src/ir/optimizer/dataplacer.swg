#global public

using Core

// Moves the values of the module data to give the smallest file, and returns how many bytes at the start the
// program never writes, for [[Compiler.NativeOptions.constantSize]].
//
// The constants come first, then the variables, and at the end the ones that are all zeros, which a file does not
// hold. Two equal constants become one, unless they hold a distance or many addresses. A value that is not in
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
// added, a multiple of [[Compiler.IrModule.dataAlign]]. Every address of the module moves by this number.
internal func addDataBefore(module: *IrModule, size: u64)->u64
{
    let shift = Memory.align(size, module.dataAlign)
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

    for ref it in module.shown.globals
    {
        it.offset += shift
    }

    module.interpreted += module.interpreted ? shift : 0
    module.sources     += module.sources ? shift : 0
    return shift
}

// Zeros take no place in a file, so that the arrays which a program fills can start where a loop reads them best:
// a vector then never lies on two cache lines.
private const VectorSize = 32_u64

// The processor compares the last twelve bits of addresses to tell whether a read needs an earlier write, so two
// arrays that a loop goes through together must not be close to a multiple of this size apart.
private const PageSize = 4096_u64
private const ArrayGap = 1024_u64 + VectorSize

// Order of the values in the data.
private enum DataPart: u8
{
    Linked     // Constants that hold an address
    Constant
    Text     // Constants that can start anywhere
    Variable
    Zero
}

private struct DataPlacer
{
    owners:   Array!{u32}              // The value that each address leads to, in the order of [[visit]]
    parts:    Array!{DataPart}         // Part of each value
    isFixed:  Array!{bool}             // The value holds a distance
    places:   Array!{u64}              // New offset of each value
    shared:   Array!{u32}              // Equal constant that each value gives its place to, or its own index
    known:    HashTable!{u64, u32}     // By hash, the first constant that has it
    links:    Array!{u32}              // First address that each value holds, among the relocations, or `NoValue`
    nextLink: Array!{u32}              // For each relocation, the next one of the same value
    linkOf:   Array!{u64}              // For each relocation, its place in `owners`
    next:     u64                      // Address to move next
    isMoving: bool                     // The values have their places
    isWhole:  bool                     // An address belongs to no value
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
        .shareConstants(module)
        var data: Array!{u8}
        var constantSize = 0_u64
        data.reserve(module.data.count)
        .places.resize(module.variables.count)
        for part in DataPart
        {
            if part == .Variable
            {
                // The file puts the end of the constants at the end of a page: what follows keeps its alignment.
                data.resize(Memory.align(data.count, module.dataAlign))
                constantSize = data.count
            }

            for ref it, i in module.variables where .parts[i] == part and .shared[i] == i
            {
                let isWide = part == .Zero and it.size >= VectorSize
                let gap    = part == .Zero and it.size >= PageSize ? ArrayGap : 0
                let place  = Memory.align(data.count + gap, isWide ? Math.max(it.align, cast(u32, VectorSize)) : it.align)
                .places[i] = place
                data.resize(place)
                if part == .Zero
                {
                    data.resize(place + it.size)
                }
                else
                {
                    data.add(module.data.toSlice()[it.offset until it.offset + it.size - 1])
                }
            }
        }

        for other, i in .shared
        {
            .places[i] = .places[other]
        }

        .isMoving = true
        .visitAll(module, ref targets)
        .moveShown(module)
        .dropLinks(module)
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
            if not .isMoving
            {
                .linkOf.add(.owners.count)
            }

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

    // Tells a debugger where the variables are now. One that the program does not use has no place.
    mtd const moveShown(module: *IrModule)
    {
        var count = 0_u64
        for i in module.shown.globals.count
        {
            var it    = module.shown.globals[i]
            let owner = findVariable(module, it.offset)
            if owner != NoValue
            {
                it.offset = .places[owner] + (it.offset - module.variables[owner].offset)
                module.shown.globals[count] = it
                count     += 1
            }
        }

        module.shown.globals.resize(count)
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
        .next         += 1
        deref address = .places[owner] + (deref address - module.variables[owner].offset)
    }

    // Chooses the part of each value.
    mtd choose(module: *const IrModule)
    {
        const Block = 64_u64

        for ref it in module.variables
        {
            let isZeros = (it.size > Block or not it.isConstant) and isZero(module.data.toSlice()[it.offset until it.offset + it.size - 1])
            .shared.add(cast(u32, .shared.count))
            .parts.add(isZeros ? DataPart.Zero : not it.isConstant ? DataPart.Variable : it.align < 8 ? DataPart.Text : DataPart.Constant)
        }

        .isFixed.resize(module.variables.count)
        .links.resize(module.variables.count)
        .links.fill(NoValue)
        .nextLink.resize(module.relocations.count)
        for i in module.relocations.count
        {
            let owner = .owners[.linkOf[i]]
            .keepLinked(module, owner)
            .nextLink[i]  = .links[owner]
            .links[owner] = cast(u32, i)
        }

        // The place of a distance is a part of it.
        for offset in module.distances
        {
            let owner = findVariable(module, offset)
            .keepLinked(module, owner)
            .isFixed[owner] = true
        }
    }

    mtd keepLinked(module: *const IrModule, owner: u32)
    {
        .parts[owner] = module.variables[owner].isConstant ? .Linked : .Variable
    }

    // Finds the constants that are equal to an earlier one. Those that hold addresses come last: they are equal
    // when they lead to the same places, which a previous round can have made the same.
    mtd shareConstants(module: *IrModule)
    {
        const MaxRounds = 4

        for part in [DataPart.Constant, .Text]
        {
            for i in cast(u32, module.variables.count) where .parts[i] == part
            {
                discard .share(module, i)
            }
        }

        for MaxRounds
        {
            .known.clear()
            var isDone = true
            for i in cast(u32, module.variables.count) where .parts[i] == .Linked and .shared[i] == i and not .isFixed[i]
            {
                isDone = not .share(module, i) and isDone
            }

            // The constant that another one gave its place to can have given its own.
            for i in .shared.count
            {
                let other = .shared[i]
                .shared[i] = .shared[other]
            }

            if isDone
            {
                break
            }
        }
    }

    // Returns what an address leads to: a function, or a byte of a value.
    mtd const linkTarget(module: *const IrModule, link: u32)->{owner: u32, offset: u64}
    {
        let it = ref module.relocations[link]
        if it.isFunction
        {
            return {NoValue, it.target}
        }

        let owner = .owners[.linkOf[link] + 1]
        return {.shared[owner], it.target - module.variables[owner].offset}
    }

    // Tells whether two values hold the same addresses.
    mtd const hasSameLinks(module: *const IrModule, a, b: u32)->bool
    {
        const MaxLinks = 32_u32

        var count = 0_u32
        var link  = .links[a]
        while link != NoValue
        {
            let place = module.relocations[link].offset - module.variables[a].offset
            var other = .links[b]
            while other != NoValue and module.relocations[other].offset - module.variables[b].offset != place
            {
                other = .nextLink[other]
            }

            if other == NoValue or
               module.relocations[link].isFunction != module.relocations[other].isFunction or
               module.relocations[link].parts != module.relocations[other].parts
            {
                return false
            }

            let x = .linkTarget(module, link)
            let y = .linkTarget(module, other)
            count += 1
            if x.owner != y.owner or x.offset != y.offset or count > MaxLinks
            {
                return false
            }

            link = .nextLink[link]
        }

        link = .links[b]
        while link != NoValue
        {
            count = count - #wrap 1
            link  = .nextLink[link]
        }

        return count == 0
    }

    // Removes the addresses of the constants that gave their place.
    mtd dropLinks(module: *IrModule)
    {
        var count = 0_u64
        for i in module.relocations.count
        {
            let owner = .owners[.linkOf[i]]
            if .shared[owner] == owner
            {
                let kept = module.relocations[i]
                module.relocations[count] = kept
                count += 1
            }
        }

        module.relocations.resize(count)
    }

    // Gives a constant the place of an equal one, and returns whether there was one.
    mtd share(module: *IrModule, index: u32)->bool
    {
        let it    = ref module.variables[index]
        let bytes = module.data.toSlice()[it.offset until it.offset + it.size - 1]
        var hash  = 0xCBF2_9CE4_8422_2325_u64 ^ it.size
        for byte in bytes
        {
            hash = (hash ^ byte) * #wrap 0x100_0000_01B3
        }

        // The addresses are in no order.
        var link = .links[index]
        while link != NoValue
        {
            let target = .linkTarget(module, link)
            let place  = module.relocations[link].offset - it.offset
            hash += #wrap (((place * #wrap 0x9E37_79B9_7F4A_7C15) ^ target.owner) * #wrap 0x100_0000_01B3 + #wrap target.offset) * #wrap 0xFF51_AFD7_ED55_8CCD
            link = .nextLink[link]
        }

        let found = .known.tryFind(hash)
        if found == null
        {
            .known.add(hash, index)
            return false
        }

        let other = ref module.variables[found.value]
        if other.size != it.size or
           Memory.compare(module.data.storage() + other.offset, bytes.buffer, bytes.count) != 0 or
           not .hasSameLinks(module, index, found.value)
        {
            return false
        }

        // A constant that can start anywhere stays among those that can.
        if other.align < it.align
        {
            if .parts[found.value] == .Text
            {
                return false
            }

            other.align = it.align
        }

        .shared[index] = found.value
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

// Tells whether bytes are all zero.
internal func isZero(bytes: [..] const u8)->bool
{
    let end = bytes.count
    var at  = 0_u64
    while end - at >= ZeroBlockSize and isZeroBlock(bytes.buffer + at)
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
