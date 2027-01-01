#global #[Swag.StrictSafety]
#global private
#global #[Swag.Safety(.Overflow, false)]     // The numbers wrap

using Core

// Every operation on vectors, against the interpreter.

const LaneTypes: [6] IrType = [.I8, .I16, .I32, .I64, .F32, .F64]

struct VectorCase
{
    op:     IrVector
    type:   IrType
    detail: u32
}

func hasInstruction(op: IrVector, isWide: bool)->bool
{
    if op == .PermuteWide or op == .PickHalves
    {
        return isWide
    }

    if op == .RotateRight
    {
        return Swag.hasCpuFeature(.PackedRotate)
    }

    if op == .MulAdd52Low or op == .MulAdd52High
    {
        return Swag.hasCpuFeature(.MultiplyAdd52)
    }

    if op >= .Sha1Schedule1 and op <= .Sha256Rounds
    {
        return not isWide and Swag.hasCpuFeature(.Sha)
    }

    if op >= .AesEncrypt and op <= .AesInverseMix
    {
        return isWide ? op != .AesInverseMix and Swag.hasCpuFeature(.WideAes) : Swag.hasCpuFeature(.Aes)
    }

    return op != .MulCarryless or not isWide or Swag.hasCpuFeature(.WideAes)
}

// Fills `cases` with every operation, on every type and with every size and selector that it has.
func listCases(cases: *Array!{VectorCase})
{
    for op in IrVector
    {
        if op >= .CpuId and op <= .Constant
        {
            continue
        }

        for type in LaneTypes
        {
            for isWide in [false, true]
            {
                if not acceptsLanes(op, type) or not hasInstruction(op, isWide)
                {
                    continue
                }

                let selectors = op == .ByteAlign ? 17_u8 : op == .Sha1Rounds ? 4 : op == .MulCarryless ? 18 : op == .RotateRight ? cast(u8, widthOf(type) * 8) : op == .PickHalves ? 52 : op == .Blend ? (isWide ? 255 : 16) : 1
                for selector in selectors
                {
                    if selector & (op == .MulCarryless ? 14 : op == .PickHalves ? 0xCC : 0) == 0
                    {
                        cases.add({op, type, vectorDetail(op, isWide, cast(u8, selector))})
                    }
                }
            }
        }
    }
}

// Fills memory with random numbers, or with ones at the ends of the ranges.
func fillLanes(memory: [..] u8, random: *IrDice, round: u64)
{
    const Bytes:  [6] u8  = [0, 1, 0x7F, 0x80, 0x81, 0xFF]
    const Floats: [8] f32 = [0.0, -0.0, 1.5, -2.5, 3000000000.0, -7.25, 0.1, 1e30]
    for i in memory.count / 4
    {
        var word = cast #wrap (u32, random.next())
        if round % 4 == 1
        {
            word = Bytes[word % 6] |
                   cast(u32, Bytes[(word >> 8) % 6]) << 8 |
                   cast(u32, Bytes[(word >> 16) % 6]) << 16 |
                   cast(u32, Bytes[(word >> 24) % 6]) << 24
        }
        else if round % 4 == 2
        {
            word = cast #bit (u32, Floats[word % 8])
        }
        else if round % 4 == 3
        {
            word = word % 3 ? word % 70 : 0
        }

        Math.writeLittleEndian(memory, i * 4, word)
    }
}

// Compares memory, where any number that is not one stands for the others.
func isSame(type: IrType, a, b: [..] const u8)->bool
{
    let size = widthOf(type)
    for i in a.count / size
    {
        var equal = true
        for j in size
        {
            if a[i * size + j] != b[i * size + j]
            {
                equal = false
                break
            }
        }

        if equal
        {
            continue
        }

        if type == .F32
        {
            let x = cast #bit (f32, Math.readLittleEndian!{u32}(a, i * size))
            let y = cast #bit (f32, Math.readLittleEndian!{u32}(b, i * size))
            if x == x or y == y
            {
                return false
            }
        }
        else if type == .F64
        {
            let x = cast #bit (f64, Math.readLittleEndian!{u64}(a, i * size))
            let y = cast #bit (f64, Math.readLittleEndian!{u64}(b, i * size))
            if x == x or y == y
            {
                return false
            }
        }
        else
        {
            return false
        }
    }

    return true
}

func checkCases(isOptimized: bool)
{
    // The target, then the operands: apart, and each one at the place of another.
    const Places: [4] [3] u64 = [[40, 80, 120], [40, 40, 80], [40, 80, 40], [80, 40, 40]]

    var cases: Array!{VectorCase}
    listCases(ref cases)
    Swag.require(cases.count > 300)

    // Each one on its own, and after it with operands in registers.
    var b: IrBuilder
    for ref entry in cases
    {
        discard b.begin("vector", .Void, [IrType.I64, IrType.I64, IrType.I64])
        b.current().emit(b.block, IrInst{.Vector, entry.type, NoValue, 0, 1, 0, imm: 2, detail: entry.detail})
        b.retVoid()
    }

    for ref entry in cases
    {
        discard b.begin("values", .Void, [IrType.I64, IrType.I64, IrType.I64])
        let size = isWideVector(entry.detail) ? 32_u64 : 16
        var places: [3] u32
        for ref place, i in places
        {
            deref place = b.emit(.SlotAddress, .I64, .I64, b.slot(32, 16))
            b.current().emit(b.block, IrInst{.MemCopy, .I64, NoValue, deref place, cast(u32, i), 0, imm: size})
        }

        // The result does not depend on what the operation leaves out, and no copy can be read in its place.
        let twice = vectorDetail(.Add, size == 32)
        b.current().emit(b.block, IrInst{.Vector, .I8, NoValue, places[1], places[1], 0, imm: places[0], detail: twice})
        b.current().emit(b.block, IrInst{.Vector, entry.type, NoValue, places[0], places[1], 0, imm: places[2], detail: entry.detail})
        b.current().emit(b.block, IrInst{.MemCopy, .I64, NoValue, 0, places[0], 0, imm: size})
        b.retVoid()
    }

    var interpreter: Interpreter
    Swag.require(interpreter.load(ref b.module).isValid())
    if isOptimized
    {
        optimizeModule(ref b.module, .Full)
    }

    for v in VariantCount
    {
        let compiled = compileVariant(ref b.module, v)
        var random   = IrDice{v + 1}
        for index in b.module.functions.count
        {
            let entry = cases[index % cases.count]
            for round in 16_u64
            {
                var start: [160] u8
                fillLanes(start, ref random, round)
                for places in Places
                {
                    var first  = start
                    var second = start
                    interpreter.forbidMemory()
                    interpreter.allowMemory(ref first[0], first.count)
                    let one = cast(u64, ref first[0])
                    let two = cast(u64, ref second[0])
                    Swag.require(interpreter.call(cast(u32, index), [one + places[0], one + places[1], one + places[2]]).isFinished())
                    discard compiled.call(cast(u32, index), two + places[0], two + places[1], two + places[2], 0)
                    Swag.require(isSame(entry.type, first, second), #typeof(IrVector).values[cast(u8, entry.op)].name)
                }
            }
        }
    }
}

#test { checkCases(false) }

// The operations work on values then.
#test { checkCases(true) }
