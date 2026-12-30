#global private

using Core

struct TestValue
{
    offset:     u64
    size:       u64
    align:      u32
    isConstant: bool
    isLinked:   bool     // Its first word is the address of another value
}

// Writes random values, some of them zero, some equal, and a program that reads all of them, writes the variables,
// and measures them.
func buildValues(seed: u64, values: *Array!{TestValue}, hasStray = false)->IrModule
{
    var dice = IrDice{seed}
    var module: IrModule
    for _ in 1 + dice.below(16)
    {
        let isLarge = dice.chance(40)
        let align   = isLarge ? 64_u32 : 8_u32 << dice.below(3)
        let size    = isLarge ? 64_u64 + dice.below(300) : 8_u64 + dice.below(60)
        let offset  = Memory.align(module.data.count, align)
        module.data.resize(offset + size + 1)
        module.variables.add(IrVariable{offset, size + 1, align, dice.chance(50)})
        values.add(TestValue{offset, size, align, module.variables[module.variables.count - 1].isConstant, false})
        if dice.chance(50)
        {
            // Few bytes and few choices, for some to be equal.
            module.data[offset + size - 1 - dice.below(2)] = cast(u8, 1 + dice.below(2))
        }
        else if dice.chance(30)
        {
            // It holds the address of another one, of its end, or its own.
            let target = dice.pick(values.toSlice())
            module.relocations.add(IrRelocation{offset, false, target.offset + dice.below(cast(u32, target.size + 1))})
            values[values.count - 1].isLinked = true
        }
    }

    var b   = IrWriter.start(ref module, "main", .I64, [.I64, .I64, .I64, .I64])
    var sum = b.integer(.I64, 0)

    #[Swag.Macro]
    func mix(b: *IrWriter, sum: *u32, value: u32)
    {
        deref sum = b.op(.Add, .I64, b.op(.Mul, .I64, deref sum, b.integer(.I64, 31)), value)
    }

    if hasStray
    {
        mix(ref b, ref sum, b.op(.And, .I64, b.op(.GlobalAddress, .I64, imm: module.data.count + 100), b.integer(.I64, 0)))
    }

    for _ in 2
    {
        for ref it in values
        {
            // A program relies on the alignment and on the distances inside of a value.
            let start = b.op(.GlobalAddress, .I64, imm: it.offset)
            mix(ref b, ref sum, b.op(.And, .I64, start, b.integer(.I64, it.align - 1)))
            mix(ref b, ref sum, b.op(.Sub, .I64, b.op(.GlobalAddress, .I64, imm: it.offset + it.size), start))
            for i in it.size
            {
                if i >= 8 or not it.isLinked
                {
                    let place = b.op(.GlobalAddress, .I64, imm: it.offset + i)
                    mix(ref b, ref sum, b.op(.ExtendU, .I64, b.op(.Load, .I8, place)))
                    if not it.isConstant and dice.chance(5)
                    {
                        b.store(.I8, place, b.op(.Truncate, .I8, sum))
                    }
                }
            }
        }

        // The addresses in the data are followed, and not shown.
        for ref it in module.relocations
        {
            let from = b.op(.Load, .I64, b.op(.GlobalAddress, .I64, imm: it.offset))
            for ref other in values where it.target >= other.offset and it.target <= other.offset + other.size
            {
                mix(ref b, ref sum, b.op(.Sub, .I64, from, b.op(.GlobalAddress, .I64, imm: other.offset)))
                if it.target < other.offset + other.size and (not other.isLinked or it.target >= other.offset + 8)
                {
                    mix(ref b, ref sum, b.op(.ExtendU, .I64, b.op(.Load, .I8, from)))
                }
            }
        }
    }

    b.ret(sum)
    return module
}

// Tells whether the program gives the same result, as machine code.
func isSame(left, right: *const IrModule)->bool => compileVariant(left, 0).call(0, 1, 2, 3, 4) == compileVariant(right, 0).call(0, 1, 2, 3, 4)

#test
{
    var moved, dropped: u64
    for seed in seedCount(150)
    {
        var values: Array!{TestValue}
        let source = buildValues(seed, ref values)
        Swag.require(verifyModule(ref source).isValid())
        var module       = source
        let constantSize = placeData(ref module)
        Swag.require(verifyModule(ref module).isValid() and
                     not (constantSize & 15) and
                     constantSize <= module.data.count)
        Swag.require(module.variables.isEmpty())
        Swag.require(isSame(ref module, ref source), Format.toString("%", seed).toString())

        // The program only writes after the constants, and what is all zeros comes last.
        for ref inst, i in module.functions[0].code where inst.op == .Store
        {
            var address = NoValue
            for at in i where module.functions[0].code[at].dst == inst.a
            {
                address = cast(u32, module.functions[0].code[at].imm)
            }

            Swag.require(address >= constantSize and address != NoValue)
        }

        var zeros = 0_u64
        while zeros < module.data.count and not module.data[module.data.count - 1 - zeros]
        {
            zeros += 1
        }

        for ref it in values where not it.isConstant and not it.isLinked
        {
            var isZero = true
            for byte in source.data.toSlice()[it.offset until it.offset + it.size]
            {
                isZero = isZero and not byte
            }

            moved += isZero ? it.size : 0
            Swag.require(not isZero or zeros >= it.size)
        }

        // The same, once the data moved as a whole.
        let place = addDataBefore(ref module, 1 + seed)
        Swag.require(place > seed and not (place & 63))
        Swag.require(isSame(ref module, ref source))

        // Only half of the program: the values that it does not reach leave.
        var part  = source
        var small = IrWriter.start(ref part, "small", .I64, [])
        let one   = ref values[seed % values.count]
        small.ret(small.op(.And, .I64, small.op(.GlobalAddress, .I64, imm: one.offset + one.size), small.integer(.I64, one.align - 1)))
        var rest = part
        discard removeUnusedFunctions(ref part, [1], dropsData: true)
        Swag.require(part.variables.count >= 1 and part.variables.count <= source.variables.count)
        dropped += source.variables.count - part.variables.count
        discard placeData(ref part)
        discard removeUnusedFunctions(ref rest, [1])
        Swag.require(rest.variables.count == source.variables.count and
                     verifyModule(ref part).isValid() and
                     isSame(ref part, ref rest))
    }

    Swag.require(moved != 0 and dropped != 0)
}

#test
{
    // A module without a list of its values, or with an address outside of them, stays as it is.
    var module: IrModule
    module.data.resize(1000)
    Swag.require(placeData(ref module) == 0 and module.data.count == 1000)
    for seed in 10_u64
    {
        var values: Array!{TestValue}
        let source = buildValues(seed, ref values, hasStray: true)
        var stray  = source
        discard removeUnusedFunctions(ref stray, [0], dropsData: true)
        Swag.require(placeData(ref stray) == 0)
        Swag.require(stray.data.toSlice() == source.data.toSlice() and stray.variables.count == source.variables.count)
    }
}

#test
{
    // Equal constants become one, unless a variable or an address makes a difference.
    var module: IrModule
    module.data.resize(16)
    module.variables.add(IrVariable{0, 16, 16, true})
    for i in 5_u64
    {
        module.data.resize(32 + i * 16)
        module.variables.add(IrVariable{16 + i * 16, 9, 8, i != 2})
        module.data[16 + i * 16] = i == 3 ? 6 : 5
    }

    module.relocations.add(IrRelocation{16 + 4 * 16, false, 16})
    var b = IrWriter.start(ref module, "f", .I64)
    for i in 5_u64
    {
        discard b.op(.GlobalAddress, .I64, imm: 16 + i * 16)
    }

    b.ret(b.integer(.I64, 0))
    let size = placeData(ref module)
    let code = module.functions[0].code.toSlice()
    Swag.require(code[0].imm == code[1].imm)
    Swag.require(code[2].imm >= size and code[3].imm != code[0].imm and code[4].imm != code[0].imm)
    Swag.require(module.data[code[2].imm] == 5 and
                 module.data[code[3].imm] == 6 and
                 module.relocations[0].target == code[0].imm)
}

// Returns the place that each value of 16 bytes has once the data is placed, for values that start with a number,
// and whose second word can hold an address: a place in the data, or a function from 1000 on.
func placesOf(module: *IrModule, numbers: [..] const u8, targets: [..] const u64, variable: u64)->Array!{u64}
{
    module.functions.clear()
    for i in 2
    {
        var leaf = IrWriter.start(module, "leaf", .I64)
        leaf.ret(leaf.integer(.I64, i))
    }

    var b = IrWriter.start(module, "main", .I64)
    for number, i in numbers
    {
        let offset = i * 32
        module.data.resize(offset + 32)
        module.data[offset] = number
        module.variables.add(IrVariable{offset, 17, 8, i != variable})
        discard b.op(.GlobalAddress, .I64, imm: offset)
        if targets[i] != Swag.U64.Max
        {
            let isFunction = targets[i] >= 1000
            module.relocations.add(IrRelocation{offset + 8, isFunction, isFunction ? targets[i] - 1000 : targets[i]})
        }
    }

    b.ret(b.integer(.I64, 0))
    discard placeData(module)
    Swag.require(verifyModule(module).isValid())
    var result: Array!{u64}
    for ref inst in module.functions[2].code where inst.op == .GlobalAddress
    {
        result.add(inst.imm)
    }

    return result
}

#test
{
    // Constants that lead to the same places are equal, even when these places only become the same.
    const None = Swag.U64.Max
    var module: IrModule
    let numbers = [5_u8, 5, 6, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 1]
    let targets = [None, None, None, 0, 32, 64, 4, 1000, 1000, 1001, 0, 3 * 32, 4 * 32, None]
    let places  = placesOf(ref module, numbers, targets, 10)
    Swag.require(places[0] == places[1] and places[0] != places[2])
    Swag.require(places[3] == places[4] and places[7] == places[8] and places[11] == places[12])
    for i in places.count
    {
        for j in i where places[i] == places[j]
        {
            Swag.require(i == 1 or i == 4 or i == 8 or i == 12, Format.toString("% %", i, j).toString())
        }
    }

    // One address stays for each constant that does, and the variable has its own.
    Swag.require(module.relocations.count == 7)
}

#test
{
    // A distance is a part of a constant, and two constants of the same bytes lead to different places.
    var module: IrModule
    module.data.resize(80)
    for i in 5_u64
    {
        module.variables.add(IrVariable{i * 16, 9, 8, true})
    }

    module.data[0]  = 1
    module.data[32] = 2
    var b   = IrWriter.start(ref module, "main", .I64)
    var sum = b.integer(.I64, 0)
    for i in 2_u64
    {
        module.data[16 + i * 32] = 12
        module.distances.add(16 + i * 32)
        let address  = b.op(.GlobalAddress, .I64, imm: 16 + i * 32)
        let distance = b.op(.ExtendS, .I64, b.op(.Load, .I32, address))
        sum = b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 10)), b.op(.Load, .I64, b.op(.Add, .I64, address, distance), imm: 4))
    }

    module.data[64] = 3
    b.ret(sum)
    Swag.require(runOnce(ref module, 0, []).value == 23)
    Swag.require(placeData(ref module) != 0)
    Swag.require(runOnce(ref module, 0, []).value == 23)
}

#test
{
    // A function that only unreached data refers to leaves, and one that reached data leads to stays.
    for isReached in [false, true]
    {
        var module: IrModule
        module.data.resize(64)
        module.variables.add(IrVariable{0, 9, 8, true})
        module.variables.add(IrVariable{16, 9, 8, true})
        module.variables.add(IrVariable{32, 9, 8, true})
        module.relocations.add(IrRelocation{0, false, 16})
        module.relocations.add(IrRelocation{16, true, 0})
        module.relocations.add(IrRelocation{32, true, 1})
        for value in [3_s64, 4]
        {
            var leaf = IrWriter.start(ref module, "leaf", .I64)
            leaf.ret(leaf.integer(.I64, value))
        }

        var b = IrWriter.start(ref module, "main", .I64)
        b.ret(b.op(.GlobalAddress, .I64, imm: isReached ? 0_u64 : 16))
        let moved = removeUnusedFunctions(ref module, [2], dropsData: true)
        Swag.require(moved.toSlice() == [0, NoValue, 1])
        Swag.require(module.relocations.count == (isReached ? 2 : 1) and module.variables.count == (isReached ? 2 : 1))
        Swag.require(not module.functions[0].isLocal)
    }
}

#test
{
    // The distances between two places are still right once what is between them has moved.
    for isBackward in [false, true]
    {
        var module: IrModule
        module.data.resize(1100)
        module.variables.add(IrVariable{0, 9, 8, false})
        module.variables.add(IrVariable{64, 901, 64, false})
        module.variables.add(IrVariable{1024, 17, 8, false})
        let from = isBackward ? 1028_u64 : 0_u64
        let goal = isBackward ? 4_u64 : 1030_u64
        module.data[goal] = 77
        let distance = cast(u32, (goal - #wrap (from + 4)) & 0xFFFF_FFFF)
        for i in 4_u32
        {
            module.data[from + i] = cast(u8, distance >> cast(u32, i * 8) & 0xFF)
        }

        module.distances.add(from)
        discard placeData(ref module)
        let place = module.distances[0]
        var bits  = 0_u32
        for i in 4_u32
        {
            bits |= cast(u32, module.data[place + i]) << cast(u32, i * 8)
        }

        let target = place + 4 + #wrap cast #wrap (u64, cast #bit (s32, bits))
        Swag.require(module.data[target] == 77)
        Swag.require(bits != distance)
    }
}

#test
{
    // Large arrays of zeros start where a vector fits, and two of them are never a multiple of a page apart.
    var module: IrModule
    module.data.resize(3 * 8193 + 40)
    module.variables.add(IrVariable{0, 9, 4, false})
    module.data[0] = 1
    for i in 3_u64
    {
        module.variables.add(IrVariable{16 + i * 8193, 8193, 4, false})
    }

    var b = IrWriter.start(ref module, "f", .I64)
    for i in 3_u64
    {
        discard b.op(.GlobalAddress, .I64, imm: 16 + i * 8193)
    }

    discard b.op(.GlobalAddress, .I64, imm: 0)
    b.ret(b.integer(.I64, 0))
    discard placeData(ref module)
    let code = module.functions[0].code.toSlice()
    for i in 3
    {
        Swag.require(code[i].imm % 32 == 0)
        for k in i
        {
            let apart = (code[i].imm - code[k].imm) % 4096
            Swag.require(apart >= 512 and apart <= 4096 - 512)
        }
    }
}

// Adds a constant that only holds addresses, and returns its place.
func addTable(module: *IrModule, targets: [..] const u64)->u64
{
    let offset = Memory.align(module.data.count, 8)
    let size   = targets.count * 8
    module.data.resize(offset + size + 1)
    module.variables.add(IrVariable{offset, size + 1, 8, true})
    for target, i in targets
    {
        module.relocations.add(IrRelocation{offset + i * 8, false, target})
    }

    return offset
}

// Equal constants have one place, however many addresses they hold, and a different one does not prevent it.
#test
{
    const Count = 100_u64
    var module: IrModule
    module.data.resize(65)
    module.variables.add(IrVariable{0, 65, 8, false})
    for i in 64_u64
    {
        module.data[i] = cast(u8, i + 1)
    }

    var targets: Array!{u64}
    for i in Count
    {
        targets.add(i * 8 % 64)
    }

    var places: Array!{u64}
    places.add(addTable(ref module, targets.toSlice()))
    places.add(addTable(ref module, targets.toSlice()))
    targets[Count - 1] = 1
    places.add(addTable(ref module, targets.toSlice()))
    for _ in 2
    {
        places.add(addTable(ref module, [8, 16, 24]))
        places.add(addTable(ref module, [16, 8, 24]))
        places.add(addTable(ref module, [24, 16, 8]))
    }

    var b   = IrWriter.start(ref module, "main", .I64, [.I64, .I64, .I64, .I64])
    var sum = b.integer(.I64, 0)
    for place, i in places
    {
        for k in i < 3 ? Count : 3
        {
            let address = b.op(.Load, .I64, b.op(.GlobalAddress, .I64, imm: place + k * 8))
            let value   = b.op(.ExtendU, .I64, b.op(.Load, .I8, address))
            sum = b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 31)), value)
        }
    }

    b.store(.I8, b.op(.GlobalAddress, .I64, imm: 0), b.op(.Truncate, .I8, sum))
    b.ret(sum)
    let source = module
    Swag.require(verifyModule(ref source).isValid())
    discard placeData(ref module)
    Swag.require(module.relocations.count == Count * 2 + 9)
    Swag.require(isSame(ref module, ref source))
}
