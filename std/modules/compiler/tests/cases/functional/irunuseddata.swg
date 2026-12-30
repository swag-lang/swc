#global private

using Core

struct LinkedValue
{
    offset:   u64
    size:     u64
    target:   u32     // Value whose address it holds in its first word, or `NoValue`
    distance: u32     // Value that its second word leads to, or `NoValue`
    function: u32     // Function whose address it holds in its third word, or `NoValue`
}

// Writes a program that follows the addresses of some of its values, and leaves the others alone.
//
// The functions before `main` return their own number.
func buildLinkedValues(seed: u64, values: *Array!{LinkedValue})->IrModule
{
    var dice = IrDice{seed}
    var module: IrModule
    module.data.resize(16)
    module.variables.add(IrVariable{0, 16, 16, true})
    for _ in 2 + dice.below(24)
    {
        let isLarge = dice.chance(30)
        let size    = isLarge ? 64_u64 + dice.below(200) : 24_u64 + dice.below(40)
        let align   = isLarge ? 64_u32 : dice.chance(50) ? 8 : 16
        let offset  = Memory.align(module.data.count, align)
        module.data.resize(offset + size + 1)
        module.variables.add(IrVariable{offset, size + 1, align, dice.chance(50)})
        values.add(LinkedValue{offset, size, NoValue, NoValue, NoValue})
        if size > 32
        {
            module.data[offset + 32] = cast(u8, 1 + dice.below(255))
        }
    }

    for i in 4
    {
        var leaf = IrWriter.start(ref module, "leaf", .I64)
        leaf.ret(leaf.integer(.I64, i + 1000))
    }

    let count = cast(u32, values.count)
    for ref it in values
    {
        if dice.chance(50)
        {
            it.target = dice.below(count)
            module.relocations.add(IrRelocation{it.offset, false, values[it.target].offset})
        }

        if dice.chance(30)
        {
            it.distance = dice.below(count)
            let distance = values[it.distance].offset - #wrap (it.offset + 12)
            for k in 4_u32
            {
                module.data[it.offset + 8 + k] = cast(u8, distance >> cast(u32, k * 8) & 0xFF)
            }

            module.distances.add(it.offset + 8)
        }

        if dice.chance(30)
        {
            it.function = dice.below(4)
            module.relocations.add(IrRelocation{it.offset + 16, true, it.function})
        }
    }

    var b   = IrWriter.start(ref module, "main", .I64)
    var sum = b.integer(.I64, 0)

    #[Swag.Macro]
    func mix(b: *IrWriter, sum: *u32, value: u32)
    {
        deref sum = b.op(.Add, .I64, b.op(.Mul, .I64, deref sum, b.integer(.I64, 31)), value)
    }

    for _ in 1 + dice.below(4)
    {
        // The addresses lead from one value to the next.
        var index   = dice.below(count)
        var address = b.op(.GlobalAddress, .I64, imm: values[index].offset)
        for _ in 6
        {
            let it = values[index]
            mix(ref b, ref sum, b.op(.And, .I64, address, b.integer(.I64, it.size >= 64 ? 63 : 7)))
            let end = b.op(.GlobalAddress, .I64, imm: it.offset + it.size)
            mix(ref b, ref sum, b.op(.Sub, .I64, end, b.op(.GlobalAddress, .I64, imm: it.offset)))
            if it.size >= 40
            {
                mix(ref b, ref sum, b.op(.Load, .I64, address, imm: 32))
            }

            if it.function != NoValue
            {
                mix(ref b, ref sum, b.call(.CallIndirect, .I64, b.op(.Load, .I64, address, imm: 16)))
            }

            if it.distance != NoValue and (it.target == NoValue or dice.chance(50))
            {
                let distance = b.op(.ExtendS, .I64, b.op(.Load, .I32, address, imm: 8))
                address = b.op(.Add, .I64, b.op(.Add, .I64, address, b.integer(.I64, 12)), distance)
                index   = it.distance
                continue
            }

            if it.target == NoValue
            {
                break
            }

            address = b.op(.Load, .I64, address)
            index   = it.target
        }
    }

    b.ret(sum)
    return module
}

#test
{
    // What a program computes does not depend on what it never reaches.
    var before, after: u64
    for seed in 60
    {
        var values: Array!{LinkedValue}
        let source = buildLinkedValues(seed, ref values)
        let main   = cast(u32, source.functions.count - 1)
        let wanted = compileVariant(ref source, 0).call(main, 0, 0, 0, 0)
        for dropsData in [false, true]
        {
            var module = source
            let moved  = removeUnusedFunctions(ref module, [main], dropsData)
            Swag.require(verifyModule(ref module).isValid())
            Swag.require(module.data.count == source.data.count)
            Swag.require(dropsData or module.variables.count == source.variables.count)
            Swag.require(compileVariant(ref module, 0).call(moved[main], 0, 0, 0, 0) == wanted, Format.toString("seed %", seed).toString())
            discard placeData(ref module)
            before += source.data.count
            after  += module.data.count
            Swag.require(verifyModule(ref module).isValid())
            optimizeModule(ref module)
            Swag.require(compileVariant(ref module, 0).call(moved[main], 0, 0, 0, 0) == wanted, Format.toString("seed %", seed).toString())
        }
    }

    Swag.require(after + 10_000 < before)
}

#test
{
    // Only what the kept functions reach stays, with the functions that its values name.
    var module: IrModule
    module.data.resize(16 + 5 * 64)
    module.variables.add(IrVariable{0, 16, 16, true})
    for i in 5_u64
    {
        module.variables.add(IrVariable{16 + i * 64, 64, 8, true})
    }

    for i in 2
    {
        var leaf = IrWriter.start(ref module, i ? "used" : "unused", .I64)
        leaf.ret(leaf.integer(.I64, i))
    }

    // The value at 80 leads to the one at 208, which holds a function. Those at 16 and 144 lead to it too.
    module.relocations.add(IrRelocation{80, false, 208})
    module.relocations.add(IrRelocation{16, false, 208})
    module.relocations.add(IrRelocation{24, true, 0})
    module.relocations.add(IrRelocation{144, false, 16})
    module.relocations.add(IrRelocation{216, true, 1})
    module.data[216 + 8] = 7
    var b = IrWriter.start(ref module, "main", .I64)
    b.ret(b.op(.Load, .I64, b.op(.Load, .I64, b.op(.GlobalAddress, .I64, imm: 80)), imm: 16))
    let moved = removeUnusedFunctions(ref module, [2], dropsData: true)
    Swag.require(moved.toSlice() == [NoValue, 0, 1])
    Swag.require(module.relocations.count == 2)
    discard placeData(ref module)
    Swag.require(module.data.count == 128)
    Swag.require(runOnce(ref module, 1, []).value == 7)
}
