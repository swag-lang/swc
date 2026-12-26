#global internal
#global namespace X64

using Core

// Folding.
impl Body
{
    // Folds loads and constants into an operation on vector values.
    mtd simplifyPacked(inst: *Inst)
        where ends .addresses
    {
        let detail = cast(u32, inst.imm)
        let op     = vectorOpOf(detail)
        if op >= .Shl and op <= .ShrS
        {
            var count: u64
            if .constantOf(inst.b, ref count)
            {
                // The byte of the instruction acts as a larger number does from the width on.
                .release(inst.b)
                inst.b     = NoValue
                inst.imm   = (detail & 0xFFFF_00FF) | Swag.min(count, 0xFF) << 8
                inst.flags |= .ImmB
            }

            return
        }

        if op == .MulAdd
        {
            .foldFactor(inst, packedType(detail))
            return
        }

        if inst.c != NoValue or op == .SignMask or op == .Extract or isSha(op) or isExtended(op)
        {
            return
        }

        var bits: u64
        if op == .Splat and .constantOf(inst.a, ref bits) and not bits
        {
            .release(inst.a)
            deref inst = Inst{op: .Const, type: inst.type, dst: inst.dst}
            return
        }

        if op == .Constant
        {
            inst.c     = .foldAddress(inst.a, 0)
            inst.a     = NoValue
            inst.flags |= .MemA
            return
        }

        if inst.b == NoValue
        {
            .foldPacked(inst, true, packedFirst(detail))
            return
        }

        if op == .Insert and packedLane(detail) == .V128 and .simplifyHalf(inst)
        {
            return
        }

        if op == .Insert and
           packedLane(detail) == .F64 and
           selectorOf(detail) == 1 and
           not isWideVector(detail)
        {
            // The high lane is written: the low one needs no copy there. An integer is not in a register of vectors.
            let start = .onlyDef(inst.a)
            if start and
               start.op == .Packed and
               vectorOpOf(cast(u32, start.imm)) == .Splat and
               packedLane(cast(u32, start.imm)) == .F64 and
               start.a != NoValue and
               .onlyDef(start.a)
            {
                let source = start.a
                .values[source].uses += 1
                .release(inst.a)
                inst.a = source
            }
        }

        if inst.a == inst.b or (op == .Insert and packedLane(detail) == .F64)
        {
            return
        }

        // Two operations read their first operand in memory.
        let isTurned = op == .ByteAlign or op == .PermuteWide
        .foldPacked(inst, isTurned, isTurned ? packedFirst(detail) : packedSecond(detail))
        if inst.c == NoValue and commutes(op, packedLane(detail))
        {
            swap(ref inst.a, ref inst.b)
            .foldPacked(inst, false, packedSecond(detail))
        }
    }

    // Writes half of a vector in a shorter way, and returns whether there is one.
    private mtd simplifyHalf(inst: *Inst)->bool
    {
        if not selectorOf(cast(u32, inst.imm))
        {
            // A move of 16 bytes clears the others.
            if not .isZeroVector(inst.a)
            {
                return false
            }

            .release(inst.a)
            inst.a = NoValue
            .foldPacked(inst, false, .V128)
            return true
        }

        // The lanes of a vector with zeros between them, in two halves, are one operation.
        let start = .onlyDef(inst.a)
        if not start or
           start.op != .Packed or
           not isHalf(start, 0) or
           start.a != NoValue or
           start.b == NoValue
        {
            return false
        }

        let low  = .onlyDef(start.b)
        let high = .onlyDef(inst.b)
        if not low or
           not high or
           not .isWidened(low, .UnpackLow) or
           not .isWidened(high, .UnpackHigh) or
           low.a != high.a or
           low.type != high.type or
           packedLane(cast(u32, low.imm)) != packedLane(cast(u32, high.imm)) or
           not .onlyDef(low.a)
        {
            return false
        }

        let source = low.a
        let detail = packedDetail(.UnpackLow, packedLane(cast(u32, low.imm)), true, WholeVector)
        .values[source].uses += 1
        .release(inst.a)
        .release(inst.b)
        inst.a   = source
        inst.b   = NoValue
        inst.imm = detail
        .foldPacked(inst, true, .V128)
        return true
    }

    // Tells whether `inst` puts zeros between the lanes of one half of a vector.
    private mtd isWidened(inst: *const Inst, op: IrVector)->bool
    {
        let detail = cast(u32, inst.imm)
        return inst.op == .Packed and
               vectorOpOf(detail) == op and
               not isWideVector(detail) and
               packedLane(detail) != .I64 and
               not isFloat(packedLane(detail)) and
               inst.a != NoValue and
               inst.b != NoValue and
               .isZeroVector(inst.b)
    }

    private mtd isZeroVector(value: u32)->bool
    {
        let def = value == NoValue ? null : .onlyDef(value)
        return def and def.op == .Const and not def.imm
    }

    private mtd foldPacked(inst: *Inst, isFirst: bool, type: IrType)
    {
        let address = .foldLoad(isFirst ? inst.a : inst.b, type)
        if address == NoValue
        {
            return
        }

        inst.c = address
        if isFirst
        {
            inst.a     = NoValue
            inst.flags |= .MemA
        }
        else
        {
            inst.b     = NoValue
            inst.flags |= .MemB
        }
    }
}

// The selector of the operation that puts zeros between the lanes of all the 16 bytes of a vector, in 32 bytes.
private const WholeVector = 1_u8

// Tells whether `inst` writes half `half` of a vector of 32 bytes.
private func isHalf(inst: *const Inst, half: u8)->bool
{
    let detail = cast(u32, inst.imm)
    return vectorOpOf(detail) == .Insert and packedLane(detail) == .V128 and selectorOf(detail) == half
}

private func isSha(op: IrVector)->bool => op >= .Sha1Schedule1 and op <= .Sha256Rounds or op == .Sha1NextE

// Tells whether the operands of `op` can be exchanged. Which NaN a float operation gives is not stated,
// but the least and the greatest one of two floats depend on the order.
private func commutes(op: IrVector, lane: IrType)->bool
{
    switch op
    {
    case .Add, .Mul, .And, .Or, .Xor, .Eq: return true
    case .MulWideU, .MulWideS, .MulHighU, .MulHighS, .MulHighRound: return true
    case .MulAddPairs, .SumAbsDiff, .AddSatU, .AddSatS, .AverageU, .MinU, .MaxU: return true
    case .MinS, .MaxS: return not isFloat(lane)
    default: return false
    }
}

impl Emitter
{
    // Moves a vector between registers, or from memory.
    mtd moveVector(type: IrType, dst: Reg, source: Operand)
        where ends .asm.fixups
    {
        if source.reg != dst
        {
            .asm.vex(type == .V256, .None, .Op0F, source.reg == NoReg ? 0x10 : 0x28, dst, NoReg, source)
        }
    }

    mtd storeVector(type: IrType, mem: Mem, src: Reg)
        where ends .asm.fixups
    {
        .asm.vex(type == .V256, .None, .Op0F, 0x11, src, NoReg, memOperand(mem))
    }

    // Returns the register that holds `value`: its own, or `scratch`.
    mtd vectorIn(value: u32, scratch: Reg)->Reg
        where ends .asm.fixups
        where ends .pool
        where ends .requests
    {
        let reg = .body.values[value].remat ? NoReg : .regOf(value)
        if reg != NoReg
        {
            return reg
        }

        .load(scratch, value)
        return scratch
    }

    // Writes an operation on vector values.
    mtd emitPackedValue(inst: *const Inst)
        where ends .asm.fixups
        where ends .pool
        where ends .requests
    {
        let detail  = cast(u32, inst.imm)
        let op      = vectorOpOf(detail)
        let lane    = packedLane(detail)
        let isWide  = isWideVector(detail)
        let form    = formOf(op, lane == .V128 ? .I64 : lane, selectorOf(detail))
        let trail   = trailOf(op, lane, selectorOf(detail))
        let scratch = .abi.floatScratch
        if isSha(op)
        {
            .emitShaValue(inst, form, trail.has, trail.byte)
            return
        }

        switch op
        {
        case .Extract:
            .emitExtractLane(inst, selectorOf(detail), lane)
            return

        case .Insert:
            .emitInsertLane(inst, selectorOf(detail), lane)
            return

        case .Constant:
            let target = .floatTarget(inst.dst)
            .moveVector(inst.type, target, memOperand(.addressOf(inst.c)))
            .storePlace(inst.dst, target)
            return

        case .Splat:
            .emitSplat(inst, form, lane)
            return

        case .SignMask:
            let target = .intTarget(inst.dst)
            let source = .vectorIn(inst.a, scratch)
            .asm.vex(isWide, form.prefix, form.map, form.opcode, target, NoReg, regOperand(source))
            .storePlace(inst.dst, target)
            return

        case .MulAdd:
            .emitVectorMulAdd(inst, form, isWide)
            return

        default:
            break
        }

        if isExtended(op)
        {
            .emitExtendedValue(inst, op, isWide, lane, selectorOf(detail))
            return
        }

        let target = .floatTarget(inst.dst)
        if op == .UnpackLow and selectorOf(detail) == WholeVector
        {
            // `vpmovzxbw`, `vpmovzxwd` and `vpmovzxdq`.
            const Opcodes: [3] u8 = [0x30, 0x33, 0x35]
            let source = inst.flags & .MemA ? memOperand(.addressOf(inst.c)) : .source(inst.a, NoReg)
            .asm.vex(true, .P66, .Op0F38, Opcodes[sizeLog2(lane)], target, NoReg, source)
        }
        else if op == .Select
        {
            let mask   = .vectorIn(inst.c, scratch)
            let first  = .vectorIn(inst.b, scratch + 1)
            let source = .source(inst.a, NoReg)
            .asm.vex(isWide, form.prefix, form.map, form.opcode, target, first, source, 1)
            .asm.byte((mask & 15) << 4)
        }
        else if op >= .Shl and op <= .ShrS
        {
            let first = .vectorIn(inst.a, scratch)
            if inst.flags & .ImmB
            {
                let extension: Reg = op == .Shl ? 6 : op == .ShrU ? 2 : 4
                .asm.vex(isWide, .P66, .Op0F, 0x70 + sizeLog2(lane), extension, target, regOperand(first))
                .asm.byte(selectorOf(detail))
            }
            else
            {
                .asm.vex(false, .P66, .Op0F, 0x6E, scratch + 1, NoReg, .source(inst.b, R11), w: true)
                .asm.vex(isWide, form.prefix, form.map, form.opcode, target, first, regOperand(scratch + 1))
            }
        }
        else
        {
            // The operand that the instruction can read in memory is the last one.
            let isTurned = op == .ByteAlign or op == .PermuteWide
            var first    = isUnary(op) ? NoValue : isTurned ? inst.b : inst.a
            var last     = isUnary(op) or isTurned ? inst.a : inst.b
            let isMemory = inst.flags & (.MemA | .MemB) != .Zero
            if first != NoValue and
               not isMemory and
               commutes(op, lane) and
               .regOf(first) == NoReg and
               .regOf(last) != NoReg
            {
                swap(ref first, ref last)
            }

            let left   = first == NoValue ? NoReg : .vectorIn(first, scratch)
            let source = isMemory ? memOperand(.addressOf(inst.c)) : .source(last, NoReg)
            .asm.vex(isWide, form.prefix, form.map, form.opcode, target, left, source, trail.has ? 1 : 0, form.w)
            if trail.has
            {
                .asm.byte(trail.byte)
            }
        }

        .storePlace(inst.dst, target)
    }

    // Tells whether an instruction can read `value` in its own register.
    private mtd isInRegister(value: u32)->bool => .regOf(value) != NoReg and not .body.values[value].remat

    // `dst = c * a + b`, in the form that writes the operand `dst` already holds.
    private mtd emitVectorMulAdd(inst: *const Inst, form: PackedForm, isWide: bool)
    {
        let scratch = .abi.floatScratch
        let target  = .floatTarget(inst.dst)
        let opcode  = form.opcode
        let inPlace = target != scratch and target == .regOf(inst.b) and not .body.values[inst.b].remat
        if inst.flags & .MemB
        {
            let factor = memOperand(.addressOf(inst.c))
            if inPlace
            {
                .asm.vex(isWide, form.prefix, form.map, opcode + 0x10, target, .vectorIn(inst.a, scratch), factor, w: form.w)
            }
            else
            {
                let sum = .vectorIn(inst.b, scratch + 1)
                .load(target, inst.a)
                .asm.vex(isWide, form.prefix, form.map, opcode - 0x10, target, sum, factor, w: form.w)
            }
        }
        else if inPlace
        {
            // One of the factors can stay in memory.
            let isTurned = .isInRegister(inst.a) and not .isInRegister(inst.c)
            let first    = .vectorIn(isTurned ? inst.a : inst.c, scratch)
            .asm.vex(isWide, form.prefix, form.map, opcode + 0x10, target, first, .source(isTurned ? inst.c : inst.a, NoReg), w: form.w)
        }
        else
        {
            let isFirst = target != scratch and target == .regOf(inst.a) and not .body.values[inst.a].remat

            // The other factor is copied, or loaded, over the target.
            let isTurned = not isFirst and
                           .isInRegister(inst.c) and
                           target != .regOf(inst.c) and
                           not .isInRegister(inst.a)
            let first = .vectorIn(isFirst or isTurned ? inst.c : inst.a, scratch + 1)
            if not isFirst
            {
                .load(target, isTurned ? inst.a : inst.c)
            }

            .asm.vex(isWide, form.prefix, form.map, opcode, target, first, .source(inst.b, NoReg), w: form.w)
        }

        .storePlace(inst.dst, target)
    }

    // Writes a scalar, from a register or from memory, in every lane.
    private mtd emitSplat(inst: *const Inst, form: PackedForm, lane: IrType)
    {
        let scratch = .abi.floatScratch
        let isWide  = isWideVector(cast(u32, inst.imm))
        let target  = .floatTarget(inst.dst)
        var source  = inst.flags & .MemA ? memOperand(.addressOf(inst.c)) : .source(inst.a, R11)
        if source.reg != NoReg and not isXmm(source.reg)
        {
            .asm.vex(false, .P66, .Op0F, 0x6E, scratch, NoReg, source, w: lane == .I64)
            source = regOperand(scratch)
        }

        // Moves made for integers would make floats wait.
        if lane == .F64 and not isWide
        {
            .asm.vex(false, .PF2, .Op0F, 0x12, target, NoReg, source)
        }
        else if isFloat(lane)
        {
            .asm.vex(isWide, .P66, .Op0F38, lane == .F64 ? 0x19 : 0x18, target, NoReg, source)
        }
        else
        {
            .asm.vex(isWide, form.prefix, form.map, form.opcode, target, NoReg, source)
        }

        .storePlace(inst.dst, target)
    }

    // Returns a register whose low half holds the wanted half of `value`.
    private mtd halfIn(value: u32, isHigh: bool, scratch: Reg)->Reg
    {
        let source = .vectorIn(value, scratch)
        if not isHigh
        {
            return source
        }

        .asm.vex(true, .P66, .Op0F3A, 0x39, source, NoReg, regOperand(scratch))
        .asm.byte(1)
        return scratch
    }

    private mtd emitExtractLane(inst: *const Inst, selector: u8, lane: IrType)
    {
        let scratch = .abi.floatScratch
        if lane == .V128
        {
            let target = .floatTarget(inst.dst)
            let half   = .halfIn(inst.a, selector != 0, scratch)
            .moveVector(.V128, target, regOperand(half))
            .storePlace(inst.dst, target)
            return
        }

        let count  = 16_u8 >> sizeLog2(lane)
        let source = .halfIn(inst.a, selector >= count, scratch)
        let index  = selector % count
        if isFloat(lane)
        {
            let target = .floatTarget(inst.dst)
            if index
            {
                .asm.vex(false, lane == .F64 ? .P66 : .None, .Op0F, 0xC6, target, source, regOperand(source), 1)
                .asm.byte(lane == .F64 ? 1 : index)
            }
            else
            {
                .moveVector(.V128, target, regOperand(source))
            }

            .storePlace(inst.dst, target)
            return
        }

        let target = .intTarget(inst.dst)
        if not index and (lane == .I32 or lane == .I64)
        {
            .asm.vex(false, .P66, .Op0F, 0x7E, source, NoReg, regOperand(target), w: lane == .I64)
        }
        else if lane == .I16
        {
            .asm.vex(false, .P66, .Op0F, 0xC5, target, NoReg, regOperand(source))
            .asm.byte(index)
        }
        else
        {
            .asm.vex(false, .P66, .Op0F3A, lane == .I8 ? 0x14 : 0x16, source, NoReg, regOperand(target), w: lane == .I64)
            .asm.byte(index)
        }

        .storePlace(inst.dst, target)
    }

    private mtd emitInsertLane(inst: *const Inst, selector: u8, lane: IrType)
    {
        let scratch = .abi.floatScratch
        let isWide  = isWideVector(cast(u32, inst.imm))
        let target  = .floatTarget(inst.dst)
        if inst.a == NoValue
        {
            // The low half, with zeros after it.
            let half = inst.flags & .MemB ? memOperand(.addressOf(inst.c)) : .source(inst.b, NoReg)
            .asm.vex(false, .None, .Op0F, half.reg == NoReg ? 0x10 : 0x28, target, NoReg, half)
            .storePlace(inst.dst, target)
            return
        }

        let source = .vectorIn(inst.a, scratch)
        let count  = 16_u8 >> sizeLog2(lane)
        let index  = selector % count
        let value  = inst.flags & .MemB ? memOperand(.addressOf(inst.c)) : .source(inst.b, isInXmm(lane) ? NoReg : R11)
        if lane == .V128
        {
            .asm.vex(true, .P66, .Op0F3A, 0x38, target, source, value, 1)
            .asm.byte(selector)
            .storePlace(inst.dst, target)
            return
        }

        // An operation on 16 bytes clears the high half, so that it goes through another register.
        let isHigh = selector >= count
        var half   = source
        var into   = target
        if isWide
        {
            into = scratch + 1
            if isHigh
            {
                .asm.vex(true, .P66, .Op0F3A, 0x39, source, NoReg, regOperand(into))
                .asm.byte(1)
                half = into
            }
        }

        switch lane
        {
        case .I8:
            .asm.vex(false, .P66, .Op0F3A, 0x20, into, half, value, 1)
            .asm.byte(index)

        case .I16:
            .asm.vex(false, .P66, .Op0F, 0xC4, into, half, value, 1)
            .asm.byte(index)

        case .I32, .I64:
            .asm.vex(false, .P66, .Op0F3A, 0x22, into, half, value, 1, lane == .I64)
            .asm.byte(index)

        case .F32:
            .asm.vex(false, .P66, .Op0F3A, 0x21, into, half, value, 1)
            .asm.byte(index << 4)

        default:
            if value.reg == NoReg
            {
                .asm.vex(false, .None, .Op0F, index ? 0x16 : 0x12, into, half, value)
            }
            else if index
            {
                .asm.vex(false, .P66, .Op0F, 0x14, into, half, value)
            }
            else
            {
                .asm.vex(false, .PF2, .Op0F, 0x10, into, half, value)
            }
        }

        if into != target
        {
            .asm.vex(true, .P66, .Op0F3A, 0x38, target, source, regOperand(into))
            .asm.byte(isHigh ? 1 : 0)
        }

        .storePlace(inst.dst, target)
    }

    // Writes an instruction for the SHA digests, which writes its first operand. The rounds read their
    // words in xmm0, which the allocator keeps free after them.
    private mtd emitShaValue(inst: *const Inst, form: PackedForm, hasTrail: bool, trail: u8)
    {
        let scratch  = .abi.floatScratch
        let isRounds = vectorOpOf(cast(u32, inst.imm)) == .Sha256Rounds
        .load(scratch, isRounds ? inst.c : inst.a)
        .load(scratch + 1, isRounds ? inst.a : inst.b)
        if isRounds
        {
            .load(Xmm0, inst.b)
        }

        // The prefix extends both registers.
        if scratch & 8
        {
            .asm.byte(0x45)
        }

        .asm.byte(0x0F)
        .asm.byte(form.map == .Op0F3A ? 0x3A : 0x38)
        .asm.byte(form.opcode)
        .asm.byte(0xC0 | (scratch & 7) << 3 | (scratch + 1) & 7)
        if hasTrail
        {
            .asm.byte(trail)
        }

        .storePlace(inst.dst, scratch)
    }
}
