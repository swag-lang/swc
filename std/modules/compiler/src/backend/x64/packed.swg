#global #[Swag.StrictSafety]
#global internal
#global namespace X64

// Tells how to write an operation on vectors that is one instruction: `t = a op b`.
struct PackedForm
{
    opcode: u8     // Zero when the operation is not one instruction
    map:    VexMap    = .Op0F
    prefix: VexPrefix = .P66
    w:      bool
}

private func form(opcode: u8, map: VexMap = .Op0F, prefix: VexPrefix = .P66, w = false)->PackedForm
{
    return {opcode, map, prefix, w}
}

private const AddOpcodes:   [4] u8 = [0xFC, 0xFD, 0xFE, 0xD4]
private const SplatOpcodes: [4] u8 = [0x78, 0x79, 0x58, 0x59]

// Returns the form of an operation on lanes of type `type`.
func formOf(op: IrVector, type: IrType, selector: u8)->PackedForm
{
    let size    = sizeLog2(type)
    let isFloat = isFloat(type)
    let kind    = type == .F64 ? VexPrefix.P66 : .None
    switch op
    {
    case .Add:              return isFloat ? form(0x58, .Op0F, kind) : form(AddOpcodes[size])
    case .Sub:              return isFloat ? form(0x5C, .Op0F, kind) : form(0xF8 + size)
    case .Mul:              return isFloat ? form(0x59, .Op0F, kind) : size == 1 ? form(0xD5) : form(0x40, .Op0F38)
    case .Div:              return form(0x5E, .Op0F, kind)
    case .MulWideU:         return form(0xF4)
    case .MulWideS:         return form(0x28, .Op0F38)
    case .MulHighU:         return form(0xE4)
    case .MulHighS:         return form(0xE5)
    case .MulHighRound:     return form(0x0B, .Op0F38)
    case .MulAddPairs:      return form(0xF5)
    case .MulAddPairsSat:   return form(0x04, .Op0F38)
    case .SumAbsDiff:       return form(0xF6)
    case .AddSatU:          return form(size ? 0xDD : 0xDC)
    case .AddSatS:          return form(size ? 0xED : 0xEC)
    case .SubSatU:          return form(size ? 0xD9 : 0xD8)
    case .SubSatS:          return form(size ? 0xE9 : 0xE8)
    case .AverageU:         return form(size ? 0xE3 : 0xE0)
    case .MinU:             return size == 0 ? form(0xDA) : form(size == 1 ? 0x3A : 0x3B, .Op0F38)
    case .MaxU:             return size == 0 ? form(0xDE) : form(size == 1 ? 0x3E : 0x3F, .Op0F38)
    case .MinS:             return isFloat ? form(0x5D, .Op0F, kind) : size == 1 ? form(0xEA) : form(size == 0 ? 0x38 : 0x39, .Op0F38)
    case .MaxS:             return isFloat ? form(0x5F, .Op0F, kind) : size == 1 ? form(0xEE) : form(size == 0 ? 0x3C : 0x3D, .Op0F38)
    case .And:              return form(0xDB)
    case .Or:               return form(0xEB)
    case .Xor:              return form(0xEF)
    case .AndNot:           return form(0xDF)
    case .Eq:               return isFloat ? form(0xC2, .Op0F, kind) : size == 3 ? form(0x29, .Op0F38) : form(0x74 + size)
    case .Gt:               return isFloat ? form(0xC2, .Op0F, kind) : size == 3 ? form(0x37, .Op0F38) : form(0x64 + size)
    case .Ge, .Ne:          return form(0xC2, .Op0F, kind)
    case .Shl:              return form(0xF0 + size)
    case .ShrU:             return form(0xD0 + size)
    case .ShrS:             return form(0xE0 + size)
    case .PackU:            return size == 1 ? form(0x67) : form(0x2B, .Op0F38)
    case .PackS:            return form(size == 1 ? 0x63 : 0x6B)
    case .UnpackLow:        return form(size == 3 ? 0x6C : 0x60 + size)
    case .UnpackHigh:       return form(size == 3 ? 0x6D : 0x68 + size)
    case .Permute:          return form(0x00, .Op0F38)
    case .ByteAlign:        return form(0x0F, .Op0F3A)
    case .PermuteWide:      return form(0x36, .Op0F38)
    case .PermuteLanes:     return form(0x0C, .Op0F38)
    case .PickHalves:       return form(0x46, .Op0F3A)
    case .Blend:            return form(0x02, .Op0F3A)
    case .Splat:            return form(SplatOpcodes[size], .Op0F38)
    case .Sqrt:             return form(0x51, .Op0F, kind)
    case .Floor:            return form(type == .F64 ? 0x09 : 0x08, .Op0F3A)
    case .Ceil:             return form(type == .F64 ? 0x09 : 0x08, .Op0F3A)
    case .Trunc:            return form(type == .F64 ? 0x09 : 0x08, .Op0F3A)
    case .ShiftEachU:       return form(0x45, .Op0F38, .P66, type == .I64)
    case .ShiftEachLeft:    return form(0x47, .Op0F38, .P66, type == .I64)
    case .ApplySign:        return form(0x08 + size, .Op0F38)
    case .Abs:              return form(0x1C + size, .Op0F38)
    case .TruncToInt:       return form(0x5B, .Op0F, .PF3)
    case .IntToFloat:       return form(0x5B, .Op0F, .None)
    case .WidenS, .WidenU:
        // From half of the width: `vpmovsxbw` and `vpmovsxwd`. From a quarter: `vpmovsxbd`.
        let opcode = size == 1 ? 0x20_u8 : selector == 4 ? 0x21 : 0x23
        return form(op == .WidenS ? opcode : opcode + 0x10, .Op0F38)

    case .SignMask:         return size == 0 ? form(0xD7) : form(0x50, .Op0F, size == 3 ? .P66 : .None)
    case .Select:           return form(isFloat ? type == .F64 ? 0x4B : 0x4A : 0x4C, .Op0F3A)
    case .MulAdd:           return form(selector == NegatedProduct ? 0xAC : selector == NegatedAddend ? 0xAA : 0xA8, .Op0F38, .P66, type == .F64)
    case .MulCarryless:     return form(0x44, .Op0F3A)
    case .AesEncrypt:       return form(0xDC, .Op0F38)
    case .AesEncryptLast:   return form(0xDD, .Op0F38)
    case .AesDecrypt:       return form(0xDE, .Op0F38)
    case .AesDecryptLast:   return form(0xDF, .Op0F38)
    case .AesInverseMix:    return form(0xDB, .Op0F38)
    case .Sha1NextE:        return form(0xC8, .Op0F38)
    case .Sha1Schedule1:    return form(0xC9, .Op0F38)
    case .Sha1Schedule2:    return form(0xCA, .Op0F38)
    case .Sha256Rounds:     return form(0xCB, .Op0F38)
    case .Sha256Schedule1:  return form(0xCC, .Op0F38)
    case .Sha256Schedule2:  return form(0xCD, .Op0F38)
    case .Sha1Rounds:       return form(0xCC, .Op0F3A)
    case .CpuId, .ReadXcr0: return {}

    // Their instructions are written apart.
    case .Extract, .Insert, .Constant, .RotateRight, .MulAdd52Low, .MulAdd52High: return {}
    }
}

// Returns the byte that follows the instruction, and whether there is one.
func trailOf(op: IrVector, type: IrType, selector: u8)->struct { has: bool, byte: u8 }
{
    switch op
    {
    case .Eq:    return {has: isFloat(type), byte: 0x00}
    case .Gt:    return {has: isFloat(type), byte: 0x1E}
    case .Ge:    return {has: true, byte: 0x1D}
    case .Ne:    return {has: true, byte: 0x04}
    case .Floor: return {has: true, byte: 0x09}
    case .Ceil:  return {has: true, byte: 0x0A}
    case .Trunc: return {has: true, byte: 0x0B}
    case .ByteAlign, .MulCarryless, .Sha1Rounds: return {has: true, byte: selector}
    case .PickHalves, .Blend: return {has: true, byte: selector}
    default:     return {has: false, byte: 0}
    }
}

impl Emitter
{
    // Writes an operation on vectors in memory. Each address is only needed while its vector is read or
    // written, so that one register is enough for the three.
    mtd emitPacked(inst: *const Inst)
        where ends .asm.fixups
        where ends .pool
        where ends .requests
    {
        let detail  = cast(u32, inst.imm)
        let op      = vectorOpOf(detail)
        let isWide  = isWideVector(detail)
        let form    = formOf(op, inst.type, selectorOf(detail))
        let trail   = trailOf(op, inst.type, selectorOf(detail))
        let scratch = .abi.floatScratch
        if op == .CpuId or op == .ReadXcr0
        {
            .emitCpuState(inst, op)
            return
        }

        if isExtended(op)
        {
            .emitExtended(inst, op, isWide)
            return
        }

        if op >= .Sha1Schedule1 and op <= .Sha256Rounds
        {
            .emitSha(inst, form, trail.has, trail.byte)
            return
        }

        // The operand that the instruction reads in memory is the last one it loads.
        var first   = NoReg
        var last    = isUnary(op) ? inst.b : inst.c
        let trailed = trail.has or op == .Select ? 1_u8 : 0
        if op == .Select or op == .MulAdd
        {
            .loadPacked(isWide, scratch, inst.a)
            first = scratch + 1
            .loadPacked(isWide, first, op == .Select ? inst.c : inst.b)
            last = op == .Select ? inst.b : inst.c
        }
        else if op == .ByteAlign or op == .PermuteWide
        {
            // Their operands are in the other order.
            first = scratch
            .loadPacked(isWide, first, inst.c)
            last = inst.b
        }
        else if not isUnary(op)
        {
            first = scratch
            .loadPacked(isWide, first, inst.b)
        }

        var source = memOperand(Mem{base: .registerOf(last, R11)})
        if op == .SignMask
        {
            .loadPacked(isWide, scratch, last)
            source = regOperand(scratch)
        }

        let target = op == .SignMask ? R10 : scratch
        .asm.vex(isWide, form.prefix, form.map, form.opcode, target, first, source, trailed, form.w)
        if op == .Select
        {
            .asm.byte((scratch & 15) << 4)
        }
        else if trail.has
        {
            .asm.byte(trail.byte)
        }

        let place = Mem{base: .registerOf(inst.a, R11)}
        if op == .SignMask
        {
            .asm.store(2, place, R10)
        }
        else
        {
            .asm.vex(isWide, .None, .Op0F, 0x11, scratch, NoReg, memOperand(place))
        }

        if isWide
        {
            .asm.clearHighVectors()
        }
    }

    // Writes an operation that only AVX-512 has.
    private mtd emitExtended(inst: *const Inst, op: IrVector, isWide: bool)
    {
        let scratch = .abi.floatScratch
        .loadPacked(isWide, scratch, op == .RotateRight ? inst.b : inst.a)
        if op == .RotateRight
        {
            .rotateLanes(isWide, inst.type, scratch, scratch, selectorOf(cast(u32, inst.imm)))
        }
        else
        {
            .loadPacked(isWide, scratch + 1, inst.b)
            .addProducts(isWide, op, scratch, scratch + 1, memOperand(Mem{base: .registerOf(inst.c, R11)}))
        }

        .asm.vex(isWide, .None, .Op0F, 0x11, scratch, NoReg, memOperand(Mem{base: .registerOf(inst.a, R11)}))
        if isWide
        {
            .asm.clearHighVectors()
        }
    }

    // Reads the vector whose address is `value`.
    private mtd loadPacked(isWide: bool, dst: Reg, value: u32)
    {
        .asm.vex(isWide, .None, .Op0F, 0x10, dst, NoReg, memOperand(Mem{base: .registerOf(value, R11)}))
    }

    // Writes an instruction for the SHA digests. They have the older form, which writes its first operand.
    private mtd emitSha(inst: *const Inst, form: PackedForm, hasTrail: bool, trail: u8)
    {
        let scratch  = .abi.floatScratch
        let isRounds = vectorOpOf(cast(u32, inst.imm)) == .Sha256Rounds
        .loadPacked(false, scratch, isRounds ? inst.a : inst.b)
        .loadPacked(false, scratch + 1, isRounds ? inst.b : inst.c)
        if isRounds
        {
            // The words are always in xmm0, where a float can be.
            .asm.movFromFloat(true, regOperand(R10), Xmm0)
            .loadPacked(false, Xmm0, inst.c)
        }

        .writeSha(form, hasTrail, trail)

        if isRounds
        {
            .asm.movToFloat(true, Xmm0, regOperand(R10))
        }

        .asm.storeVector(Mem{base: .registerOf(inst.a, R11)}, scratch)
    }

    // Writes the instruction of `form` on the two scratch registers.
    private mtd writeSha(form: PackedForm, hasTrail: bool, trail: u8)
    {
        // The prefix extends both registers.
        let scratch = .abi.floatScratch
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
    }

    // Reads what the processor is. The registers it writes are kept in the free vector ones.
    private mtd emitCpuState(inst: *const Inst, op: IrVector)
    {
        let scratch = .abi.floatScratch
        .load(R11, inst.a)
        .asm.movToFloat(true, scratch, regOperand(Rax))
        .asm.movToFloat(true, scratch + 1, regOperand(Rcx))
        .asm.mov(true, R10, Rdx)
        if op == .ReadXcr0
        {
            .asm.movImm(Rcx, 0, false)
            .asm.byte(0x0F)
            .asm.byte(0x01)
            .asm.byte(0xD0)
            .asm.store(2, Mem{base: R11}, Rax)
        }
        else
        {
            // `rbx` has no free register left: it takes the high half of a vector.
            .asm.vex(false, .P66, .Op0F3A, 0x22, scratch, scratch, regOperand(Rbx), 1, true)
            .asm.byte(1)
            .asm.loadZero(2, Rax, Mem{base: R11})
            .asm.loadZero(2, Rcx, Mem{base: R11, disp: 4})
            .asm.byte(0x0F)
            .asm.byte(0xA2)
            .asm.store(2, Mem{base: R11}, Rax)
            .asm.store(2, Mem{base: R11, disp: 4}, Rbx)
            .asm.store(2, Mem{base: R11, disp: 8}, Rcx)
            .asm.store(2, Mem{base: R11, disp: 12}, Rdx)
            .asm.vex(false, .P66, .Op0F3A, 0x16, scratch, NoReg, regOperand(Rbx), 1, true)
            .asm.byte(1)
        }

        .asm.mov(true, Rdx, R10)
        .asm.movFromFloat(true, regOperand(Rcx), scratch + 1)
        .asm.movFromFloat(true, regOperand(Rax), scratch)
    }
}
