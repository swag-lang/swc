#global private

using Core

struct TestVariable
{
    offset:   u64
    size:     u64
    isListed: bool
}

// Writes random variables, some of them zero, and a program that reads and writes them, and measures
// them.
func buildVariables(seed: u64, variables: *Array!{TestVariable})->IrModule
{
    var dice = IrDice{seed}
    var module: IrModule
    module.data.resize(16)
    for 1 + dice.below(12)
    {
        let isLarge = dice.chance(60)
        let size    = isLarge ? 64_u64 + dice.below(300) : 8_u64 + dice.below(60)
        let offset  = isLarge ? Memory.align(module.data.count + 1, 64) : Memory.align(module.data.count, 8)
        module.data.resize(offset + size + (isLarge ? 1 : 0))
        variables.add(TestVariable{offset, size, isLarge})
        if isLarge
        {
            module.variables.add(IrVariable{offset, size + 1})
        }

        if dice.chance(50)
        {
            module.data[offset + dice.below(cast(u32, size))] = cast(u8, 1 + dice.below(255))
        }
        else if dice.chance(20)
        {
            // It holds the address of another one, or its own.
            let target = dice.pick(variables.toSlice())
            module.relocations.add(IrRelocation{offset, false, target.offset + dice.below(cast(u32, target.size - 7))})
        }
    }

    var b   = IrWriter.start(ref module, "main", .I64, [.I64, .I64, .I64, .I64])
    var sum = b.integer(.I64, 0)

    #[Swag.Macro]
    func mix(b: *IrWriter, sum: *u32, value: u32)
    {
        deref sum = b.op(.Add, .I64, b.op(.Mul, .I64, deref sum, b.integer(.I64, 31)), value)
    }

    for 2
    {
        for ref it in variables
        {
            // A program relies on the alignment and on the distances inside of a variable.
            let start = b.op(.GlobalAddress, .I64, imm: it.offset)
            mix(ref b, ref sum, b.op(.And, .I64, start, b.integer(.I64, it.isListed ? 63 : 7)))
            mix(ref b, ref sum, b.op(.Sub, .I64, b.op(.GlobalAddress, .I64, imm: it.offset + it.size), start))
            for i in it.size / 8
            {
                let word = b.op(.GlobalAddress, .I64, imm: it.offset + i * 8)
                if i != 0
                {
                    mix(ref b, ref sum, b.op(.Load, .I64, word))
                }

                if i != 0 and dice.chance(20)
                {
                    b.store(.I64, word, sum)
                }
            }
        }

        // Addresses in the data are followed, and not shown.
        for ref it in module.relocations
        {
            mix(ref b, ref sum, b.op(.Load, .I64, b.op(.Load, .I64, b.op(.GlobalAddress, .I64, imm: it.offset))))
        }
    }

    b.ret(sum)
    return module
}

// Runs a program twice from its first state, as machine code.
func runVariables(module: *const IrModule)->u64
{
    let variant = compileVariant(module, 0)
    return variant.call(0, 1, 2, 3, 4)
}

#test
{
    var moved: u64
    for seed in 0_u64 until 300
    {
        var variables: Array!{TestVariable}
        let source = buildVariables(seed, ref variables)
        var module = source
        moveZeros(ref module)
        Swag.require(verifyModule(ref module).isValid())
        var hasPointer: bool
        for ref it in source.relocations
        {
            // The first word of a variable with an address is an address, that depends on the run.
            for ref other in source.relocations where it.target < other.offset + 8 and it.target + 8 > other.offset
            {
                hasPointer = true
            }
        }

        if not hasPointer
        {
            Swag.require(runVariables(ref module) == runVariables(ref source))
        }

        var zeros = 0_u64
        while module.data.count > zeros and not module.data[module.data.count - 1 - zeros]
        {
            zeros += 1
        }

        for ref it in module.variables
        {
            Swag.require(not (it.offset & 63))
        }

        // Everything that is zero and listed is past the last byte that is not.
        for ref it in source.variables
        {
            var isZero = true
            for byte in source.data.toSlice()[it.offset until it.offset + it.size]
            {
                isZero = isZero and not byte
            }

            for ref other in source.relocations where other.offset == it.offset
            {
                isZero = false
            }

            moved += isZero ? it.size : 0
            zeros -= isZero ? it.size : 0
        }
    }

    Swag.require(moved != 0)
}

#test
{
    // A module without variables stays as it is.
    var module: IrModule
    module.data.resize(1000)
    moveZeros(ref module)
    Swag.require(module.data.count == 1000)
}

#test
{
    // The distances between two places are still right once what is between them has moved.
    for isBackward in [false, true]
    {
        var module: IrModule
        module.data.resize(1024)
        module.variables.add(IrVariable{128, 513})
        let from = isBackward ? 960_u64 : 32_u64
        let goal = isBackward ? 40_u64 : 1000_u64
        module.data[goal] = 77
        let distance = cast(u32, goal - #wrap (from + 4) & 0xFFFF_FFFF)
        for i in 4
        {
            module.data[from + i] = cast(u8, distance >> cast(u32, i * 8) & 0xFF)
        }

        module.distances.add(from)
        moveZeros(ref module)
        let place = module.distances[0]
        var bits  = 0_u32
        for i in 4
        {
            bits |= cast(u32, module.data[place + i]) << cast(u32, i * 8)
        }

        let target = place + 4 + #wrap cast #wrap (u64, cast #bit (s32, bits))
        Swag.require(module.data[target] == 77)
        Swag.require(bits != distance)
    }
}
