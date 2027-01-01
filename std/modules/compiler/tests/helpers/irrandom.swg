#global internal

using Core

// Draws the same numbers for the same seed.
struct IrDice
{
    state: u64
}

impl IrDice
{
    mtd next()->u64
    {
        .state += #wrap 0x9E37_79B9_7F4A_7C15
        var bits = .state
        bits = (bits ^ (bits >> 30)) * #wrap 0xBF58_476D_1CE4_E5B9
        bits = (bits ^ (bits >> 27)) * #wrap 0x94D0_49BB_1331_11EB
        return bits ^ (bits >> 31)
    }

    mtd below(limit: u64)->u32            => cast(u32, .next() % limit)
    mtd chance(percent: u32)->bool        => .below(100) < percent
    mtd pick!{T}(values: [..] const T)->T => values[.below(values.count)]
}

// Does the same with another generator, whose state is not zero.
struct IrXorDice
{
    state: u64
}

impl IrXorDice
{
    mtd below(count: u32)->u32
    {
        .state ^= .state << 13
        .state ^= .state >> 7
        .state ^= .state << 17
        return cast(u32, (.state >> 20) % count)
    }
}

// Holds an address and the constant to add to it.
struct IrPlace
{
    address: u32
    offset:  u64
}

// Writes random functions that always end.
//
// They are structured as the code of a front end is: variables written several times, temporaries
// that are only read where their definition dominates, loops counted by a variable of their own, and
// stack variables accessed by a constant offset or by address. A function only calls the next ones.
struct IrRandomizer
{
    dice:        IrDice
    module:      *IrModule
    builder:     IrWriter
    temporaries: Array!{u32}
    variables:   Array!{u32}
    slots:       Array!{u32}
    places:      Array!{IrPlace}     // Addresses used before, as visible as the temporaries
    loopExits:   Array!{u32}         // Block after each enclosing loop
    budget:      s32                 // Statements left to write in this function
    hasScopes:   bool                // Nested blocks can have stack variables of their own
    callCount:   u32
}

private const DataSize                 = 256
private const SlotSize                 = 32
private const FunctionCount            = 4
private const AllTypes:     [6] IrType = [.I8, .I16, .I32, .I64, .F32, .F64]
private const IntegerTypes: [4] IrType = [.I8, .I16, .I32, .I64]
private const FloatTypes:   [2] IrType = [.F32, .F64]

// Returns the module that `seed` gives. Function zero is the one to call, with two integers.
//
// With `hasScopes`, some stack variables are only used in a nested block.
func buildRandomModule(seed: u64, hasScopes = false)->IrModule
{
    var module: IrModule
    module.data.resize(DataSize)
    addHost(ref module, "observe", null, .I64, [.I64, .F64])

    var dice = IrDice{seed}
    for i in DataSize
    {
        module.data[i] = cast(u8, dice.next() & 0xFF)
    }

    // The functions are declared first, for the calls to refer to them.
    for i in FunctionCount
    {
        with var function: IrFunction
        {
            .name       = Format.toString("f%", i)
            .returnType = i == 0 ? IrType.I64 : dice.pick(AllTypes)
            .paramCount = i == 0 ? 2_u32 : dice.below(4)
            for _ in .paramCount
            {
                .values.add(i == 0 ? IrType.I64 : dice.pick(AllTypes))
            }
        }

        module.functions.add(#move function)
    }

    addPointerFunction(ref module)
    for i in FunctionCount
    {
        var randomizer = IrRandomizer{dice: {dice.next()}, module: ref module, builder: {ref module, cast(u32, i), 0}, hasScopes: hasScopes}
        randomizer.writeFunction()
    }

    return module
}

// Adds a function that reads and writes through a pointer, to make a stack variable escape.
private func addPointerFunction(module: *IrModule)
{
    var b   = IrWriter.start(module, "touch", .I64, [.I64, .I64])
    let old = b.op(.Load, .I64, 0, imm: 8)
    b.store(.I64, 0, b.op(.Xor, .I64, old, 1), 8)
    b.ret(old)
}

impl IrRandomizer
{
    mtd writeFunction()
    {
        .budget = cast(s32, 8 + .dice.below(50))
        let b = ref .builder
        b.begin(b.addBlock())

        for i in b.function().paramCount
        {
            .temporaries.add(cast(u32, i))
            if .dice.chance(30)
            {
                .variables.add(cast(u32, i))
            }
        }

        for _ in 1 + .dice.below(3)
        {
            let slot = b.slot(SlotSize, 16)
            .slots.add(slot)
            b.emit({op: .MemZero, dst: NoValue, a: b.op(.SlotAddress, .I64, slot), imm: SlotSize})
        }

        for type in AllTypes
        {
            for _ in 1 + .dice.below(2)
            {
                let variable = b.value(type)
                b.copy(variable, .constant(type))
                .variables.add(variable)
            }
        }

        .writeStatements(0)
        b.ret(.operand(b.function().returnType))
    }

    mtd typeOf(value: u32)->IrType => .builder.function().values[value]

    mtd constant(type: IrType)->u32
    {
        if type == .F32
        {
            return .builder.float32(cast(f32, cast(s32, .dice.below(64)) - 32) * 0.5)
        }

        if type == .F64
        {
            return .builder.float(cast(f64, cast(s32, .dice.below(64)) - 32) * 0.25)
        }

        const Special: [12] u64 = [0, 0, 1, 1, 2, 4, 8, 0xFF, 0x7F, 0x8000_0000, 0xFFFF_FFFF_FFFF_FFFF, 0x8000_0000_0000_0000]
        let bits = .dice.chance(70) ? .dice.pick(Special) : .dice.next() >> .dice.below(64)
        return .builder.op(.Const, type, imm: bits & maskOf(type))
    }

    // Returns a value of type `type` that is defined here.
    mtd operand(type: IrType)->u32
    {
        for _ in 6
        {
            let fromVariables = .temporaries.count == 0 or .dice.chance(40)
            let list          = fromVariables ? ref .variables : ref .temporaries
            let first         = list.count > 12 and .dice.chance(60) ? list.count - 12 : 0_u64
            let value         = list.toSlice()[first + .dice.below(list.count - first)]
            if .typeOf(value) == type
            {
                return value
            }
        }

        return .constant(type)
    }

    // Keeps a result as a temporary, or writes it in a variable of its type.
    mtd keep(value: u32)
    {
        if .dice.chance(35)
        {
            for _ in 8
            {
                let variable = .dice.pick(.variables.toSlice())
                if .typeOf(variable) == .typeOf(value)
                {
                    .builder.copy(variable, value)
                    break
                }
            }
        }

        .temporaries.add(value)
    }

    mtd writeStatements(depth: u32)
    {
        for _ in 1 + .dice.below(8)
        {
            .budget -= 1
            if .budget < 0
            {
                return
            }

            let choice = .dice.below(100)
            if choice < 42
            {
                .writeOperation()
            }
            else if choice < 62
            {
                .writeAccess()
            }
            else if choice < 70
            {
                .writeCall()
            }
            else if choice < 75
            {
                .writeVariable()
            }
            else if depth < 3
            {
                if choice < 90
                {
                    .writeCondition(depth)
                }
                else
                {
                    .writeLoop(depth)
                }
            }
        }
    }

    mtd writeVariable()
    {
        // Half of the time, the variable is read between the computation of its value and its update,
        // as `i++` does.
        let b        = ref .builder
        let variable = .dice.pick(.variables.toSlice())
        let type     = .typeOf(variable)
        let source   = .operand(type)
        if .dice.chance(50) and isInteger(type)
        {
            let next = b.op(.Add, type, source, .constant(type))
            .keep(b.op(.Xor, type, variable, .operand(type)))
            b.copy(variable, next)
            .temporaries.add(next)
            return
        }

        b.copy(variable, source)
    }

    mtd writeOperation()
    {
        const Integer:  [..] const IrOp = [.Add, .Add, .Sub, .Sub, .Mul, .And, .Or, .Xor]
        const Division: [..] const IrOp = [.DivS, .DivU, .RemS, .RemU]
        const Shift:    [..] const IrOp = [.Shl, .ShrS, .ShrU]
        const Unary:    [..] const IrOp = [.Neg, .Not]
        const Float:    [..] const IrOp = [.AddF, .SubF, .MulF, .DivF]
        let b    = ref .builder
        let type = .dice.pick(IntegerTypes)
        switch .dice.below(12)
        {
        case 0, 1, 2:
            .keep(b.op(.dice.pick(Integer), type, .operand(type), .operand(type)))

        case 3:

            // Most divisors are made valid, the others test that a trap stays where it is.
            var divisor = .operand(type)
            if .dice.chance(90)
            {
                divisor = .dice.chance(50) ? b.op(.And, type, divisor, b.integer(type, 0x7E)) : .constant(type)
                divisor = b.op(.Or, type, divisor, b.integer(type, 1))
            }

            .keep(b.op(.dice.pick(Division), type, .operand(type), divisor))

        case 4:
            let count = b.op(.And, type, .operand(type), b.integer(type, sizeOf(type) * 8 - 1))
            .keep(b.op(.dice.pick(Shift), type, .operand(type), count))

        case 5:
            if type >= .I32 and .dice.chance(50)
            {
                .keep(b.op(.dice.pick([IrOp.CountOnes, .LeadingZeros, .TrailingZeros, .SwapBytes]), type, .operand(type)))
            }
            else
            {
                .keep(b.op(.dice.pick(Unary), type, .operand(type)))
            }

        case 10, 11:

            // A chain of operations with constants, for the rules that combine them.
            var chain = .operand(type)
            for _ in 2 + .dice.below(3)
            {
                let kind = .dice.below(10)
                if kind < 5
                {
                    chain = b.op(.dice.pick(Integer), type, chain, .constant(type))
                }
                else if kind < 8
                {
                    chain = b.op(.dice.pick(Shift), type, chain, b.integer(type, .dice.below(sizeOf(type) * 8)))
                }
                else
                {
                    let divisor = b.integer(type, cast(s64, 1_u64 << .dice.below(6)))
                    chain = b.op(.dice.pick(Division), type, chain, divisor)
                }
            }

            .keep(chain)

        case 6:
            .keep(.condition())

        case 7:
            .keep(.conversion())

        case 8:
            let chosen = .dice.pick(AllTypes)
            .keep(b.op(.Select, chosen, .operand(chosen), .operand(chosen), .condition()))

        default:
            let float = .dice.pick(FloatTypes)
            if .dice.chance(20)
            {
                .keep(b.op(.MulAddF, float, .operand(float), .operand(float), .operand(float)))
            }
            else if .dice.chance(80)
            {
                .keep(b.op(.dice.pick(Float), float, .operand(float), .operand(float)))
            }
            else
            {
                .keep(b.op(.dice.pick([IrOp.NegF, .NegF, .SqrtF, .FloorF, .CeilF, .TruncF, .RoundF]), float, .operand(float)))
            }
        }
    }

    // Returns a new value that is 0 or 1.
    mtd condition()->u32
    {
        const Integer: [..] const IrOp = [.Eq, .Ne, .LtS, .LeS, .LtU, .LeU]
        const Float:   [..] const IrOp = [.EqF, .NeF, .LtF, .LeF]
        let b      = ref .builder
        let type   = .dice.pick(AllTypes)
        let op     = isFloat(type) ? .dice.pick(Float) : .dice.pick(Integer)
        let result = b.op(op, type, .operand(type), .operand(type))
        return .dice.chance(20) ? b.op(.dice.chance(50) ? .Eq : .Ne, .I8, result, b.integer(.I8, .dice.below(2))) : result
    }

    mtd conversion()->u32
    {
        let b      = ref .builder
        let target = .dice.pick(AllTypes)
        let from   = .dice.pick(AllTypes)
        let source = .operand(from)
        let signed = .dice.chance(50)
        if isInteger(target) and isInteger(from)
        {
            if sizeOf(target) == sizeOf(from)
            {
                return b.op(.BitCast, target, source)
            }

            return b.op(sizeOf(target) < sizeOf(from) ? .Truncate : signed ? .ExtendS : .ExtendU, target, source)
        }

        if isFloat(target) and isFloat(from)
        {
            return b.op(target == from ? .BitCast : .FloatToFloat, target, source)
        }

        if sizeOf(target) == sizeOf(from) and .dice.chance(50)
        {
            return b.op(.BitCast, target, source)
        }

        if isFloat(target)
        {
            return b.op(signed ? .IntToFloatS : .IntToFloatU, target, source)
        }

        return b.op(signed ? .FloatToIntS : .FloatToIntU, target, source)
    }

    // Returns the address of a place that holds a value of type `type`, and an offset to add.
    mtd place(type: IrType)->IrPlace
    {
        // Going back to the same places is what makes loads and stores interact.
        if .places.count != 0 and .dice.chance(55)
        {
            var known = .dice.pick(.places.toSlice())
            known.offset += .dice.below(8 / sizeOf(type)) * sizeOf(type)
            return known
        }

        if .dice.chance(50)
        {
            return .newPlace(type)
        }

        // Eight bytes that any type can access.
        .places.add(.newPlace(.I64))
        return .places.back()
    }

    mtd newPlace(type: IrType)->IrPlace
    {
        let b      = ref .builder
        let size   = sizeOf(type)
        let offset = .dice.below(SlotSize / size) * size
        if .dice.chance(65)
        {
            let slot  = .dice.pick(.slots.toSlice())
            let split = .dice.below(offset + 1)
            if .dice.chance(20)
            {
                return {b.op(.Add, .I64, b.op(.SlotAddress, .I64, slot, imm: split), b.integer(.I64, offset - split)), 0}
            }

            return {b.op(.SlotAddress, .I64, slot, imm: split), offset - split}
        }

        if .dice.chance(30)
        {
            return {b.op(.GlobalAddress, .I64), offset}
        }

        // An index computed by the program, in the data.
        let index = b.op(.And, .I64, .operand(.I64), b.integer(.I64, DataSize - SlotSize))
        return {b.op(.Add, .I64, b.op(.GlobalAddress, .I64), index), offset}
    }

    mtd writeAccess()
    {
        let b     = ref .builder
        let type  = .dice.pick(AllTypes)
        let place = .place(type)
        let kind  = .dice.below(100)
        if kind < 42
        {
            .keep(b.op(.Load, type, place.address, imm: place.offset))
        }
        else if kind < 80
        {
            b.store(type, place.address, .operand(type), place.offset)
        }
        else if kind < 86
        {
            // The address of an atomic operation has no offset of its own.
            let number  = isFloat(type) ? IrType.I32 : type
            let address = b.op(.Add, .I64, place.address, b.integer(.I64, place.offset))
            let given   = .operand(number)
            switch .dice.below(4)
            {
            case 0:  .keep(b.op(.AtomicAdd, number, address, given))
            case 1:  .keep(b.op(.AtomicCompare, number, address, given, .operand(number)))
            case 2:  .keep(b.op(.AtomicLoad, number, address))
            default: b.emit({op: .AtomicStore, type: number, dst: NoValue, a: address, b: given})
            }
        }
        else if kind < 90
        {
            let slot = b.op(.SlotAddress, .I64, .dice.pick(.slots.toSlice()), imm: .dice.below(3) * 4)
            b.emit({op: .MemZero, dst: NoValue, a: slot, imm: .dice.below(7) * 4})
        }
        else
        {
            let target = .dice.below(cast(u64, .slots.count))
            let first  = b.op(.SlotAddress, .I64, .slots[target])
            var second = b.op(.GlobalAddress, .I64, imm: .dice.below(8) * 16)
            if .slots.count > 1 and .dice.chance(60)
            {
                second = b.op(.SlotAddress, .I64, .slots[(target + 1) % .slots.count])
            }

            if .dice.chance(35)
            {
                .writeVector(first, second)
            }

            let swaps = .dice.chance(50)
            b.emit({op: .MemCopy, dst: NoValue, a: swaps ? second : first, b: swaps ? first : second, imm: .dice.below(9) * 4})
            if .dice.chance(60)
            {
                .keep(b.op(.MemEqual, .I8, first, second, b.integer(.I64, .dice.below(37))))
            }
        }
    }

    // Changes a stack variable with an operation on vectors, whose result has no float that is not a number.
    mtd writeVector(target, other: u32)
    {
        const Ops: [18] IrVector = [
            .Add, .Sub, .Mul, .MulWideS, .MulAddPairs, .And, .AndNot, .Xor, .Eq, .Gt, .MinU, .MaxS, .Shl, .ShrU, .PackS, .UnpackLow,
            .Permute, .Select]

        let b     = ref .builder
        let op    = .dice.pick(Ops)
        let third = b.op(.SlotAddress, .I64, .dice.pick(.slots.toSlice()))
        let type  = .dice.pick([IrType.I16, .I32])
        let first = .dice.chance(50) ? third : target
        b.emit({
            op: .Vector,
            type: type,
            dst: NoValue,
            a: target,
            b: first,
            imm: other,
            detail: vectorDetail(op, .dice.chance(50))})
        if .dice.chance(50)
        {
            .keep(b.op(.Load, .I64, target, imm: .dice.below(4) * 8))
        }
    }

    mtd writeCall()
    {
        let b    = ref .builder
        let kind = .dice.below(100)
        if kind < 35
        {
            .keep(b.call(.CallHost, .I64, 0, [.operand(.I64), .operand(.F64)]))
        }
        else if kind < 50
        {
            let slot = b.op(.SlotAddress, .I64, .dice.pick(.slots.toSlice()))
            .keep(b.op(.Load, .I64, slot, imm: 8))
            .keep(b.call(.Call, .I64, FunctionCount, [slot, .operand(.I64)]))
            .keep(b.op(.Load, .I64, slot, imm: 8))
        }
        else if b.index + 1 < FunctionCount and .callCount < 3
        {
            .callCount += 1
            let index = b.index + 1 + .dice.below(FunctionCount - 1 - b.index)
            let types = rangeOf(ref .module.functions[index].values, 0, .module.functions[index].paramCount)
            var arguments: Array!{u32}
            for type in types
            {
                arguments.add(.operand(type))
            }

            let result = .module.functions[index].returnType
            if .dice.chance(25)
            {
                .keep(b.call(.CallIndirect, result, b.op(.FuncAddress, .I64, index), arguments.toSlice()))
            }
            else
            {
                .keep(b.call(.Call, result, index, arguments.toSlice()))
            }
        }
    }

    // Writes the statements of a nested block, whose temporaries are not visible afterwards.
    mtd writeNested(depth: u32)
    {
        let count      = .temporaries.count
        let placeCount = .places.count
        let slotCount  = .slots.count
        if .hasScopes and .dice.chance(70)
        {
            let slot = .builder.slot(SlotSize, 16)
            .slots.add(slot)
            .builder.emit({op: .MemZero, dst: NoValue, a: .builder.op(.SlotAddress, .I64, slot), imm: SlotSize})
        }

        .writeStatements(depth + 1)
        .slots.resize(slotCount)
        .temporaries.resize(count)
        .places.resize(placeCount)
    }

    mtd writeCondition(depth: u32)
    {
        let b    = ref .builder
        let yes  = b.addBlock()
        let test = .condition()
        if .dice.chance(50)
        {
            // Without an `else`, possibly leaving the loop or the function.
            let after = b.addBlock()
            b.branch(test, .dice.chance(95) ? yes : after, after)
            b.begin(yes)
            .writeNested(depth)
            if .loopExits.count != 0 and .dice.chance(25)
            {
                b.jump(.loopExits.back())
            }
            else if .dice.chance(8)
            {
                b.ret(.operand(b.function().returnType))
            }
            else
            {
                b.jump(after)
            }

            b.begin(after)
            return
        }

        let no    = b.addBlock()
        let after = b.addBlock()
        b.branch(test, yes, no)
        b.begin(yes)
        .writeNested(depth)
        b.jump(after)
        b.begin(no)
        .writeNested(depth)
        b.jump(after)
        b.begin(after)
    }

    mtd writeLoop(depth: u32)
    {
        let b       = ref .builder
        let type    = .dice.pick(IntegerTypes)
        let counter = b.value(type)
        let limit   = b.integer(type, 1 + .dice.below(5))
        b.copy(counter, b.integer(type, 0))

        // The counter can be read by the body, but not written.
        let count = .temporaries.count
        let head  = b.addBlock()
        let body  = b.addBlock()
        let after = b.addBlock()
        b.jump(head)
        b.begin(head)
        b.branch(b.op(.LtU, type, counter, limit), body, after)
        b.begin(body)
        .temporaries.add(counter)
        .loopExits.add(after)
        .writeNested(depth)
        .loopExits.removeBack()
        b.copy(counter, b.op(.Add, type, counter, b.integer(type, 1)))
        b.jump(head)
        b.begin(after)
        .temporaries.resize(count)
    }
}

// Holds everything a program does that its host can see.
struct IrObservation
{
    result: InterpreterResult
    data:   Array!{u8}
    calls:  u64     // Hash of the calls to the host
}

// Runs function zero of a random module.
func observe(module: *const IrModule, a, b: u64)->IrObservation
{
    var observation: IrObservation
    var interpreter: Interpreter
    requireLoaded(ref interpreter, module)
    interpreter.setBudget(2_000_000)

    let calls = ref observation.calls
    interpreter.bindHost(0, func|calls|(call)
    {
        for value in call.arguments
        {
            deref calls = (deref calls ^ value) * #wrap 0x9E37_79B9_7F4A_7C15 + #wrap 1
        }

        call.result = deref calls >> 7
    })

    observation.result = interpreter.call(0, [a, b])
    observation.data.add(Swag.makeSlice(cast([*] const u8, interpreter.dataAddress()), module.data.count))
    return observation
}

// Tells whether two programs did the same thing.
func areSame(first, second: *const IrObservation)->bool
{
    return first.result.status == second.result.status and
           first.result.value == second.result.value and
           (first.result.status != .Trapped or first.result.trap == second.result.trap) and
           first.calls == second.calls and
           first.data == second.data
}

// Checks that optimizing the module of `seed` changes nothing it does. Returns false when it does.
//
// `sharesSlots` also gives the same place to the stack variables that can share it.
func checkRandomModule(seed: u64, level: OptimizationLevel, sharesSlots = false)->bool
{
    var module = buildRandomModule(seed, sharesSlots)
    var check  = verifyModule(ref module)
    if not check.isValid()
    {
        Console.println(Format.toString("seed %: generated %", seed, check.message))
        return false
    }

    let a        = seed * #wrap 0x9E37_79B9
    let b        = seed & 3
    var expected = observe(ref module, a, b)
    if expected.result.status == .OutOfBudget
    {
        return true
    }

    optimizeModule(ref module, level)
    if sharesSlots
    {
        carryCopies(ref module, 1)
        shareSlots(ref module, 1)
    }

    check = verifyModule(ref module)
    if not check.isValid()
    {
        Console.println(Format.toString("seed %: optimized %", seed, check.message))
        return false
    }

    var found = observe(ref module, a, b)
    return areSame(ref expected, ref found)
}
