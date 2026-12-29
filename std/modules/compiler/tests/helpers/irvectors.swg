#global internal

using Core

// Writes random work on vectors in stack variables, as the language gives it: each operation reads and
// writes whole variables, whose lanes scalar code reads and writes too.
//
// The variables stay alive through branches, loops and calls, and there are more than registers. Some
// accesses are across two lanes, which keeps the variable in memory.
struct IrVectorWriter
{
    dice:     IrDice
    builder:  IrWriter
    hash:     u32
    slots:    Array!{u32}
    shared:   u32     // Variables from this one on have 32 bytes
    hasCalls: bool
    hasSplit: bool
}

private const DataSize = 256

// No float can come out of these as something that is not a number.
private const VectorOps: [43] IrVector = [
    .Add, .Sub, .Mul, .MulWideU, .MulWideS, .MulHighU, .MulHighS, .MulHighRound, .MulAddPairs, .MulAddPairsSat, .SumAbsDiff, .AddSatU,
    .AddSatS, .SubSatU, .SubSatS, .AverageU, .MinU, .MaxS, .And, .Or, .Xor, .AndNot, .Eq, .Gt, .PackU, .PackS, .UnpackLow, .UnpackHigh,
    .Permute, .ByteAlign, .PermuteWide, .Abs, .Select, .Splat,
    .PermuteLanes, .RotateRight, .MulAdd52Low, .MulAdd52High, .PickHalves, .Blend, .WidenS, .WidenU, .TruncToInt]

func buildVectorModule(seed: u64)->IrModule
{
    var module: IrModule
    module.data.resize(DataSize)
    var dice = IrDice{seed}
    for i in DataSize
    {
        module.data[i] = i < 128 ? cast(u8, dice.next() & 0xFF) : cast(u8, i / 8 % 2 * 7 + 1)
    }

    var writer = IrVectorWriter{dice: dice, builder: IrWriter{ref module, 0, 0}}
    writer.write("leaf", 0)
    writer.slots.clear()
    writer.hasCalls = true
    writer.hasSplit = writer.dice.chance(50)
    writer.write("main", 2)
    return module
}

// Tells whether what `seed` gives does the same in the interpreter, optimized or not, and as machine code.
func checkVectorValues(seed: u64)->bool
{
    var module = buildVectorModule(seed)
    let source = module
    optimizeModule(ref module, .Full)
    return checkVectors(ref source, ref module, 1, seed)
}

// Returns whether function `index` of `module` does what the one of `source` does, interpreted and as machine code.
func checkVectors(source, module: *const IrModule, index: u32, input: u64)->bool
{
    if not verifyModule(source).isValid() or not verifyModule(module).isValid()
    {
        return false
    }

    var first:  Interpreter
    var second: Interpreter
    if not first.load(source).isValid() or not second.load(module).isValid()
    {
        return false
    }

    let one = first.call(index, [input, 7, 0, 0])
    let two = second.call(index, [input, 7, 0, 0])
    if not one.isFinished() or not two.isFinished() or one.value != two.value
    {
        return false
    }

    for v in VariantCount
    {
        let compiled = compileVariant(module, v)
        let slow     = compileVariant(source, v)
        if compiled.call(index, input, 7, 0, 0) != one.value or slow.call(index, input, 7, 0, 0) != one.value
        {
            return false
        }
    }

    return true
}

impl IrVectorWriter
{
    mtd write(name: string, depth: u32)
    {
        .builder = IrWriter.start(.builder.module, name, .I64, [.I64, .I64, .I64, .I64])
        let b = ref .builder
        .hash = b.value(.I64)
        b.copy(.hash, 0)
        let count = 4 + .dice.below(20)
        .shared = .dice.below(count + 1)
        for i in count
        {
            let size = i < .shared ? 16_u32 : 32
            .slots.add(b.slot(size, 16))
            if .dice.chance(30)
            {
                b.emit({op: .MemCopy, dst: NoValue, a: .address(i), b: .constantAddress(.dice.below(12) * 16), imm: size})
            }
            else
            {
                for k in size / 8
                {
                    b.store(.I64, .address(i), b.op(.Mul, .I64, .dice.below(2), b.integer(.I64, cast(s64, .dice.next() & 0xFFFF_FFFF))), k * 8)
                }
            }
        }

        .writeBlock(depth)
        for i in cast(u32, .slots.count)
        {
            for k in .sizeOfSlot(i) / 8
            {
                .mix(b.op(.Load, .I64, .address(i), imm: k * 8))
            }
        }

        b.ret(.hash)
    }

    private mtd const sizeOfSlot(i: u32)->u32 => i < .shared ? 16_u32 : 32
    private mtd address(i: u32)->u32 => .builder.op(.SlotAddress, .I64, .slots[i])
    private mtd anySlot()->u32       => .dice.below(.slots.count)

    private mtd constantAddress(offset: u64)->u32
    {
        let result = .builder.value(.I64)
        .builder.emit({op: .GlobalAddress, type: .I64, dst: result, imm: offset, detail: .dice.below(2)})
        return result
    }

    private mtd mix(value: u32)
    {
        let b = ref .builder
        b.copy(.hash, b.op(.Add, .I64, b.op(.Mul, .I64, .hash, b.integer(.I64, 31)), value))
    }

    private mtd writeBlock(depth: u32)
    {
        let b = ref .builder
        for _ in 3 + .dice.below(12)
        {
            switch .dice.below(12)
            {
            case 0, 1:
                .writeLaneRead()

            case 2:
                .writeLaneWrite()

            case 3:
                let size = .dice.chance(70) ? 16_u32 : 32
                let from = .anySlot()
                let into = .anySlot()
                if from == into or size > .sizeOfSlot(from) or size > .sizeOfSlot(into)
                {
                    continue
                }

                // Any half of a vector can be read and written.
                var places = [.address(into), .address(from)]
                for ref place, i in places
                {
                    if .sizeOfSlot(i ? from : into) > size and .dice.chance(50)
                    {
                        deref place = b.op(.Add, .I64, deref place, b.integer(.I64, 16))
                    }
                }

                b.emit({op: .MemCopy, dst: NoValue, a: places[0], b: places[1], imm: size, detail: .dice.below(2)})

            case 4:
                if depth
                {
                    .writeBranch(depth - 1)
                }

            case 5:
                if depth
                {
                    .writeLoop(depth - 1)
                }

            case 6:
                if .hasCalls and .dice.chance(40)
                {
                    .mix(b.call(.Call, .I64, 0, [.hash, b.integer(.I64, 5), .hash, .hash]))
                }

            default:
                .writeOperation()
            }
        }
    }

    private mtd writeBranch(depth: u32)
    {
        let b    = ref .builder
        let yes  = b.addBlock()
        let no   = b.addBlock()
        let next = b.addBlock()
        b.branch(b.op(.LtU, .I64, b.op(.And, .I64, .hash, b.integer(.I64, 7)), b.integer(.I64, .dice.below(8))), yes, no)
        for block in [yes, no]
        {
            b.begin(block)
            .writeBlock(depth)
            b.jump(next)
        }

        b.begin(next)
    }

    private mtd writeLoop(depth: u32)
    {
        let b       = ref .builder
        let counter = b.value(.I64)
        let body    = b.addBlock()
        let next    = b.addBlock()
        b.copy(counter, b.integer(.I64, 0))
        b.jump(body)
        b.begin(body)
        .writeBlock(depth)
        b.copy(counter, b.op(.Add, .I64, counter, b.integer(.I64, 1)))
        b.branch(b.op(.LtU, .I64, counter, b.integer(.I64, 1 + .dice.below(4))), body, next)
        b.begin(next)
    }

    private mtd writeLaneRead()
    {
        let b      = ref .builder
        let slot   = .anySlot()
        let type   = .dice.pick([IrType.I8, .I16, .I32, .I64, .F32, .F64])
        var offset = cast(u64, .dice.below(.sizeOfSlot(slot) / sizeOf(type)) * sizeOf(type))
        if .hasSplit and .dice.chance(5) and sizeOf(type) == 8
        {
            offset = 4
        }

        let value = b.op(.Load, type, .address(slot), imm: offset)
        switch type
        {
        case .F32: .mix(b.op(.ExtendU, .I64, .bits(.I32, value)))
        case .F64: .mix(.bits(.I64, value))
        case .I64: .mix(value)
        default:   .mix(b.op(.dice.chance(50) ? .ExtendU : .ExtendS, .I64, value))
        }
    }

    private mtd bits(type: IrType, value: u32)->u32 => .builder.op(.BitCast, type, value)

    private mtd writeLaneWrite()
    {
        let b      = ref .builder
        let slot   = .anySlot()
        let type   = .dice.pick([IrType.I8, .I16, .I32, .I64, .F32, .F64])
        let offset = cast(u64, .dice.below(.sizeOfSlot(slot) / sizeOf(type)) * sizeOf(type))
        var value  = .hash
        switch type
        {
        case .F32: value = .bits(.F32, b.op(.Truncate, .I32, .hash))
        case .F64: value = .bits(.F64, .hash)
        case .I8, .I16, .I32: value = b.op(.Truncate, type, .hash)
        default:   break
        }

        if .dice.chance(30)
        {
            // The number comes from memory.
            value = b.op(.Load, type, .address(.anySlot()))
        }

        b.store(type, .address(slot), value, offset)
    }

    private mtd writeOperation()
    {
        let b     = ref .builder
        var op    = .dice.pick(VectorOps)
        var type  = .dice.pick([IrType.I8, .I16, .I32, .I64])
        let shift = .dice.chance(20)
        if shift
        {
            op = .dice.pick([IrVector.Shl, .ShrU, .ShrS])
        }
        else if .dice.chance(8)
        {
            op = .SignMask
        }

        while not acceptsLanes(op, type)
        {
            type = .dice.pick([IrType.I8, .I16, .I32, .I64])
        }

        let isRotation = op == .RotateRight
        if isRotation and not Swag.hasCpuFeature(.PackedRotate) or (op == .MulAdd52Low or op == .MulAdd52High) and not Swag.hasCpuFeature(.MultiplyAdd52)
        {
            return
        }

        let isWide = op == .PermuteWide or op == .PickHalves or .dice.chance(50)
        if isWide and .shared == .slots.count or (op == .SignMask and not .slots.count)
        {
            return
        }

        let first    = isWide ? .shared : 0
        let count    = cast(u32, .slots.count) - first
        var operand  = [.address(first + .dice.below(count)), .address(first + .dice.below(count)), .address(first + .dice.below(count))]
        let selector = op == .WidenS or op == .WidenU ? type == .I16 or .dice.chance(50) ? 2_u32 : 4 : op == .ByteAlign ? .dice.below(17) : isRotation ? .dice.below(sizeOf(type) * 8) : op == .PickHalves or op == .Blend ? .dice.below(256) & (op == .Blend ? (isWide ? 0xFF_u32 : 0xF) : 0x33) : 0
        if shift
        {
            // The number of bits is small, and often known.
            if .dice.chance(60)
            {
                operand[2] = .constantAddress(128 + .dice.below(8) * 8)
            }
            else
            {
                let count = b.op(.SlotAddress, .I64, b.slot(16, 16))
                b.emit({op: .MemZero, dst: NoValue, a: count, imm: 16})
                b.store(.I64, count, b.op(.And, .I64, .hash, b.integer(.I64, 63)))
                operand[2] = count
            }
        }
        else if .dice.chance(25)
        {
            operand[2] = .constantAddress(.dice.below(12) * 16)
        }

        b.emit({
            op: .Vector,
            type: type,
            dst: NoValue,
            a: operand[0],
            b: operand[1],
            imm: operand[2],
            detail: vectorDetail(op, isWide, cast(u8, selector))})
    }
}
