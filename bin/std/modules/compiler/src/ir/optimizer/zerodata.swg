#global public

using Core

// Moves the variables that hold only zeros to the end of the module data, where a file does not need
// to store them.
//
// Only [[Compiler.IrModule.variables]] move. Call it before [[Compiler.optimizeModule]], which can
// compute an address outside of the variable it comes from.
func moveZeros(module: *IrModule)
{
    // What moves must leave a multiple of the largest alignment, for the rest to keep its own.
    const Alignment = 64_u64

    // The variables that an address is written in stay.
    var isMoved: Array!{bool}
    isMoved.resize(module.variables.count)
    for ref it, i in module.variables
    {
        isMoved[i] = it.size >= Alignment and isZero(module, it)
    }

    for ref it in module.relocations
    {
        let index = findVariable(module, it.offset)
        if index != NoValue
        {
            isMoved[index] = false
        }
    }

    // Close the gaps.
    var targets = readDistances(module)
    var data:   Array!{u8}
    var shifts: Array!{u64}     // What the bytes after each variable move back by
    var next    = 0_u64
    var shift   = 0_u64
    for ref it, i in module.variables
    {
        if isMoved[i]
        {
            let removed = it.size / Alignment * Alignment
            data.add(module.data.toSlice()[next until it.offset])
            next  = it.offset + removed
            shift += removed
        }

        shifts.add(shift)
    }

    if not shift
    {
        return
    }

    data.add(module.data.toSlice()[next until module.data.count])
    var places: Array!{u64}     // New offset of each variable
    for ref it, i in module.variables
    {
        if isMoved[i]
        {
            let place = Memory.align(data.count + 1, cast(u32, Alignment))
            data.resize(place + it.size)
            places.add(place)
        }
        else
        {
            places.add(it.offset - (i ? shifts[i - 1] : 0))
        }
    }

    if module.interpreted != 0
    {
        module.interpreted = placeOf(module, module.interpreted - 1, shifts.toSlice(), places.toSlice()) + 1
    }

    if module.sources != 0
    {
        module.sources = placeOf(module, module.sources - 1, shifts.toSlice(), places.toSlice()) + 1
    }

    for i in targets.count
    {
        let offset = module.distances[i]
        module.distances[i] = placeOf(module, offset, shifts.toSlice(), places.toSlice())
        targets[i] = placeOf(module, targets[i], shifts.toSlice(), places.toSlice())
    }

    for ref function in module.functions
    {
        for ref inst in function.code where inst.op == .GlobalAddress
        {
            inst.imm = placeOf(module, inst.imm, shifts.toSlice(), places.toSlice())
        }
    }

    for ref it in module.relocations
    {
        it.offset = placeOf(module, it.offset, shifts.toSlice(), places.toSlice())
        if not it.isFunction
        {
            it.target = placeOf(module, it.target, shifts.toSlice(), places.toSlice())
        }
    }

    // The ones that moved follow the others.
    var variables: Array!{IrVariable}
    for last in [false, true]
    {
        for ref it, i in module.variables where isMoved[i] == last
        {
            variables.add(IrVariable{places[i], it.size})
        }
    }

    module.variables = #move variables
    module.data      = #move data
    writeDistances(module, targets.toSlice())
}

// Returns the offsets that the distances of the module data lead to.
internal func readDistances(module: *const IrModule)->Array!{u64}
{
    var result: Array!{u64}
    for offset in module.distances
    {
        var distance = 0_u32
        for i in 4
        {
            distance |= cast(u32, module.data[offset + i]) << cast(u32, i * 8)
        }

        result.add(offset + 4 + #wrap cast #wrap (u64, cast #bit (s32, distance)))
    }

    return result
}

// Writes the distances again, once their own places and what they lead to have moved.
internal func writeDistances(module: *IrModule, targets: [..] const u64)
{
    for offset, i in module.distances
    {
        let distance = targets[i] - #wrap (offset + 4)
        for k in 4
        {
            module.data[offset + k] = cast(u8, distance >> cast(u32, k * 8) & 0xFF)
        }
    }
}

private func isZero(module: *const IrModule, variable: IrVariable)->bool
{
    let bytes = module.data.storage()
    let end   = variable.offset + variable.size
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

// Number of bytes that [[Compiler.isZeroBlock]] reads.
internal const ZeroBlockSize = 64_u64

// Tells whether the 64 bytes at `bytes`, at any alignment, are all zero.
#[Swag.Inline]
internal func isZeroBlock(bytes: [*] const u8)->bool
{
    let all = Simd.load(bytes) | Simd.load(bytes + 16) | Simd.load(bytes + 32) | Simd.load(bytes + 48)
    return Simd.allTrue(all == Simd.splat(0_u8))
}

// Returns the last variable that starts at `offset` or before it, or [[Compiler.NoValue]].
private func lastBefore(module: *const IrModule, offset: u64)->u32
{
    var first = 0_u32
    var end   = cast(u32, module.variables.count)
    while first < end
    {
        let middle = (first + end) / 2
        if module.variables[middle].offset <= offset
        {
            first = middle + 1
        }
        else
        {
            end = middle
        }
    }

    return first ? first - 1 : NoValue
}

// Returns the variable that byte `offset` belongs to, or [[Compiler.NoValue]].
private func findVariable(module: *const IrModule, offset: u64)->u32
{
    let index = lastBefore(module, offset)
    if index == NoValue
    {
        return NoValue
    }

    let variable = ref module.variables[index]
    return offset - variable.offset < variable.size ? index : NoValue
}

// Returns the new offset of byte `offset`.
private func placeOf(module: *const IrModule, offset: u64, shifts, places: [..] const u64)->u64
{
    let index = lastBefore(module, offset)
    if index == NoValue
    {
        return offset
    }

    let variable = ref module.variables[index]
    let distance = offset - variable.offset
    return distance < variable.size ? places[index] + distance : offset - shifts[index]
}
