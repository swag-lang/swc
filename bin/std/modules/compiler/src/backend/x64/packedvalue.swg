#global internal
#global namespace X64

using Core

// What the selector of a [[IrVector.MulAdd]] of the body tells about its product and the operand `b`.
private const PackedSum        = 0_u8     // The product plus `b`
private const PackedDifference = 1_u8     // The product minus `b`
private const PackedNegated    = 2_u8     // `b` minus the product

// Folding.
impl Body
{
    // Folds loads and constants into an operation on vector values.
    mtd simplifyPacked(inst: *Inst)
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

    // Makes a sum of lanes compute one of its operands, a product, without rounding it.
    //
    // The result is `c * a + b`, which the selector turns into `c * a - b` or `b - c * a`. With flag `MemB`, `c` is
    // the address of the factor.
    mtd contractPacked(inst: *Inst)->bool
    {
        let detail = cast(u32, inst.imm)
        let op     = vectorOpOf(detail)
        let lane   = packedLane(detail)
        if op != .Add and op != .Sub or not canRoundLanes(detail, lane) or selectorOf(detail) == RoundedLanes or inst.a == inst.b
        {
            return false
        }

        let product = packedDetail(.Mul, lane, isWideVector(detail))
        for isFirst in [false, true]
        {
            let value = isFirst ? inst.a : inst.b
            let other = isFirst ? inst.b : inst.a
            let info  = ref .values[value]
            let def   = .onlyDef(value)
            if .values[other].defs > 1 or
               not def or
               def.op != .Packed or
               cast(u32, def.imm) != product or
               info.uses != 1 or
               info.lastDef <= .first or
               not .isStable(def.a, info.lastDef)
            {
                continue
            }

            let isMemory = def.flags & .MemB
            if isMemory ? .lastWrite > info.lastDef or not .isAddressStable(def.c, info.lastDef)
               : not .isStable(def.b, info.lastDef)
            {
                continue
            }

            let selector: u8 = op == .Add ? PackedSum : isFirst ? PackedDifference : PackedNegated
            inst.imm = packedDetail(.MulAdd, lane, isWideVector(detail), selector)
            inst.b   = other
            inst.a   = isMemory ? def.a : def.b
            inst.c   = isMemory ? def.c : def.a
            if isMemory
            {
                inst.flags |= .MemB
            }

            deref def = Inst{op: .Nop, dst: NoValue}
            info.defs = 0
            info.uses = 0
            return true
        }

        return false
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
    {
        if source.reg != dst
        {
            .asm.vex(type == .V256, .None, .Op0F, source.reg == NoReg ? 0x10 : 0x28, dst, NoReg, source)
        }
    }

    mtd storeVector(type: IrType, mem: Mem, src: Reg)
    {
        .asm.vex(type == .V256, .None, .Op0F, 0x11, src, NoReg, memOperand(mem))
    }

    // Returns the register that holds `value`: its own, or `scratch`.
    mtd vectorIn(value: u32, scratch: Reg)->Reg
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
    {
        let detail  = cast(u32, inst.imm)
        let op      = vectorOpOf(detail)
        let lane    = packedLane(detail)
        let isWide  = isWideVector(detail)
        let form    = formOf(op, lane == .V128 ? .I64 : lane)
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
        if op == .Select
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

    // `dst = c * a + b` or what the selector tells, in the form that writes the operand `dst` already holds.
    private mtd emitVectorMulAdd(inst: *const Inst, form: PackedForm, isWide: bool)
    {
        let scratch = .abi.floatScratch
        let target  = .floatTarget(inst.dst)
        let opcode  = form.opcode + 2 * selectorOf(cast(u32, inst.imm))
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
            let first = .vectorIn(inst.c, scratch)
            .asm.vex(isWide, form.prefix, form.map, opcode + 0x10, target, first, .source(inst.a, NoReg), w: form.w)
        }
        else
        {
            let isFirst = target != scratch and target == .regOf(inst.a) and not .body.values[inst.a].remat
            let first   = .vectorIn(isFirst ? inst.c : inst.a, scratch + 1)
            if not isFirst
            {
                .load(target, inst.c)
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

        .asm.vex(isWide, form.prefix, form.map, form.opcode, target, NoReg, source)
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
                .asm.vex(false, .P66, .Op0F, 0x70, target, NoReg, regOperand(source))
                .asm.byte(lane == .F64 ? 0xEE : index)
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
        let source  = .vectorIn(inst.a, scratch)
        let count   = 16_u8 >> sizeLog2(lane)
        let index   = selector % count
        let value   = inst.flags & .MemB ? memOperand(.addressOf(inst.c)) : .source(inst.b, isInXmm(lane) ? NoReg : R11)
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
