#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Builds random well-formed programs that always end, from one seed.
//
// They have the shapes a front end gives: variables written several times, temporaries written
// once, conditions, loops, calls and address computations.
struct IrFuzzer
{
    builder:   IrBuilder
    dice:      IrXorDice
    variables: Array!{IrValue}
    temps:     Array!{IrValue}
    floats:    [3] u32     // Slots of integers, of `F32` and of `F64`
    budget:    s32         // Statements left for the function
    depth:     u32
    size:      u32 = 60     // Upper bound of the statements of a function
}

const FuzzTypes: [6] IrType = [.I8, .I16, .I32, .I64, .F32, .F64]

private const FuzzConstants: [16] u64 = [
    0, 1, 2, 3, 7, 8, 10, 31, 100, 127, 255, 4096, 0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFF_FFFF_FFFF, 0x1234_5678_9ABC_DEF0]

private const SlotSize = 256_u32

impl IrFuzzer
{
    // Builds a program whose last function takes four `I64` and returns an `I64`.
    mtd build(seed: u64)
    {
        .dice.state = seed * #wrap 0x9E37_79B9_7F4A_7C15 + #wrap 0x1234_5678_9ABC_DEF1
        for _ in .dice.below(3)
        {
            var params: Array!{IrType}
            for _ in .dice.below(12)
            {
                params.add(FuzzTypes[.dice.below(6)])
            }

            .buildFunction(FuzzTypes[.dice.below(6)], params.toSlice())
        }

        .buildFunction(.I64, [IrType.I64, IrType.I64, IrType.I64, IrType.I64])
    }

    private mtd buildFunction(type: IrType, params: [..] const IrType)
    {
        let b = ref .builder
        discard b.begin("fuzz", type, params)
        .variables.clear()
        .temps.clear()
        .budget = cast(s32, .dice.below(.size))
        .depth  = 0
        for i in params.count
        {
            .variables.add(cast(u32, i))
        }

        for i in 3
        {
            .floats[i] = b.slot(SlotSize, 8_u32 << .dice.below(2))
            b.raw(.MemZero, .Void, NoValue, b.emit(.SlotAddress, .I64, .I64, .floats[i]), NoValue, SlotSize)
        }

        for kind in FuzzTypes
        {
            for _ in 1 + .dice.below(4)
            {
                let variable = b.value(kind)
                b.copy(variable, .constant(kind))
                .variables.add(variable)
            }
        }

        .statements()
        while .budget > 0
        {
            .statements()
        }

        b.ret(type, .result(type))
    }

    // Mixes every variable in one value.
    private mtd result(type: IrType)->IrValue
    {
        let b   = ref .builder
        var sum = b.constant(.I64, 0)
        for variable in .variables
        {
            var value = variable
            let kind  = b.current().values[variable]
            if IrType.isFloat(kind)
            {
                let scaled = b.binary(.MulF, kind, variable, .floatConstant(kind, 1000))
                value = b.emit(.FloatToIntS, .I64, .I64, scaled)
            }
            else if kind != .I64
            {
                value = b.emit(.dice.below(2) ? .ExtendS : .ExtendU, .I64, .I64, variable)
            }

            sum = b.binary(.Add, .I64, b.binary(.Mul, .I64, sum, b.constant(.I64, 31)), value)
        }

        return .convert(sum, type)
    }

    private mtd convert(value: IrValue, type: IrType)->IrValue
    {
        let b    = ref .builder
        let from = b.current().values[value]
        if from == type
        {
            return value
        }

        if IrType.isFloat(type)
        {
            let op: IrOp = IrType.isFloat(from) ? .FloatToFloat : .dice.below(2) ? .IntToFloatS : .IntToFloatU
            return b.emit(op, type, type, value)
        }

        if IrType.isFloat(from)
        {
            return b.emit(.dice.below(2) ? .FloatToIntS : .FloatToIntU, type, type, value)
        }

        if X64.sizeLog2(type) < X64.sizeLog2(from)
        {
            return b.emit(.Truncate, type, type, value)
        }

        return b.emit(.dice.below(2) ? .ExtendS : .ExtendU, type, type, value)
    }

    private mtd floatConstant(type: IrType, value: f64)->IrValue
    {
        return type == .F64 ? .builder.float64(value) : .builder.float32(cast(f32, value))
    }

    private mtd constant(type: IrType)->IrValue
    {
        if IrType.isFloat(type)
        {
            return .floatConstant(type, cast(f64, .dice.below(9)) * 0.75 - 2)
        }

        return .builder.constant(type, clip(type, FuzzConstants[.dice.below(16)]))
    }

    // Returns a value of type `type`, in one of the ways an operand can be given.
    private mtd pick(type: IrType)->IrValue
    {
        if not .dice.below(6)
        {
            return .constant(type)
        }

        for _ in 6
        {
            let pool  = .temps.count and .dice.below(2) ? .temps.toSlice() : .variables.toSlice()
            let value = pool[.dice.below(cast(u32, pool.count))]
            if .builder.current().values[value] == type
            {
                return value
            }
        }

        let pool = .variables.toSlice()
        return .convert(pool[.dice.below(cast(u32, pool.count))], type)
    }

    // Keeps `value`, or assigns it to a variable.
    private mtd keep(value: IrValue)
    {
        let type = .builder.current().values[value]
        if .dice.below(2)
        {
            for variable in .variables
            {
                if .builder.current().values[variable] == type and not .dice.below(3)
                {
                    .builder.copy(variable, value)
                    return
                }
            }
        }

        .temps.add(value)
    }

    private mtd condition()->IrValue
    {
        const IntOps:   [6] IrOp = [.Eq, .Ne, .LtS, .LeS, .LtU, .LeU]
        const FloatOps: [4] IrOp = [.EqF, .NeF, .LtF, .LeF]

        let b    = ref .builder
        let type = FuzzTypes[.dice.below(6)]
        let op   = IrType.isFloat(type) ? FloatOps[.dice.below(4)] : IntOps[.dice.below(6)]
        let left = .pick(type)
        let test = b.compare(op, type, left, .pick(type))
        return .dice.below(4) ? test : b.compare(.Eq, .I8, test, b.constant(.I8, 0))
    }

    // Returns an address inside the slot for `type`, at least 8 bytes before its end.
    private mtd address(type: IrType)->IrValue
    {
        let b     = ref .builder
        let slot  = .floats[type == .F32 ? 1 : type == .F64 ? 2 : 0]
        let align = IrType.isFloat(type) ? cast(u32, widthOf(type)) : 1
        let base  = b.emit(.SlotAddress, .I64, .I64, slot, imm: .dice.below(8) * align)
        if not .dice.below(3)
        {
            return base
        }

        let index  = b.binary(.And, .I64, .pick(.I64), b.constant(.I64, 15))
        let shift  = 3_u32 - .dice.below(IrType.isFloat(type) ? 1 : 4)
        let scaled = .dice.below(2) ? b.binary(.Mul, .I64, index, b.constant(.I64, 1_u64 << shift)) : b.binary(.Shl, .I64, index, b.constant(.I64, shift))
        let sum    = .dice.below(2) ? b.binary(.Add, .I64, base, scaled) : b.binary(.Add, .I64, scaled, base)
        return .dice.below(2) ? sum : b.binary(.Add, .I64, sum, b.constant(.I64, .dice.below(6) * 8))
    }

    private mtd statements()
    {
        let known = .temps.count
        for _ in 1 + .dice.below(12)
        {
            .statement()
        }

        .temps.resize(known)
    }

    private mtd statement()
    {
        const IntOps:    [6] IrOp = [.Add, .Sub, .Mul, .And, .Or, .Xor]
        const ShiftOps:  [3] IrOp = [.Shl, .ShrS, .ShrU]
        const DivideOps: [4] IrOp = [.DivS, .DivU, .RemS, .RemU]
        const UnaryOps:  [6] IrOp = [.NegF, .SqrtF, .FloorF, .CeilF, .TruncF, .RoundF]
        const FloatOps:  [4] IrOp = [.AddF, .SubF, .MulF, .DivF]

        let b     = ref .builder
        let type  = FuzzTypes[.dice.below(4)]
        let float = FuzzTypes[4 + .dice.below(2)]
        .budget -= 1
        switch .dice.below(24)
        {
        case 0 to 5:
            let left = .pick(type)
            let op   = type == .I64 and not .dice.below(8) ? IrOp.MulHigh : IntOps[.dice.below(6)]
            .keep(b.binary(op, type, left, .pick(type)))

        case 6:
            let limit = b.constant(type, widthOf(type) * 8 - 1)
            let count = .dice.below(2) ? b.constant(type, .dice.below(cast(u32, widthOf(type)) * 8)) : b.binary(.And, type, .pick(type), limit)
            .keep(b.binary(ShiftOps[.dice.below(3)], type, .pick(type), count))

        case 7:
            var divisor = .constant(type)
            if .dice.below(2) or not b.current().code.back().imm
            {
                divisor = b.binary(.Or, type, .pick(type), b.constant(type, 1))
            }

            .keep(b.binary(DivideOps[.dice.below(4)], type, .pick(type), divisor))

        case 8:
            const Bits: [4] IrOp = [.CountOnes, .LeadingZeros, .TrailingZeros, .SwapBytes]
            let isWord = type == .I32 or type == .I64
            .keep(b.unary(isWord and .dice.below(2) ? Bits[.dice.below(4)] : .dice.below(2) ? .Neg : .Not, type, .pick(type)))

        case 9, 10:
            let left = .pick(float)
            .keep(b.binary(FloatOps[.dice.below(4)], float, left, .pick(float)))

        case 22:
            let left  = .pick(float)
            let right = .pick(float)
            .keep(b.emit(.MulAddF, float, float, left, right, .pick(float)))

        case 11:
            .keep(b.unary(UnaryOps[.dice.below(6)], float, .pick(float)))

        case 12:
            let kind = FuzzTypes[.dice.below(6)]
            .keep(.convert(.pick(kind), FuzzTypes[.dice.below(6)]))

        case 13:
            let kind = FuzzTypes[.dice.below(6)]
            let test = .condition()
            let yes  = .pick(kind)
            .keep(b.emit(.Select, kind, kind, yes, .pick(kind), test))

        case 14:
            .keep(.condition())

        case 15, 16:
            let kind = FuzzTypes[.dice.below(6)]
            .keep(b.load(kind, .address(kind), .dice.below(4) * 8))

        case 17, 18:
            let kind    = FuzzTypes[.dice.below(6)]
            let address = .address(kind)
            b.store(kind, address, .pick(kind), .dice.below(4) * 8)
            if .dice.below(2)
            {
                .keep(b.load(kind, address))
            }

        case 19:
            .copyMemory()

        case 20:
            .call()

        case 23:
            .atomic(type)

        default:
            .control()
        }
    }

    // Changes an integer in memory at once. Half of the results are not used.
    private mtd atomic(type: IrType)
    {
        const Ops: [6] IrOp = [.AtomicAdd, .AtomicAnd, .AtomicOr, .AtomicXor, .AtomicExchange, .AtomicCompare]

        let b     = ref .builder
        let place = .address(type)
        if not .dice.below(6)
        {
            b.raw(.AtomicStore, type, NoValue, place, .pick(type), 0)
            b.raw(.Prefetch, .Void, NoValue, .pick(.I64), NoValue, 0)
            .keep(b.emit(.AtomicLoad, type, type, place))
            return
        }

        let op     = Ops[.dice.below(6)]
        let given  = .pick(type)
        let wanted = op != .AtomicCompare ? 0_u32 : .dice.below(2) ? b.load(type, place) : .pick(type)
        let result = b.emit(op, type, type, place, given, wanted)
        if .dice.below(2)
        {
            .keep(result)
        }
    }

    private mtd copyMemory()
    {
        let b    = ref .builder
        let into = .address(.I8)
        if .dice.below(2)
        {
            b.raw(.MemZero, .Void, NoValue, into, NoValue, .dice.below(60))
            return
        }

        // Go through another slot, so that the ranges never overlap.
        let size  = .dice.below(60)
        let other = b.emit(.SlotAddress, .I64, .I64, b.slot(SlotSize, 1), imm: .dice.below(8))
        b.raw(.MemZero, .Void, NoValue, other, NoValue, 200)
        b.raw(.MemCopy, .Void, NoValue, other, into, size)
        b.raw(.MemCopy, .Void, NoValue, .address(.I8), other, size)

        // The ranges are the same, unless the last copy changed what the first one read.
        .keep(b.emit(.MemEqual, .I8, .I8, into, other, .dice.below(2) ? b.constant(.I64, size) : b.binary(.And, .I64, .pick(.I64), b.constant(.I64, 31))))
        .keep(b.emit(.MemEqual, .I8, .I8, .address(.I8), into, b.constant(.I64, .dice.below(50))))
    }

    // Writes a loop of one block that goes through a slot. Its counter grows early, and a call can take it before or
    // after.
    private mtd turns()
    {
        let b     = ref .builder
        let count = b.value(.I64)
        let loop  = b.newBlock()
        let done  = b.newBlock()
        b.copy(count, b.constant(.I64, 0))
        b.jump(loop)
        b.enter(loop)
        let known = .temps.count
        let slot  = b.emit(.SlotAddress, .I64, .I64, .floats[0], imm: .dice.below(8))
        let place = b.binary(.Add, .I64, slot, b.binary(.Shl, .I64, count, b.constant(.I64, 3)))
        let grows = .dice.below(4)
        let calls = .dice.below(5)
        for i in 4_u32
        {
            if i == calls
            {
                .call(count)
            }

            if i == grows
            {
                b.copy(count, b.binary(.Add, .I64, count, b.constant(.I64, 1)))
            }

            if .dice.below(3) == 0
            {
                let held = .dice.below(3) ? place : b.binary(.Add, .I64, slot, b.binary(.Mul, .I64, count, b.constant(.I64, 8)))
                if .dice.below(2)
                {
                    b.store(.I64, held, .pick(.I64), .dice.below(3) * 8)
                }
                else
                {
                    .keep(b.load(.I64, held, .dice.below(3) * 8))
                }
            }
        }

        b.branch(b.compare(.LtU, .I64, count, b.constant(.I64, 1 + .dice.below(6))), loop, done)
        b.enter(done)
        .temps.resize(known)
    }

    // Calls a function that is already written. The integers of 64 bits that it takes are `value`, if there is one.
    private mtd call(value = NoValue)
    {
        let b     = ref .builder
        let count = cast(u32, b.module.functions.count - 1)
        if not count
        {
            return
        }

        let target = .dice.below(count)
        var args: Array!{IrValue}
        for i in b.module.functions[target].paramCount
        {
            let type = b.module.functions[target].values[i]
            args.add(value != NoValue and type == .I64 ? value : .pick(type))
        }

        .keep(b.call(.Call, b.module.functions[target].returnType, target, args.toSlice()))
    }

    private mtd control()
    {
        if .depth == 3
        {
            return
        }

        let b = ref .builder
        .depth += 1
        switch .dice.below(9)
        {
        case 8:
            .turns()

        case 0 to 3:
            let test = .condition()
            let yes  = b.newBlock()
            let no   = b.newBlock()
            let done = b.newBlock()
            b.branch(test, yes, .dice.below(2) ? no : done)
            b.enter(yes)
            .statements()
            b.jump(done)
            b.enter(no)
            .statements()
            b.jump(done)
            b.enter(done)

        case 4 to 6:
            let type: IrType = .dice.below(2) ? .I64 : .I32
            let counter      = b.value(type)
            b.copy(counter, b.constant(type, 0))
            let head = b.newBlock()
            let body = b.newBlock()
            let done = b.newBlock()
            b.jump(head)
            b.enter(head)
            b.branch(b.compare(.LtS, type, counter, b.constant(type, 1 + .dice.below(4))), body, done)
            b.enter(body)
            .statements()
            b.copy(counter, b.binary(.Add, type, counter, b.constant(type, 1)))
            b.jump(head)
            b.enter(done)

        default:

            // Rare enough for most programs to reach their end.
            let stop = b.newBlock()
            let next = b.newBlock()
            b.branch(b.compare(.Eq, .I32, .pick(.I32), b.constant(.I32, 100)), stop, next)
            b.enter(stop)
            b.trap(.Bounds)
            b.enter(next)
        }

        .depth -= 1
    }
}

const FuzzInputs: [5] u64 = [0, 1, 100, 0xFFFF_FFFF_FFFF_FFFB, 0x1234_5678_9ABC_DEF0]

// Runs the program of `seed` in every variant and returns whether each agrees with the interpreter.
func checkFuzz(seed: u64, size: u32 = 60)->bool
{
    var fuzzer = IrFuzzer{size: size}
    fuzzer.build(seed)
    return checkModule(ref fuzzer.builder.module)
}

// Does the same for the last function of a module, which takes four `I64` and returns one.
func checkModule(module: *const IrModule)->bool => checkModule(module, module)

// Runs the last function of `module` in every variant and returns whether each does what
// interpreting the last one of `reference` does.
func checkModule(module, reference: *const IrModule)->bool
{
    let main = cast(u32, module.functions.count - 1)
    var wanted: [FuzzInputs.count] u64
    var traps:  [FuzzInputs.count] u32
    for i in FuzzInputs.count
    {
        var interpreter = IrInterpreter{module: reference}
        wanted[i] = interpreter.run(cast(u32, reference.functions.count - 1), inputsOf(i))
        traps[i]  = interpreter.trap
        if traps[i] == GaveUp
        {
            return true
        }
    }

    for v in VariantCount
    {
        let variant = compileVariant(module, v)
        for i in FuzzInputs.count
        {
            let args   = inputsOf(i)
            let result = variant.call(main, args[0], args[1], args[2], args[3])
            let trap   = variant.program.trap()
            if (trap.reason != .None) != (traps[i] != NoValue) or result != wanted[i]
            {
                return false
            }
        }
    }

    return true
}

func inputsOf(index: u64)->[4] u64
{
    var result: [4] u64
    for i in 4_u32
    {
        result[i] = FuzzInputs[(index + i) % FuzzInputs.count]
    }

    return result
}

// Returns whether `module` does the same in the interpreter and as machine code, before and after the optimizer.
func keepsMeaning(module: IrModule)->bool
{
    if not verifyModule(ref module).isValid() or not checkModule(ref module)
    {
        return false
    }

    var optimized = module
    optimizeModule(ref optimized, .Full)
    return verifyModule(ref optimized).isValid() and checkModule(ref optimized, ref module)
}
