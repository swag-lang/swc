#global #[Swag.StrictSafety]
#global internal
#global namespace X64

// The instructions of AVX-512 on the registers of 16 and 32 bytes. Only what a program asks for after it
// tested the processor uses them.
impl Assembler
{
    // Writes `dst = src1 op src2`, where every register is one of the first sixteen.
    //
    // A displacement of one byte would count in vectors: the ones here always take four.
    mtd evex(wide: bool, prefix: VexPrefix, map: VexMap, opcode: u8, dst, src1: Reg, src2: Operand, trail: u8 = 0, w = false)
        where ends .fixups
    {
        // The prefix holds every register bit inverted, and the ones of the last sixteen registers are set.
        let high  = ((dst & 8) >> 1) | (src2.reg != NoReg ? (src2.reg & 8) >> 3 : highBits(src2.mem))
        let first = src1 == NoReg ? 15_u8 : ~src1 & 15
        .byte(0x62)
        .byte((~high & 7) << 5 | 0x10 | cast(u8, map))
        .byte((w ? 0x80_u8 : 0) | (first << 3) | 4 | cast(u8, prefix))
        .byte((wide ? 0x20_u8 : 0) | 8)
        .byte(opcode)
        if src2.reg != NoReg
        {
            .byte(0xC0 | ((dst & 7) << 3) | (src2.reg & 7))
        }
        else
        {
            .memory(dst, src2.mem, trail, true)
        }
    }
}

// Tells whether `op` has an instruction of AVX-512 only.
func isExtended(op: IrVector)->bool => op == .RotateRight or op == .MulAdd52Low or op == .MulAdd52High

impl Emitter
{
    // `dst = a rotated right by count`, on the lanes of registers.
    mtd rotateLanes(isWide: bool, lane: IrType, dst, a: Reg, count: u8)
        where ends .asm.fixups
    {
        // The field of the first operand tells the operation, and the prefix has the register it writes.
        .asm.evex(isWide, .P66, .Op0F, 0x72, 0, dst, regOperand(a), 1, lane == .I64)
        .asm.byte(count)
    }

    // `dst += a * b`, on 52 bits.
    mtd addProducts(isWide: bool, op: IrVector, dst, a: Reg, b: Operand)
        where ends .asm.fixups
    {
        .asm.evex(isWide, .P66, .Op0F38, op == .MulAdd52Low ? 0xB4 : 0xB5, dst, a, b, w: true)
    }

    // Writes one of these operations on vector values.
    mtd emitExtendedValue(inst: *const Inst, op: IrVector, isWide: bool, lane: IrType, selector: u8)
        where ends .asm.fixups
        where ends .pool
        where ends .requests
    {
        let scratch = .abi.floatScratch
        var target  = .floatTarget(inst.dst)
        if op == .RotateRight
        {
            .rotateLanes(isWide, lane, target, .registerOf(inst.a, scratch), selector)
            .storePlace(inst.dst, target)
            return
        }

        // The factors stay until the sum is written.
        let result = target
        if not .holds(target, inst.c) and (.holds(target, inst.a) or .holds(target, inst.b))
        {
            target = scratch
        }

        .load(target, inst.c)
        .addProducts(isWide, op, target, .registerOf(inst.a, scratch + 1), .source(inst.b, NoReg))
        if target != result
        {
            .moveVector(inst.type, result, regOperand(target))
        }

        .storePlace(inst.dst, result)
    }

    // Tells whether `value` is in `reg`.
    private mtd holds(reg: Reg, value: u32)->bool => reg == .regOf(value) and not .body.values[value].remat
}
