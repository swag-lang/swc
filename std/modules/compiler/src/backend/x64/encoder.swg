#global internal
#global namespace X64

using Core

// Machine registers have one number space: 0 to 15 are the general ones, 16 to 31 the vector ones.
alias Reg = u8

const Rax      = 0_u8
const Rcx      = 1_u8
const Rdx      = 2_u8
const Rbx      = 3_u8
const Rsp      = 4_u8
const Rbp      = 5_u8
const Rsi      = 6_u8
const Rdi      = 7_u8
const R8       = 8_u8
const R9       = 9_u8
const R10      = 10_u8
const R11      = 11_u8
const R12      = 12_u8
const R13      = 13_u8
const R14      = 14_u8
const R15      = 15_u8
const Xmm0     = 16_u8
const NoReg    = 0xFF_u8
const FirstXmm = 16_u8

// Names the condition codes, with the numbers the processor gives them.
enum Cond: u8
{
    Overflow     = 0x0
    NoOverflow   = 0x1
    Below        = 0x2
    AboveEqual   = 0x3
    Equal        = 0x4
    NotEqual     = 0x5
    BelowEqual   = 0x6
    Above        = 0x7
    Sign         = 0x8
    NoSign       = 0x9
    Parity       = 0xA
    NoParity     = 0xB
    Less         = 0xC
    GreaterEqual = 0xD
    LessEqual    = 0xE
    Greater      = 0xF
}

private const Inverted: [16] Cond = [
    .NoOverflow, .Overflow, .AboveEqual, .Below, .NotEqual, .Equal, .Above, .BelowEqual,
    .NoSign, .Sign, .NoParity, .Parity, .GreaterEqual, .Less, .Greater, .LessEqual]

func invert(cond: Cond)->Cond => Inverted[cast(u8, cond)]

// Names the integer operations that share one encoding, with their opcode extension.
enum Alu: u8
{
    Add = 0
    Or  = 1
    Adc = 2
    Sbb = 3
    And = 4
    Sub = 5
    Xor = 6
    Cmp = 7
}

// Names the shifts, with their opcode extension.
enum Shift: u8
{
    Rol = 0
    Ror = 1
    Shl = 4
    Shr = 5
    Sar = 7
}

// Names what a displacement is relative to when only the whole program knows it.
enum FixupKind: u8
{
    None          // Nothing: the displacement is final
    Function      // The body of a function
    Stub          // The entry of a function for a caller of unknown origin
    Label         // A runtime routine, by index
    Pool          // A constant, by byte offset in the pool
    Context       // A field of the program context, by byte offset
    Data          // A byte of the module data
    FixedData     // Not a displacement: the address of a byte of the module data, in a program that cannot move
    FixedCode     // The same for the byte of the code that the field holds
    Host          // The slot that holds the address of a host function, by index
    Site          // Not a displacement: the number of a trap site, which counts from the first one of the function
    Caller        // Not a displacement: the number of the function being written
    CodeSize      // Not a displacement: the size of the code
}

// Names the prefixes a VEX prefix stands for, with their numbers there.
enum VexPrefix: u8
{
    None = 0
    P66  = 1
    PF3  = 2
    PF2  = 3
}

// Names the opcode maps, with their numbers in a VEX prefix.
enum VexMap: u8
{
    Op0F   = 1
    Op0F38 = 2
    Op0F3A = 3
}

// Asks for a 32-bit displacement to be made relative to the end of its instruction.
//
// The bytes at `at` hold the addend.
struct Fixup
{
    at:     u32
    target: u32
    trail:  u8     // Bytes of the instruction that follow the displacement
    kind:   FixupKind
}

// Describes a memory operand: `[base + index << scale + disp]`, or a place known at link time.
struct Mem
{
    base:   Reg       = NoReg
    index:  Reg       = NoReg
    scale:  u8
    fix:    FixupKind = .None
    disp:   s32
    target: u32
}

// Describes an operand that is either a register or a place in memory.
struct Operand
{
    reg: Reg     // The register, or `NoReg` for the memory operand
    mem: Mem
}

func regOperand(reg: Reg)->Operand => Operand{reg: reg}
func memOperand(mem: Mem)->Operand => Operand{reg: NoReg, mem: mem}

func isXmm(reg: Reg)->bool => reg >= FirstXmm and reg != NoReg

// Returns whether a sign-extended 32-bit field can hold `value`.
#[Swag.Inline]
func fits32(value: s64)->bool => value == cast(s64, cast #wrap(s32, value))

#[Swag.Inline]
func fits8(value: s64)->bool => value >= -128 and value <= 127

// Writes x86-64 instructions one after the other.
//
// The width of an integer operation is a `wide` flag: 64 bits, or else 32. [[Assembler.need]] must
// have reserved the bytes: the methods write without checking.
struct Assembler
{
    code:   Array!{u8}
    at:     u64     // Address of the next byte to write
    fixups: Array!{Fixup}

    // The module data is at an address that fits 31 bits, known when the program is made.
    isFixed: bool

    // Register that holds the stack pointer plus `frameBias`, or `NoReg`: more places of the frame then have a
    // displacement of one byte. It is rbx or rbp, which take the same prefixes as rsp.
    frameReg:  Reg = NoReg
    frameBias: s32
}

// The longest instruction the processor accepts.
const MaxInstruction = 15_u64

impl Assembler
{
    // Forgets everything and keeps the storage.
    mtd clear()
    {
        .code.clear()
        .code.reserve(65536)
        .at = .start()
        .fixups.clear()
    }

    // Makes room for `bytes` more bytes.
    mtd need(bytes: u64)
    {
        let used = cast(u64, .size())
        if used + bytes > .code.capacity
        {
            .code.resizeUninitialized(used)
            .code.grow(used + bytes)
            .at = .start() + used
        }
    }

    // Publishes the written bytes in `code`.
    mtd finish() { .code.resizeUninitialized(.size()) }

    // Goes back to an earlier size, forgetting what follows.
    mtd truncate(size: u32, fixups: u64)
    {
        .at = .start() + size
        .fixups.truncate(fixups)
    }

    #[Swag.Inline]
    {
        mtd const start()->u64 => cast(u64, .code.storage())
        mtd const size()->u32  => cast(u32, .at - .start())

        mtd byte(value: u8)
        {
            deref cast(*u8, .at) = value
            .at += 1
        }

        mtd dword(value: u32)
        {
            deref cast(*u32, .at) = value
            .at += 4
        }

        mtd qword(value: u64)
        {
            deref cast(*u64, .at) = value
            .at += 8
        }
    }

    // Writes an instruction on an integer of `1 << sizeLog2` bytes that no other processor interrupts.
    //
    // `opcode` is the one of the form on 32 bits, which follows the one on bytes.
    mtd locked(sizeLog2: u8, opcode: u32, mem: Mem, reg: Reg)
        where ends .fixups
    {
        let rex: u8 = sizeLog2 == 3 ? 0x48 : not sizeLog2 and reg >= 4 ? 0x40 : 0
        .byte(0xF0)
        .rm(sizeLog2 == 1 ? 0x66 : 0, sizeLog2 ? opcode : opcode - 1, rex, reg, mem)
    }

    // Fills with breakpoints up to a multiple of 16 bytes.
    mtd alignCode()
    {
        .need(16)
        while .size() & 15
        {
            .byte(0xCC)
        }
    }

    // Largest multiple at which code has its place.
    const MaxAlign = 64_u32

    // Writes `size` bytes of instructions that do nothing, fewer than [[MaxAlign]].
    mtd fill(size: u32)
    {
        const Longest = 11_u32
        const Forms: [9] [9] u8 = [
            [0x90, 0, 0, 0, 0, 0, 0, 0, 0],
            [0x66, 0x90, 0, 0, 0, 0, 0, 0, 0],
            [0x0F, 0x1F, 0, 0, 0, 0, 0, 0, 0],
            [0x0F, 0x1F, 0x40, 0, 0, 0, 0, 0, 0],
            [0x0F, 0x1F, 0x44, 0, 0, 0, 0, 0, 0],
            [0x66, 0x0F, 0x1F, 0x44, 0, 0, 0, 0, 0],
            [0x0F, 0x1F, 0x80, 0, 0, 0, 0, 0, 0],
            [0x0F, 0x1F, 0x84, 0, 0, 0, 0, 0, 0],
            [0x66, 0x0F, 0x1F, 0x84, 0, 0, 0, 0, 0]]

        .need(MaxAlign)
        var count = size
        while count
        {
            // Each prefix adds a byte to the longest form, `nop word [rax + rax + 0]`.
            let part = Math.min(count, Longest)
            count -= part
            for _ in part > 9 ? part - 9 : 0
            {
                .byte(0x66)
            }

            let form = Math.min(part, 9)
            for i in form
            {
                .byte(Forms[form - 1][i])
            }
        }
    }

    // Stops with an invalid instruction.
    mtd undefined()
    {
        .byte(0x0F)
        .byte(0x0B)
    }

    // Asks the system for service `rax`.
    mtd systemCall()
    {
        .byte(0x0F)
        .byte(0x05)
    }

    // Writes the prefixes and the opcode. The high byte selects the map: 1 for 0F, 2 for 0F 38.
    private mtd head(prefix: u8, opcode: u32, rex: u8)
    {
        if prefix
        {
            .byte(prefix)
        }

        if rex
        {
            .byte(rex)
        }

        if opcode > 0xFF
        {
            .byte(0x0F)
            if opcode > 0x1FF
            {
                .byte(0x38)
            }
        }

        .byte(cast #wrap(u8, opcode))
    }

    // Writes an instruction whose operands are the field `reg` and the register `rm`.
    //
    // `rex` holds the forced prefix bits: 0x48 for a 64-bit operation, 0x40 for a byte register.
    mtd rr(prefix: u8, opcode: u32, rex: u8, reg, rm: Reg)
    {
        let high = ((reg & 8) >> 1) | ((rm & 8) >> 3)
        .head(prefix, opcode, (rex or high) ? rex | 0x40 | high : 0)
        .byte(0xC0 | ((reg & 7) << 3) | (rm & 7))
    }

    // Writes an instruction whose operands are the field `reg` and a place in memory.
    //
    // `trail` counts the immediate bytes the caller writes after it.
    mtd rm(prefix: u8, opcode: u32, rex: u8, reg: Reg, mem: Mem, trail: u8 = 0)
        where ends .fixups
    {
        let high = ((reg & 8) >> 1) | highBits(mem)
        .head(prefix, opcode, (rex or high) ? rex | 0x40 | high : 0)
        .memory(reg, mem, trail)
    }

    // Returns the high bits of the registers of `mem`, where a REX prefix holds them.
    func highBits(mem: Mem)->u8
    {
        var high = 0_u8
        if mem.base != NoReg
        {
            high |= (mem.base & 8) >> 3
        }

        if mem.index != NoReg
        {
            high |= (mem.index & 8) >> 2
        }

        return high
    }

    // Writes the bytes that follow an opcode whose operands are the field `reg` and `mem`. A displacement always
    // takes four bytes when `isLong` is set.
    mtd memory(reg: Reg, place: Mem, trail: u8, isLong = false)
        where ends .fixups
    {
        var mem = place
        if mem.base == Rsp and
           .frameReg != NoReg and
           not isLong and
           mem.disp >= .frameBias - 128 and
           mem.disp > 127 and
           mem.disp < .frameBias + 128
        {
            mem.base = .frameReg
            mem.disp -= .frameBias
        }

        let field = (reg & 7) << 3
        if mem.fix != .None and mem.index != NoReg
        {
            // An index goes with an address, not with a distance from the instruction.
            Swag.assert(.isFixed and (mem.fix == .Data or mem.fix == .FixedCode) and mem.base == NoReg)
            .byte(field | 4)
            .byte((mem.scale << 6) | ((mem.index & 7) << 3) | 5)
            .fixups.add(Fixup{.size(), 0, 0, mem.fix == .Data ? .FixedData : .FixedCode})
            .dword(cast #bit(u32, mem.disp))
            return
        }

        if mem.fix != .None and mem.base != NoReg
        {
            // A base is shorter than an index, and faster.
            let low = mem.base & 7
            Swag.assert(.isFixed and mem.fix == .Data)
            .byte(0x80 | field | low)
            if low == 4
            {
                .byte(0x24)
            }

            .fixups.add(Fixup{.size(), 0, 0, .FixedData})
            .dword(cast #bit(u32, mem.disp))
            return
        }

        if mem.fix != .None
        {
            .byte(field | 5)
            .fixups.add(Fixup{.size(), mem.target, trail, mem.fix})
            .dword(cast #bit(u32, mem.disp))
            return
        }

        // Without a base, the displacement always takes four bytes.
        let base     = mem.base
        let hasIndex = mem.index != NoReg
        if base == NoReg
        {
            let index = hasIndex ? (mem.index & 7) : 4_u8
            .byte(field | 4)
            .byte((mem.scale << 6) | (index << 3) | 5)
            .dword(cast #bit(u32, mem.disp))
            return
        }

        // rbp and r13 have no form without a displacement.
        let low      = base & 7
        let mode: u8 = not mem.disp and low != 5 ? 0 : fits8(mem.disp) and not isLong ? 0x40 : 0x80
        if hasIndex
        {
            .byte(mode | field | 4)
            .byte((mem.scale << 6) | ((mem.index & 7) << 3) | low)
        }
        else if low == 4
        {
            .byte(mode | field | 4)
            .byte(0x24)
        }
        else
        {
            .byte(mode | field | low)
        }

        switch mode
        {
        case 0x40: .byte(cast #wrap(u8, mem.disp))
        case 0x80: .dword(cast #bit(u32, mem.disp))
        }
    }

    // Writes an instruction whose second operand is a register or a place in memory.
    mtd op(prefix: u8, opcode: u32, rex: u8, reg: Reg, operand: Operand, trail: u8 = 0)
        where ends .fixups
    {
        if operand.reg != NoReg
        {
            .rr(prefix, opcode, rex, reg, operand.reg)
        }
        else
        {
            .rm(prefix, opcode, rex, reg, operand.mem, trail)
        }
    }

    // `dst = src` over all the bits an integer of 32 or 64 bits holds.
    mtd mov(wide: bool, dst, src: Reg) { .rr(0, 0x8B, wide ? 0x48 : 0, dst, src) }

    // `dst = value`, leaving the flags alone when `keepFlags` is set.
    mtd movImm(dst: Reg, value: u64, keepFlags = false)
    {
        if not value and not keepFlags
        {
            .rr(0, 0x33, 0, dst, dst)
        }
        else if value <= Swag.U32.Max
        {
            if dst & 8
            {
                .byte(0x41)
            }

            .byte(0xB8 | (dst & 7))
            .dword(cast(u32, value))
        }
        else if fits32(cast #bit(s64, value))
        {
            .rr(0, 0xC7, 0x48, 0, dst)
            .dword(cast #wrap(u32, value))
        }
        else
        {
            .byte(0x48 | (dst >> 3))
            .byte(0xB8 | (dst & 7))
            .qword(value)
        }
    }

    // `dst = address of mem`.
    mtd lea(wide: bool, dst: Reg, mem: Mem)
        where ends .fixups
    {
        if mem.fix == .Data and .isFixed and mem.index == NoReg and mem.base == NoReg
        {
            if dst & 8
            {
                .byte(0x41)
            }

            .byte(0xB8 | (dst & 7))
            .fixups.add(Fixup{.size(), 0, 0, .FixedData})
            .dword(cast #bit(u32, mem.disp))
            return
        }

        .rm(0, 0x8D, wide ? 0x48 : 0, dst, mem)
    }

    // `dst op= src`.
    mtd alu(what: Alu, wide: bool, dst: Reg, src: Operand)
        where ends .fixups
    {
        .op(0, 0x03 | (cast(u32, what) << 3), wide ? 0x48 : 0, dst, src)
    }

    // Computes a byte operation from a register or memory, keeping its carry flag.
    mtd aluByte(what: Alu, dst: Reg, src: Operand)
        where ends .fixups
    {
        let rex: u8 = dst >= 4 or src.reg != NoReg and src.reg >= 4 ? 0x40 : 0
        .op(0, 0x02 | (cast(u32, what) << 3), rex, dst, src)
    }

    // Computes a word operation from a register or memory, keeping its carry flag.
    mtd aluWord(what: Alu, dst: Reg, src: Operand)
        where ends .fixups
    {
        .op(0x66, 0x03 | (cast(u32, what) << 3), 0, dst, src)
    }

    // `dst op= src`, where `dst` is in memory.
    mtd aluStore(what: Alu, wide: bool, dst: Mem, src: Reg)
        where ends .fixups
    {
        .rm(0, 0x01 | (cast(u32, what) << 3), wide ? 0x48 : 0, src, dst)
    }

    // `dst op= src`, where `dst` is an integer of `1 << sizeLog2` bytes in memory.
    mtd update(what: Alu, sizeLog2: u8, dst: Mem, src: Reg)
        where ends .fixups
    {
        let rex: u8 = sizeLog2 == 3 ? 0x48 : not sizeLog2 and src >= 4 ? 0x40 : 0
        .rm(sizeLog2 == 1 ? 0x66 : 0, (sizeLog2 ? 0x01 : 0x00) | (cast(u32, what) << 3), rex, src, dst)
    }

    // `dst op= imm`, where `dst` is an integer of `1 << sizeLog2` bytes in memory. One of two bytes takes a short `imm`.
    mtd updateImm(what: Alu, sizeLog2: u8, dst: Mem, imm: s32)
        where ends .fixups
    {
        if sizeLog2 >= 2
        {
            .aluImm(what, sizeLog2 == 3, memOperand(dst), imm)
            return
        }

        .rm(sizeLog2 ? 0x66 : 0, sizeLog2 ? 0x83 : 0x80, 0, cast(u8, what), dst, 1)
        .byte(cast #wrap(u8, imm))
    }

    // Compares an integer of `1 << sizeLog2` bytes.
    mtd compare(sizeLog2: u8, a: Reg, b: Operand)
        where ends .fixups
    {
        let needsRex = not sizeLog2 and (a >= 4 or (b.reg != NoReg and b.reg >= 4))
        let rex: u8  = sizeLog2 == 3 ? 0x48 : needsRex ? 0x40 : 0
        .op(sizeLog2 == 1 ? 0x66 : 0, sizeLog2 ? 0x3B : 0x3A, rex, a, b)
    }

    // Compares an integer of memory with `b`.
    mtd compareStore(sizeLog2: u8, a: Mem, b: Reg)
        where ends .fixups
    {
        let rex: u8 = sizeLog2 == 3 ? 0x48 : not sizeLog2 and b >= 4 ? 0x40 : 0
        .rm(sizeLog2 == 1 ? 0x66 : 0, sizeLog2 ? 0x39 : 0x38, rex, b, a)
    }

    mtd compareImm(sizeLog2: u8, a: Operand, imm: s32)
        where ends .fixups
    {
        let prefix: u8 = sizeLog2 == 1 ? 0x66 : 0
        if not sizeLog2
        {
            .op(0, 0x80, a.reg != NoReg and a.reg >= 4 ? 0x40 : 0, 7, a, 1)
            .byte(cast #wrap(u8, imm))
        }
        else if fits8(imm) or sizeLog2 >= 2
        {
            if prefix
            {
                .op(prefix, 0x83, 0, 7, a, 1)
                .byte(cast #wrap(u8, imm))
            }
            else
            {
                .aluImm(.Cmp, sizeLog2 == 3, a, imm)
            }
        }
        else
        {
            .op(prefix, 0x81, 0, 7, a, 2)
            .byte(cast #wrap(u8, imm))
            .byte(cast #wrap(u8, imm >> 8))
        }
    }

    // Tests an integer of `1 << sizeLog2` bytes against zero.
    mtd testSelf(sizeLog2: u8, reg: Reg)
    {
        let rex: u8 = sizeLog2 == 3 ? 0x48 : not sizeLog2 and reg >= 4 ? 0x40 : 0
        .rr(sizeLog2 == 1 ? 0x66 : 0, sizeLog2 ? 0x85 : 0x84, rex, reg, reg)
    }

    // Tests the bits of `mask` in an integer of `1 << sizeLog2` bytes.
    mtd testImm(sizeLog2: u8, reg: Reg, mask: s32)
    {
        if mask >= 0 and mask <= 0xFF
        {
            .rr(0, 0xF6, reg >= 4 ? 0x40 : 0, 0, reg)
            .byte(cast(u8, mask))
            return
        }

        // Above a narrow integer the register holds anything, which the mask leaves out.
        let kept = sizeLog2 == 0 ? mask & 0xFF : sizeLog2 == 1 ? mask & 0xFFFF : mask
        .rr(0, 0xF7, sizeLog2 == 3 and mask < 0 ? 0x48 : 0, 0, reg)
        .dword(cast #bit(u32, kept))
    }

    // Tests the bits that `a` and `b` share.
    mtd testBoth(sizeLog2: u8, a, b: Reg)
    {
        let rex: u8 = sizeLog2 == 3 ? 0x48 : not sizeLog2 and (a >= 4 or b >= 4) ? 0x40 : 0
        .rr(sizeLog2 == 1 ? 0x66 : 0, sizeLog2 ? 0x85 : 0x84, rex, b, a)
    }

    // Gives the carry flag bit `index` of `word`, modulo its size.
    mtd testBit(sizeLog2: u8, word, index: Reg) { .rr(0, 0x1A3, sizeLog2 == 3 ? 0x48 : 0, index, word) }

    // `dst op= imm`.
    mtd aluImm(what: Alu, wide: bool, dst: Operand, imm: s32)
        where ends .fixups
    {
        let rex: u8 = wide ? 0x48 : 0
        if fits8(imm)
        {
            .op(0, 0x83, rex, cast(u8, what), dst, 1)
            .byte(cast #wrap(u8, imm))
        }
        else if dst.reg == Rax
        {
            if wide
            {
                .byte(0x48)
            }

            .byte(0x05 | (cast(u8, what) << 3))
            .dword(cast #bit(u32, imm))
        }
        else
        {
            .op(0, 0x81, rex, cast(u8, what), dst, 4)
            .dword(cast #bit(u32, imm))
        }
    }

    // Computes a byte operation by a constant, retaining its carry flag.
    mtd aluByteImm(what: Alu, dst: Reg, imm: s32)
    {
        .op(0, 0x80, dst >= 4 ? 0x40 : 0, cast(u8, what), regOperand(dst), 1)
        .byte(cast #wrap(u8, imm))
    }

    // Computes a word operation by a constant, retaining its carry flag.
    mtd aluWordImm(what: Alu, dst: Reg, imm: s32)
    {
        let short = cast(s32, cast #wrap(s16, imm))
        if fits8(short)
        {
            .op(0x66, 0x83, 0, cast(u8, what), regOperand(dst), 1)
            .byte(cast #wrap(u8, short))
        }
        else
        {
            .op(0x66, 0x81, 0, cast(u8, what), regOperand(dst), 2)
            .byte(cast #wrap(u8, short))
            .byte(cast #wrap(u8, short >> 8))
        }
    }

    // `dst op= amount`, a count below the width.
    mtd shiftImm(what: Shift, wide: bool, dst: Operand, amount: u8)
        where ends .fixups
    {
        let rex: u8 = wide ? 0x48 : 0
        if amount == 1
        {
            .op(0, 0xD1, rex, cast(u8, what), dst)
        }
        else
        {
            .op(0, 0xC1, rex, cast(u8, what), dst, 1)
            .byte(amount)
        }
    }

    // `dst = src << count`, or another shift. The flags stay as they are, and only the low bits of the
    // count matter.
    mtd shiftBy(what: Shift, wide: bool, dst: Reg, src: Operand, count: Reg)
        where ends .fixups
    {
        let prefix: VexPrefix = what == .Shl ? .P66 : what == .Sar ? .PF3 : .PF2
        .vex(false, prefix, .Op0F38, 0xF7, dst, count, src, w: wide)
    }

    // Rotates `reg` by the count that rcx holds.
    mtd rotateBy(what: Shift, wide: bool, reg: Reg) { .rr(0, 0xD3, wide ? 0x48 : 0, cast(u8, what), reg) }

    // `dst = src` rotated to the right by `amount`. The flags stay as they are.
    mtd rotateRight(wide: bool, dst: Reg, src: Operand, amount: u8)
        where ends .fixups
    {
        .vex(false, .PF2, .Op0F3A, 0xF0, dst, NoReg, src, 1, w: wide)
        .byte(amount)
    }

    // `dst = ~a & b`.
    mtd andNot(wide: bool, dst, a: Reg, b: Operand)
        where ends .fixups
    {
        .vex(false, .None, .Op0F38, 0xF2, dst, a, b, w: wide)
    }

    // Counts bits: `opcode` is 0xB8 for the ones, 0xBC for the low zeros and 0xBD for the high ones.
    mtd countBits(opcode: u8, wide: bool, dst: Reg, src: Operand)
        where ends .fixups
    {
        .op(0xF3, 0x100 | cast(u32, opcode), wide ? 0x48 : 0, dst, src)
    }

    // Exchanges the bytes of an integer of `1 << sizeLog2` bytes, more than one. Two bytes leave the rest of
    // the register as it is.
    mtd swapBytes(sizeLog2: u8, reg: Reg)
    {
        if sizeLog2 == 1
        {
            .rr(0x66, 0xC1, 0, 0, reg)
            .byte(8)
            return
        }

        .rexBytes(sizeLog2 == 3, reg)
        .byte(0x0F)
        .byte(0xC8 | (reg & 7))
    }

    private mtd rexBytes(wide: bool, reg: Reg)
    {
        let rex: u8 = (wide ? 0x48_u8 : 0) | (reg >= 8 ? 0x41 : 0)
        if rex
        {
            .byte(rex)
        }
    }

    // `test a, b`.
    mtd test(wide: bool, a, b: Reg) { .rr(0, 0x85, wide ? 0x48 : 0, b, a) }

    // `dst = src * imm`.
    mtd imulImm(wide: bool, dst: Reg, src: Operand, imm: s32)
        where ends .fixups
    {
        let rex: u8 = wide ? 0x48 : 0
        if fits8(imm)
        {
            .op(0, 0x6B, rex, dst, src, 1)
            .byte(cast #wrap(u8, imm))
        }
        else
        {
            .op(0, 0x69, rex, dst, src, 4)
            .dword(cast #bit(u32, imm))
        }
    }

    // `dst *= src`.
    mtd imul(wide: bool, dst: Reg, src: Operand)
        where ends .fixups
    {
        .op(0, 0x1AF, wide ? 0x48 : 0, dst, src)
    }

    // Writes one of the operations of opcode F7 over `operand`, such as `neg`.
    mtd unary(extension: u8, wide: bool, operand: Operand)
        where ends .fixups
    {
        .op(0, 0xF7, wide ? 0x48 : 0, extension, operand)
    }

    // Writes a byte or word unary operation and leaves its flags.
    mtd unaryNarrow(extension: u8, byte: bool, target: Reg)
    {
        let rex: u8 = byte and target >= 4 ? 0x40 : 0
        .rr(byte ? 0 : 0x66, byte ? 0xF6 : 0xF7, rex, extension, target)
    }

    // Moves a big-endian word, doubleword or quadword to or from memory.
    mtd moveSwapped(sizeLog2: u8, reg: Reg, mem: Mem, isStore: bool)
        where ends .fixups
    {
        .rm(sizeLog2 == 1 ? 0x66 : 0, isStore ? 0x2F1 : 0x2F0, sizeLog2 == 3 ? 0x48 : 0, reg, mem)
    }

    // Loads an integer of `1 << sizeLog2` bytes, clearing the rest of the register.
    mtd loadZero(sizeLog2: u8, dst: Reg, mem: Mem)
        where ends .fixups
    {
        switch sizeLog2
        {
        case 0:  .rm(0, 0x1B6, 0, dst, mem)
        case 1:  .rm(0, 0x1B7, 0, dst, mem)
        case 2:  .rm(0, 0x8B, 0, dst, mem)
        default: .rm(0, 0x8B, 0x48, dst, mem)
        }
    }

    // Loads the 8 bytes at `offset` from the address that the system gives to the running thread.
    mtd loadThread(dst, offset: Reg)
        where ends .fixups
    {
        .byte(0x64)
        .rm(0, 0x8B, 0x48, dst, Mem{base: offset})
    }

    // Stores the low `1 << sizeLog2` bytes of `src`.
    mtd store(sizeLog2: u8, mem: Mem, src: Reg)
        where ends .fixups
    {
        switch sizeLog2
        {
        case 0:  .rm(0, 0x88, src >= 4 ? 0x40 : 0, src, mem)
        case 1:  .rm(0x66, 0x89, 0, src, mem)
        case 2:  .rm(0, 0x89, 0, src, mem)
        default: .rm(0, 0x89, 0x48, src, mem)
        }
    }

    // Stores an immediate, sign-extended to `1 << sizeLog2` bytes.
    mtd storeImm(sizeLog2: u8, mem: Mem, imm: s32)
        where ends .fixups
    {
        switch sizeLog2
        {
        case 0:
            .rm(0, 0xC6, 0, 0, mem, 1)
            .byte(cast #wrap(u8, imm))

        case 1:
            .rm(0x66, 0xC7, 0, 0, mem, 2)
            .byte(cast #wrap(u8, imm))
            .byte(cast #wrap(u8, imm >> 8))

        default:
            .rm(0, 0xC7, sizeLog2 == 3 ? 0x48 : 0, 0, mem, 4)
            .dword(cast #bit(u32, imm))
        }
    }

    // `dst = src` extended from one or two bytes to 64 bits when `sign` is set, to 32 or 64 otherwise.
    mtd extend(sign: bool, sizeLog2: u8, wide: bool, dst: Reg, src: Operand)
        where ends .fixups
    {
        let byteRex: u8 = not sizeLog2 and src.reg != NoReg and src.reg >= 4 ? 0x40 : 0
        .op(0, 0x1B6 + (sign ? 8_u32 : 0) + sizeLog2, wide ? 0x48 : byteRex, dst, src)
    }

    // Extends bits 8 to 15 with zeros when the register pair needs no REX prefix.
    mtd extendHighByte(dst, src: Reg)->bool
        where ends .fixups
    {
        if dst >= R8 or src > Rbx
        {
            return false
        }

        // Without a REX prefix the byte codes 4 through 7 name AH, CH, DH and BH.
        .op(0, 0x1B6, 0, dst, regOperand(src + 4))
        return true
    }

    // `dst = src` sign-extended from 32 to 64 bits.
    mtd extendDword(dst: Reg, src: Operand)
        where ends .fixups
    {
        .op(0, 0x63, 0x48, dst, src)
    }

    // `dst = cond`, one byte.
    mtd setcc(cond: Cond, dst: Reg) { .rr(0, 0x190 | cast(u32, cond), dst >= 4 ? 0x40 : 0, 0, dst) }

    // `if cond do dst = src`.
    mtd cmov(cond: Cond, wide: bool, dst: Reg, src: Operand)
        where ends .fixups
    {
        .op(0, 0x140 | cast(u32, cond), wide ? 0x48 : 0, dst, src)
    }

    mtd push(reg: Reg)
    {
        if reg & 8
        {
            .byte(0x41)
        }

        .byte(0x50 | (reg & 7))
    }

    mtd pop(reg: Reg)
    {
        if reg & 8
        {
            .byte(0x41)
        }

        .byte(0x58 | (reg & 7))
    }

    mtd ret() { .byte(0xC3) }

    // Writes a call or a jump to a place of the program.
    mtd branchTo(opcode: u8, kind: FixupKind, target: u32)
        where ends .fixups
    {
        .byte(opcode)
        .fixups.add(Fixup{.size(), target, 0, kind})
        .dword(0)
    }

    mtd callTo(kind: FixupKind, target: u32)
        where ends .fixups
    {
        .branchTo(0xE8, kind, target)
    }

    mtd jumpTo(kind: FixupKind, target: u32)
        where ends .fixups
    {
        .branchTo(0xE9, kind, target)
    }

    // Jumps to a place of the program when `cond` holds.
    mtd jumpTo(cond: Cond, kind: FixupKind, target: u32)
        where ends .fixups
    {
        .byte(0x0F)
        .branchTo(0x80 | cast(u8, cond), kind, target)
    }

    mtd callOperand(operand: Operand)
        where ends .fixups
    {
        .op(0, 0xFF, 0, 2, operand)
    }

    mtd jumpOperand(operand: Operand)
        where ends .fixups
    {
        .op(0, 0xFF, 0, 4, operand)
    }

    // Jumps to a place that is already written.
    mtd jumpBack(place: u32)
    {
        let distance = cast(s64, place) - cast(s64, .size() + 2)
        if fits8(distance)
        {
            .byte(0xEB)
            .byte(cast #wrap(u8, distance))
        }
        else
        {
            .byte(0xE9)
            .dword(place - #wrap (.size() + 4))
        }
    }

    // Jumps ahead by less than 128 bytes. Give the result to [[bind]] at the destination.
    mtd skipIf(cond: Cond)->u32
    {
        .byte(0x70 | cast(u8, cond))
        .byte(0)
        return .size()
    }

    // Jumps back to `start`, by less than 128 bytes.
    mtd repeatIf(cond: Cond, start: u32)
        where ends .code
    {
        let end = .skipIf(cond)
        .code.storage()[end - 1] = cast #bit (u8, cast(s8, cast(s32, start) - cast(s32, end)))
    }

    mtd skip()->u32
    {
        .byte(0xEB)
        .byte(0)
        return .size()
    }

    // Makes a jump written by [[skipIf]] or [[skip]] arrive here.
    mtd bind(from: u32)
    {
        .code.storage()[from - 1] = cast(u8, .size() - from)
    }

    // Writes `dst = a op b` on scalar floats. The bits of `dst` above the float come from `a`, so
    // that the instruction does not wait for what `dst` held.
    mtd scalar(double: bool, opcode: u8, dst, a: Reg, b: Operand)
        where ends .fixups
    {
        .vex(false, double ? .PF2 : .PF3, .Op0F, opcode, dst, a, b)
    }

    // `dst = src`, one float.
    //
    // This one and the following ones have an older form of the same size, but it keeps the high half of
    // the register. It has to wait for it once the function has used a vector of 32 bytes.
    mtd movFloat(double: bool, dst: Reg, src: Operand)
        where ends .fixups
    {
        if src.reg == NoReg
        {
            .vex(false, double ? .PF2 : .PF3, .Op0F, 0x10, dst, NoReg, src)
        }
        else if src.reg != dst
        {
            .vex(false, .None, .Op0F, 0x28, dst, NoReg, src)
        }
    }

    mtd storeFloat(double: bool, mem: Mem, src: Reg)
        where ends .fixups
    {
        .vex(false, double ? .PF2 : .PF3, .Op0F, 0x11, src, NoReg, memOperand(mem))
    }

    mtd clearFloat(dst: Reg)
        where ends .fixups
    {
        .vex(false, .None, .Op0F, 0x57, dst, dst, regOperand(dst))
    }

    // Compares two floats and sets the flags as for unsigned integers, all three with a NaN.
    mtd ucomis(double: bool, a: Reg, b: Operand)
        where ends .fixups
    {
        .vex(false, double ? .P66 : .None, .Op0F, 0x2E, a, NoReg, b)
    }

    // Moves the bits of a general register or memory to a vector register.
    mtd movToFloat(wide: bool, dst: Reg, src: Operand)
        where ends .fixups
    {
        .vex(false, .P66, .Op0F, 0x6E, dst, NoReg, src, w: wide)
    }

    // Moves the bits of a vector register to a general register or memory.
    mtd movFromFloat(wide: bool, dst: Operand, src: Reg)
        where ends .fixups
    {
        .vex(false, .P66, .Op0F, 0x7E, src, NoReg, dst, w: wide)
    }

    // Writes the conversion of an integer to a float. The other bits of `dst` stay as they are.
    mtd toFloat(double, wide: bool, dst: Reg, src: Operand)
        where ends .fixups
    {
        .vex(false, double ? .PF2 : .PF3, .Op0F, 0x2A, dst, dst, src, w: wide)
    }

    // Writes the conversion of a float to a signed integer, toward zero.
    mtd toInteger(double, wide: bool, dst: Reg, src: Operand)
        where ends .fixups
    {
        .vex(false, double ? .PF2 : .PF3, .Op0F, 0x2C, dst, NoReg, src, w: wide)
    }

    // Moves sixteen bytes that need no alignment.
    mtd loadVector(dst: Reg, mem: Mem)
        where ends .fixups
    {
        .vex(false, .None, .Op0F, 0x10, dst, NoReg, memOperand(mem))
    }

    mtd storeVector(mem: Mem, src: Reg)
        where ends .fixups
    {
        .vex(false, .None, .Op0F, 0x11, src, NoReg, memOperand(mem))
    }

    // Writes an instruction on vectors of 32 bytes, or of 16 unless `wide`: `dst = src1 op src2`.
    //
    // `src1` is [[NoReg]] when the instruction reads one operand. A store has its source in `dst`.
    mtd vex(wide: bool, prefix: VexPrefix, map: VexMap, opcode: u8, dst, src1: Reg, src2: Operand, trail: u8 = 0, w = false)
        where ends .fixups
    {
        // The prefix holds every register bit inverted.
        let high   = ((dst & 8) >> 1) | (src2.reg != NoReg ? (src2.reg & 8) >> 3 : highBits(src2.mem))
        let first  = src1 == NoReg ? 15_u8 : ~src1 & 15
        let fields = (first << 3) | (wide ? 4_u8 : 0) | cast(u8, prefix)
        if map == .Op0F and not (high & 3) and not w
        {
            .byte(0xC5)
            .byte((high & 4 ? 0_u8 : 0x80) | fields)
        }
        else
        {
            .byte(0xC4)
            .byte((~high & 7) << 5 | cast(u8, map))
            .byte((w ? 0x80_u8 : 0) | fields)
        }

        .byte(opcode)
        if src2.reg != NoReg
        {
            .byte(0xC0 | ((dst & 7) << 3) | (src2.reg & 7))
        }
        else
        {
            .memory(dst, src2.mem, trail)
        }
    }

    // Clears the high half of every vector register, which older instructions would have to keep.
    mtd clearHighVectors()
    {
        .byte(0xC5)
        .byte(0xF8)
        .byte(0x77)
    }
}
