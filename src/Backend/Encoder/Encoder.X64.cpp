#include "pch.h"
#include "Backend/Encoder/Encoder.X64.h"
#include "Backend/Encoder/Immediate.X64.h"
#include "Backend/Micro/MicroInstr.h"
#include "Backend/RuntimeName.h"
#include "Main/Command/CommandLine.h"
#include "Main/CompilerInstance.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

constexpr uint8_t MODRM_REG_0 = 0;
constexpr uint8_t MODRM_REG_1 = 1;
constexpr uint8_t MODRM_REG_2 = 2;
constexpr uint8_t MODRM_REG_3 = 3;
constexpr uint8_t MODRM_REG_4 = 4;
constexpr uint8_t MODRM_REG_5 = 5;
constexpr uint8_t MODRM_REG_6 = 6;
constexpr uint8_t MODRM_REG_7 = 7;

constexpr uint8_t MODRM_RM_SIB = 0b100;
constexpr uint8_t MODRM_RM_RIP = 0b101;

constexpr uint8_t SIB_NO_BASE = 0b101;

namespace
{
    // MicroReg numbering follows the compiler ABI; these values are the actual x64
    // encoding bits. Keep the two maps explicit so calling conventions can evolve
    // independently from instruction encoding.
    enum class ModRmMode : uint8_t
    {
        Memory         = 0b00,
        Displacement8  = 0b01,
        Displacement32 = 0b10,
        Register       = 0b11,
    };

    enum class X64Reg : uint8_t
    {
        Rax   = 0b000000,
        Rbx   = 0b000011,
        Rcx   = 0b000001,
        Rdx   = 0b000010,
        Rsp   = 0b000100,
        Rbp   = 0b000101,
        Rsi   = 0b000110,
        Rdi   = 0b000111,
        R8    = 0b001000,
        R9    = 0b001001,
        R10   = 0b001010,
        R11   = 0b001011,
        R12   = 0b001100,
        R13   = 0b001101,
        R14   = 0b001110,
        R15   = 0b001111,
        Xmm0  = 0b100000,
        Xmm1  = 0b100001,
        Xmm2  = 0b100010,
        Xmm3  = 0b100011,
        Xmm4  = 0b100100,
        Xmm5  = 0b100101,
        Xmm6  = 0b100110,
        Xmm7  = 0b100111,
        Xmm8  = 0b101000,
        Xmm9  = 0b101001,
        Xmm10 = 0b101010,
        Xmm11 = 0b101011,
        Xmm12 = 0b101100,
        Xmm13 = 0b101101,
        Xmm14 = 0b101110,
        Xmm15 = 0b101111,
        Rip   = 0b110000
    };

    constexpr X64Reg K_INT_REG_MAP[] = {
        X64Reg::Rax,
        X64Reg::Rbx,
        X64Reg::Rcx,
        X64Reg::Rdx,
        X64Reg::Rsp,
        X64Reg::Rbp,
        X64Reg::Rsi,
        X64Reg::Rdi,
        X64Reg::R8,
        X64Reg::R9,
        X64Reg::R10,
        X64Reg::R11,
        X64Reg::R12,
        X64Reg::R13,
        X64Reg::R14,
        X64Reg::R15,
    };

    constexpr X64Reg K_FLOAT_REG_MAP[] = {
        X64Reg::Xmm0,
        X64Reg::Xmm1,
        X64Reg::Xmm2,
        X64Reg::Xmm3,
        X64Reg::Xmm4,
        X64Reg::Xmm5,
        X64Reg::Xmm6,
        X64Reg::Xmm7,
        X64Reg::Xmm8,
        X64Reg::Xmm9,
        X64Reg::Xmm10,
        X64Reg::Xmm11,
        X64Reg::Xmm12,
        X64Reg::Xmm13,
        X64Reg::Xmm14,
        X64Reg::Xmm15,
    };

    constexpr size_t K_INT_REG_COUNT   = std::size(K_INT_REG_MAP);
    constexpr size_t K_FLOAT_REG_COUNT = std::size(K_FLOAT_REG_MAP);

    MicroReg x64RegToMicroReg(X64Reg reg)
    {
        switch (reg)
        {
            case X64Reg::Rax:
                return MicroReg::intReg(0);
            case X64Reg::Rbx:
                return MicroReg::intReg(1);
            case X64Reg::Rcx:
                return MicroReg::intReg(2);
            case X64Reg::Rdx:
                return MicroReg::intReg(3);
            case X64Reg::Rsp:
                return MicroReg::intReg(4);
            case X64Reg::Rbp:
                return MicroReg::intReg(5);
            case X64Reg::Rsi:
                return MicroReg::intReg(6);
            case X64Reg::Rdi:
                return MicroReg::intReg(7);
            case X64Reg::R8:
                return MicroReg::intReg(8);
            case X64Reg::R9:
                return MicroReg::intReg(9);
            case X64Reg::R10:
                return MicroReg::intReg(10);
            case X64Reg::R11:
                return MicroReg::intReg(11);
            case X64Reg::R12:
                return MicroReg::intReg(12);
            case X64Reg::R13:
                return MicroReg::intReg(13);
            case X64Reg::R14:
                return MicroReg::intReg(14);
            case X64Reg::R15:
                return MicroReg::intReg(15);
            case X64Reg::Xmm0:
                return MicroReg::floatReg(0);
            case X64Reg::Xmm1:
                return MicroReg::floatReg(1);
            case X64Reg::Xmm2:
                return MicroReg::floatReg(2);
            case X64Reg::Xmm3:
                return MicroReg::floatReg(3);
            case X64Reg::Xmm4:
                return MicroReg::floatReg(4);
            case X64Reg::Xmm5:
                return MicroReg::floatReg(5);
            case X64Reg::Xmm6:
                return MicroReg::floatReg(6);
            case X64Reg::Xmm7:
                return MicroReg::floatReg(7);
            case X64Reg::Xmm8:
                return MicroReg::floatReg(8);
            case X64Reg::Xmm9:
                return MicroReg::floatReg(9);
            case X64Reg::Xmm10:
                return MicroReg::floatReg(10);
            case X64Reg::Xmm11:
                return MicroReg::floatReg(11);
            case X64Reg::Xmm12:
                return MicroReg::floatReg(12);
            case X64Reg::Xmm13:
                return MicroReg::floatReg(13);
            case X64Reg::Xmm14:
                return MicroReg::floatReg(14);
            case X64Reg::Xmm15:
                return MicroReg::floatReg(15);
            case X64Reg::Rip:
                return MicroReg::instructionPointer();
            default:
                SWC_UNREACHABLE();
        }
    }

    std::string_view x64RegName(X64Reg reg)
    {
        switch (reg)
        {
            case X64Reg::Rax:
                return "rax";
            case X64Reg::Rbx:
                return "rbx";
            case X64Reg::Rcx:
                return "rcx";
            case X64Reg::Rdx:
                return "rdx";
            case X64Reg::Rsp:
                return "rsp";
            case X64Reg::Rbp:
                return "rbp";
            case X64Reg::Rsi:
                return "rsi";
            case X64Reg::Rdi:
                return "rdi";
            case X64Reg::R8:
                return "r8";
            case X64Reg::R9:
                return "r9";
            case X64Reg::R10:
                return "r10";
            case X64Reg::R11:
                return "r11";
            case X64Reg::R12:
                return "r12";
            case X64Reg::R13:
                return "r13";
            case X64Reg::R14:
                return "r14";
            case X64Reg::R15:
                return "r15";
            case X64Reg::Xmm0:
                return "xmm0";
            case X64Reg::Xmm1:
                return "xmm1";
            case X64Reg::Xmm2:
                return "xmm2";
            case X64Reg::Xmm3:
                return "xmm3";
            case X64Reg::Xmm4:
                return "xmm4";
            case X64Reg::Xmm5:
                return "xmm5";
            case X64Reg::Xmm6:
                return "xmm6";
            case X64Reg::Xmm7:
                return "xmm7";
            case X64Reg::Xmm8:
                return "xmm8";
            case X64Reg::Xmm9:
                return "xmm9";
            case X64Reg::Xmm10:
                return "xmm10";
            case X64Reg::Xmm11:
                return "xmm11";
            case X64Reg::Xmm12:
                return "xmm12";
            case X64Reg::Xmm13:
                return "xmm13";
            case X64Reg::Xmm14:
                return "xmm14";
            case X64Reg::Xmm15:
                return "xmm15";
            case X64Reg::Rip:
                return "rip";
            default:
                return "?";
        }
    }

    X64Reg microRegToX64Reg(MicroReg reg)
    {
        if (reg.isInstructionPointer())
            return X64Reg::Rip;

        if (reg.isInt())
        {
            SWC_ASSERT(reg.index() < K_INT_REG_COUNT);
            return K_INT_REG_MAP[reg.index()];
        }

        if (reg.isFloat())
        {
            SWC_ASSERT(reg.index() < K_FLOAT_REG_COUNT);
            return K_FLOAT_REG_MAP[reg.index()];
        }

        SWC_UNREACHABLE();
    }

    bool isExtendedReg(X64Reg reg)
    {
        return (static_cast<uint8_t>(reg) & 0b001000) != 0;
    }

    bool needsRexForByteReg(X64Reg reg)
    {
        return reg == X64Reg::Rsi || reg == X64Reg::Rdi || reg == X64Reg::Rsp || reg == X64Reg::Rbp;
    }

    uint8_t encodeReg(X64Reg reg)
    {
        return static_cast<uint8_t>(reg) & 0b111;
    }

    uint8_t encodeReg(MicroReg reg)
    {
        return encodeReg(microRegToX64Reg(reg));
    }

    bool canEncode8(uint64_t value, MicroOpBits opBits)
    {
        // Micro immediates are stored unsigned, so negative signed immediates arrive in
        // two's-complement form. Accept the low positive range and the sign-extended
        // high range for the requested operand width.
        return value <= 0x7F ||
               (opBits == MicroOpBits::B16 && value >= 0xFF80) ||
               (opBits == MicroOpBits::B32 && value >= 0xFFFFFF80) ||
               (opBits == MicroOpBits::B64 && value >= 0xFFFFFFFFFFFFFF80);
    }

    bool canEncodeSigned8(uint64_t value)
    {
        return value <= 0x7F || value >= 0xFFFFFFFFFFFFFF80;
    }

    bool canEncodeOpImmediate(uint64_t value, MicroOpBits opBits)
    {
        if (opBits == MicroOpBits::B8)
            return value <= 0xFF;
        if (opBits == MicroOpBits::B16)
            return value <= 0xFFFF;
        if (opBits == MicroOpBits::B32)
            return value <= 0xFFFFFFFF;
        if (opBits == MicroOpBits::B64)
            return X64Immediate::canEncodeSigned32(value);
        return false;
    }

    bool canEncodeOpImmediate(const ApInt& value, MicroOpBits opBits)
    {
        if (!value.fit64())
            return false;
        return canEncodeOpImmediate(value.as64(), opBits);
    }

    // The immediate an operand carries, wide or not, measured against the width it encodes at.
    bool immediateFitsOperand(const MicroInstrOperand& op, MicroOpBits opBits)
    {
        return op.hasWideImmediateValue() ? canEncodeOpImmediate(op.wideImmediateValue(), opBits) : canEncodeOpImmediate(op.valueU64, opBits);
    }

    // The four widths every integer form encodes. Anything else has to be normalized first, so
    // this records the issue and answers whether the caller should stop.
    bool requireStandardIntOpBits(MicroConformanceIssue& outIssue, MicroOpBits opBits, uint8_t operandIndex, MicroOpBits normalized = MicroOpBits::B64)
    {
        if (opBits == MicroOpBits::B8 || opBits == MicroOpBits::B16 || opBits == MicroOpBits::B32 || opBits == MicroOpBits::B64)
            return false;

        outIssue.kind             = MicroConformanceIssueKind::NormalizeOpBits;
        outIssue.operandIndex     = operandIndex;
        outIssue.normalizedOpBits = normalized;
        return true;
    }

    uint64_t immediateToU64(const ApInt& value)
    {
        SWC_INTERNAL_CHECK(value.fit64());
        return value.as64();
    }

    bool requiresRegImmRewrite(MicroOp op)
    {
        return op == MicroOp::DivideUnsigned ||
               op == MicroOp::DivideSigned ||
               op == MicroOp::ModuloUnsigned ||
               op == MicroOp::ModuloSigned ||
               op == MicroOp::MultiplyUnsigned ||
               op == MicroOp::MultiplyWideSigned ||
               op == MicroOp::MultiplyWideUnsigned ||
               op == MicroOp::MultiplyHighSigned ||
               op == MicroOp::MultiplyHighUnsigned;
    }

    bool supportsOpBinaryRegImm(MicroOp op)
    {
        return op == MicroOp::FloatRound ||
               op == MicroOp::Xor ||
               op == MicroOp::Or ||
               op == MicroOp::And ||
               op == MicroOp::Add ||
               op == MicroOp::Subtract ||
               op == MicroOp::MultiplySigned ||
               op == MicroOp::ShiftLeft ||
               op == MicroOp::ShiftArithmeticLeft ||
               op == MicroOp::ShiftRight ||
               op == MicroOp::RotateLeft ||
               op == MicroOp::RotateRight ||
               op == MicroOp::ShiftArithmeticRight;
    }

    bool supportsOpBinaryMemImm(MicroOp op)
    {
        return op == MicroOp::Xor ||
               op == MicroOp::Or ||
               op == MicroOp::And ||
               op == MicroOp::Add ||
               op == MicroOp::Subtract ||
               op == MicroOp::ShiftLeft ||
               op == MicroOp::ShiftArithmeticLeft ||
               op == MicroOp::ShiftRight ||
               op == MicroOp::RotateLeft ||
               op == MicroOp::RotateRight ||
               op == MicroOp::ShiftArithmeticRight;
    }

    // The exchange stays a memory form: `xchg [mem], reg` is the atomic
    // instruction 'Swag.atomicExchange' asks for, and its register rewrite - a load,
    // a register exchange and a store - is a plain read-modify-write.
    bool supportsOpBinaryMemReg(MicroOp op)
    {
        return op == MicroOp::Xor ||
               op == MicroOp::Or ||
               op == MicroOp::And ||
               op == MicroOp::Add ||
               op == MicroOp::Subtract ||
               op == MicroOp::Exchange ||
               op == MicroOp::ShiftLeft ||
               op == MicroOp::ShiftArithmeticLeft ||
               op == MicroOp::ShiftRight ||
               op == MicroOp::RotateLeft ||
               op == MicroOp::RotateRight ||
               op == MicroOp::ShiftArithmeticRight;
    }

    uint8_t getRex(bool w, bool r, bool x, bool b)
    {
        uint8_t rex = 0x40;
        if (w) // 64 bits
            rex |= 8;
        if (r) // extended MODRM.reg
            rex |= 4;
        if (x) // extended SIB.index
            rex |= 2;
        if (b) // extended MODRM.rm
            rex |= 1;
        return rex;
    }

    uint8_t getModRm(ModRmMode mod, uint8_t reg, uint8_t rm)
    {
        const uint32_t result = static_cast<uint32_t>(mod) << 6 | ((reg & 0b111) << 3) | (rm & 0b111);
        return static_cast<uint8_t>(result);
    }

    void emitSib(PagedStore& store, uint8_t scale, uint8_t index, uint8_t base)
    {
        const uint8_t value = static_cast<uint8_t>(scale << 6) | static_cast<uint8_t>(index << 3) | base;
        store.pushU8(value);
    }

    void emitRex(PagedStore& store, MicroOpBits opBits, MicroReg reg0 = {}, MicroReg reg1 = {}, bool hasByteRegisterOperand = false)
    {
        if (opBits == MicroOpBits::B16)
            store.pushU8(0x66);

        // REX is required for 64-bit operands, extended registers, and the byte-register
        // hole (sil/dil/spl/bpl) even when the instruction itself is 8-bit.
        const bool hasReg0 = reg0.isValid() && !reg0.isNoBase();
        const bool hasReg1 = reg1.isValid() && !reg1.isNoBase();

        const auto x64Reg0 = hasReg0 ? microRegToX64Reg(reg0) : X64Reg::Rax;
        const auto x64Reg1 = hasReg1 ? microRegToX64Reg(reg1) : X64Reg::Rax;

        const bool b1           = hasReg0 && isExtendedReg(x64Reg0);
        const bool b2           = hasReg1 && isExtendedReg(x64Reg1);
        const bool needsByteRex = opBits == MicroOpBits::B8 || hasByteRegisterOperand;
        if (opBits == MicroOpBits::B64 ||
            b1 || b2 ||
            (needsByteRex && hasReg0 && needsRexForByteReg(x64Reg0)) ||
            (needsByteRex && hasReg1 && needsRexForByteReg(x64Reg1)))
        {
            const auto value = getRex(opBits == MicroOpBits::B64, b1, false, b2);
            store.pushU8(value);
        }
    }

    void emitValue(PagedStore& store, uint64_t value, MicroOpBits opBits)
    {
        if (opBits == MicroOpBits::B8)
            store.pushU8(static_cast<uint8_t>(value));
        else if (opBits == MicroOpBits::B16)
            store.pushU16(static_cast<uint16_t>(value));
        else if (opBits == MicroOpBits::B32)
            store.pushU32(static_cast<uint32_t>(value));
        else
            store.pushU64(value);
    }

    void emitModRm(PagedStore& store, ModRmMode mod, uint8_t reg, uint8_t rm)
    {
        const auto value = getModRm(mod, reg, rm);
        store.pushU8(value);
    }

    void emitModRm(PagedStore& store, ModRmMode mod, MicroReg reg, uint8_t rm)
    {
        emitModRm(store, mod, encodeReg(reg), rm);
    }

    void emitModRm(PagedStore& store, uint8_t reg, MicroReg rm)
    {
        emitModRm(store, ModRmMode::Register, reg, encodeReg(rm));
    }

    void emitModRm(PagedStore& store, MicroReg reg, MicroReg memReg)
    {
        emitModRm(store, ModRmMode::Register, encodeReg(reg), encodeReg(memReg));
    }

    void emitModRm(PagedStore& store, uint64_t memOffset, uint8_t reg, MicroReg memReg)
    {
        const auto memX64 = microRegToX64Reg(memReg);

        // rbp/r13 cannot encode bare [base] with mod=00; rsp/r12 always require SIB.
        // Centralize those x64 quirks here so instruction encoders can request a
        // logical [base + offset] form without duplicating addressing edge cases.
        if (memOffset == 0 && memX64 != X64Reg::R13 && memX64 != X64Reg::Rbp)
        {
            if (memX64 == X64Reg::Rsp || memX64 == X64Reg::R12)
            {
                const auto modRm = getModRm(ModRmMode::Memory, reg, MODRM_RM_SIB);
                store.pushU8(modRm);
                emitSib(store, 0, MODRM_RM_SIB, encodeReg(memX64) & 0b111);
            }
            else
            {
                const auto modRm = getModRm(ModRmMode::Memory, reg, encodeReg(memX64));
                store.pushU8(modRm);
            }
        }
        else if (canEncodeSigned8(memOffset))
        {
            if (memX64 == X64Reg::Rsp || memX64 == X64Reg::R12)
            {
                const auto modRm = getModRm(ModRmMode::Displacement8, reg, MODRM_RM_SIB);
                store.pushU8(modRm);
                emitSib(store, 0, MODRM_RM_SIB, encodeReg(memX64) & 0b111);
            }
            else
            {
                const auto modRm = getModRm(ModRmMode::Displacement8, reg, encodeReg(memX64));
                store.pushU8(modRm);
            }

            emitValue(store, memOffset, MicroOpBits::B8);
        }
        else
        {
            if (memX64 == X64Reg::Rsp || memX64 == X64Reg::R12)
            {
                const auto modRm = getModRm(ModRmMode::Displacement32, reg, MODRM_RM_SIB);
                store.pushU8(modRm);
                emitSib(store, 0, MODRM_RM_SIB, encodeReg(memX64) & 0b111);
            }
            else
            {
                const auto modRm = getModRm(ModRmMode::Displacement32, reg, encodeReg(memX64));
                store.pushU8(modRm);
            }

            SWC_ASSERT(X64Immediate::canEncodeSigned32(memOffset));
            emitValue(store, memOffset, MicroOpBits::B32);
        }
    }

    void emitModRm(PagedStore& store, uint64_t memOffset, MicroReg reg, MicroReg memReg)
    {
        emitModRm(store, memOffset, encodeReg(reg), memReg);
    }

    // An instruction-pointer-relative operand addresses a constant, or a global living in the
    // proximity arena. Its displacement is left at zero and a Relative32 relocation fills in the
    // distance once both the code and the target have addresses; ModRM mode 00 with rm 101 is
    // what selects it, so the four bytes are mandatory even when the distance ends up small.
    // They precede an immediate where the instruction has one.
    void emitMemoryOperand(PagedStore& store, uint64_t memOffset, uint8_t reg, MicroReg memReg)
    {
        if (memReg.isInstructionPointer())
        {
            SWC_ASSERT(memOffset == 0);
            emitModRm(store, ModRmMode::Memory, reg, MODRM_RM_RIP);
            store.pushU32(0);
        }
        else
            emitModRm(store, memOffset, reg, memReg);
    }

    void emitMemoryOperand(PagedStore& store, uint64_t memOffset, MicroReg reg, MicroReg memReg)
    {
        emitMemoryOperand(store, memOffset, encodeReg(reg), memReg);
    }

    // The mandatory prefix of a scalar float move: F2 for a double, F3 for a float, none otherwise.
    uint8_t scalarFloatMovePrefix(MicroOpBits opBits)
    {
        return opBits == MicroOpBits::B64 ? 0xF2 : (opBits == MicroOpBits::B32 ? 0xF3 : 0);
    }

    // The mandatory prefix of a float operation: the packed-double prefix for a bitwise one on
    // doubles, otherwise the scalar double or float prefix.
    uint8_t floatArithmeticPrefix(MicroOpBits opBits, bool isBitwise)
    {
        if (isBitwise)
            return opBits == MicroOpBits::B64 ? 0x66 : 0;
        return opBits == MicroOpBits::B64 ? 0xF2 : 0xF3;
    }

    void emitSpecB8(PagedStore& store, uint8_t value, MicroOpBits opBits)
    {
        if (opBits == MicroOpBits::B8)
            store.pushU8(value & ~1);
        else
            store.pushU8(value);
    }

    uint8_t x64RegNumber(X64Reg reg)
    {
        return static_cast<uint8_t>((isExtendedReg(reg) ? 8 : 0) | encodeReg(reg));
    }

    // pp replaces the mandatory prefix byte the legacy encoding would have
    // emitted ahead of the 0F escape.
    uint8_t vexPrefixBits(uint8_t mandatoryPrefix)
    {
        switch (mandatoryPrefix)
        {
            case 0x66:
                return 0b01;
            case 0xF3:
                return 0b10;
            case 0xF2:
                return 0b11;
            default:
                return 0b00;
        }
    }

    // Opcode maps reachable through a VEX prefix; the value is the mmmmm field.
    constexpr uint8_t VEX_MAP_0F   = 1;
    constexpr uint8_t VEX_MAP_0F38 = 2;
    constexpr uint8_t VEX_MAP_0F3A = 3;

    // VEX prefix, normally 128-bit (L = 0), or 256-bit for a wide zero store, and
    // the opcode map named explicitly. The two-byte C5 form only exists for
    // the 0F map, so the other maps always take the three-byte form. The
    // R/X/B/vvvv fields are stored inverted, which is why every one of them
    // is written as its complement. Use Rax for src1 when vvvv is reserved.
    void emitVex(PagedStore& store, uint8_t mandatoryPrefix, uint8_t map, X64Reg dst, X64Reg src1, X64Reg src2, bool wide = false, bool extendedIndex = false, bool vector256 = false)
    {
        const uint8_t pp     = vexPrefixBits(mandatoryPrefix);
        const uint8_t vvvv   = static_cast<uint8_t>(~x64RegNumber(src1) & 0x0F);
        const bool    extDst = isExtendedReg(dst);
        const bool    extSrc = isExtendedReg(src2);

        if (map == VEX_MAP_0F && !extSrc && !wide && !extendedIndex)
        {
            store.pushU8(0xC5);
            store.pushU8(static_cast<uint8_t>((extDst ? 0 : 0x80) | (vvvv << 3) | (vector256 ? 4 : 0) | pp));
            return;
        }

        // Three-byte form: X covers the index, B the r/m register, and mmmmm
        // names the opcode map.
        store.pushU8(0xC4);
        store.pushU8(static_cast<uint8_t>((extDst ? 0 : 0x80) | (extendedIndex ? 0 : 0x40) | (extSrc ? 0 : 0x20) | map));
        store.pushU8(static_cast<uint8_t>((wide ? 0x80 : 0) | (vvvv << 3) | (vector256 ? 4 : 0) | pp));
    }

    enum class EvexVectorLength : uint8_t
    {
        Xmm = 0,
        Ymm = 1,
        Zmm = 2,
    };

    // With a register r/m operand, X encodes its fifth bit. For a memory operand
    // without an index, the base number fits in four bits and leaves X set.
    void emitEvex(PagedStore& store, uint8_t mandatoryPrefix, uint8_t map, uint8_t dst, uint8_t src1, uint8_t src2, EvexVectorLength length, bool wide = false)
    {
        const uint8_t pp     = vexPrefixBits(mandatoryPrefix);
        const uint8_t vvvv   = static_cast<uint8_t>(~src1 & 0x0F);
        const uint8_t r      = dst & 0x08 ? 0 : 0x80;
        const uint8_t x      = src2 & 0x10 ? 0 : 0x40;
        const uint8_t b      = src2 & 0x08 ? 0 : 0x20;
        const uint8_t rPrime = dst & 0x10 ? 0 : 0x10;
        const uint8_t vPrime = src1 & 0x10 ? 0 : 0x08;
        const uint8_t w      = wide ? 0x80 : 0;

        store.pushU8(0x62);
        store.pushU8(static_cast<uint8_t>(r | x | b | rPrime | map));
        store.pushU8(static_cast<uint8_t>(w | (vvvv << 3) | 0x04 | pp));
        store.pushU8(static_cast<uint8_t>((static_cast<uint8_t>(length) << 5) | vPrime));
    }

    void emitEvex(PagedStore& store, uint8_t mandatoryPrefix, uint8_t map, X64Reg dst, X64Reg src1, X64Reg src2, EvexVectorLength length, bool wide = false)
    {
        emitEvex(store, mandatoryPrefix, map, x64RegNumber(dst), x64RegNumber(src1), x64RegNumber(src2), length, wide);
    }

    struct VecOpEncoding
    {
        uint8_t map;
        uint8_t prefix;
        uint8_t opcode;
    };

    // Opcode selection for the packed forms whose ModRM carries plain
    // registers. Two- and three-operand Micro forms share VEX encoding. Immediate
    // shifts use vecShiftImmEncoding because ModRM.reg holds an opcode extension.
    VecOpEncoding vecOpEncoding(MicroOp op)
    {
        switch (op)
        {
            case MicroOp::VecAdd8: return {VEX_MAP_0F, 0x66, 0xFC};
            case MicroOp::VecAdd16: return {VEX_MAP_0F, 0x66, 0xFD};
            case MicroOp::VecAdd32: return {VEX_MAP_0F, 0x66, 0xFE};
            case MicroOp::VecAdd64: return {VEX_MAP_0F, 0x66, 0xD4};

            case MicroOp::VecSub8: return {VEX_MAP_0F, 0x66, 0xF8};
            case MicroOp::VecSub16: return {VEX_MAP_0F, 0x66, 0xF9};
            case MicroOp::VecSub32: return {VEX_MAP_0F, 0x66, 0xFA};
            case MicroOp::VecSub64: return {VEX_MAP_0F, 0x66, 0xFB};

            case MicroOp::VecMul16: return {VEX_MAP_0F, 0x66, 0xD5};
            case MicroOp::VecMul32: return {VEX_MAP_0F38, 0x66, 0x40};
            case MicroOp::VecMulHiS16: return {VEX_MAP_0F, 0x66, 0xE5};
            case MicroOp::VecMulHiU16: return {VEX_MAP_0F, 0x66, 0xE4};
            case MicroOp::VecMulS32Wide: return {VEX_MAP_0F38, 0x66, 0x28};
            case MicroOp::VecMulU32Wide: return {VEX_MAP_0F, 0x66, 0xF4};

            case MicroOp::VecSatAddS8: return {VEX_MAP_0F, 0x66, 0xEC};
            case MicroOp::VecSatAddS16: return {VEX_MAP_0F, 0x66, 0xED};
            case MicroOp::VecSatAddU8: return {VEX_MAP_0F, 0x66, 0xDC};
            case MicroOp::VecSatAddU16: return {VEX_MAP_0F, 0x66, 0xDD};
            case MicroOp::VecSatSubS8: return {VEX_MAP_0F, 0x66, 0xE8};
            case MicroOp::VecSatSubS16: return {VEX_MAP_0F, 0x66, 0xE9};
            case MicroOp::VecSatSubU8: return {VEX_MAP_0F, 0x66, 0xD8};
            case MicroOp::VecSatSubU16: return {VEX_MAP_0F, 0x66, 0xD9};
            case MicroOp::VecAvgU8: return {VEX_MAP_0F, 0x66, 0xE0};
            case MicroOp::VecAvgU16: return {VEX_MAP_0F, 0x66, 0xE3};
            case MicroOp::VecMaddS16: return {VEX_MAP_0F, 0x66, 0xF5};
            case MicroOp::VecMaddUBS16: return {VEX_MAP_0F38, 0x66, 0x04};
            case MicroOp::VecSadU8: return {VEX_MAP_0F, 0x66, 0xF6};
            case MicroOp::VecAnd: return {VEX_MAP_0F, 0x66, 0xDB};
            case MicroOp::VecAndNot: return {VEX_MAP_0F, 0x66, 0xDF};
            case MicroOp::VecOr: return {VEX_MAP_0F, 0x66, 0xEB};
            case MicroOp::VecXor: return {VEX_MAP_0F, 0x66, 0xEF};

            case MicroOp::VecMinS8: return {VEX_MAP_0F38, 0x66, 0x38};
            case MicroOp::VecMinS16: return {VEX_MAP_0F, 0x66, 0xEA};
            case MicroOp::VecMinS32: return {VEX_MAP_0F38, 0x66, 0x39};
            case MicroOp::VecMinU8: return {VEX_MAP_0F, 0x66, 0xDA};
            case MicroOp::VecMinU16: return {VEX_MAP_0F38, 0x66, 0x3A};
            case MicroOp::VecMinU32: return {VEX_MAP_0F38, 0x66, 0x3B};
            case MicroOp::VecMaxS8: return {VEX_MAP_0F38, 0x66, 0x3C};
            case MicroOp::VecMaxS16: return {VEX_MAP_0F, 0x66, 0xEE};
            case MicroOp::VecMaxS32: return {VEX_MAP_0F38, 0x66, 0x3D};
            case MicroOp::VecMaxU8: return {VEX_MAP_0F, 0x66, 0xDE};
            case MicroOp::VecMaxU16: return {VEX_MAP_0F38, 0x66, 0x3E};
            case MicroOp::VecMaxU32: return {VEX_MAP_0F38, 0x66, 0x3F};

            case MicroOp::VecCmpEq8: return {VEX_MAP_0F, 0x66, 0x74};
            case MicroOp::VecCmpEq16: return {VEX_MAP_0F, 0x66, 0x75};
            case MicroOp::VecCmpEq32: return {VEX_MAP_0F, 0x66, 0x76};
            case MicroOp::VecCmpEq64: return {VEX_MAP_0F38, 0x66, 0x29};
            case MicroOp::VecCmpGtS8: return {VEX_MAP_0F, 0x66, 0x64};
            case MicroOp::VecCmpGtS16: return {VEX_MAP_0F, 0x66, 0x65};
            case MicroOp::VecCmpGtS32: return {VEX_MAP_0F, 0x66, 0x66};
            case MicroOp::VecCmpGtS64: return {VEX_MAP_0F38, 0x66, 0x37};

            case MicroOp::VecPackSS16: return {VEX_MAP_0F, 0x66, 0x63};
            case MicroOp::VecPackSS32: return {VEX_MAP_0F, 0x66, 0x6B};
            case MicroOp::VecPackUS16: return {VEX_MAP_0F, 0x66, 0x67};
            case MicroOp::VecPackUS32: return {VEX_MAP_0F38, 0x66, 0x2B};

            case MicroOp::VecUnpackLo8: return {VEX_MAP_0F, 0x66, 0x60};
            case MicroOp::VecUnpackLo16: return {VEX_MAP_0F, 0x66, 0x61};
            case MicroOp::VecUnpackLo32: return {VEX_MAP_0F, 0x66, 0x62};
            case MicroOp::VecUnpackLo64: return {VEX_MAP_0F, 0x66, 0x6C};
            case MicroOp::VecUnpackHi8: return {VEX_MAP_0F, 0x66, 0x68};
            case MicroOp::VecUnpackHi16: return {VEX_MAP_0F, 0x66, 0x69};
            case MicroOp::VecUnpackHi32: return {VEX_MAP_0F, 0x66, 0x6A};
            case MicroOp::VecUnpackHi64: return {VEX_MAP_0F, 0x66, 0x6D};

            case MicroOp::VecPermB: return {VEX_MAP_0F38, 0x66, 0x00};
            case MicroOp::VecPermD32: return {VEX_MAP_0F38, 0x66, 0x36};
            case MicroOp::VecPermute128: return {VEX_MAP_0F3A, 0x66, 0x46};
            case MicroOp::VecBlend32: return {VEX_MAP_0F3A, 0x66, 0x02};
            case MicroOp::VecBroadcast32: return {VEX_MAP_0F38, 0x66, 0x58};
            case MicroOp::VecBroadcast64: return {VEX_MAP_0F38, 0x66, 0x59};
            case MicroOp::VecBlendVB: return {VEX_MAP_0F3A, 0x66, 0x4C};

            case MicroOp::VecAddF32: return {VEX_MAP_0F, 0x00, 0x58};
            case MicroOp::VecAddF64: return {VEX_MAP_0F, 0x66, 0x58};
            case MicroOp::VecSubF32: return {VEX_MAP_0F, 0x00, 0x5C};
            case MicroOp::VecSubF64: return {VEX_MAP_0F, 0x66, 0x5C};
            case MicroOp::VecMulF32: return {VEX_MAP_0F, 0x00, 0x59};
            case MicroOp::VecMulF64: return {VEX_MAP_0F, 0x66, 0x59};
            case MicroOp::VecDivF32: return {VEX_MAP_0F, 0x00, 0x5E};
            case MicroOp::VecDivF64: return {VEX_MAP_0F, 0x66, 0x5E};
            case MicroOp::VecMinF32: return {VEX_MAP_0F, 0x00, 0x5D};
            case MicroOp::VecMinF64: return {VEX_MAP_0F, 0x66, 0x5D};
            case MicroOp::VecMaxF32: return {VEX_MAP_0F, 0x00, 0x5F};
            case MicroOp::VecMaxF64: return {VEX_MAP_0F, 0x66, 0x5F};

            case MicroOp::VecAesEncryptRound: return {VEX_MAP_0F38, 0x66, 0xDC};
            case MicroOp::VecAesEncryptLastRound: return {VEX_MAP_0F38, 0x66, 0xDD};
            case MicroOp::VecAesDecryptRound: return {VEX_MAP_0F38, 0x66, 0xDE};
            case MicroOp::VecAesDecryptLastRound: return {VEX_MAP_0F38, 0x66, 0xDF};
            case MicroOp::VecAesInverseMixColumns: return {VEX_MAP_0F38, 0x66, 0xDB};

            case MicroOp::VecAbsS8: return {VEX_MAP_0F38, 0x66, 0x1C};
            case MicroOp::VecAbsS16: return {VEX_MAP_0F38, 0x66, 0x1D};
            case MicroOp::VecAbsS32: return {VEX_MAP_0F38, 0x66, 0x1E};

            case MicroOp::VecWidenLoS8: return {VEX_MAP_0F38, 0x66, 0x20};
            case MicroOp::VecWidenLoS16: return {VEX_MAP_0F38, 0x66, 0x23};
            case MicroOp::VecWidenLoS32: return {VEX_MAP_0F38, 0x66, 0x25};
            case MicroOp::VecWidenLoU8: return {VEX_MAP_0F38, 0x66, 0x30};
            case MicroOp::VecWidenLoU16: return {VEX_MAP_0F38, 0x66, 0x33};
            case MicroOp::VecWidenLoU32: return {VEX_MAP_0F38, 0x66, 0x35};

            case MicroOp::VecSqrtF32: return {VEX_MAP_0F, 0x00, 0x51};
            case MicroOp::VecSqrtF64: return {VEX_MAP_0F, 0x66, 0x51};

            case MicroOp::VecTruncF32ToS32: return {VEX_MAP_0F, 0xF3, 0x5B};

            case MicroOp::VecMoveMaskB: return {VEX_MAP_0F, 0x66, 0xD7};
            case MicroOp::VecMoveMaskF32: return {VEX_MAP_0F, 0x00, 0x50};
            case MicroOp::VecMoveMaskF64: return {VEX_MAP_0F, 0x66, 0x50};

            case MicroOp::VecRoundF32: return {VEX_MAP_0F3A, 0x66, 0x08};
            case MicroOp::VecRoundF64: return {VEX_MAP_0F3A, 0x66, 0x09};

            case MicroOp::VecCmpF32: return {VEX_MAP_0F, 0x00, 0xC2};
            case MicroOp::VecCmpF64: return {VEX_MAP_0F, 0x66, 0xC2};

            case MicroOp::VecShufF32: return {VEX_MAP_0F, 0x00, 0xC6};
            case MicroOp::VecAlignR: return {VEX_MAP_0F3A, 0x66, 0x0F};
            case MicroOp::VecClmul: return {VEX_MAP_0F3A, 0x66, 0x44};

            case MicroOp::VecShiftLeftV16: return {VEX_MAP_0F, 0x66, 0xF1};
            case MicroOp::VecShiftLeftV32: return {VEX_MAP_0F, 0x66, 0xF2};
            case MicroOp::VecShiftLeftV64: return {VEX_MAP_0F, 0x66, 0xF3};

            case MicroOp::VecShiftRightV16: return {VEX_MAP_0F, 0x66, 0xD1};
            case MicroOp::VecShiftRightV32: return {VEX_MAP_0F, 0x66, 0xD2};
            case MicroOp::VecShiftRightV64: return {VEX_MAP_0F, 0x66, 0xD3};

            case MicroOp::VecShiftRightAV16: return {VEX_MAP_0F, 0x66, 0xE1};
            case MicroOp::VecShiftRightAV32: return {VEX_MAP_0F, 0x66, 0xE2};

            case MicroOp::VecInsert8: return {VEX_MAP_0F3A, 0x66, 0x20};
            case MicroOp::VecInsert16: return {VEX_MAP_0F, 0x66, 0xC4};
            case MicroOp::VecInsert32: return {VEX_MAP_0F3A, 0x66, 0x22};
            case MicroOp::VecInsert64: return {VEX_MAP_0F3A, 0x66, 0x22};

            default:
                SWC_INTERNAL_ERROR();
        }

        return {};
    }

    // The packed shift-by-immediate group: the opcode byte names the lane
    // width, the operation rides in ModRM.reg as an opcode extension.
    bool vecShiftImmEncoding(MicroOp op, uint8_t& outOpcode, uint8_t& outModRmReg)
    {
        switch (op)
        {
            case MicroOp::VecShiftLeft16:
                outOpcode   = 0x71;
                outModRmReg = MODRM_REG_6;
                return true;
            case MicroOp::VecShiftRight16:
                outOpcode   = 0x71;
                outModRmReg = MODRM_REG_2;
                return true;
            case MicroOp::VecShiftRightA16:
                outOpcode   = 0x71;
                outModRmReg = MODRM_REG_4;
                return true;
            case MicroOp::VecShiftLeft32:
                outOpcode   = 0x72;
                outModRmReg = MODRM_REG_6;
                return true;
            case MicroOp::VecShiftRight32:
                outOpcode   = 0x72;
                outModRmReg = MODRM_REG_2;
                return true;
            case MicroOp::VecShiftRightA32:
                outOpcode   = 0x72;
                outModRmReg = MODRM_REG_4;
                return true;
            case MicroOp::VecShiftLeft64:
                outOpcode   = 0x73;
                outModRmReg = MODRM_REG_6;
                return true;
            case MicroOp::VecShiftRight64:
                outOpcode   = 0x73;
                outModRmReg = MODRM_REG_2;
                return true;
            case MicroOp::VecShiftLeftBytes:
                outOpcode   = 0x73;
                outModRmReg = MODRM_REG_7;
                return true;
            case MicroOp::VecShiftRightBytes:
                outOpcode   = 0x73;
                outModRmReg = MODRM_REG_3;
                return true;
            default:
                return false;
        }
    }

    uint8_t getX64OpCode(MicroOp op)
    {
        switch (op)
        {
            case MicroOp::Add:
                return 0x01;
            case MicroOp::Or:
                return 0x09;
            case MicroOp::And:
                return 0x21;
            case MicroOp::Subtract:
                return 0x29;
            case MicroOp::ConvertIntToFloat:
            case MicroOp::ConvertInt64ToFloat32:
            case MicroOp::ConvertInt32ToFloat64:
                return 0x2A;
            case MicroOp::ConvertUIntToFloat64:
                return 0x2B;
            case MicroOp::ConvertFloatToInt:
                return 0x2C;
            case MicroOp::Xor:
                return 0x31;
            case MicroOp::Compare:
                return 0x39;
            case MicroOp::FloatSqrt:
                return 0x51;
            case MicroOp::FloatAnd:
                return 0x54;
            case MicroOp::FloatXor:
                return 0x57;
            case MicroOp::FloatAdd:
                return 0x58;
            case MicroOp::FloatMultiply:
                return 0x59;
            case MicroOp::FloatRound:
                return 0x0A;
            case MicroOp::ConvertFloatToFloat:
                return 0x5A;
            case MicroOp::FloatSubtract:
                return 0x5C;
            case MicroOp::FloatMin:
                return 0x5D;
            case MicroOp::FloatDivide:
                return 0x5E;
            case MicroOp::FloatMax:
                return 0x5F;
            case MicroOp::MoveSignExtend:
                return 0x63;
            case MicroOp::Test:
                return 0x85;
            case MicroOp::Exchange:
                return 0x87;
            case MicroOp::Move:
                return 0x8B;
            case MicroOp::LoadEffectiveAddress:
                return 0x8D;
            case MicroOp::Negate:
                return 0x9F;
            case MicroOp::ByteSwap:
                return 0xB0;
            case MicroOp::PopCount:
                return 0xB8;
            case MicroOp::BitScanForward:
            case MicroOp::TrailingZeroCount:
                return 0xBC;
            case MicroOp::BitScanReverse:
            case MicroOp::LeadingZeroCount:
                return 0xBD;
            case MicroOp::MultiplyUnsigned:
                return 0xC0;
            case MicroOp::MultiplySigned:
                return 0xC1;
            case MicroOp::RotateLeft:
                return 0xC7;
            case MicroOp::RotateRight:
                return 0xC8;
            case MicroOp::ShiftLeft:
                return 0xE0;
            case MicroOp::ShiftRight:
                return 0xE8;
            case MicroOp::ShiftArithmeticLeft:
                return 0xF0;
            case MicroOp::DivideUnsigned:
                return 0xF1;
            case MicroOp::ModuloUnsigned:
                return 0xF3;
            case MicroOp::BitwiseNot:
                return 0xF7;
            case MicroOp::ShiftArithmeticRight:
                return 0xF8;
            case MicroOp::DivideSigned:
                return 0xF9;
            case MicroOp::CompareExchange:
                return 0xFA;
            case MicroOp::ModuloSigned:
                return 0xFB;
            case MicroOp::MultiplyAdd:
                return 0xFC;
            default:
                SWC_UNREACHABLE();
        }
    }

    uint8_t getX64RegMemOpCode(MicroOp op)
    {
        switch (op)
        {
            case MicroOp::Add:
            case MicroOp::And:
            case MicroOp::Or:
            case MicroOp::Subtract:
            case MicroOp::Xor:
            case MicroOp::Compare:
                return getX64OpCode(op) + 2;
            case MicroOp::Move:
                return getX64OpCode(op) - 2;
            default:
                SWC_UNREACHABLE();
        }
    }

    void emitCpuOp(PagedStore& store, MicroOp op)
    {
        store.pushU8(getX64OpCode(op));
    }

    void emitCpuOp(PagedStore& store, uint8_t op)
    {
        store.pushU8(op);
    }

    void emitCpuOp(PagedStore& store, uint8_t op, MicroReg reg)
    {
        store.pushU8(op | (encodeReg(reg) & 0b111));
    }

    void emitSpecCpuOp(PagedStore& store, MicroOp op, MicroOpBits opBits)
    {
        emitSpecB8(store, getX64OpCode(op), opBits);
    }

    void emitSpecCpuOp(PagedStore& store, uint8_t op, MicroOpBits opBits)
    {
        emitSpecB8(store, op, opBits);
    }

    template<ModRmMode Mode>
    SWC_FORCE_INLINE void emitImmediateOperand(PagedStore& store, MicroReg reg, uint64_t memOffset, uint8_t group)
    {
        if constexpr (Mode == ModRmMode::Memory)
            emitMemoryOperand(store, memOffset, group, reg);
        else
            emitModRm(store, group, reg);
    }

    template<ModRmMode Mode>
    SWC_FORCE_INLINE void emitGroup1Immediate(PagedStore& store, MicroReg reg, uint64_t memOffset, uint64_t value, MicroOpBits opBits, uint8_t group)
    {
        if (opBits == MicroOpBits::B8)
        {
            emitRex(store, opBits, MicroReg{}, reg);
            emitCpuOp(store, 0x80);
            emitImmediateOperand<Mode>(store, reg, memOffset, group);
            emitValue(store, value, MicroOpBits::B8);
        }
        else if (canEncode8(value, opBits))
        {
            emitRex(store, opBits, MicroReg{}, reg);
            emitCpuOp(store, 0x83);
            emitImmediateOperand<Mode>(store, reg, memOffset, group);
            emitValue(store, value, MicroOpBits::B8);
        }
        else if (canEncodeOpImmediate(value, opBits))
        {
            emitRex(store, opBits, MicroReg{}, reg);
            emitCpuOp(store, 0x81);
            emitImmediateOperand<Mode>(store, reg, memOffset, group);
            emitValue(store, value, std::min(opBits, MicroOpBits::B32));
        }
        else
        {
            SWC_INTERNAL_ERROR();
        }
    }

    template<ModRmMode Mode>
    SWC_FORCE_INLINE void emitShiftImmediate(PagedStore& store, MicroReg reg, uint64_t memOffset, uint64_t value, MicroOpBits opBits, uint8_t group)
    {
        if constexpr (Mode == ModRmMode::Register)
            SWC_ASSERT(value <= 0x7F);
        if (value == 1)
        {
            emitRex(store, opBits, MicroReg{}, reg);
            emitSpecCpuOp(store, 0xD1, opBits);
            emitImmediateOperand<Mode>(store, reg, memOffset, group);
        }
        else
        {
            if constexpr (Mode == ModRmMode::Memory)
                SWC_ASSERT(value <= 0x7F);
            emitRex(store, opBits, MicroReg{}, reg);
            emitSpecCpuOp(store, 0xC1, opBits);
            emitImmediateOperand<Mode>(store, reg, memOffset, group);
            emitValue(store, std::min(static_cast<uint32_t>(value), getNumBits(opBits) - 1), MicroOpBits::B8);
        }
    }
}

// ============================================================================

std::string X64Encoder::formatRegisterName(MicroReg reg) const
{
    if (!reg.isValid())
        return "inv";

    if (reg.isNoBase())
        return "nobase";

    if (reg.isVirtualInt())
        return std::format("v{}", reg.index());
    if (reg.isVirtualFloat())
        return std::format("vf{}", reg.index());

    if (reg.isInt() || reg.isFloat() || reg.isInstructionPointer())
        return std::string(x64RegName(microRegToX64Reg(reg)));

    return std::format("reg#{}", reg.packed);
}

X64Encoder::X64Encoder(TaskContext& ctx) :
    Encoder(ctx),
    unwind_(X64Unwind::create(ctx.compiler().cmdLine().targetOs)),
    unwindTargetOs_(ctx.compiler().cmdLine().targetOs)
{
}

void X64Encoder::enableHostUnwind()
{
    if (unwindTargetOs_ != hostTargetOs() && !hostUnwind_)
        hostUnwind_ = X64Unwind::create(hostTargetOs());
}

void X64Encoder::reset(TaskContext& ctx)
{
    // The tracker is the target's; a job for another target gets another one.
    const Runtime::TargetOs targetOs = ctx.compiler().cmdLine().targetOs;
    if (targetOs != unwindTargetOs_)
    {
        unwind_         = X64Unwind::create(targetOs);
        unwindTargetOs_ = targetOs;
        hostUnwind_.reset();
    }

    Encoder::reset(ctx);
}

void X64Encoder::resetCode()
{
    Encoder::resetCode();
    tlsAccesses_.clear();
    unwind_->reset();
    if (hostUnwind_)
        hostUnwind_->reset();
}

void X64Encoder::prepareUnwind(MicroBuilder& builder, const CallConvKind callConv)
{
    unwind_->prepare(builder, callConv, this);
    if (hostUnwind_)
        hostUnwind_->prepare(builder, callConv, this);
}

void X64Encoder::buildUnwindInfo(ByteArray& outUnwindInfo) const
{
    SWC_ASSERT(unwind_);
    unwind_->buildInfo(outUnwindInfo, size());
}

void X64Encoder::buildHostUnwindInfo(ByteArray& outUnwindInfo) const
{
    outUnwindInfo.clear();
    if (hostUnwind_)
        hostUnwind_->buildInfo(outUnwindInfo, size());
}

void X64Encoder::setUnwindFrameRegister(const MicroReg reg)
{
    SWC_ASSERT(unwind_);
    unwind_->setFrameRegister(reg);
    if (hostUnwind_)
        hostUnwind_->setFrameRegister(reg);
}

void X64Encoder::onInstructionEncoded(const MicroInstr& inst, const MicroInstrOperand* ops, const uint32_t codeStartOffset, const uint32_t codeEndOffset)
{
    SWC_ASSERT(unwind_);
    unwind_->onInstructionEncoded(inst, ops, codeStartOffset, codeEndOffset);
    if (hostUnwind_)
        hostUnwind_->onInstructionEncoded(inst, ops, codeStartOffset, codeEndOffset);
}

// ============================================================================

void X64Encoder::updateRegUseDef(const MicroInstr& inst, const MicroInstrOperand* ops, MicroInstrUseDef& info) const
{
    if (inst.op == MicroInstrOpcode::CpuId)
    {
        info.addUseDef(x64RegToMicroReg(X64Reg::Rax));
        info.addDef(x64RegToMicroReg(X64Reg::Rbx));
        info.addUseDef(x64RegToMicroReg(X64Reg::Rcx));
        info.addDef(x64RegToMicroReg(X64Reg::Rdx));
        return;
    }

    if (inst.op == MicroInstrOpcode::XGetBv)
    {
        info.addUse(x64RegToMicroReg(X64Reg::Rcx));
        info.addDef(x64RegToMicroReg(X64Reg::Rax));
        info.addDef(x64RegToMicroReg(X64Reg::Rdx));
        return;
    }

    if (!ops)
        return;

    if (inst.op == MicroInstrOpcode::VecClmulXorPair || inst.op == MicroInstrOpcode::VecClmulXorQuad)
    {
        info.addDef(x64RegToMicroReg(X64Reg::Xmm0));
        info.addDef(x64RegToMicroReg(X64Reg::Xmm1));
        info.addDef(x64RegToMicroReg(X64Reg::Xmm2));
        return;
    }

    if (inst.op == MicroInstrOpcode::VecClmulXorQuadRun || inst.op == MicroInstrOpcode::VecWeightedByteSums)
    {
        if (inst.op == MicroInstrOpcode::VecWeightedByteSums)
            info.addUse(x64RegToMicroReg(X64Reg::R8));
        info.addDef(x64RegToMicroReg(X64Reg::R10));
        info.addDef(x64RegToMicroReg(X64Reg::R11));
        for (uint8_t reg = 0; reg < 6; ++reg)
            info.addDef(MicroReg::floatReg(reg));
        return;
    }

    if (inst.op == MicroInstrOpcode::VecCarrylessProductSum16)
    {
        info.addUse(MicroReg::floatReg(6));
        for (uint8_t reg = 0; reg < 7; ++reg)
            info.addDef(MicroReg::floatReg(reg));
        return;
    }

    if (inst.op == MicroInstrOpcode::VecGatherS32)
    {
        // VPGATHERDD destroys its mask. XMM15 is a late encoder scratch, and
        // announcing the clobber makes register allocation preserve any live value.
        info.addDef(x64RegToMicroReg(X64Reg::Xmm15));
        return;
    }

    switch (inst.op)
    {
        case MicroInstrOpcode::SetCondReg:
            // SETcc replaces only the low byte. Physical liveness must keep
            // the previous upper bits, including a preceding full clear.
            if (ops[0].reg.isInt())
                info.addUse(ops[0].reg);
            return;

        case MicroInstrOpcode::Push:
        case MicroInstrOpcode::Pop:
            info.addUseDef(stackPointerReg());
            return;

        default:
            break;
    }

    auto microOp             = MicroOp::Add;
    bool shiftUsesFixedCount = false;
    switch (inst.op)
    {
        case MicroInstrOpcode::OpBinaryRegReg:
        case MicroInstrOpcode::OpBinaryRegMem:
        case MicroInstrOpcode::OpBinaryMemReg:
            microOp = ops[3].microOp;
            break;
        case MicroInstrOpcode::OpBinaryAmcMemReg:
            microOp = ops[7].microOp;
            break;
        case MicroInstrOpcode::OpBinaryRegImm:
        case MicroInstrOpcode::OpBinaryMemImm:
            microOp = ops[2].microOp;
            break;
        default:
            return;
    }

    if (microOp == MicroOp::RotateLeft ||
        microOp == MicroOp::RotateRight ||
        microOp == MicroOp::ShiftArithmeticLeft ||
        microOp == MicroOp::ShiftArithmeticRight ||
        microOp == MicroOp::ShiftLeft ||
        microOp == MicroOp::ShiftRight)
    {
        const MicroReg rcxReg = x64RegToMicroReg(X64Reg::Rcx);
        if (inst.op == MicroInstrOpcode::OpBinaryRegReg)
            shiftUsesFixedCount = ops[1].reg == rcxReg;
        else if (inst.op == MicroInstrOpcode::OpBinaryMemReg)
            shiftUsesFixedCount = ops[1].reg == rcxReg;
        else if (inst.op == MicroInstrOpcode::OpBinaryAmcMemReg)
            shiftUsesFixedCount = ops[2].reg == rcxReg;
    }

    switch (microOp)
    {
        case MicroOp::RotateLeft:
        case MicroOp::RotateRight:
        case MicroOp::ShiftArithmeticLeft:
        case MicroOp::ShiftArithmeticRight:
        case MicroOp::ShiftLeft:
        case MicroOp::ShiftRight:
            if (shiftUsesFixedCount)
                info.addUse(x64RegToMicroReg(X64Reg::Rcx));
            break;
        case MicroOp::VecSha256Rounds2:
            info.addUse(x64RegToMicroReg(X64Reg::Xmm0));
            break;
        case MicroOp::MultiplySigned:
        {
            // B8 signed multiply uses one-operand IMUL (no two-operand 8-bit form exists),
            // which requires RAX and clobbers RDX, like MultiplyUnsigned.
            const MicroOpBits opBits = (inst.op == MicroInstrOpcode::OpBinaryRegImm || inst.op == MicroInstrOpcode::OpBinaryMemImm) ? ops[1].opBits : ops[2].opBits;
            if (opBits == MicroOpBits::B8)
            {
                info.addUseDef(x64RegToMicroReg(X64Reg::Rax));
                info.addDef(x64RegToMicroReg(X64Reg::Rdx));
            }
            break;
        }
        case MicroOp::MultiplyUnsigned:
        case MicroOp::MultiplyWideSigned:
        case MicroOp::MultiplyWideUnsigned:
        case MicroOp::MultiplyHighSigned:
        case MicroOp::MultiplyHighUnsigned:
            info.addUseDef(x64RegToMicroReg(X64Reg::Rax));
            info.addDef(x64RegToMicroReg(X64Reg::Rdx));
            break;
        case MicroOp::DivideUnsigned:
        case MicroOp::ModuloUnsigned:
        case MicroOp::DivideSigned:
        case MicroOp::ModuloSigned:
            info.addUseDef(x64RegToMicroReg(X64Reg::Rax));
            info.addUseDef(x64RegToMicroReg(X64Reg::Rdx));
            break;
        default:
            break;
    }
}

bool X64Encoder::queryConformanceIssue(MicroConformanceIssue& outIssue, const MicroInstr& inst, const MicroInstrOperand* ops) const
{
    outIssue = {};
    if (!ops)
        return false;

    // Contract with Legalize: every issue reported here must be rewritten before byte
    // emission. The encode* functions can then assume remaining instruction forms are
    // representable on x64.
    ///////////////////////////////////////////
    if (inst.op == MicroInstrOpcode::OpBinaryRegReg)
    {
        const MicroOp op = ops[3].microOp;

        if (isScalarShiftOp(op))
        {
            const MicroReg rcxReg = x64RegToMicroReg(X64Reg::Rcx);
            if (ops[1].reg != rcxReg)
            {
                outIssue.kind         = MicroConformanceIssueKind::RewriteRegRegOperandToFixedReg;
                outIssue.operandIndex = 1;
                outIssue.requiredReg  = rcxReg;
                return true;
            }
        }

        if ((op == MicroOp::MultiplyHighUnsigned || op == MicroOp::MultiplyHighSigned) &&
            (ops[2].opBits == MicroOpBits::B32 || ops[2].opBits == MicroOpBits::B64))
        {
            // Expose MUL/IMUL's high output to allocation instead of hiding an RDX-to-RAX
            // copy inside emission. This runs after scalar strength reduction.
            outIssue.kind          = MicroConformanceIssueKind::RewriteRegRegOperandToFixedReg;
            outIssue.operandIndex  = 0;
            outIssue.requiredReg   = x64RegToMicroReg(X64Reg::Rax);
            outIssue.resultReg     = x64RegToMicroReg(X64Reg::Rdx);
            outIssue.replacementOp = op == MicroOp::MultiplyHighSigned ? MicroOp::MultiplyWideSigned : MicroOp::MultiplyUnsigned;
            return true;
        }

        const bool isB8SignedMul = op == MicroOp::MultiplySigned && ops[2].opBits == MicroOpBits::B8;
        if (op == MicroOp::MultiplyUnsigned || op == MicroOp::MultiplyWideSigned || op == MicroOp::MultiplyWideUnsigned ||
            isB8SignedMul ||
            op == MicroOp::MultiplyHighSigned ||
            op == MicroOp::MultiplyHighUnsigned ||
            op == MicroOp::DivideUnsigned ||
            op == MicroOp::DivideSigned ||
            op == MicroOp::ModuloUnsigned ||
            op == MicroOp::ModuloSigned)
        {
            const MicroReg raxReg = x64RegToMicroReg(X64Reg::Rax);
            const MicroReg rdxReg = x64RegToMicroReg(X64Reg::Rdx);
            if (ops[0].reg != raxReg)
            {
                outIssue.kind         = MicroConformanceIssueKind::RewriteRegRegOperandToFixedReg;
                outIssue.operandIndex = 0;
                outIssue.requiredReg  = raxReg;
                return true;
            }

            if ((op == MicroOp::DivideUnsigned ||
                 op == MicroOp::DivideSigned ||
                 op == MicroOp::ModuloUnsigned ||
                 op == MicroOp::ModuloSigned) &&
                ops[1].reg == rdxReg)
            {
                outIssue.kind         = MicroConformanceIssueKind::RewriteRegRegOperandAwayFromFixedReg;
                outIssue.operandIndex = 1;
                outIssue.forbiddenReg = rdxReg;
                return true;
            }
        }
    }

    ///////////////////////////////////////////
    if (inst.op == MicroInstrOpcode::OpBinaryRegMem)
    {
        const MicroOp op = ops[3].microOp;

        if (requireStandardIntOpBits(outIssue, ops[2].opBits, 2))
            return true;

        const bool isB8SignedMul = op == MicroOp::MultiplySigned && ops[2].opBits == MicroOpBits::B8;
        if (op == MicroOp::MultiplyUnsigned || isB8SignedMul)
        {
            const MicroReg raxReg = x64RegToMicroReg(X64Reg::Rax);
            if (ops[0].reg != raxReg)
            {
                outIssue.kind         = MicroConformanceIssueKind::RewriteRegRegOperandToFixedReg;
                outIssue.operandIndex = 0;
                outIssue.requiredReg  = raxReg;
                return true;
            }
        }
    }

    ///////////////////////////////////////////
    if (inst.op == MicroInstrOpcode::OpBinaryRegAmcMem)
        return requireStandardIntOpBits(outIssue, ops[3].opBits, 3);

    if (inst.op == MicroInstrOpcode::OpBinaryAmcMemReg)
    {
        if (requireStandardIntOpBits(outIssue, ops[4].opBits, 4))
            return true;
        SWC_ASSERT(supportsOpBinaryMemReg(ops[7].microOp));
        if (isScalarShiftOp(ops[7].microOp))
        {
            const MicroReg rcxReg = x64RegToMicroReg(X64Reg::Rcx);
            if (ops[2].reg != rcxReg)
            {
                outIssue.kind         = MicroConformanceIssueKind::RewriteRegRegOperandToFixedReg;
                outIssue.operandIndex = 2;
                outIssue.requiredReg  = rcxReg;
                return true;
            }
        }
    }

    if (inst.op == MicroInstrOpcode::OpUnaryAmcMem)
        return requireStandardIntOpBits(outIssue, ops[4].opBits, 4);

    if (inst.op == MicroInstrOpcode::CmpAmcReg)
        return requireStandardIntOpBits(outIssue, ops[4].opBits, 4);

    if (inst.op == MicroInstrOpcode::OpBinaryAmcMemImm)
    {
        if (requireStandardIntOpBits(outIssue, ops[2].opBits, 2))
            return true;
        const bool shiftImmediate = isScalarShiftOp(ops[7].microOp);
        if (!supportsOpBinaryMemImm(ops[7].microOp) ||
            (shiftImmediate ? ops[6].hasWideImmediateValue() || ops[6].valueU64 > 0x7F : !immediateFitsOperand(ops[6], ops[2].opBits)))
        {
            outIssue.kind = MicroConformanceIssueKind::RewriteRegImmToRegReg;
            return true;
        }
    }

    ///////////////////////////////////////////
    if (inst.op == MicroInstrOpcode::OpBinaryMemReg)
    {
        const MicroOp op = ops[3].microOp;

        if (requireStandardIntOpBits(outIssue, ops[2].opBits, 2))
            return true;

        if ((!ops[0].reg.isAnyInt() && !ops[0].reg.isInstructionPointer()) ||
            !ops[1].reg.isAnyInt() || !supportsOpBinaryMemReg(op))
        {
            outIssue.kind = MicroConformanceIssueKind::RewriteMemRegToRegReg;
            return true;
        }

        if (isScalarShiftOp(op))
        {
            const MicroReg rcxReg = x64RegToMicroReg(X64Reg::Rcx);
            if (ops[1].reg != rcxReg)
            {
                outIssue.kind         = MicroConformanceIssueKind::RewriteRegRegOperandToFixedReg;
                outIssue.operandIndex = 1;
                outIssue.requiredReg  = rcxReg;
                return true;
            }
        }
    }

    ///////////////////////////////////////////
    if (inst.op == MicroInstrOpcode::CompareExchangeRegMemReg)
    {
        // cmpxchg compares against rax and answers in it; the address and the
        // desired value therefore live anywhere else.
        const MicroReg raxReg = x64RegToMicroReg(X64Reg::Rax);
        if (ops[0].reg != raxReg)
        {
            outIssue.kind         = MicroConformanceIssueKind::RewriteRegRegOperandToFixedReg;
            outIssue.operandIndex = 0;
            outIssue.requiredReg  = raxReg;
            return true;
        }

        if (ops[1].reg == raxReg)
        {
            outIssue.kind         = MicroConformanceIssueKind::RewriteRegRegOperandAwayFromFixedReg;
            outIssue.operandIndex = 1;
            outIssue.forbiddenReg = raxReg;
            return true;
        }

        if (ops[2].reg == raxReg)
        {
            outIssue.kind         = MicroConformanceIssueKind::RewriteRegRegOperandAwayFromFixedReg;
            outIssue.operandIndex = 2;
            outIssue.forbiddenReg = raxReg;
            return true;
        }
    }

    ///////////////////////////////////////////
    if (inst.op == MicroInstrOpcode::LoadRegImm || inst.op == MicroInstrOpcode::LoadRegPtrImm || inst.op == MicroInstrOpcode::LoadRegPtrReloc)
    {
        if (ops[0].reg.isAnyFloat())
        {
            outIssue.kind = MicroConformanceIssueKind::RewriteLoadFloatRegImm;
            return true;
        }

        if (requireStandardIntOpBits(outIssue, ops[1].opBits, 1))
            return true;

        const bool     immediateIsWide = ops[2].hasWideImmediateValue();
        const bool     immediateFits64 = !immediateIsWide || ops[2].wideImmediateValue().fit64();
        const uint64_t immediateU64    = immediateIsWide && immediateFits64 ? ops[2].wideImmediateValue().as64() : ops[2].valueU64;

        if (ops[1].opBits == MicroOpBits::B8 &&
            ((!immediateFits64 && immediateIsWide) || immediateU64 > 0xFF))
        {
            outIssue.kind          = MicroConformanceIssueKind::ClampImmediate;
            outIssue.operandIndex  = 2;
            outIssue.valueLimitU64 = 0xFF;
            return true;
        }

        if (ops[1].opBits == MicroOpBits::B16 &&
            ((!immediateFits64 && immediateIsWide) || immediateU64 > 0xFFFF))
        {
            outIssue.kind          = MicroConformanceIssueKind::ClampImmediate;
            outIssue.operandIndex  = 2;
            outIssue.valueLimitU64 = 0xFFFF;
            return true;
        }

        if (ops[1].opBits == MicroOpBits::B32 &&
            ((!immediateFits64 && immediateIsWide) || immediateU64 > 0xFFFFFFFF))
        {
            outIssue.kind          = MicroConformanceIssueKind::ClampImmediate;
            outIssue.operandIndex  = 2;
            outIssue.valueLimitU64 = 0xFFFFFFFF;
            return true;
        }
    }

    ///////////////////////////////////////////
    if (inst.op == MicroInstrOpcode::OpBinaryRegImm)
    {
        // The packed shift forms are emitted by the vectorizer already in their
        // exact encodable shape (float register, B128, imm8 count); the scalar
        // normalizations below would corrupt them.
        if (isVecMicroOp(ops[2].microOp))
            return false;

        if (requireStandardIntOpBits(outIssue, ops[1].opBits, 1))
            return true;

        const bool isB8SignedMulImm = ops[2].microOp == MicroOp::MultiplySigned && ops[1].opBits == MicroOpBits::B8;
        if (!supportsOpBinaryRegImm(ops[2].microOp) || requiresRegImmRewrite(ops[2].microOp) || isB8SignedMulImm)
        {
            outIssue.kind        = MicroConformanceIssueKind::RewriteRegImmToRegReg;
            outIssue.requiredReg = x64RegToMicroReg(X64Reg::Rax);
            if (ops[2].microOp == MicroOp::DivideUnsigned ||
                ops[2].microOp == MicroOp::DivideSigned ||
                ops[2].microOp == MicroOp::ModuloUnsigned ||
                ops[2].microOp == MicroOp::ModuloSigned)
            {
                outIssue.forbiddenReg = x64RegToMicroReg(X64Reg::Rdx);
            }
            return true;
        }

        if (isScalarShiftOp(ops[2].microOp))
        {
            const bool immediateIsWide = ops[3].hasWideImmediateValue();
            if ((!immediateIsWide && ops[3].valueU64 <= 0x7F) ||
                (immediateIsWide && ops[3].wideImmediateValue().fit64() && ops[3].wideImmediateValue().as64() <= 0x7F))
                return false;

            outIssue.kind          = MicroConformanceIssueKind::ClampImmediate;
            outIssue.operandIndex  = 3;
            outIssue.valueLimitU64 = 0x7F;
            return true;
        }

        const bool immediateIsEncodable = immediateFitsOperand(ops[3], ops[1].opBits);
        if (!immediateIsEncodable)
        {
            outIssue.kind = MicroConformanceIssueKind::RewriteRegImmToRegReg;
            return true;
        }
    }

    ///////////////////////////////////////////
    if ((inst.op == MicroInstrOpcode::TestRegReg || inst.op == MicroInstrOpcode::TestMemReg) && requireStandardIntOpBits(outIssue, ops[2].opBits, 2))
        return true;

    // Tests and compares share the immediate encoding limits. The memory
    // compare spends an extra operand on its address.
    if (inst.op == MicroInstrOpcode::TestRegImm || inst.op == MicroInstrOpcode::TestMemImm || inst.op == MicroInstrOpcode::CmpRegImm || inst.op == MicroInstrOpcode::CmpMemImm)
    {
        if (requireStandardIntOpBits(outIssue, ops[1].opBits, 1))
            return true;

        const uint32_t immediateIndex = (inst.op == MicroInstrOpcode::CmpMemImm || inst.op == MicroInstrOpcode::TestMemImm) ? 3 : 2;
        if (!immediateFitsOperand(ops[immediateIndex], ops[1].opBits))
        {
            outIssue.kind = MicroConformanceIssueKind::RewriteRegImmToRegReg;
            return true;
        }
    }

    ///////////////////////////////////////////
    if (inst.op == MicroInstrOpcode::OpBinaryMemImm)
    {
        if (requireStandardIntOpBits(outIssue, ops[1].opBits, 1))
            return true;

        if (!supportsOpBinaryMemImm(ops[2].microOp))
        {
            outIssue.kind = MicroConformanceIssueKind::RewriteRegImmToRegReg;
            return true;
        }

        if (isScalarShiftOp(ops[2].microOp))
        {
            const bool immediateIsWide = ops[4].hasWideImmediateValue();
            if ((!immediateIsWide && ops[4].valueU64 <= 0x7F) ||
                (immediateIsWide && ops[4].wideImmediateValue().fit64() && ops[4].wideImmediateValue().as64() <= 0x7F))
                return false;

            outIssue.kind          = MicroConformanceIssueKind::ClampImmediate;
            outIssue.operandIndex  = 4;
            outIssue.valueLimitU64 = 0x7F;
            return true;
        }

        const bool immediateIsEncodable = immediateFitsOperand(ops[4], ops[1].opBits);
        if (!immediateIsEncodable)
        {
            outIssue.kind = MicroConformanceIssueKind::RewriteRegImmToRegReg;
            return true;
        }
    }

    ///////////////////////////////////////////
    if (inst.op == MicroInstrOpcode::JumpCond || inst.op == MicroInstrOpcode::JumpCondImm)
    {
        if (ops[1].opBits != MicroOpBits::B8 && ops[1].opBits != MicroOpBits::B32)
        {
            outIssue.kind             = MicroConformanceIssueKind::NormalizeOpBits;
            outIssue.operandIndex     = 1;
            outIssue.normalizedOpBits = MicroOpBits::B32;
            return true;
        }

        return false;
    }

    ///////////////////////////////////////////
    if (inst.op == MicroInstrOpcode::LoadMemImm)
    {
        if (ops[1].opBits == MicroOpBits::B128 || ops[1].opBits == MicroOpBits::Zero)
        {
            outIssue.kind             = MicroConformanceIssueKind::NormalizeOpBits;
            outIssue.operandIndex     = 1;
            outIssue.normalizedOpBits = MicroOpBits::B64;
            return true;
        }

        const bool immediateIsEncodable = immediateFitsOperand(ops[3], ops[1].opBits);
        if (ops[1].opBits == MicroOpBits::B64 && !immediateIsEncodable)
        {
            outIssue.kind = MicroConformanceIssueKind::SplitLoadMemImm64;
            return true;
        }

        if (!immediateIsEncodable)
        {
            outIssue.kind         = MicroConformanceIssueKind::ClampImmediate;
            outIssue.operandIndex = 3;
            switch (ops[1].opBits)
            {
                case MicroOpBits::B8:
                    outIssue.valueLimitU64 = 0xFF;
                    return true;
                case MicroOpBits::B16:
                    outIssue.valueLimitU64 = 0xFFFF;
                    return true;
                case MicroOpBits::B32:
                    outIssue.valueLimitU64 = 0xFFFFFFFF;
                    return true;
                default:
                    outIssue.kind             = MicroConformanceIssueKind::NormalizeOpBits;
                    outIssue.operandIndex     = 1;
                    outIssue.normalizedOpBits = MicroOpBits::B64;
                    return true;
            }
        }
    }

    ///////////////////////////////////////////
    if (inst.op == MicroInstrOpcode::LoadAmcMemImm)
    {
        const bool immediateIsEncodable = immediateFitsOperand(ops[7], ops[4].opBits);
        if (ops[4].opBits == MicroOpBits::B64 && !immediateIsEncodable)
        {
            outIssue.kind = MicroConformanceIssueKind::SplitLoadAmcMemImm64;
            return true;
        }

        if (!immediateIsEncodable)
        {
            outIssue.kind         = MicroConformanceIssueKind::ClampImmediate;
            outIssue.operandIndex = 7;
            switch (ops[4].opBits)
            {
                case MicroOpBits::B8:
                    outIssue.valueLimitU64 = 0xFF;
                    return true;
                case MicroOpBits::B16:
                    outIssue.valueLimitU64 = 0xFFFF;
                    return true;
                case MicroOpBits::B32:
                    outIssue.valueLimitU64 = 0xFFFFFFFF;
                    return true;
                default:
                    outIssue.kind             = MicroConformanceIssueKind::NormalizeOpBits;
                    outIssue.operandIndex     = 4;
                    outIssue.normalizedOpBits = MicroOpBits::B64;
                    return true;
            }
        }
    }

    ///////////////////////////////////////////
    if (inst.op == MicroInstrOpcode::LoadAddrAmcRegMem)
    {
        const uint64_t mulValue = ops[5].valueU64;
        if (mulValue != 1 && mulValue != 2 && mulValue != 4 && mulValue != 8)
        {
            outIssue.kind = MicroConformanceIssueKind::RewriteLoadAddrAmcScale;
            return true;
        }
    }

    return false;
}

void X64Encoder::encodePush(MicroReg reg)
{
    const auto x64Reg = microRegToX64Reg(reg);
    if (isExtendedReg(x64Reg))
        store_.pushU8(getRex(false, false, false, true));
    emitCpuOp(store_, 0x50, reg);
}

void X64Encoder::encodePop(MicroReg reg)
{
    const auto x64Reg = microRegToX64Reg(reg);
    if (isExtendedReg(x64Reg))
        store_.pushU8(getRex(false, false, false, true));
    emitCpuOp(store_, 0x58, reg);
}

void X64Encoder::encodeRet()
{
    emitCpuOp(store_, 0xC3);
}

void X64Encoder::encodeVZeroUpper()
{
    // VEX.128.0F.WIG 77: clears bits 255:128 of every vector register.
    store_.pushU8(0xC5);
    store_.pushU8(0xF8);
    store_.pushU8(0x77);
}

// ============================================================================

void X64Encoder::encodeLoadRegReg(MicroReg regDst, MicroReg regSrc, MicroOpBits opBits)
{
    if (regDst.isFloat() && regSrc.isFloat())
    {
        // Scalar register moves preserve the destination's other XMM lanes.
        const bool    wide   = opBits == MicroOpBits::B256;
        const uint8_t prefix = wide ? 0 : scalarFloatMovePrefix(opBits);
        const X64Reg  merge  = opBits >= MicroOpBits::B128 ? X64Reg::Rax : microRegToX64Reg(regDst);
        emitVex(store_, prefix, VEX_MAP_0F, microRegToX64Reg(regDst), merge, microRegToX64Reg(regSrc), false, false, wide);
        emitCpuOp(store_, 0x10);
        emitModRm(store_, regDst, regSrc);
    }
    else if (regDst.isFloat())
    {
        emitVex(store_, 0x66, VEX_MAP_0F, microRegToX64Reg(regDst), X64Reg::Rax, microRegToX64Reg(regSrc), opBits == MicroOpBits::B64);
        emitCpuOp(store_, 0x6E);
        emitModRm(store_, regDst, regSrc);
    }
    else if (regSrc.isFloat())
    {
        emitVex(store_, 0x66, VEX_MAP_0F, microRegToX64Reg(regSrc), X64Reg::Rax, microRegToX64Reg(regDst), opBits == MicroOpBits::B64);
        emitCpuOp(store_, 0x7E);
        emitModRm(store_, regSrc, regDst);
    }
    else
    {
        const auto x64Src = microRegToX64Reg(regSrc);
        const auto x64Dst = microRegToX64Reg(regDst);

        if (opBits == MicroOpBits::B16)
            store_.pushU8(0x66);

        const bool rexR         = isExtendedReg(x64Src);
        const bool rexB         = isExtendedReg(x64Dst);
        const bool needsByteRex = opBits == MicroOpBits::B8 && (needsRexForByteReg(x64Src) || needsRexForByteReg(x64Dst));
        if (opBits == MicroOpBits::B64 || rexR || rexB || needsByteRex)
            store_.pushU8(getRex(opBits == MicroOpBits::B64, rexR, false, rexB));

        emitSpecCpuOp(store_, getX64RegMemOpCode(MicroOp::Move), opBits);
        emitModRm(store_, regSrc, regDst);
    }
}

void X64Encoder::encodeLoadRegImm(MicroReg reg, const ApInt& value, MicroOpBits opBits)
{
    SWC_INTERNAL_CHECK(!reg.isFloat());
    const uint64_t valueU64 = immediateToU64(value);

    if (opBits == MicroOpBits::B8)
    {
        emitRex(store_, opBits, MicroReg{}, reg);
        emitCpuOp(store_, 0xB0, reg);
        emitValue(store_, valueU64, opBits);
    }
    else
    {
        emitRex(store_, opBits, MicroReg{}, reg);
        emitCpuOp(store_, 0xB8, reg);
        emitValue(store_, valueU64, opBits);
    }
}

void X64Encoder::encodeLoadRegImmCompact(MicroReg reg, const ApInt& value, MicroOpBits opBits)
{
    SWC_INTERNAL_CHECK(!reg.isFloat());
    if (opBits != MicroOpBits::B64 || !value.fit64())
    {
        encodeLoadRegImm(reg, value, opBits);
        return;
    }

    const uint64_t valueU64 = value.as64();
    if (valueU64 <= std::numeric_limits<uint32_t>::max())
    {
        // Writing a 32-bit register zeroes its upper half, so this is the exact
        // 64-bit value with a five- or six-byte encoding instead of movabs.
        encodeLoadRegImm(reg, value, MicroOpBits::B32);
        return;
    }

    if (X64Immediate::canEncodeSigned32(valueU64))
    {
        // C7 /0 sign-extends imm32 to 64 bits and saves three bytes over movabs.
        emitRex(store_, MicroOpBits::B64, MicroReg{}, reg);
        emitCpuOp(store_, 0xC7);
        emitModRm(store_, MODRM_REG_0, reg);
        store_.pushU32(static_cast<uint32_t>(valueU64));
        return;
    }

    encodeLoadRegImm(reg, value, opBits);
}

void X64Encoder::encodeLoadRegMem(MicroReg reg, MicroReg memReg, uint64_t memOffset, MicroOpBits opBits)
{
    if (opBits == MicroOpBits::B256)
        return encodeLoadVecRegMem(reg, memReg, memOffset, opBits);

    SWC_ASSERT(!memReg.isFloat());
    SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(memOffset));

    if (reg.isFloat())
    {
        const uint8_t prefix = scalarFloatMovePrefix(opBits);
        emitVex(store_, prefix, VEX_MAP_0F, microRegToX64Reg(reg), X64Reg::Rax, microRegToX64Reg(memReg));
        emitCpuOp(store_, 0x10);
    }
    else
    {
        emitRex(store_, opBits, reg, memReg);
        emitSpecCpuOp(store_, MicroOp::Move, opBits);
    }

    emitMemoryOperand(store_, memOffset, reg, memReg);
}

void X64Encoder::encodeLoadZeroExtendRegMem(MicroReg reg, MicroReg memReg, uint64_t memOffset, MicroOpBits numBitsDst, MicroOpBits numBitsSrc)
{
    SWC_ASSERT(numBitsSrc != numBitsDst);
    SWC_ASSERT(!memReg.isFloat());
    SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(memOffset));

    // A 32-bit destination already clears its upper half on x64.
    // Keep 16-bit writes narrow, but avoid REX.W for a 64-bit zero-extension.
    const MicroOpBits encodedBits = numBitsDst == MicroOpBits::B64 ? MicroOpBits::B32 : numBitsDst;

    if (numBitsSrc == MicroOpBits::B8 && (numBitsDst == MicroOpBits::B16 || numBitsDst == MicroOpBits::B32 || numBitsDst == MicroOpBits::B64))
    {
        emitRex(store_, encodedBits, reg, memReg);
        emitCpuOp(store_, 0x0F);
        emitCpuOp(store_, 0xB6);
        emitModRm(store_, memOffset, reg, memReg);
    }
    else if (numBitsSrc == MicroOpBits::B16 && (numBitsDst == MicroOpBits::B32 || numBitsDst == MicroOpBits::B64))
    {
        emitRex(store_, encodedBits, reg, memReg);
        emitCpuOp(store_, 0x0F);
        emitCpuOp(store_, 0xB7);
        emitModRm(store_, memOffset, reg, memReg);
    }
    else if (numBitsSrc == MicroOpBits::B32 && numBitsDst == MicroOpBits::B64)
    {
        return encodeLoadRegMem(reg, memReg, memOffset, numBitsSrc);
    }
    else
    {
        SWC_INTERNAL_ERROR();
    }
}

void X64Encoder::encodeAddCarryRegImm(MicroReg regDst, uint64_t value, MicroOpBits bits)
{
    SWC_ASSERT(regDst.isInt() && (bits == MicroOpBits::B32 || bits == MicroOpBits::B64));
    SWC_INTERNAL_CHECK(canEncodeOpImmediate(value, bits));
    const bool small = canEncode8(value, bits);
    emitRex(store_, bits, MicroReg{}, regDst);
    emitCpuOp(store_, small ? 0x83 : 0x81);
    emitModRm(store_, MODRM_REG_2, regDst);
    emitValue(store_, value, small ? MicroOpBits::B8 : MicroOpBits::B32);
}

void X64Encoder::encodeSubtractBorrowRegImm(MicroReg regDst, uint64_t value, MicroOpBits bits)
{
    SWC_ASSERT(regDst.isInt() && (bits == MicroOpBits::B8 || bits == MicroOpBits::B32 || bits == MicroOpBits::B64));
    SWC_INTERNAL_CHECK(canEncodeOpImmediate(value, bits));
    emitRex(store_, bits, MicroReg{}, regDst);
    if (bits == MicroOpBits::B8)
    {
        // sbb r/m8, imm8: an unsigned three-way compare subtracts the carry
        // from its `a > b` byte.
        emitCpuOp(store_, 0x80);
        emitModRm(store_, MODRM_REG_3, regDst);
        emitValue(store_, value, MicroOpBits::B8);
        return;
    }

    const bool small = canEncode8(value, bits);
    emitCpuOp(store_, small ? 0x83 : 0x81);
    emitModRm(store_, MODRM_REG_3, regDst);
    emitValue(store_, value, small ? MicroOpBits::B8 : MicroOpBits::B32);
}

void X64Encoder::encodeSubtractBorrowRegReg(MicroReg regDst, MicroReg regSrc, MicroOpBits bits)
{
    SWC_ASSERT(regDst.isInt() && regSrc.isInt() && (bits == MicroOpBits::B32 || bits == MicroOpBits::B64));
    emitRex(store_, bits, regSrc, regDst);
    emitCpuOp(store_, 0x19);
    emitModRm(store_, regSrc, regDst);
}

bool X64Encoder::supportsHighByteExtract(MicroReg regDst, MicroReg regSrc) const
{
    if (!regDst.isInt() || !regSrc.isInt())
        return false;
    const X64Reg source = microRegToX64Reg(regSrc);
    return !isExtendedReg(microRegToX64Reg(regDst)) &&
           (source == X64Reg::Rax || source == X64Reg::Rbx || source == X64Reg::Rcx || source == X64Reg::Rdx);
}

void X64Encoder::encodeLoadHighByteRegReg(MicroReg regDst, MicroReg regSrc)
{
    SWC_ASSERT(supportsHighByteExtract(regDst, regSrc));
    // A REX prefix would select SPL/BPL/SIL/DIL instead of AH/CH/DH/BH.
    // The dword destination clears its upper half without REX.W.
    emitCpuOp(store_, 0x0F);
    emitCpuOp(store_, 0xB6);
    store_.pushU8(static_cast<uint8_t>(0xC0 | (encodeReg(regDst) << 3) | (encodeReg(regSrc) + 4)));
}

void X64Encoder::encodeLoadZeroExtendRegReg(MicroReg regDst, MicroReg regSrc, MicroOpBits numBitsDst, MicroOpBits numBitsSrc)
{
    SWC_ASSERT(numBitsSrc != numBitsDst);
    SWC_ASSERT(!regDst.isFloat());
    SWC_ASSERT(!regSrc.isFloat() || (numBitsSrc == MicroOpBits::B32 && numBitsDst == MicroOpBits::B64));

    // A 32-bit destination already clears its upper half on x64.
    // Keep 16-bit writes narrow, but avoid REX.W for a 64-bit zero-extension.
    const MicroOpBits encodedBits = numBitsDst == MicroOpBits::B64 ? MicroOpBits::B32 : numBitsDst;

    if (numBitsSrc == MicroOpBits::B8 && (numBitsDst == MicroOpBits::B16 || numBitsDst == MicroOpBits::B32 || numBitsDst == MicroOpBits::B64))
    {
        emitRex(store_, encodedBits, regDst, regSrc, true);
        emitCpuOp(store_, 0x0F);
        emitCpuOp(store_, 0xB6);
        emitModRm(store_, regDst, regSrc);
    }
    else if (numBitsSrc == MicroOpBits::B16 && (numBitsDst == MicroOpBits::B32 || numBitsDst == MicroOpBits::B64))
    {
        emitRex(store_, encodedBits, regDst, regSrc);
        emitCpuOp(store_, 0x0F);
        emitCpuOp(store_, 0xB7);
        emitModRm(store_, regDst, regSrc);
    }
    else if (numBitsSrc == MicroOpBits::B32 && numBitsDst == MicroOpBits::B64)
    {
        return encodeLoadRegReg(regDst, regSrc, numBitsSrc);
    }
    else
    {
        SWC_INTERNAL_ERROR();
    }
}

void X64Encoder::encodeLoadSignedExtendRegMem(MicroReg reg, MicroReg memReg, uint64_t memOffset, MicroOpBits numBitsDst, MicroOpBits numBitsSrc)
{
    SWC_ASSERT(numBitsSrc != numBitsDst);
    SWC_ASSERT(!memReg.isFloat());
    SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(memOffset));

    if (numBitsSrc == MicroOpBits::B8)
    {
        emitRex(store_, numBitsDst, reg, memReg);
        store_.pushU8(0x0F);
        store_.pushU8(0xBE);
        emitModRm(store_, memOffset, reg, memReg);
    }
    else if (numBitsSrc == MicroOpBits::B16)
    {
        emitRex(store_, numBitsDst, reg, memReg);
        store_.pushU8(0x0F);
        store_.pushU8(0xBF);
        emitModRm(store_, memOffset, reg, memReg);
    }
    else if (numBitsSrc == MicroOpBits::B32)
    {
        SWC_ASSERT(numBitsDst == MicroOpBits::B64);
        emitRex(store_, MicroOpBits::B64, reg, memReg);
        emitCpuOp(store_, MicroOp::MoveSignExtend);
        emitModRm(store_, memOffset, reg, memReg);
    }
    else
    {
        SWC_INTERNAL_ERROR();
    }
}

void X64Encoder::encodeLoadSignedExtendRegReg(MicroReg regDst, MicroReg regSrc, MicroOpBits numBitsDst, MicroOpBits numBitsSrc)
{
    SWC_ASSERT(numBitsSrc != numBitsDst);
    SWC_ASSERT(!(regDst.isFloat() || regSrc.isFloat()));

    if (numBitsSrc == MicroOpBits::B8)
    {
        emitRex(store_, numBitsDst, regDst, regSrc, true);
        emitCpuOp(store_, 0x0F);
        emitCpuOp(store_, 0xBE);
        emitModRm(store_, regDst, regSrc);
    }
    else if (numBitsSrc == MicroOpBits::B16)
    {
        emitRex(store_, numBitsDst, regDst, regSrc);
        emitCpuOp(store_, 0x0F);
        emitCpuOp(store_, 0xBF);
        emitModRm(store_, regDst, regSrc);
    }
    else if (numBitsSrc == MicroOpBits::B32 && numBitsDst == MicroOpBits::B64)
    {
        emitRex(store_, numBitsDst, regDst, regSrc);
        emitCpuOp(store_, MicroOp::MoveSignExtend);
        emitModRm(store_, regDst, regSrc);
    }
    else
    {
        SWC_INTERNAL_ERROR();
    }
}

// ============================================================================

void X64Encoder::encodeLoadAddressRegMem(MicroReg reg, MicroReg memReg, uint64_t memOffset, MicroOpBits opBits)
{
    SWC_ASSERT(!memReg.isFloat());
    SWC_ASSERT(opBits == MicroOpBits::B32 || opBits == MicroOpBits::B64);
    SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(memOffset));

    if (!memReg.isInstructionPointer() && memOffset == 0)
    {
        encodeLoadRegReg(reg, memReg, opBits);
        return;
    }

    emitRex(store_, opBits, reg, memReg);
    emitCpuOp(store_, MicroOp::LoadEffectiveAddress);
    emitMemoryOperand(store_, memOffset, reg, memReg);
}

namespace
{
    // The [base + index*scale + disp] operand that follows the opcode: a ModRM selecting a
    // SIB byte, the SIB, then the displacement. rbp/r13 cannot be a bare base with mod=00.
    void emitAmcAddress(PagedStore& store, uint8_t modRmReg, X64Reg baseX64, X64Reg mulX64, bool baseIsNoBase, uint64_t mulValue, uint64_t addValue)
    {
        const bool needsForcedDisplacement = !baseIsNoBase && (baseX64 == X64Reg::R13 || baseX64 == X64Reg::Rbp);

        // ModRM
        if (!needsForcedDisplacement && (addValue == 0 || baseIsNoBase))
            emitModRm(store, ModRmMode::Memory, modRmReg, MODRM_RM_SIB);
        else
            emitModRm(store, canEncodeSigned8(addValue) ? ModRmMode::Displacement8 : ModRmMode::Displacement32, modRmReg, MODRM_RM_SIB);

        // SIB
        SWC_ASSERT(mulValue == 1 || mulValue == 2 || mulValue == 4 || mulValue == 8);
        const auto scale = static_cast<uint8_t>(log2(mulValue));
        if (baseIsNoBase)
        {
            emitSib(store, scale, encodeReg(mulX64) & 0b111, SIB_NO_BASE);
            emitValue(store, addValue, MicroOpBits::B32);
        }
        else
        {
            emitSib(store, scale, encodeReg(mulX64) & 0b111, encodeReg(baseX64) & 0b111);
            if (needsForcedDisplacement || addValue != 0)
                emitValue(store, addValue, canEncodeSigned8(addValue) ? MicroOpBits::B8 : MicroOpBits::B32);
        }
    }

    void encodeAmcImm(PagedStore& store, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsBaseMul, const ApInt& value, MicroOpBits opBitsValue)
    {
        SWC_UNUSED(opBitsBaseMul);
        SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(addValue));
        const uint64_t valueU64 = immediateToU64(value);

        const bool baseIsNoBase = regBase.isNoBase();
        auto       baseX64      = baseIsNoBase ? X64Reg::Rax : microRegToX64Reg(regBase);
        auto       mulX64       = microRegToX64Reg(regMul);
        if (mulX64 == X64Reg::Rsp)
        {
            SWC_ASSERT(mulValue == 1);
            std::swap(regMul, regBase);
            baseX64 = microRegToX64Reg(regBase);
            mulX64  = microRegToX64Reg(regMul);
        }

        // Prefixes
        if (opBitsValue == MicroOpBits::B16)
            store.pushU8(0x66);

        // REX prefix
        const bool b1 = isExtendedReg(mulX64);
        const bool b2 = !baseIsNoBase && isExtendedReg(baseX64);
        if (opBitsValue == MicroOpBits::B64 || b1 || b2)
        {
            const auto val = getRex(opBitsValue == MicroOpBits::B64, false, b1, b2);
            store.pushU8(val);
        }

        // OpCode
        emitSpecCpuOp(store, 0xC7, opBitsValue);

        emitAmcAddress(store, MODRM_REG_0, baseX64, mulX64, baseIsNoBase, mulValue, addValue);

        // Value
        emitValue(store, valueU64, std::min(opBitsValue, MicroOpBits::B32));
    }

    // Group-1/2 immediate operation on [base + index*scale + disp]. Addressing
    // is always 64-bit here.
    void encodeAmcOpImm(PagedStore& store, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, const ApInt& value, MicroOp op, MicroOpBits opBitsValue)
    {
        SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(addValue));
        const uint64_t valueU64 = immediateToU64(value);

        const bool baseIsNoBase = regBase.isNoBase();
        auto       baseX64      = baseIsNoBase ? X64Reg::Rax : microRegToX64Reg(regBase);
        auto       mulX64       = microRegToX64Reg(regMul);
        if (mulX64 == X64Reg::Rsp)
        {
            SWC_ASSERT(mulValue == 1);
            std::swap(regMul, regBase);
            baseX64 = microRegToX64Reg(regBase);
            mulX64  = microRegToX64Reg(regMul);
        }

        // Prefixes
        if (opBitsValue == MicroOpBits::B16)
            store.pushU8(0x66);

        // REX prefix
        const bool b1 = isExtendedReg(mulX64);
        const bool b2 = !baseIsNoBase && isExtendedReg(baseX64);
        if (opBitsValue == MicroOpBits::B64 || b1 || b2)
        {
            const auto val = getRex(opBitsValue == MicroOpBits::B64, false, b1, b2);
            store.pushU8(val);
        }

        uint8_t group;
        switch (op)
        {
            case MicroOp::Add: group = MODRM_REG_0; break;
            case MicroOp::RotateLeft: group = MODRM_REG_0; break;
            case MicroOp::Or: group = MODRM_REG_1; break;
            case MicroOp::RotateRight: group = MODRM_REG_1; break;
            case MicroOp::And:
            case MicroOp::ShiftLeft:
            case MicroOp::ShiftArithmeticLeft: group = MODRM_REG_4; break;
            case MicroOp::ShiftRight: group = MODRM_REG_5; break;
            case MicroOp::Subtract: group = MODRM_REG_5; break;
            case MicroOp::Xor: group = MODRM_REG_6; break;
            case MicroOp::Compare:
            case MicroOp::ShiftArithmeticRight: group = MODRM_REG_7; break;
            default: SWC_UNREACHABLE();
        }

        const bool isShift = isScalarShiftOp(op);

        // OpCode
        MicroOpBits immBits = MicroOpBits::B8;
        if (isShift)
        {
            SWC_ASSERT(valueU64 <= 0x7F);
            emitSpecCpuOp(store, valueU64 == 1 ? 0xD1 : 0xC1, opBitsValue);
        }
        else if (opBitsValue == MicroOpBits::B8)
        {
            store.pushU8(0x80);
        }
        else if (canEncode8(valueU64, opBitsValue))
        {
            store.pushU8(0x83);
        }
        else if (canEncodeOpImmediate(valueU64, opBitsValue))
        {
            store.pushU8(0x81);
            immBits = opBitsValue == MicroOpBits::B16 ? MicroOpBits::B16 : MicroOpBits::B32;
        }
        else
        {
            SWC_INTERNAL_ERROR();
        }

        emitAmcAddress(store, group, baseX64, mulX64, baseIsNoBase, mulValue, addValue);

        // Value. Group-2 has no immediate byte for the dedicated count-one
        // opcode; other counts are masked by the operand width as on x64.
        if (!isShift || valueU64 != 1)
            emitValue(store, isShift ? std::min(static_cast<uint32_t>(valueU64), getNumBits(opBitsValue) - 1) : valueU64, immBits);
    }

    void encodeAmcReg(PagedStore& store, MicroReg reg, MicroOpBits opBitsReg, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsBaseMul, MicroOp op, bool mr, MicroOpBits extendSrcBits = MicroOpBits::Zero)
    {
        SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(addValue));

        const bool baseIsNoBase = regBase.isNoBase();
        auto       baseX64      = baseIsNoBase ? X64Reg::Rax : microRegToX64Reg(regBase);
        auto       mulX64       = microRegToX64Reg(regMul);
        const auto regX64       = microRegToX64Reg(reg);
        if (mulX64 == X64Reg::Rsp)
        {
            SWC_ASSERT(mulValue == 1);
            std::swap(regMul, regBase);
            baseX64 = microRegToX64Reg(regBase);
            mulX64  = microRegToX64Reg(regMul);
        }

        // Prefixes
        const bool countMemory     = op == MicroOp::PopCount || op == MicroOp::LeadingZeroCount || op == MicroOp::TrailingZeroCount;
        const bool floatArithmetic = reg.isFloat() && (op == MicroOp::FloatAdd || op == MicroOp::FloatSubtract || op == MicroOp::FloatMultiply ||
                                                       op == MicroOp::FloatDivide || op == MicroOp::FloatMin || op == MicroOp::FloatMax);
        const bool floatCompare    = reg.isFloat() && op == MicroOp::Compare;
        if (countMemory)
            store.pushU8(0xF3);
        if (opBitsBaseMul == MicroOpBits::B32)
            store.pushU8(0x67);
        if (reg.isFloat())
        {
            uint8_t prefix;
            if (floatArithmetic)
                prefix = opBitsReg == MicroOpBits::B64 ? 0xF2 : 0xF3;
            else if (floatCompare)
                prefix = opBitsReg == MicroOpBits::B64 ? 0x66 : 0;
            else
                prefix = opBitsReg >= MicroOpBits::B128 || (opBitsReg == MicroOpBits::B64 && !mr) ? 0xF3 : 0x66;
            emitVex(store, prefix, VEX_MAP_0F, regX64, floatArithmetic ? regX64 : X64Reg::Rax, baseX64, false, isExtendedReg(mulX64), opBitsReg == MicroOpBits::B256);
        }
        else
        {
            if (opBitsReg == MicroOpBits::B16)
                store.pushU8(0x66);

            const bool wide = opBitsReg == MicroOpBits::B64;
            const bool b0   = isExtendedReg(regX64);
            const bool b1   = isExtendedReg(mulX64);
            const bool b2   = !baseIsNoBase && isExtendedReg(baseX64);
            if (wide || needsRexForByteReg(regX64) || b0 || b1 || b2)
                store.pushU8(getRex(wide, b0, b1, b2));
        }

        // Opcode
        uint8_t modRmReg = encodeReg(regX64) & 0b111;
        switch (op)
        {
            case MicroOp::Add:
            case MicroOp::Subtract:
            case MicroOp::And:
            case MicroOp::Or:
            case MicroOp::Xor:
                SWC_ASSERT(!reg.isFloat());
                emitSpecCpuOp(store, mr ? getX64OpCode(op) : getX64RegMemOpCode(op), opBitsReg);
                break;

            case MicroOp::Compare:
                if (floatCompare)
                {
                    SWC_ASSERT(!mr && (opBitsReg == MicroOpBits::B32 || opBitsReg == MicroOpBits::B64));
                    emitCpuOp(store, 0x2F);
                }
                else
                    emitSpecCpuOp(store, mr ? getX64OpCode(op) : getX64RegMemOpCode(op), opBitsReg);
                break;

            case MicroOp::ShiftLeft:
            case MicroOp::ShiftArithmeticLeft:
            case MicroOp::ShiftRight:
            case MicroOp::ShiftArithmeticRight:
                SWC_ASSERT(mr && !reg.isFloat() && regX64 == X64Reg::Rcx);
                emitSpecCpuOp(store, 0xD3, opBitsReg);

                if (op == MicroOp::ShiftLeft || op == MicroOp::ShiftArithmeticLeft)
                    modRmReg = MODRM_REG_4;
                else if (op == MicroOp::ShiftRight)
                    modRmReg = MODRM_REG_5;
                else
                    modRmReg = MODRM_REG_7;
                break;

            case MicroOp::MultiplySigned:
                SWC_ASSERT(!mr && !reg.isFloat() && opBitsReg != MicroOpBits::B8);
                emitCpuOp(store, 0x0F);
                emitCpuOp(store, 0xAF);
                break;

            case MicroOp::PopCount:
            case MicroOp::LeadingZeroCount:
            case MicroOp::TrailingZeroCount:
                SWC_ASSERT(!mr && !reg.isFloat() && opBitsReg != MicroOpBits::B8);
                emitCpuOp(store, 0x0F);
                emitCpuOp(store, op);
                break;

            case MicroOp::LoadEffectiveAddress:
                emitSpecCpuOp(store, MicroOp::LoadEffectiveAddress, opBitsReg);
                break;

            case MicroOp::FloatAdd:
            case MicroOp::FloatSubtract:
            case MicroOp::FloatMultiply:
            case MicroOp::FloatDivide:
            case MicroOp::FloatMin:
            case MicroOp::FloatMax:
                SWC_ASSERT(!mr && floatArithmetic);
                emitCpuOp(store, op);
                break;

            case MicroOp::ByteSwap:
                SWC_ASSERT(!mr && reg.isInt() && (opBitsReg == MicroOpBits::B32 || opBitsReg == MicroOpBits::B64));
                emitCpuOp(store, 0x0F);
                emitCpuOp(store, 0x38);
                emitCpuOp(store, 0xF0);
                break;

            case MicroOp::MoveSignExtend:
                if (extendSrcBits == MicroOpBits::B8 || extendSrcBits == MicroOpBits::B16)
                {
                    SWC_ASSERT(!mr && !reg.isFloat());
                    emitCpuOp(store, 0x0F);
                    emitCpuOp(store, extendSrcBits == MicroOpBits::B8 ? 0xBE : 0xBF);
                }
                else
                {
                    SWC_ASSERT(extendSrcBits == MicroOpBits::B32 && opBitsReg == MicroOpBits::B64);
                    emitSpecCpuOp(store, MicroOp::MoveSignExtend, opBitsReg);
                }
                break;

            case MicroOp::Move:
                if (extendSrcBits != MicroOpBits::Zero)
                {
                    // Indexed movzx: 0F B6 (byte source) / 0F B7 (word source);
                    // the destination width rides the prefixes emitted above.
                    SWC_ASSERT(!mr && !reg.isFloat());
                    SWC_ASSERT(extendSrcBits == MicroOpBits::B8 || extendSrcBits == MicroOpBits::B16);
                    emitCpuOp(store, 0x0F);
                    emitCpuOp(store, extendSrcBits == MicroOpBits::B8 ? 0xB6 : 0xB7);
                }
                else if (reg.isFloat())
                {
                    if (opBitsReg >= MicroOpBits::B128)
                        emitCpuOp(store, mr ? 0x7F : 0x6F); // vmovdqu
                    else if (opBitsReg == MicroOpBits::B64)
                        emitCpuOp(store, mr ? 0xD6 : 0x7E); // vmovq
                    else
                        emitCpuOp(store, mr ? 0x7E : 0x6E); // vmovd
                }
                else
                {
                    emitSpecCpuOp(store, mr ? getX64RegMemOpCode(MicroOp::Move) : getX64OpCode(MicroOp::Move), opBitsReg);
                }
                break;

            default:
                SWC_UNREACHABLE();
        }

        emitAmcAddress(store, modRmReg, baseX64, mulX64, baseIsNoBase, mulValue, addValue);
    }
}

void X64Encoder::encodeLoadAmcRegMem(MicroReg regDst, MicroOpBits opBitsDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsSrc)
{
    return encodeAmcReg(store_, regDst, opBitsDst, regBase, regMul, mulValue, addValue, opBitsSrc, MicroOp::Move, false);
}

void X64Encoder::encodeVecGatherS32(MicroReg regDst, MicroReg baseReg, MicroReg indicesReg)
{
    SWC_ASSERT(regDst.isFloat());
    SWC_ASSERT(baseReg.isInt());
    SWC_ASSERT(indicesReg.isFloat());

    const X64Reg     dstX64     = microRegToX64Reg(regDst);
    const X64Reg     baseX64    = microRegToX64Reg(baseReg);
    const X64Reg     indicesX64 = microRegToX64Reg(indicesReg);
    constexpr X64Reg K_MASK     = X64Reg::Xmm15;
    SWC_ASSERT(dstX64 != K_MASK && indicesX64 != K_MASK && dstX64 != indicesX64);

    // VPGATHERDD clears every mask lane it consumes, so rebuild an all-ones
    // mask for each operation: vpcmpeqd xmm15, xmm15, xmm15.
    emitVex(store_, 0x66, VEX_MAP_0F, K_MASK, K_MASK, K_MASK);
    store_.pushU8(0x76);
    emitModRm(store_, x64RegToMicroReg(K_MASK), x64RegToMicroReg(K_MASK));

    // VEX.128.66.0F38.W0 90 /r with VSIB addressing. Unlike an ordinary
    // ModRM/SIB load, VEX.X extends the vector index and VEX.B extends the
    // integer base.
    const uint8_t pp   = vexPrefixBits(0x66);
    const uint8_t vvvv = static_cast<uint8_t>(~x64RegNumber(K_MASK) & 0x0F);
    store_.pushU8(0xC4);
    store_.pushU8(static_cast<uint8_t>((isExtendedReg(dstX64) ? 0 : 0x80) |
                                       (isExtendedReg(indicesX64) ? 0 : 0x40) |
                                       (isExtendedReg(baseX64) ? 0 : 0x20) |
                                       VEX_MAP_0F38));
    store_.pushU8(static_cast<uint8_t>((vvvv << 3) | pp));
    store_.pushU8(0x90);

    const bool needsDisplacement = (encodeReg(baseX64) & 0b111) == 0b101;
    emitModRm(store_, needsDisplacement ? ModRmMode::Displacement8 : ModRmMode::Memory, encodeReg(dstX64), MODRM_RM_SIB);
    emitSib(store_, 2, encodeReg(indicesX64) & 0b111, encodeReg(baseX64) & 0b111);
    if (needsDisplacement)
        store_.pushU8(0);
}

void X64Encoder::encodeLoadSignedExtendAmcRegMem(MicroReg regDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits numBitsDst, MicroOpBits numBitsSrc)
{
    // Indexed movsx/movsxd uses the source width in its opcode and the
    // destination width in REX.W. Addressing remains 64-bit.
    SWC_ASSERT(numBitsDst == MicroOpBits::B32 || numBitsDst == MicroOpBits::B64);
    SWC_ASSERT(numBitsSrc == MicroOpBits::B8 || numBitsSrc == MicroOpBits::B16 ||
               (numBitsSrc == MicroOpBits::B32 && numBitsDst == MicroOpBits::B64));
    return encodeAmcReg(store_, regDst, numBitsDst, regBase, regMul, mulValue, addValue, MicroOpBits::B64, MicroOp::MoveSignExtend, false, numBitsSrc);
}

void X64Encoder::encodeLoadZeroExtendAmcRegMem(MicroReg regDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits numBitsDst, MicroOpBits numBitsSrc)
{
    // Indexed movzx: load a byte or word from [base + index*scale + disp] and
    // zero-extend it into a 32- or 64-bit register.
    SWC_ASSERT(numBitsDst == MicroOpBits::B32 || numBitsDst == MicroOpBits::B64);
    SWC_ASSERT(numBitsSrc == MicroOpBits::B8 || numBitsSrc == MicroOpBits::B16);
    return encodeAmcReg(store_, regDst, MicroOpBits::B32, regBase, regMul, mulValue, addValue, MicroOpBits::B64, MicroOp::Move, false, numBitsSrc);
}

void X64Encoder::encodeLoadAmcMemReg(MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsBaseMul, MicroReg regSrc, MicroOpBits opBitsSrc)
{
    return encodeAmcReg(store_, regSrc, opBitsSrc, regBase, regMul, mulValue, addValue, opBitsBaseMul, MicroOp::Move, true);
}

void X64Encoder::encodeLoadAmcMemImm(MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsBaseMul, const ApInt& value, MicroOpBits opBitsValue)
{
    return encodeAmcImm(store_, regBase, regMul, mulValue, addValue, opBitsBaseMul, value, opBitsValue);
}

void X64Encoder::encodeLoadAddressAmcRegMem(MicroReg regDst, MicroOpBits opBitsDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsValue)
{
    return encodeAmcReg(store_, regDst, opBitsDst, regBase, regMul, mulValue, addValue, opBitsValue, MicroOp::LoadEffectiveAddress, false);
}

void X64Encoder::encodeCmpAmcImm(MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, const ApInt& value, MicroOpBits opBits)
{
    SWC_ASSERT(!regBase.isFloat() && !regMul.isFloat());
    return encodeAmcOpImm(store_, regBase, regMul, mulValue, addValue, value, MicroOp::Compare, opBits);
}

void X64Encoder::encodeCmpAmcReg(MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroReg regSrc, MicroOpBits opBits)
{
    SWC_ASSERT(regBase.isInt() && regMul.isInt() && regSrc.isInt());
    return encodeAmcReg(store_, regSrc, opBits, regBase, regMul, mulValue, addValue, MicroOpBits::B64, MicroOp::Compare, true);
}

void X64Encoder::encodeCmpRegAmc(MicroReg regLhs, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBits)
{
    SWC_ASSERT(regLhs.isFloat() && regBase.isInt() && regMul.isInt());
    SWC_ASSERT(opBits == MicroOpBits::B32 || opBits == MicroOpBits::B64);
    encodeAmcReg(store_, regLhs, opBits, regBase, regMul, mulValue, addValue, MicroOpBits::B64, MicroOp::Compare, false);
}

// ============================================================================

// mov dst, gs:[index * 8 + K_TEB_TLS_SLOTS]: the thread's slot array lives at a
// fixed offset of the thread environment block, which the GS segment addresses.
// The index operand carries the slot number plus one, so the displacement is
// one slot short of the array - what the caller holds is what the runtime
// stores, and no instruction is spent bringing it back.
void X64Encoder::encodeLoadRegTlsSlot(MicroReg regDst, MicroReg indexReg)
{
    SWC_ASSERT(!regDst.isFloat() && !indexReg.isFloat());

    constexpr uint32_t K_TEB_TLS_SLOTS_MINUS_ONE = 0x1478;

    const uint32_t codeOffset = store_.size();
    tlsAccesses_.push_back({codeOffset, static_cast<uint32_t>(microRegToX64Reg(regDst)), static_cast<uint32_t>(microRegToX64Reg(indexReg))});
    store_.pushU8(0x65); // GS segment override
    const auto x64Dst   = microRegToX64Reg(regDst);
    const auto x64Index = microRegToX64Reg(indexReg);
    store_.pushU8(getRex(true, isExtendedReg(x64Dst), isExtendedReg(x64Index), false));
    emitCpuOp(store_, 0x8B);
    emitModRm(store_, ModRmMode::Memory, regDst, MODRM_RM_SIB);
    emitSib(store_, 3, encodeReg(x64Index), SIB_NO_BASE); // scale eight, no base register
    store_.pushU32(K_TEB_TLS_SLOTS_MINUS_ONE);
}

void X64Encoder::encodeLoadVecRegMem(MicroReg regDst, MicroReg memReg, uint64_t memOffset, MicroOpBits opBits)
{
    SWC_ASSERT(opBits >= MicroOpBits::B128 && regDst.isFloat() && !memReg.isFloat());
    SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(memOffset));
    emitVex(store_, 0xF3, VEX_MAP_0F, microRegToX64Reg(regDst), X64Reg::Rax, microRegToX64Reg(memReg), false, false, opBits == MicroOpBits::B256);
    emitCpuOp(store_, 0x6F);
    emitMemoryOperand(store_, memOffset, regDst, memReg);
}

// A packed unary operation reads eight bytes for widening, sixteen for the
// full-width operations. The VEX B bit covers the base register; vvvv is unused.
void X64Encoder::encodeVecUnaryRegMem(MicroReg regDst, MicroReg memReg, uint64_t memOffset, MicroOp op, MicroOpBits opBits)
{
    SWC_ASSERT(opBits == MicroOpBits::B128 && regDst.isFloat() && !memReg.isFloat());
    SWC_ASSERT(op == MicroOp::VecWidenLoU8 || op == MicroOp::VecWidenLoU16 || op == MicroOp::VecWidenLoU32 ||
               op == MicroOp::VecWidenLoS8 || op == MicroOp::VecWidenLoS16 || op == MicroOp::VecWidenLoS32 ||
               op == MicroOp::VecAbsS8 || op == MicroOp::VecAbsS16 || op == MicroOp::VecAbsS32 ||
               op == MicroOp::VecSqrtF32 || op == MicroOp::VecSqrtF64 || op == MicroOp::VecTruncF32ToS32);
    SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(memOffset));

    const VecOpEncoding enc = vecOpEncoding(op);
    emitVex(store_, enc.prefix, enc.map, microRegToX64Reg(regDst), X64Reg::Rax, microRegToX64Reg(memReg));
    emitCpuOp(store_, enc.opcode);
    emitModRm(store_, memOffset, regDst, memReg);
}

// Packed unary operation from an indexed address. The three-byte VEX form carries the index in X and the
// base in B, as the REX prefix does for the legacy indexed forms; vvvv is
// unused. The stack pointer cannot index, so it changes places with the
// base when the scale is one, as the legacy encoder does.
void X64Encoder::encodeVecUnaryAmcRegMem(MicroReg regDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsBaseMul, MicroOp op, MicroOpBits opBits)
{
    SWC_ASSERT(opBits == MicroOpBits::B128 && regDst.isFloat() && !regBase.isFloat() && !regMul.isFloat() && !regBase.isNoBase());
    SWC_ASSERT(op == MicroOp::VecWidenLoU8 || op == MicroOp::VecWidenLoU16 || op == MicroOp::VecWidenLoU32 ||
               op == MicroOp::VecWidenLoS8 || op == MicroOp::VecWidenLoS16 || op == MicroOp::VecWidenLoS32 ||
               op == MicroOp::VecAbsS8 || op == MicroOp::VecAbsS16 || op == MicroOp::VecAbsS32 ||
               op == MicroOp::VecSqrtF32 || op == MicroOp::VecSqrtF64 || op == MicroOp::VecTruncF32ToS32);
    SWC_ASSERT(mulValue == 1 || mulValue == 2 || mulValue == 4 || mulValue == 8);
    SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(addValue));

    X64Reg baseX64 = microRegToX64Reg(regBase);
    X64Reg mulX64  = microRegToX64Reg(regMul);
    if (mulX64 == X64Reg::Rsp)
    {
        SWC_ASSERT(mulValue == 1);
        std::swap(baseX64, mulX64);
    }
    const X64Reg dstX64 = microRegToX64Reg(regDst);

    if (opBitsBaseMul == MicroOpBits::B32)
        store_.pushU8(0x67);

    const VecOpEncoding enc = vecOpEncoding(op);
    const uint8_t       pp  = vexPrefixBits(enc.prefix);
    store_.pushU8(0xC4);
    store_.pushU8(static_cast<uint8_t>((isExtendedReg(dstX64) ? 0 : 0x80) |
                                       (isExtendedReg(mulX64) ? 0 : 0x40) |
                                       (isExtendedReg(baseX64) ? 0 : 0x20) |
                                       enc.map));
    store_.pushU8(static_cast<uint8_t>((0x0F << 3) | pp));
    emitCpuOp(store_, enc.opcode);

    const bool      forcedDisplacement = baseX64 == X64Reg::R13 || baseX64 == X64Reg::Rbp;
    const ModRmMode mode               = addValue == 0 && !forcedDisplacement ? ModRmMode::Memory : canEncodeSigned8(addValue) ? ModRmMode::Displacement8
                                                                                                                               : ModRmMode::Displacement32;
    emitModRm(store_, mode, encodeReg(dstX64), MODRM_RM_SIB);

    uint8_t scale = 0;
    for (uint64_t value = mulValue; value > 1; value >>= 1)
        ++scale;
    emitSib(store_, scale, encodeReg(mulX64) & 0b111, encodeReg(baseX64) & 0b111);
    if (mode != ModRmMode::Memory)
        emitValue(store_, addValue, mode == ModRmMode::Displacement8 ? MicroOpBits::B8 : MicroOpBits::B32);
}

// Insert exactly eight bytes from an indexed address into the high 64-bit lane.
void X64Encoder::encodeVecInsertHigh64Amc(MicroReg regDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsBaseMul)
{
    SWC_ASSERT(regDst.isFloat() && regBase.isInt() && regMul.isInt());
    SWC_ASSERT(mulValue == 1 || mulValue == 2 || mulValue == 4 || mulValue == 8);
    SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(addValue));
    X64Reg base  = microRegToX64Reg(regBase);
    X64Reg index = microRegToX64Reg(regMul);
    if (index == X64Reg::Rsp)
    {
        SWC_ASSERT(mulValue == 1);
        std::swap(base, index);
    }
    const X64Reg dst = microRegToX64Reg(regDst);
    if (opBitsBaseMul == MicroOpBits::B32)
        store_.pushU8(0x67);
    emitVex(store_, 0x66, VEX_MAP_0F3A, dst, dst, base, true, isExtendedReg(index));
    emitCpuOp(store_, 0x22);
    const bool      forcedDisplacement = base == X64Reg::R13 || base == X64Reg::Rbp;
    const ModRmMode mode               = addValue == 0 && !forcedDisplacement ? ModRmMode::Memory : canEncodeSigned8(addValue) ? ModRmMode::Displacement8
                                                                                                                               : ModRmMode::Displacement32;
    emitModRm(store_, mode, encodeReg(dst), MODRM_RM_SIB);
    uint8_t scale = 0;
    for (uint64_t value = mulValue; value > 1; value >>= 1)
        ++scale;
    emitSib(store_, scale, encodeReg(index) & 0b111, encodeReg(base) & 0b111);
    if (mode != ModRmMode::Memory)
        emitValue(store_, addValue, mode == ModRmMode::Displacement8 ? MicroOpBits::B8 : MicroOpBits::B32);
    emitValue(store_, 1, MicroOpBits::B8);
}

// Unaligned 128-bit packed store.
void X64Encoder::encodeStoreVecMemReg(MicroReg memReg, uint64_t memOffset, MicroReg regSrc, MicroOpBits opBits)
{
    SWC_ASSERT(opBits >= MicroOpBits::B128 && regSrc.isFloat() && !memReg.isFloat());
    SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(memOffset));
    emitVex(store_, 0xF3, VEX_MAP_0F, microRegToX64Reg(regSrc), X64Reg::Rax, microRegToX64Reg(memReg), false, false, opBits == MicroOpBits::B256);
    emitCpuOp(store_, 0x7F);
    emitMemoryOperand(store_, memOffset, regSrc, memReg);
}

// Four-lane 32-bit permutation.
void X64Encoder::encodeVecShuffleRegRegImm(MicroReg regDst, MicroReg regSrc, uint64_t control, MicroOpBits opBits)
{
    SWC_ASSERT(opBits >= MicroOpBits::B128 && regDst.isFloat() && regSrc.isFloat());
    SWC_ASSERT(control <= 0xFF);
    emitVex(store_, 0x66, VEX_MAP_0F, microRegToX64Reg(regDst), X64Reg::Rax, microRegToX64Reg(regSrc), false, false, opBits == MicroOpBits::B256);
    emitCpuOp(store_, 0x70);
    emitModRm(store_, regDst, regSrc);
    emitValue(store_, control, MicroOpBits::B8);
}

void X64Encoder::encodeVecClmulXorPair(MicroReg value, MicroReg factor, MicroReg addend, uint8_t first, uint8_t second, bool finishRun)
{
    SWC_ASSERT(value.isInt() && factor.isInt() && addend.isInt());
    constexpr MicroReg ymm0 = MicroReg::floatReg(0);
    constexpr MicroReg ymm1 = MicroReg::floatReg(1);
    constexpr MicroReg ymm2 = MicroReg::floatReg(2);

    const auto loadWide = [this](MicroReg dst, MicroReg src) {
        emitVex(store_, 0xF3, VEX_MAP_0F, microRegToX64Reg(dst), X64Reg::Rax, microRegToX64Reg(src), false, false, true);
        emitCpuOp(store_, 0x6F);
        emitMemoryOperand(store_, 0, dst, src);
    };
    const auto multiplyWide = [this](MicroReg dst, MicroReg lhs, MicroReg rhs, uint8_t selector) {
        emitVex(store_, 0x66, VEX_MAP_0F3A, microRegToX64Reg(dst), microRegToX64Reg(lhs), microRegToX64Reg(rhs), false, false, true);
        emitCpuOp(store_, 0x44);
        emitModRm(store_, dst, rhs);
        store_.pushU8(selector);
    };

    loadWide(ymm0, value);
    loadWide(ymm1, factor);
    multiplyWide(ymm2, ymm0, ymm1, second);
    multiplyWide(ymm0, ymm0, ymm1, first);
    emitVex(store_, 0x66, VEX_MAP_0F, X64Reg::Xmm0, X64Reg::Xmm0, X64Reg::Xmm2, false, false, true);
    emitCpuOp(store_, 0xEF);
    emitModRm(store_, ymm0, ymm2);

    emitVex(store_, 0x66, VEX_MAP_0F, X64Reg::Xmm0, X64Reg::Xmm0, microRegToX64Reg(addend), false, false, true);
    emitCpuOp(store_, 0xEF);
    emitMemoryOperand(store_, 0, ymm0, addend);
    emitVex(store_, 0xF3, VEX_MAP_0F, X64Reg::Xmm0, X64Reg::Rax, microRegToX64Reg(value), false, false, true);
    emitCpuOp(store_, 0x7F);
    emitMemoryOperand(store_, 0, ymm0, value);

    // A typed wide value can be live in an untouched register.
    if (finishRun)
    {
        store_.pushU8(0xC5);
        store_.pushU8(0xF8);
        store_.pushU8(0x77);
    }
}

void X64Encoder::encodeVecClmulXorQuad(MicroReg value, MicroReg factor, MicroReg addend, uint8_t first, uint8_t second, bool finishRun)
{
    SWC_ASSERT(value.isInt() && factor.isInt() && addend.isInt());
    constexpr auto     length = EvexVectorLength::Zmm;
    constexpr MicroReg zmm0   = MicroReg::floatReg(0);
    constexpr MicroReg zmm1   = MicroReg::floatReg(1);
    constexpr MicroReg zmm2   = MicroReg::floatReg(2);

    const auto load = [this](MicroReg dst, MicroReg src) {
        emitEvex(store_, 0xF3, VEX_MAP_0F, microRegToX64Reg(dst), X64Reg::Rax, microRegToX64Reg(src), length, true);
        emitCpuOp(store_, 0x6F);
        emitMemoryOperand(store_, 0, dst, src);
    };
    const auto multiply = [this, zmm1](MicroReg dst, uint8_t selector) {
        emitEvex(store_, 0x66, VEX_MAP_0F3A, microRegToX64Reg(dst), X64Reg::Xmm0, X64Reg::Xmm1, length);
        emitCpuOp(store_, 0x44);
        emitModRm(store_, dst, zmm1);
        store_.pushU8(selector);
    };

    load(zmm0, value);
    load(zmm1, factor);
    multiply(zmm2, second);
    multiply(zmm0, first);

    // A ternary XOR combines the two products and the memory addend.
    emitEvex(store_, 0x66, VEX_MAP_0F3A, X64Reg::Xmm0, X64Reg::Xmm2, microRegToX64Reg(addend), length);
    emitCpuOp(store_, 0x25);
    emitMemoryOperand(store_, 0, zmm0, addend);
    store_.pushU8(0x96);

    emitEvex(store_, 0xF3, VEX_MAP_0F, X64Reg::Xmm0, X64Reg::Rax, microRegToX64Reg(value), length, true);
    emitCpuOp(store_, 0x7F);
    emitMemoryOperand(store_, 0, zmm0, value);
    // A typed wide value can be live in an untouched register.
    if (finishRun)
    {
        store_.pushU8(0xC5);
        store_.pushU8(0xF8);
        store_.pushU8(0x77);
    }
}

void X64Encoder::encodeVecClmulXorQuadRun(MicroReg state, MicroReg input, MicroReg groups, bool shuffle)
{
    constexpr auto     length      = EvexVectorLength::Zmm;
    constexpr uint64_t vectorBytes = 64;
    const MicroReg     cursor      = x64RegToMicroReg(X64Reg::R10);
    const MicroReg     count       = x64RegToMicroReg(X64Reg::R11);
    SWC_ASSERT(state.isInt() && input.isInt() && groups.isInt());
    SWC_ASSERT(state != cursor && state != count && input != cursor && input != count && groups != cursor && groups != count);

    constexpr std::array stateRegs = {MicroReg::floatReg(0), MicroReg::floatReg(1), MicroReg::floatReg(2), MicroReg::floatReg(3)};
    constexpr MicroReg   factors   = MicroReg::floatReg(4);
    constexpr MicroReg   productHi = MicroReg::floatReg(5);
    // These ZMM temporaries sit outside the allocator's register file.
    constexpr uint8_t source = 16;
    constexpr uint8_t mask   = 17;

    // Every offset is a whole ZMM vector. EVEX displacement bytes count vectors.
    const auto load = [this](uint8_t dst, MicroReg base, uint64_t vectorOffset) {
        emitEvex(store_, 0xF3, VEX_MAP_0F, dst, 0, x64RegNumber(microRegToX64Reg(base)), length, true);
        emitCpuOp(store_, 0x6F);
        emitMemoryOperand(store_, vectorOffset, dst & 7, base);
    };
    const auto product = [this, factors](MicroReg dst, MicroReg lane, uint8_t selector) {
        emitEvex(store_, 0x66, VEX_MAP_0F3A, microRegToX64Reg(dst), microRegToX64Reg(lane), X64Reg::Xmm4, length);
        emitCpuOp(store_, 0x44);
        emitModRm(store_, dst, factors);
        store_.pushU8(selector);
    };

    encodeLoadRegReg(cursor, input, MicroOpBits::B64);
    encodeLoadRegReg(count, groups, MicroOpBits::B64);
    encodeTestRegReg(count, count, MicroOpBits::B64);
    MicroJump empty{};
    encodeJump(empty, MicroCond::Zero, MicroOpBits::B32);

    for (uint64_t lane = 0; lane < stateRegs.size(); ++lane)
        load(x64RegNumber(microRegToX64Reg(stateRegs[lane])), state, lane);
    load(x64RegNumber(X64Reg::Xmm4), state, stateRegs.size());
    if (shuffle)
        load(mask, state, stateRegs.size() + 1);

    const uint64_t loop = store_.size();
    for (uint64_t lane = 0; lane < stateRegs.size(); ++lane)
    {
        const MicroReg accumulator = stateRegs[lane];
        product(productHi, accumulator, 0x11);
        product(accumulator, accumulator, 0x00);
        if (shuffle)
        {
            load(source, cursor, lane);
            emitEvex(store_, 0x66, VEX_MAP_0F38, source, source, mask, length);
            emitCpuOp(store_, 0x00);
            emitModRm(store_, ModRmMode::Register, source & 7, mask & 7);
            emitEvex(store_, 0x66, VEX_MAP_0F3A, x64RegNumber(microRegToX64Reg(accumulator)), 5, source, length);
            emitCpuOp(store_, 0x25);
            emitModRm(store_, ModRmMode::Register, encodeReg(accumulator), source & 7);
        }
        else
        {
            emitEvex(store_, 0x66, VEX_MAP_0F3A, microRegToX64Reg(accumulator), X64Reg::Xmm5, X64Reg::R10, length);
            emitCpuOp(store_, 0x25);
            emitMemoryOperand(store_, lane, accumulator, cursor);
        }
        store_.pushU8(0x96);
    }

    encodeOpBinaryRegImm(cursor, ApInt(stateRegs.size() * vectorBytes, 64), MicroOp::Add, MicroOpBits::B64);
    encodeOpBinaryRegImm(count, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
    MicroJump again{};
    encodeJump(again, MicroCond::NotZero, MicroOpBits::B32);
    encodePatchJump(again, loop);

    for (uint64_t lane = 0; lane < stateRegs.size(); ++lane)
    {
        const MicroReg accumulator = stateRegs[lane];
        emitEvex(store_, 0xF3, VEX_MAP_0F, microRegToX64Reg(accumulator), X64Reg::Rax, microRegToX64Reg(state), length, true);
        emitCpuOp(store_, 0x7F);
        emitMemoryOperand(store_, lane, accumulator, state);
    }
    encodePatchJump(empty);
}

void X64Encoder::encodeVecWeightedByteSums(MicroReg result, MicroReg input, MicroReg groups)
{
    constexpr auto     length      = EvexVectorLength::Zmm;
    constexpr uint64_t vectorBytes = 64;
    const MicroReg     cursor      = x64RegToMicroReg(X64Reg::R10);
    const MicroReg     count       = x64RegToMicroReg(X64Reg::R11);
    const MicroReg     weights     = x64RegToMicroReg(X64Reg::R8);
    SWC_ASSERT(result.isInt() && input.isInt() && groups.isInt());
    SWC_ASSERT(result != cursor && result != count && input != cursor && input != count &&
               groups != cursor && groups != count);

    constexpr uint8_t sumFirst        = 0;
    constexpr uint8_t weightedFirst   = 1;
    constexpr uint8_t sumSecond       = 2;
    constexpr uint8_t weightedSecond  = 3;
    constexpr uint8_t precedingFirst  = 4;
    constexpr uint8_t precedingSecond = 5;
    // These high registers are volatile with AVX-512VL and outside the allocator.
    constexpr uint8_t ones         = 16;
    constexpr uint8_t coefficients = 17;
    constexpr uint8_t firstInput   = 18;
    constexpr uint8_t secondInput  = 19;

    const auto emitVector = [this](uint8_t map, uint8_t opcode, uint8_t dst, uint8_t first, uint8_t second) {
        emitEvex(store_, 0x66, map, dst, first, second, length);
        emitCpuOp(store_, opcode);
        emitModRm(store_, ModRmMode::Register, dst & 7, second & 7);
    };
    const auto add = [&emitVector](uint8_t dst, uint8_t left, uint8_t right) {
        emitVector(VEX_MAP_0F, 0xFE, dst, left, right);
    };
    const auto clear = [&emitVector](uint8_t dst) {
        emitVector(VEX_MAP_0F, 0xEF, dst, dst, dst);
    };
    const auto dot = [&emitVector](uint8_t dst, uint8_t data, uint8_t factors) {
        emitVector(VEX_MAP_0F38, 0x50, dst, data, factors);
    };
    const auto shift = [this](uint8_t dst, uint8_t src, uint8_t amount) {
        constexpr uint8_t extension = 6;
        emitEvex(store_, 0x66, VEX_MAP_0F, extension, dst, src, length);
        emitCpuOp(store_, 0x72);
        emitModRm(store_, ModRmMode::Register, extension, src & 7);
        store_.pushU8(amount);
    };
    const auto load = [this](uint8_t dst, MicroReg base, uint64_t vectorOffset) {
        emitEvex(store_, 0xF3, VEX_MAP_0F, dst, 0, x64RegNumber(microRegToX64Reg(base)), length, true);
        emitCpuOp(store_, 0x6F);
        emitMemoryOperand(store_, vectorOffset, dst & 7, base);
    };
    const auto store = [this](MicroReg base, uint64_t vectorOffset, uint8_t reg) {
        emitEvex(store_, 0xF3, VEX_MAP_0F, reg, 0, x64RegNumber(microRegToX64Reg(base)), length, true);
        emitCpuOp(store_, 0x7F);
        emitMemoryOperand(store_, vectorOffset, reg & 7, base);
    };

    clear(sumFirst);
    clear(weightedFirst);
    encodeLoadRegReg(count, groups, MicroOpBits::B64);
    encodeTestRegReg(count, count, MicroOpBits::B64);
    MicroJump empty{};
    encodeJump(empty, MicroCond::Zero, MicroOpBits::B32);

    encodeLoadRegImm(cursor, ApInt(1, 32), MicroOpBits::B32);
    emitVector(VEX_MAP_0F38, 0x7A, ones, 0, x64RegNumber(X64Reg::R10));
    load(coefficients, weights, 0);
    encodeLoadRegReg(cursor, input, MicroOpBits::B64);
    clear(sumSecond);
    clear(weightedSecond);
    clear(precedingFirst);
    clear(precedingSecond);
    encodeCmpRegImm(count, ApInt(2, 64), MicroOpBits::B64);
    MicroJump single{};
    encodeJump(single, MicroCond::Below, MicroOpBits::B32);

    const uint64_t loop = store_.size();
    load(firstInput, cursor, 0);
    load(secondInput, cursor, 1);
    add(precedingFirst, precedingFirst, sumFirst);
    add(precedingSecond, precedingSecond, sumSecond);
    dot(sumFirst, firstInput, ones);
    dot(sumSecond, secondInput, ones);
    dot(weightedFirst, firstInput, coefficients);
    dot(weightedSecond, secondInput, coefficients);
    encodeOpBinaryRegImm(cursor, ApInt(2 * vectorBytes, 64), MicroOp::Add, MicroOpBits::B64);
    encodeOpBinaryRegImm(count, ApInt(2, 64), MicroOp::Subtract, MicroOpBits::B64);
    encodeCmpRegImm(count, ApInt(2, 64), MicroOpBits::B64);
    MicroJump again{};
    encodeJump(again, MicroCond::AboveOrEqual, MicroOpBits::B32);
    encodePatchJump(again, loop);

    // Earlier pairs each advance by 128 bytes. The first stream precedes the second by 64 bytes.
    add(precedingFirst, precedingFirst, precedingSecond);
    shift(precedingFirst, precedingFirst, 7);
    shift(precedingSecond, sumFirst, 6);
    add(sumFirst, sumFirst, sumSecond);
    add(weightedFirst, weightedFirst, weightedSecond);
    add(weightedFirst, weightedFirst, precedingFirst);
    add(weightedFirst, weightedFirst, precedingSecond);
    encodeTestRegReg(count, count, MicroOpBits::B64);
    MicroJump even{};
    encodeJump(even, MicroCond::Zero, MicroOpBits::B32);

    encodePatchJump(single);
    load(firstInput, cursor, 0);
    shift(precedingFirst, sumFirst, 6);
    add(weightedFirst, weightedFirst, precedingFirst);
    dot(weightedFirst, firstInput, coefficients);
    dot(sumFirst, firstInput, ones);

    encodePatchJump(empty);
    encodePatchJump(even);
    store(result, 0, sumFirst);
    store(result, 1, weightedFirst);
}

void X64Encoder::encodeVecCarrylessProductSum16(MicroReg result, MicroReg input, MicroReg factors, bool finishRun)
{
    SWC_ASSERT(result.isInt() && input.isInt() && factors.isInt());
    constexpr auto     length  = EvexVectorLength::Zmm;
    constexpr MicroReg inputLo = MicroReg::floatReg(0);
    constexpr MicroReg inputHi = MicroReg::floatReg(1);
    constexpr MicroReg sumLo   = MicroReg::floatReg(2);
    constexpr MicroReg sumHi   = MicroReg::floatReg(3);
    constexpr MicroReg cross   = MicroReg::floatReg(4);
    constexpr MicroReg scratch = MicroReg::floatReg(5);
    constexpr MicroReg mask    = MicroReg::floatReg(6);

    const auto loadInput = [this](MicroReg reg, MicroReg base, uint64_t offset, bool wide) {
        emitVex(store_, 0xF3, VEX_MAP_0F, microRegToX64Reg(reg), X64Reg::Rax, microRegToX64Reg(base), false, false, wide);
        emitCpuOp(store_, 0x6F);
        emitMemoryOperand(store_, offset, reg, base);
    };
    const auto shuffleBytes = [this, mask](MicroReg reg) {
        emitVex(store_, 0x66, VEX_MAP_0F38, microRegToX64Reg(reg), microRegToX64Reg(reg), X64Reg::Xmm6, false, false, true);
        emitCpuOp(store_, 0x00);
        emitModRm(store_, reg, mask);
    };
    const auto xorWide = [this](MicroReg dst, MicroReg src) {
        emitEvex(store_, 0x66, VEX_MAP_0F, microRegToX64Reg(dst), microRegToX64Reg(dst), microRegToX64Reg(src), length, true);
        emitCpuOp(store_, 0xEF);
        emitModRm(store_, dst, src);
    };
    const auto xorNarrow = [this](MicroReg dst, MicroReg src) {
        emitVex(store_, 0x66, VEX_MAP_0F, microRegToX64Reg(dst), microRegToX64Reg(dst), microRegToX64Reg(src));
        emitCpuOp(store_, 0xEF);
        emitModRm(store_, dst, src);
    };
    const auto multiply = [this, inputHi](MicroReg dst, uint8_t selector) {
        emitEvex(store_, 0x66, VEX_MAP_0F3A, microRegToX64Reg(dst), X64Reg::Xmm0, X64Reg::Xmm1, length);
        emitCpuOp(store_, 0x44);
        emitModRm(store_, dst, inputHi);
        store_.pushU8(selector);
    };

    // Broadcast the 128-bit shuffle carried in XMM6 to both halves.
    emitVex(store_, 0x66, VEX_MAP_0F3A, X64Reg::Xmm6, X64Reg::Xmm6, X64Reg::Xmm6, false, false, true);
    emitCpuOp(store_, 0x38);
    emitModRm(store_, mask, mask);
    store_.pushU8(1);

    for (uint64_t group = 0; group < 4; ++group)
    {
        // Two AVX2 shuffles per group avoid requiring AVX-512BW.
        loadInput(inputLo, input, group * 64, true);
        loadInput(inputHi, input, group * 64 + 32, true);
        shuffleBytes(inputLo);
        shuffleBytes(inputHi);
        emitEvex(store_, 0x66, VEX_MAP_0F3A, X64Reg::Xmm0, X64Reg::Xmm0, X64Reg::Xmm1, length, true);
        emitCpuOp(store_, 0x3A);
        emitModRm(store_, inputLo, inputHi);
        store_.pushU8(1);

        if (!group)
        {
            // The 128-bit load clears the upper lanes, so the seed affects
            // only the first input lane.
            loadInput(scratch, result, 0, false);
            xorWide(inputLo, scratch);
        }

        emitEvex(store_, 0xF3, VEX_MAP_0F, X64Reg::Xmm1, X64Reg::Rax, microRegToX64Reg(factors), length, true);
        emitCpuOp(store_, 0x6F);
        // EVEX scales this signed byte displacement by the full 64-byte width.
        emitMemoryOperand(store_, group, inputHi, factors);

        if (!group)
        {
            multiply(sumLo, 0x00);
            multiply(sumHi, 0x11);
            multiply(cross, 0x01);
            multiply(inputLo, 0x10);
            xorWide(cross, inputLo);
            continue;
        }

        multiply(scratch, 0x00);
        xorWide(sumLo, scratch);
        multiply(scratch, 0x11);
        xorWide(sumHi, scratch);
        multiply(scratch, 0x01);
        multiply(inputLo, 0x10);
        emitEvex(store_, 0x66, VEX_MAP_0F3A, X64Reg::Xmm4, X64Reg::Xmm5, X64Reg::Xmm0, length, true);
        emitCpuOp(store_, 0x25);
        emitModRm(store_, cross, inputLo);
        store_.pushU8(0x96);
    }

    for (const MicroReg sum : {sumLo, sumHi, cross})
    {
        const X64Reg reg = microRegToX64Reg(sum);
        emitEvex(store_, 0x66, VEX_MAP_0F3A, reg, X64Reg::Rax, X64Reg::Xmm0, length, true);
        emitCpuOp(store_, 0x3B);
        emitModRm(store_, sum, inputLo);
        store_.pushU8(1);
        emitVex(store_, 0x66, VEX_MAP_0F, reg, reg, X64Reg::Xmm0, false, false, true);
        emitCpuOp(store_, 0xEF);
        emitModRm(store_, sum, inputLo);
        emitVex(store_, 0x66, VEX_MAP_0F3A, reg, X64Reg::Rax, X64Reg::Xmm0, false, false, true);
        emitCpuOp(store_, 0x39);
        emitModRm(store_, sum, inputLo);
        store_.pushU8(1);
        xorNarrow(sum, inputLo);
    }

    encodeOpBinaryRegRegImm(inputLo, cross, MicroOp::VecShiftLeftBytes, MicroOpBits::B128, 8);
    encodeOpBinaryRegRegImm(inputHi, cross, MicroOp::VecShiftRightBytes, MicroOpBits::B128, 8);
    xorNarrow(sumLo, inputLo);
    xorNarrow(sumHi, inputHi);
    encodeStoreVecMemReg(result, 0, sumLo, MicroOpBits::B128);
    encodeStoreVecMemReg(result, 16, sumHi, MicroOpBits::B128);

    if (finishRun)
    {
        store_.pushU8(0xC5);
        store_.pushU8(0xF8);
        store_.pushU8(0x77);
    }
}

void X64Encoder::encodeStoreZero32MemReg(MicroReg memReg, uint64_t memOffset, MicroReg zeroReg, bool finishRun)
{
    SWC_ASSERT(memReg.isInt() && zeroReg.isFloat());
    SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(memOffset));
    // The peephole requires a VEX zero idiom immediately before its store run:
    // both the named XMM value and the unmodelled upper YMM half are zero.
    emitVex(store_, 0, VEX_MAP_0F, microRegToX64Reg(zeroReg), X64Reg::Rax, microRegToX64Reg(memReg), false, false, true);
    emitCpuOp(store_, 0x11);
    emitMemoryOperand(store_, memOffset, zeroReg, memReg);
    // End each straight-line run before any branch or external/SSE boundary.
    // This leaves the modelled XMM values intact, as in GCC/LLVM memset lowering.
    if (finishRun)
    {
        store_.pushU8(0xC5);
        store_.pushU8(0xF8);
        store_.pushU8(0x77);
    }
}

void X64Encoder::encodeLoadMemReg(MicroReg memReg, uint64_t memOffset, MicroReg reg, MicroOpBits opBits)
{
    if (opBits == MicroOpBits::B256)
        return encodeStoreVecMemReg(memReg, memOffset, reg, opBits);

    SWC_ASSERT(!memReg.isFloat());
    SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(memOffset));

    if (reg.isFloat())
    {
        const uint8_t prefix = scalarFloatMovePrefix(opBits);
        emitVex(store_, prefix, VEX_MAP_0F, microRegToX64Reg(reg), X64Reg::Rax, microRegToX64Reg(memReg));
        emitCpuOp(store_, 0x11);
    }
    else
    {
        emitRex(store_, opBits, reg, memReg);
        emitSpecCpuOp(store_, getX64RegMemOpCode(MicroOp::Move), opBits);
    }

    emitMemoryOperand(store_, memOffset, reg, memReg);
}

void X64Encoder::encodeLoadMemImm(MicroReg memReg, uint64_t memOffset, const ApInt& value, MicroOpBits opBits)
{
    SWC_ASSERT(!memReg.isFloat());
    SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(memOffset));
    SWC_INTERNAL_CHECK(opBits != MicroOpBits::B128);
    uint64_t valueU64 = immediateToU64(value);

    if (!canEncodeOpImmediate(valueU64, opBits))
    {
        if (opBits == MicroOpBits::B64)
        {
            const auto lowU32  = static_cast<uint32_t>(valueU64 & 0xFFFFFFFFu);
            const auto highU32 = static_cast<uint32_t>((valueU64 >> 32) & 0xFFFFFFFFu);
            encodeLoadMemImm(memReg, memOffset, ApInt(lowU32, 64), MicroOpBits::B32);
            encodeLoadMemImm(memReg, memOffset + 4, ApInt(highU32, 64), MicroOpBits::B32);
            return;
        }

        if (opBits == MicroOpBits::B8)
            valueU64 &= 0xFF;
        else if (opBits == MicroOpBits::B16)
            valueU64 &= 0xFFFF;
        else if (opBits == MicroOpBits::B32)
            valueU64 &= 0xFFFFFFFF;
    }

    emitRex(store_, opBits, MicroReg{}, memReg);
    emitSpecB8(store_, 0xC7, opBits);
    emitMemoryOperand(store_, memOffset, MODRM_REG_0, memReg);
    emitValue(store_, valueU64, std::min(opBits, MicroOpBits::B32));
}

// ============================================================================

void X64Encoder::encodeClearReg(MicroReg reg, MicroOpBits opBits)
{
    if (reg.isFloat())
    {
        emitVex(store_, opBits == MicroOpBits::B64 ? 0x66 : 0, VEX_MAP_0F, microRegToX64Reg(reg), microRegToX64Reg(reg), microRegToX64Reg(reg));
        emitCpuOp(store_, MicroOp::FloatXor);
        emitModRm(store_, reg, reg);
    }
    else
    {
        // A 32-bit XOR also clears the upper half, with identical zero flags.
        const MicroOpBits encodedBits = opBits == MicroOpBits::B64 ? MicroOpBits::B32 : opBits;
        emitRex(store_, encodedBits, reg, reg);
        emitSpecCpuOp(store_, MicroOp::Xor, encodedBits);
        emitModRm(store_, reg, reg);
    }
}

// ============================================================================

void X64Encoder::encodeSetCondReg(MicroReg reg, MicroCond cpuCond)
{
    emitRex(store_, MicroOpBits::B8, MicroReg{}, reg);
    emitCpuOp(store_, 0x0F);

    switch (cpuCond)
    {
        case MicroCond::Above:
            emitCpuOp(store_, 0x97);
            break;
        case MicroCond::Overflow:
            emitCpuOp(store_, 0x90);
            break;
        case MicroCond::NotOverflow:
            emitCpuOp(store_, 0x91);
            break;
        case MicroCond::AboveOrEqual:
            emitCpuOp(store_, 0x93);
            break;
        case MicroCond::Greater:
            emitCpuOp(store_, 0x9F);
            break;
        case MicroCond::NotEqual:
        case MicroCond::NotZero:
            emitCpuOp(store_, 0x95);
            break;
        case MicroCond::NotAbove:
            emitCpuOp(store_, 0x96);
            break;
        case MicroCond::Below:
            emitCpuOp(store_, 0x92);
            break;
        case MicroCond::BelowOrEqual:
            emitCpuOp(store_, 0x96);
            break;
        case MicroCond::Equal:
        case MicroCond::Zero:
            emitCpuOp(store_, 0x94);
            break;
        case MicroCond::GreaterOrEqual:
            emitCpuOp(store_, 0x9D);
            break;
        case MicroCond::Less:
            emitCpuOp(store_, 0x9C);
            break;
        case MicroCond::LessOrEqual:
            emitCpuOp(store_, 0x9E);
            break;
        case MicroCond::Parity:
        case MicroCond::EvenParity:
            emitCpuOp(store_, 0x9A);
            break;
        case MicroCond::NotParity:
        case MicroCond::NotEvenParity:
            emitCpuOp(store_, 0x9B);
            break;
        case MicroCond::Sign:
            emitCpuOp(store_, 0x98);
            break;
        case MicroCond::NotSign:
            emitCpuOp(store_, 0x99);
            break;
        default:
            SWC_UNREACHABLE();
    }

    emitModRm(store_, MODRM_REG_0, reg);
}

void X64Encoder::encodeLoadCondRegReg(MicroReg regDst, MicroReg regSrc, MicroCond setType, MicroOpBits opBits)
{
    opBits = std::max(opBits, MicroOpBits::B32);
    emitRex(store_, opBits, regDst, regSrc);
    emitCpuOp(store_, 0x0F);

    switch (setType)
    {
        case MicroCond::Overflow:
            emitCpuOp(store_, 0x40);
            break;
        case MicroCond::NotOverflow:
            emitCpuOp(store_, 0x41);
            break;
        case MicroCond::Below:
            emitCpuOp(store_, 0x42);
            break;
        case MicroCond::AboveOrEqual:
            emitCpuOp(store_, 0x43);
            break;
        case MicroCond::Equal:
        case MicroCond::Zero:
            emitCpuOp(store_, 0x44);
            break;
        case MicroCond::NotEqual:
        case MicroCond::NotZero:
            emitCpuOp(store_, 0x45);
            break;
        case MicroCond::BelowOrEqual:
        case MicroCond::NotAbove:
            emitCpuOp(store_, 0x46);
            break;
        case MicroCond::Above:
            emitCpuOp(store_, 0x47);
            break;
        case MicroCond::Sign:
            emitCpuOp(store_, 0x48);
            break;
        case MicroCond::NotSign:
            emitCpuOp(store_, 0x49);
            break;
        case MicroCond::Parity:
        case MicroCond::EvenParity:
            emitCpuOp(store_, 0x4A);
            break;
        case MicroCond::NotParity:
        case MicroCond::NotEvenParity:
            emitCpuOp(store_, 0x4B);
            break;
        case MicroCond::Less:
            emitCpuOp(store_, 0x4C);
            break;
        case MicroCond::GreaterOrEqual:
            emitCpuOp(store_, 0x4D);
            break;
        case MicroCond::LessOrEqual:
            emitCpuOp(store_, 0x4E);
            break;
        case MicroCond::Greater:
            emitCpuOp(store_, 0x4F);
            break;
        default:
            SWC_UNREACHABLE();
    }

    emitModRm(store_, regDst, regSrc);
}

// ============================================================================

void X64Encoder::encodeVecTestReg(MicroReg reg)
{
    SWC_ASSERT(reg.isFloat());
    emitVex(store_, 0x66, VEX_MAP_0F38, microRegToX64Reg(reg), X64Reg::Rax, microRegToX64Reg(reg));
    emitCpuOp(store_, 0x17);
    emitModRm(store_, reg, reg);
}

void X64Encoder::encodeTestRegReg(MicroReg reg0, MicroReg reg1, MicroOpBits opBits)
{
    SWC_ASSERT(reg0.isInt() && reg1.isInt());
    emitRex(store_, opBits, reg1, reg0);
    emitSpecCpuOp(store_, MicroOp::Test, opBits);
    emitModRm(store_, reg1, reg0);
}

void X64Encoder::encodeTestRegImm(MicroReg reg, const ApInt& value, MicroOpBits opBits)
{
    SWC_ASSERT(reg.isInt());
    const uint64_t valueU64 = immediateToU64(value);
    SWC_INTERNAL_CHECK(canEncodeOpImmediate(valueU64, opBits));
    emitRex(store_, opBits, MicroReg{}, reg);
    emitSpecCpuOp(store_, 0xF7, opBits);
    emitModRm(store_, MODRM_REG_0, reg);
    emitValue(store_, valueU64, std::min(opBits, MicroOpBits::B32));
}

void X64Encoder::encodeCmpRegReg(MicroReg reg0, MicroReg reg1, MicroOpBits opBits)
{
    if (reg0.isFloat())
    {
        SWC_ASSERT(!reg1.isInt());

        emitVex(store_, opBits == MicroOpBits::B64 ? 0x66 : 0, VEX_MAP_0F, microRegToX64Reg(reg0), X64Reg::Rax, microRegToX64Reg(reg1));
        emitCpuOp(store_, 0x2F);
        emitModRm(store_, reg0, reg1);
    }
    else
    {
        emitRex(store_, opBits, reg1, reg0);
        emitSpecCpuOp(store_, MicroOp::Compare, opBits);
        emitModRm(store_, reg1, reg0);
    }
}

void X64Encoder::encodeCmpRegImm(MicroReg reg, const ApInt& value, MicroOpBits opBits)
{
    SWC_ASSERT(!reg.isFloat());
    const uint64_t valueU64 = immediateToU64(value);

    if (valueU64 == 0)
    {
        SWC_ASSERT(reg.isInt());
        emitRex(store_, opBits, reg, reg);
        emitSpecCpuOp(store_, MicroOp::Test, opBits);
        emitModRm(store_, reg, reg);
        return;
    }

    if (opBits == MicroOpBits::B8)
    {
        emitRex(store_, opBits, MicroReg{}, reg);
        emitCpuOp(store_, 0x80);
        emitModRm(store_, MODRM_REG_7, reg);
        emitValue(store_, valueU64, MicroOpBits::B8);
    }
    else if (canEncode8(valueU64, opBits))
    {
        emitRex(store_, opBits, MicroReg{}, reg);
        emitCpuOp(store_, 0x83);
        emitModRm(store_, MODRM_REG_7, reg);
        emitValue(store_, valueU64, MicroOpBits::B8);
    }
    else if (canEncodeOpImmediate(valueU64, opBits))
    {
        emitRex(store_, opBits, MicroReg{}, reg);
        emitCpuOp(store_, 0x81);
        emitModRm(store_, MODRM_REG_7, reg);
        emitValue(store_, valueU64, std::min(opBits, MicroOpBits::B32));
    }
    else
    {
        SWC_INTERNAL_ERROR();
    }
}

void X64Encoder::encodeTestMemReg(MicroReg memReg, uint64_t memOffset, MicroReg reg, MicroOpBits opBits)
{
    SWC_ASSERT((memReg.isInt() || memReg.isInstructionPointer()) && reg.isInt());
    SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(memOffset));
    emitRex(store_, opBits, reg, memReg);
    emitSpecCpuOp(store_, MicroOp::Test, opBits);
    emitMemoryOperand(store_, memOffset, reg, memReg);
}

void X64Encoder::encodeTestMemImm(MicroReg memReg, uint64_t memOffset, const ApInt& value, MicroOpBits opBits)
{
    SWC_ASSERT(memReg.isInt() || memReg.isInstructionPointer());
    SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(memOffset));
    const uint64_t valueU64 = immediateToU64(value);
    SWC_INTERNAL_CHECK(canEncodeOpImmediate(valueU64, opBits));
    emitRex(store_, opBits, MicroReg{}, memReg);
    emitSpecCpuOp(store_, 0xF7, opBits);
    emitMemoryOperand(store_, memOffset, MODRM_REG_0, memReg);
    emitValue(store_, valueU64, std::min(opBits, MicroOpBits::B32));
}

void X64Encoder::encodeCmpMemReg(MicroReg memReg, uint64_t memOffset, MicroReg reg, MicroOpBits opBits)
{
    SWC_ASSERT(!memReg.isFloat());
    SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(memOffset));
    SWC_ASSERT(!reg.isFloat());

    emitRex(store_, opBits, reg, memReg);
    emitSpecCpuOp(store_, MicroOp::Compare, opBits);
    emitMemoryOperand(store_, memOffset, reg, memReg);
}

void X64Encoder::encodeCmpMemImm(MicroReg memReg, uint64_t memOffset, const ApInt& value, MicroOpBits opBits)
{
    SWC_ASSERT(!memReg.isFloat());
    SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(memOffset));
    const uint64_t valueU64 = immediateToU64(value);

    if (opBits == MicroOpBits::B8)
    {
        emitRex(store_, opBits, MicroReg{}, memReg);
        emitCpuOp(store_, 0x80);
        emitMemoryOperand(store_, memOffset, MODRM_REG_7, memReg);
        emitValue(store_, valueU64, MicroOpBits::B8);
    }
    else if (canEncode8(valueU64, opBits))
    {
        emitRex(store_, opBits, MicroReg{}, memReg);
        emitCpuOp(store_, 0x83);
        emitMemoryOperand(store_, memOffset, MODRM_REG_7, memReg);
        emitValue(store_, valueU64, MicroOpBits::B8);
    }
    else if (canEncodeOpImmediate(valueU64, opBits))
    {
        emitRex(store_, opBits, MicroReg{}, memReg);
        emitCpuOp(store_, 0x81);
        emitMemoryOperand(store_, memOffset, MODRM_REG_7, memReg);
        emitValue(store_, valueU64, opBits == MicroOpBits::B16 ? opBits : MicroOpBits::B32);
    }
    else
    {
        SWC_INTERNAL_ERROR();
    }
}

// ============================================================================

void X64Encoder::encodeOpUnaryMem(MicroReg memReg, uint64_t memOffset, MicroOp op, MicroOpBits opBits)
{
    SWC_ASSERT(!memReg.isFloat());
    SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(memOffset));

    ///////////////////////////////////////////
    if (op == MicroOp::Add || op == MicroOp::Subtract)
    {
        // A memory step of one is ADD/SUB [mem], 1 rather than INC/DEC: one
        // fused uop less on Intel cores before Ice Lake. No reader relies on
        // the CF that INC/DEC would preserve: the flags model treats this
        // form as overwriting the flags, and the folds prove CF dead.
        emitRex(store_, opBits, MicroReg{}, memReg);
        emitSpecCpuOp(store_, opBits == MicroOpBits::B8 ? 0x80 : 0x83, opBits);
        emitMemoryOperand(store_, memOffset, op == MicroOp::Add ? MODRM_REG_0 : MODRM_REG_5, memReg);
        store_.pushU8(1);
    }

    ///////////////////////////////////////////

    else if (op == MicroOp::BitwiseNot)
    {
        emitRex(store_, opBits, MicroReg{}, memReg);
        emitSpecCpuOp(store_, MicroOp::BitwiseNot, opBits);
        emitMemoryOperand(store_, memOffset, MODRM_REG_2, memReg);
    }

    ///////////////////////////////////////////

    else if (op == MicroOp::Negate)
    {
        emitRex(store_, opBits, MicroReg{}, memReg);
        emitSpecCpuOp(store_, MicroOp::BitwiseNot, opBits);
        emitMemoryOperand(store_, memOffset, MODRM_REG_3, memReg);
    }

    ///////////////////////////////////////////

    else
    {
        SWC_INTERNAL_ERROR();
    }
}

void X64Encoder::encodeOpUnaryAmcMem(MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOp op, MicroOpBits opBits)
{
    SWC_ASSERT(regBase.isInt() && regMul.isInt());
    SWC_ASSERT(op == MicroOp::Add || op == MicroOp::Subtract || op == MicroOp::BitwiseNot || op == MicroOp::Negate);
    SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(addValue));

    auto baseX64 = microRegToX64Reg(regBase);
    auto mulX64  = microRegToX64Reg(regMul);
    if (mulX64 == X64Reg::Rsp)
    {
        SWC_ASSERT(mulValue == 1);
        std::swap(regBase, regMul);
        baseX64 = microRegToX64Reg(regBase);
        mulX64  = microRegToX64Reg(regMul);
    }

    if (opBits == MicroOpBits::B16)
        store_.pushU8(0x66);

    const bool indexExtended = isExtendedReg(mulX64);
    const bool baseExtended  = isExtendedReg(baseX64);
    if (opBits == MicroOpBits::B64 || indexExtended || baseExtended)
        store_.pushU8(getRex(opBits == MicroOpBits::B64, false, indexExtended, baseExtended));

    const bool increment = op == MicroOp::Add || op == MicroOp::Subtract;
    // In this unary instruction family Add/Subtract are a step of one,
    // encoded as ADD/SUB [amc], 1 (one fused uop less than INC/DEC on Intel
    // cores before Ice Lake). The fold creating them proves the flags dead,
    // and reuseIndexedResultFlags reads only SF and ZF, which match.
    if (increment)
        emitSpecCpuOp(store_, opBits == MicroOpBits::B8 ? 0x80 : 0x83, opBits);
    else
        emitSpecCpuOp(store_, MicroOp::BitwiseNot, opBits);

    const bool    forcedDisplacement = baseX64 == X64Reg::R13 || baseX64 == X64Reg::Rbp;
    const auto    mod                = forcedDisplacement || addValue != 0 ? (canEncodeSigned8(addValue) ? ModRmMode::Displacement8 : ModRmMode::Displacement32) : ModRmMode::Memory;
    const uint8_t group              = op == MicroOp::Add ? MODRM_REG_0 : op == MicroOp::Subtract ? MODRM_REG_5
                                                                      : op == MicroOp::BitwiseNot ? MODRM_REG_2
                                                                                                  : MODRM_REG_3;
    emitModRm(store_, mod, group, MODRM_RM_SIB);

    SWC_ASSERT(mulValue == 1 || mulValue == 2 || mulValue == 4 || mulValue == 8);
    emitSib(store_, static_cast<uint8_t>(log2(mulValue)), encodeReg(mulX64) & 0b111, encodeReg(baseX64) & 0b111);
    if (forcedDisplacement || addValue != 0)
        emitValue(store_, addValue, canEncodeSigned8(addValue) ? MicroOpBits::B8 : MicroOpBits::B32);
    if (increment)
        store_.pushU8(1);
}

void X64Encoder::encodeOpUnaryReg(MicroReg reg, MicroOp op, MicroOpBits opBits)
{
    ///////////////////////////////////////////

    if (op == MicroOp::Add || op == MicroOp::Subtract)
    {
        emitRex(store_, opBits, MicroReg{}, reg);
        emitSpecCpuOp(store_, opBits == MicroOpBits::B8 ? 0xFE : 0xFF, opBits);
        emitModRm(store_, op == MicroOp::Add ? MODRM_REG_0 : MODRM_REG_1, reg);
    }

    ///////////////////////////////////////////

    else if (op == MicroOp::BitwiseNot)
    {
        emitRex(store_, opBits, MicroReg{}, reg);
        emitSpecCpuOp(store_, MicroOp::BitwiseNot, opBits);
        emitModRm(store_, MODRM_REG_2, reg);
    }

    ///////////////////////////////////////////

    else if (op == MicroOp::Negate)
    {
        SWC_ASSERT(!reg.isFloat());

        emitRex(store_, opBits, MicroReg{}, reg);
        emitSpecCpuOp(store_, MicroOp::BitwiseNot, opBits);
        emitModRm(store_, MODRM_REG_3, reg);
    }

    ///////////////////////////////////////////

    else if (op == MicroOp::ByteSwap)
    {
        if (opBits == MicroOpBits::B16)
        {
            // rol r16, 8  (C1 /0 ib)
            emitRex(store_, opBits, MicroReg{}, reg);
            emitCpuOp(store_, 0xC1);
            emitModRm(store_, MODRM_REG_0, reg);
            emitValue(store_, 0x08, MicroOpBits::B8);
        }
        else
        {
            SWC_ASSERT(opBits == MicroOpBits::B16 || opBits == MicroOpBits::B32 || opBits == MicroOpBits::B64);
            emitRex(store_, opBits, MicroReg{}, reg);
            emitCpuOp(store_, 0x0F);
            emitCpuOp(store_, 0xC8, reg);
        }
    }

    ///////////////////////////////////////////

    else
    {
        SWC_INTERNAL_ERROR();
    }
}

void X64Encoder::encodeOpBinaryRegMem(MicroReg regDst, MicroReg memReg, uint64_t memOffset, MicroOp op, MicroOpBits opBits)
{
    SWC_ASSERT(!memReg.isFloat());
    SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(memOffset));

    ///////////////////////////////////////////
    // Float arithmetic reads memory directly, exactly as the register form does
    // but with a memory ModRM. Without this the operand has to be loaded into a
    // register first, which is a whole extra instruction every time a value
    // comes from a spill slot.
    if (regDst.isFloat())
    {
        // Scalar roots must not read the adjacent lane. Clear the destination
        // to avoid a false dependency through the preserved upper XMM lanes.
        if (op == MicroOp::FloatSqrt)
            encodeClearReg(regDst, MicroOpBits::B128);
        const bool    isBitwise = op == MicroOp::FloatAnd || op == MicroOp::FloatXor;
        const uint8_t prefix    = floatArithmeticPrefix(opBits, isBitwise);
        emitVex(store_, prefix, VEX_MAP_0F, microRegToX64Reg(regDst), microRegToX64Reg(regDst), microRegToX64Reg(memReg));
        emitCpuOp(store_, op);
        emitMemoryOperand(store_, memOffset, encodeReg(regDst), memReg);
    }

    ///////////////////////////////////////////

    else if (op == MicroOp::Add || op == MicroOp::Subtract || op == MicroOp::And || op == MicroOp::Or || op == MicroOp::Xor)
    {
        emitRex(store_, opBits, regDst, memReg);
        emitSpecCpuOp(store_, getX64RegMemOpCode(op), opBits);
        emitMemoryOperand(store_, memOffset, encodeReg(regDst), memReg);
    }

    ///////////////////////////////////////////

    else if (op == MicroOp::MultiplySigned)
    {
        if (opBits == MicroOpBits::B8)
        {
            // One-operand IMUL r/m8 from memory: AL * [mem] -> AX, OF correct for s8.
            emitRex(store_, opBits, MicroReg{}, memReg);
            emitSpecCpuOp(store_, MicroOp::BitwiseNot, opBits);
            emitMemoryOperand(store_, memOffset, MODRM_REG_5, memReg);
        }
        else
        {
            emitRex(store_, opBits, regDst, memReg);
            emitCpuOp(store_, 0x0F);
            emitCpuOp(store_, 0xAF);
            emitMemoryOperand(store_, memOffset, encodeReg(regDst), memReg);
        }
    }

    ///////////////////////////////////////////

    else if (op == MicroOp::ByteSwap)
    {
        SWC_ASSERT(regDst.isInt() && (opBits == MicroOpBits::B32 || opBits == MicroOpBits::B64));
        emitRex(store_, opBits, regDst, memReg);
        emitCpuOp(store_, 0x0F);
        emitCpuOp(store_, 0x38);
        emitCpuOp(store_, 0xF0);
        emitMemoryOperand(store_, memOffset, encodeReg(regDst), memReg);
    }

    ///////////////////////////////////////////

    else if (op == MicroOp::PopCount || op == MicroOp::LeadingZeroCount || op == MicroOp::TrailingZeroCount)
    {
        SWC_ASSERT(opBits != MicroOpBits::B8);
        emitCpuOp(store_, 0xF3);
        emitRex(store_, opBits, regDst, memReg);
        emitCpuOp(store_, 0x0F);
        emitCpuOp(store_, op);
        emitMemoryOperand(store_, memOffset, encodeReg(regDst), memReg);
    }

    ///////////////////////////////////////////

    else
    {
        SWC_INTERNAL_ERROR();
    }
}

void X64Encoder::encodeOpBinaryRegAmcMem(MicroReg regDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOp op, MicroOpBits opBits)
{
    SWC_ASSERT((regDst.isInt() || regDst.isFloat()) && regBase.isInt() && regMul.isInt());
    encodeAmcReg(store_, regDst, opBits, regBase, regMul, mulValue, addValue, MicroOpBits::B64, op, false);
}

void X64Encoder::encodeOpBinaryAmcMemReg(MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroReg regSrc, MicroOp op, MicroOpBits opBits)
{
    SWC_ASSERT(regBase.isInt() && regMul.isInt() && regSrc.isInt());
    encodeAmcReg(store_, regSrc, opBits, regBase, regMul, mulValue, addValue, MicroOpBits::B64, op, true);
}

void X64Encoder::encodeOpBinaryAmcMemImm(MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, const ApInt& value, MicroOp op, MicroOpBits opBits)
{
    SWC_ASSERT(regBase.isInt() && regMul.isInt());
    return encodeAmcOpImm(store_, regBase, regMul, mulValue, addValue, value, op, opBits);
}

void X64Encoder::encodeOpBinaryRegReg(MicroReg regDst, MicroReg regSrc, MicroOp op, MicroOpBits opBits)
{
    ///////////////////////////////////////////

    SWC_ASSERT(op != MicroOp::ConvertUIntToFloat64);

    ///////////////////////////////////////////
    if (isShaMicroOp(op))
    {
        SWC_ASSERT(opBits == MicroOpBits::B128 && regDst.isFloat() && regSrc.isFloat());
        emitRex(store_, MicroOpBits::Zero, regDst, regSrc);
        emitCpuOp(store_, 0x0F);

        if (op >= MicroOp::VecSha1Rounds4Phase0)
        {
            emitCpuOp(store_, 0x3A);
            emitCpuOp(store_, 0xCC);
            emitModRm(store_, regDst, regSrc);
            emitValue(store_, static_cast<uint8_t>(op) - static_cast<uint8_t>(MicroOp::VecSha1Rounds4Phase0), MicroOpBits::B8);
        }
        else
        {
            // The six register-only SHA opcodes follow the MicroOp order above.
            emitCpuOp(store_, 0x38);
            emitCpuOp(store_, static_cast<uint8_t>(0xC8 + static_cast<uint8_t>(op) - static_cast<uint8_t>(MicroOp::VecSha1NextE)));
            emitModRm(store_, regDst, regSrc);
        }

        return;
    }

    // Keep two-operand Micro operations in VEX form too: a caller may leave
    // the volatile upper YMM halves dirty, even when this function uses only XMM.
    if (isVecMicroOp(op))
    {
        SWC_ASSERT(opBits >= MicroOpBits::B128 && regDst.isFloat() && regSrc.isFloat());

        const VecOpEncoding enc = vecOpEncoding(op);
        SWC_ASSERT(enc.map == VEX_MAP_0F && enc.prefix == 0x66);
        emitVex(store_, enc.prefix, enc.map, microRegToX64Reg(regDst), microRegToX64Reg(regDst), microRegToX64Reg(regSrc), false, false, opBits == MicroOpBits::B256);
        emitCpuOp(store_, enc.opcode);
        emitModRm(store_, regDst, regSrc);
        return;
    }

    ///////////////////////////////////////////
    if (regDst.isFloat() && regSrc.isInt())
    {
        const bool wide = op == MicroOp::ConvertInt64ToFloat32 || (opBits == MicroOpBits::B64 && op != MicroOp::ConvertInt32ToFloat64);
        SWC_ASSERT(op != MicroOp::ConvertInt64ToFloat32 || opBits == MicroOpBits::B32);
        SWC_ASSERT(op != MicroOp::ConvertInt32ToFloat64 || opBits == MicroOpBits::B64);
        emitVex(store_, opBits == MicroOpBits::B64 ? 0xF2 : 0xF3, VEX_MAP_0F, microRegToX64Reg(regDst), microRegToX64Reg(regDst), microRegToX64Reg(regSrc), wide);
        emitCpuOp(store_, op);
        emitModRm(store_, regDst, regSrc);
    }

    else if (regDst.isInt() && regSrc.isFloat())
    {
        emitVex(store_, opBits == MicroOpBits::B64 ? 0xF2 : 0xF3, VEX_MAP_0F, microRegToX64Reg(regDst), X64Reg::Rax, microRegToX64Reg(regSrc), opBits == MicroOpBits::B64);
        emitCpuOp(store_, op);
        emitModRm(store_, regDst, regSrc);
    }

    else if (regDst.isFloat() && regSrc.isFloat())
    {
        // A scalar root takes its preserved upper lanes from the source, avoiding
        // a dependency on the old destination without evaluating another lane.
        const MicroReg merge     = op == MicroOp::FloatSqrt ? regSrc : regDst;
        const bool     isBitwise = op == MicroOp::FloatAnd || op == MicroOp::FloatXor;
        const uint8_t  prefix    = floatArithmeticPrefix(opBits, isBitwise);
        emitVex(store_, prefix, VEX_MAP_0F, microRegToX64Reg(regDst), microRegToX64Reg(merge), microRegToX64Reg(regSrc));
        emitCpuOp(store_, op);
        emitModRm(store_, regDst, regSrc);
    }

    ///////////////////////////////////////////

    else if (op == MicroOp::DivideUnsigned ||
             op == MicroOp::DivideSigned ||
             op == MicroOp::ModuloUnsigned ||
             op == MicroOp::ModuloSigned)
    {
        const auto rax = x64RegToMicroReg(X64Reg::Rax);
        if ((op == MicroOp::DivideSigned || op == MicroOp::ModuloSigned) && opBits == MicroOpBits::B8)
            encodeLoadSignedExtendRegReg(rax, rax, MicroOpBits::B32, MicroOpBits::B8);
        else if (opBits == MicroOpBits::B8)
            encodeLoadZeroExtendRegReg(rax, rax, MicroOpBits::B32, MicroOpBits::B8);
        else if (op == MicroOp::DivideUnsigned || op == MicroOp::ModuloUnsigned)
            encodeClearReg(x64RegToMicroReg(X64Reg::Rdx), opBits);
        else
        {
            emitRex(store_, opBits);
            emitCpuOp(store_, 0x99); // cdq
        }

        emitRex(store_, opBits, rax, regSrc);
        emitSpecCpuOp(store_, MicroOp::BitwiseNot, opBits);
        if (op == MicroOp::DivideUnsigned || op == MicroOp::ModuloUnsigned)
            emitModRm(store_, MODRM_REG_6, regSrc);
        else if (op == MicroOp::DivideSigned || op == MicroOp::ModuloSigned)
            emitModRm(store_, MODRM_REG_7, regSrc);

        if ((op == MicroOp::ModuloUnsigned || op == MicroOp::ModuloSigned) && opBits == MicroOpBits::B8)
            encodeOpBinaryRegImm(rax, ApInt(8, 64), MicroOp::ShiftRight, MicroOpBits::B32); // AH => AL
        else if (op == MicroOp::ModuloUnsigned || op == MicroOp::ModuloSigned)
            encodeLoadRegReg(rax, x64RegToMicroReg(X64Reg::Rdx), opBits);
    }

    ///////////////////////////////////////////

    else if (op == MicroOp::MultiplyUnsigned || op == MicroOp::MultiplyWideSigned || op == MicroOp::MultiplyWideUnsigned)
    {
        SWC_ASSERT(op == MicroOp::MultiplyUnsigned || opBits == MicroOpBits::B32 || opBits == MicroOpBits::B64);
        const auto rax = x64RegToMicroReg(X64Reg::Rax);
        emitRex(store_, opBits, rax, regSrc);
        emitSpecCpuOp(store_, MicroOp::BitwiseNot, opBits);
        emitModRm(store_, op == MicroOp::MultiplyWideSigned ? MODRM_REG_5 : MODRM_REG_4, regSrc);
    }

    ///////////////////////////////////////////

    else if (op == MicroOp::MultiplyHighSigned || op == MicroOp::MultiplyHighUnsigned)
    {
        // One-operand MUL/IMUL leaves the high half in RDX; the result contract of
        // the micro op is RAX, so move it there, like ModuloUnsigned does.
        SWC_ASSERT(opBits == MicroOpBits::B32 || opBits == MicroOpBits::B64);
        const auto rax = x64RegToMicroReg(X64Reg::Rax);
        emitRex(store_, opBits, rax, regSrc);
        emitSpecCpuOp(store_, MicroOp::BitwiseNot, opBits);
        emitModRm(store_, op == MicroOp::MultiplyHighUnsigned ? MODRM_REG_4 : MODRM_REG_5, regSrc);
        encodeLoadRegReg(rax, x64RegToMicroReg(X64Reg::Rdx), opBits);
    }

    ///////////////////////////////////////////

    else if (op == MicroOp::MultiplySigned)
    {
        if (opBits == MicroOpBits::B8)
        {
            // Two-operand IMUL has no 8-bit form. Use one-operand IMUL r/m8 (F6 /5):
            // AL * r/m8 -> AX, with OF=1 when the result doesn't fit in s8.
            const auto rax = x64RegToMicroReg(X64Reg::Rax);
            emitRex(store_, opBits, rax, regSrc);
            emitSpecCpuOp(store_, MicroOp::BitwiseNot, opBits);
            emitModRm(store_, MODRM_REG_5, regSrc);
        }
        else
        {
            emitRex(store_, opBits, regDst, regSrc);
            emitCpuOp(store_, 0x0F);
            emitCpuOp(store_, 0xAF);
            emitModRm(store_, regDst, regSrc);
        }
    }

    ///////////////////////////////////////////

    else if (op == MicroOp::RotateLeft ||
             op == MicroOp::RotateRight ||
             op == MicroOp::ShiftArithmeticLeft ||
             op == MicroOp::ShiftArithmeticRight ||
             op == MicroOp::ShiftLeft ||
             op == MicroOp::ShiftRight)
    {
        SWC_ASSERT(microRegToX64Reg(regSrc) == X64Reg::Rcx);
        emitRex(store_, opBits, MicroReg{}, regDst);
        emitSpecCpuOp(store_, 0xD3, opBits);
        if (op == MicroOp::RotateLeft)
            emitModRm(store_, MODRM_REG_0, regDst);
        else if (op == MicroOp::RotateRight)
            emitModRm(store_, MODRM_REG_1, regDst);
        else if (op == MicroOp::ShiftArithmeticLeft || op == MicroOp::ShiftLeft)
            emitModRm(store_, MODRM_REG_4, regDst);
        else if (op == MicroOp::ShiftArithmeticRight)
            emitModRm(store_, MODRM_REG_7, regDst);
        else if (op == MicroOp::ShiftRight)
            emitModRm(store_, MODRM_REG_5, regDst);
    }

    ///////////////////////////////////////////

    else if (op == MicroOp::Add ||
             op == MicroOp::Subtract ||
             op == MicroOp::Xor ||
             op == MicroOp::And ||
             op == MicroOp::Or)
    {
        emitRex(store_, opBits, regSrc, regDst);
        emitSpecCpuOp(store_, op, opBits);
        emitModRm(store_, regSrc, regDst);
    }

    ///////////////////////////////////////////

    else if (op == MicroOp::Exchange)
    {
        emitRex(store_, opBits, regSrc, regDst);
        emitSpecCpuOp(store_, MicroOp::Exchange, opBits);
        emitModRm(store_, regSrc, regDst);
    }

    ///////////////////////////////////////////

    else if (op == MicroOp::BitScanForward || op == MicroOp::BitScanReverse)
    {
        if (opBits == MicroOpBits::B8)
        {
            encodeLoadZeroExtendRegReg(regDst, regSrc, MicroOpBits::B16, MicroOpBits::B8);
            emitRex(store_, MicroOpBits::B16, regDst, regDst);
            emitCpuOp(store_, 0x0F);
            emitCpuOp(store_, op);
            emitModRm(store_, regDst, regDst);
        }
        else
        {
            emitRex(store_, opBits, regDst, regSrc);
            emitCpuOp(store_, 0x0F);
            emitCpuOp(store_, op);
            emitModRm(store_, regDst, regSrc);
        }
    }

    ///////////////////////////////////////////

    else if (op == MicroOp::LeadingZeroCount || op == MicroOp::TrailingZeroCount)
    {
        // The bit scans with the count prefix: defined at zero as the operand width. They exist
        // at 16, 32 and 64 bits; a byte operand is widened by the caller, since the 16-bit count
        // of a widened byte answers 16 at zero where the byte's width is 8.
        SWC_ASSERT(opBits != MicroOpBits::B8);
        emitCpuOp(store_, 0xF3);
        emitRex(store_, opBits, regDst, regSrc);
        emitCpuOp(store_, 0x0F);
        emitCpuOp(store_, op);
        emitModRm(store_, regDst, regSrc);
    }

    ///////////////////////////////////////////

    else if (op == MicroOp::PopCount)
    {
        if (opBits == MicroOpBits::B8)
        {
            encodeLoadZeroExtendRegReg(regDst, regSrc, MicroOpBits::B16, MicroOpBits::B8);
            emitCpuOp(store_, 0xF3);
            emitRex(store_, MicroOpBits::B16, regDst, regDst);
            emitCpuOp(store_, 0x0F);
            emitCpuOp(store_, MicroOp::PopCount);
            emitModRm(store_, regDst, regDst);
        }
        else
        {
            emitCpuOp(store_, 0xF3);
            emitRex(store_, opBits, regDst, regSrc);
            emitCpuOp(store_, 0x0F);
            emitCpuOp(store_, MicroOp::PopCount);
            emitModRm(store_, regDst, regSrc);
        }
    }

    ///////////////////////////////////////////

    else
    {
        SWC_INTERNAL_ERROR();
    }
}

void X64Encoder::encodeOpBinaryMemReg(MicroReg memReg, uint64_t memOffset, MicroReg reg, MicroOp op, MicroOpBits opBits)
{
    SWC_ASSERT(!memReg.isFloat());
    SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(memOffset));
    SWC_ASSERT(!reg.isFloat());
    SWC_ASSERT(!(op == MicroOp::DivideUnsigned || op == MicroOp::DivideSigned || op == MicroOp::ModuloUnsigned || op == MicroOp::ModuloSigned || op == MicroOp::MultiplySigned || op == MicroOp::MultiplyUnsigned || op == MicroOp::MultiplyWideSigned || op == MicroOp::MultiplyWideUnsigned || op == MicroOp::MultiplyHighSigned || op == MicroOp::MultiplyHighUnsigned));

    ///////////////////////////////////////////

    if (op == MicroOp::RotateLeft ||
        op == MicroOp::RotateRight ||
        op == MicroOp::ShiftArithmeticLeft ||
        op == MicroOp::ShiftArithmeticRight ||
        op == MicroOp::ShiftRight ||
        op == MicroOp::ShiftLeft)
    {
        SWC_ASSERT(microRegToX64Reg(reg) == X64Reg::Rcx);
        emitRex(store_, opBits, MicroReg{}, memReg);
        emitSpecCpuOp(store_, 0xD3, opBits);
        if (op == MicroOp::RotateLeft)
            emitMemoryOperand(store_, memOffset, MODRM_REG_0, memReg);
        else if (op == MicroOp::RotateRight)
            emitMemoryOperand(store_, memOffset, MODRM_REG_1, memReg);
        else if (op == MicroOp::ShiftArithmeticLeft || op == MicroOp::ShiftLeft)
            emitMemoryOperand(store_, memOffset, MODRM_REG_4, memReg);
        else if (op == MicroOp::ShiftArithmeticRight)
            emitMemoryOperand(store_, memOffset, MODRM_REG_7, memReg);
        else if (op == MicroOp::ShiftRight)
            emitMemoryOperand(store_, memOffset, MODRM_REG_5, memReg);
    }

    ///////////////////////////////////////////

    else
    {
        emitRex(store_, opBits, reg, memReg);
        emitSpecCpuOp(store_, op, opBits);
        emitMemoryOperand(store_, memOffset, encodeReg(reg), memReg);
    }
}

void X64Encoder::encodeOpBinaryRegImm(MicroReg reg, const ApInt& valueInt, MicroOp op, MicroOpBits opBits)
{
    const uint64_t value = immediateToU64(valueInt);

    ///////////////////////////////////////////
    // Packed 32-bit lane shift by an immediate count.
    if (op == MicroOp::VecShiftLeft32 || op == MicroOp::VecShiftRight32)
    {
        SWC_ASSERT(opBits >= MicroOpBits::B128 && reg.isFloat());
        SWC_ASSERT(value <= 31);
        emitVex(store_, 0x66, VEX_MAP_0F, X64Reg::Rax, microRegToX64Reg(reg), microRegToX64Reg(reg), false, false, opBits == MicroOpBits::B256);
        emitCpuOp(store_, 0x72);
        emitModRm(store_, op == MicroOp::VecShiftLeft32 ? MODRM_REG_6 : MODRM_REG_2, reg);
        emitValue(store_, value, MicroOpBits::B8);
        return;
    }

    ///////////////////////////////////////////

    if (op == MicroOp::FloatRound)
    {
        SWC_ASSERT(reg.isFloat());
        SWC_ASSERT(opBits == MicroOpBits::B32 || opBits == MicroOpBits::B64);
        SWC_ASSERT(value <= 0x03);
        emitVex(store_, 0x66, VEX_MAP_0F3A, microRegToX64Reg(reg), microRegToX64Reg(reg), microRegToX64Reg(reg));
        emitCpuOp(store_, opBits == MicroOpBits::B64 ? 0x0B : 0x0A);
        emitModRm(store_, reg, reg);
        emitValue(store_, value, MicroOpBits::B8);
    }

    ///////////////////////////////////////////

    else if (op == MicroOp::Xor)
        emitGroup1Immediate<ModRmMode::Register>(store_, reg, 0, value, opBits, MODRM_REG_6);

    ///////////////////////////////////////////

    else if (op == MicroOp::Or)
        emitGroup1Immediate<ModRmMode::Register>(store_, reg, 0, value, opBits, MODRM_REG_1);

    ///////////////////////////////////////////

    else if (op == MicroOp::And)
        emitGroup1Immediate<ModRmMode::Register>(store_, reg, 0, value, opBits, MODRM_REG_4);

    ///////////////////////////////////////////

    else if (op == MicroOp::Add)
        emitGroup1Immediate<ModRmMode::Register>(store_, reg, 0, value, opBits, MODRM_REG_0);

    ///////////////////////////////////////////

    else if (op == MicroOp::Subtract)
        emitGroup1Immediate<ModRmMode::Register>(store_, reg, 0, value, opBits, MODRM_REG_5);

    ///////////////////////////////////////////

    else if (op == MicroOp::ModuloUnsigned ||
             op == MicroOp::ModuloSigned ||
             op == MicroOp::DivideUnsigned ||
             op == MicroOp::DivideSigned ||
             op == MicroOp::MultiplyUnsigned ||
             op == MicroOp::MultiplyWideSigned ||
             op == MicroOp::MultiplyWideUnsigned ||
             op == MicroOp::MultiplyHighSigned ||
             op == MicroOp::MultiplyHighUnsigned)
    {
        SWC_ASSERT(!(op == MicroOp::ModuloUnsigned || op == MicroOp::ModuloSigned || op == MicroOp::DivideUnsigned || op == MicroOp::DivideSigned || op == MicroOp::MultiplyUnsigned || op == MicroOp::MultiplyWideSigned || op == MicroOp::MultiplyWideUnsigned || op == MicroOp::MultiplyHighSigned || op == MicroOp::MultiplyHighUnsigned));
    }

    ///////////////////////////////////////////

    else if (op == MicroOp::MultiplySigned)
    {
        if (canEncode8(value, opBits))
        {
            if (opBits == MicroOpBits::B8)
                encodeLoadSignedExtendRegReg(reg, reg, MicroOpBits::B32, opBits);
            emitRex(store_, opBits, reg, reg);
            emitCpuOp(store_, 0x6B);
            emitModRm(store_, reg, reg);
            emitValue(store_, value, MicroOpBits::B8);
        }
        else if (canEncodeOpImmediate(value, opBits))
        {
            // The immediate is written as four bytes, so the multiply has to be
            // encoded at 32 bits: at 16 the operand-size prefix would have the
            // decoder read only two of them and take the rest for the next
            // instruction. Widening the operand first is what makes that sound -
            // the low half of the product is the same either way.
            MicroOpBits encodeBits = opBits;
            if (opBits == MicroOpBits::B8 || opBits == MicroOpBits::B16)
            {
                encodeLoadSignedExtendRegReg(reg, reg, MicroOpBits::B32, opBits);
                encodeBits = MicroOpBits::B32;
            }

            emitRex(store_, encodeBits, reg, reg);
            emitCpuOp(store_, 0x69);
            emitModRm(store_, reg, reg);
            emitValue(store_, value, MicroOpBits::B32);
        }
        else
        {
            SWC_INTERNAL_ERROR();
        }
    }

    ///////////////////////////////////////////

    else if (op == MicroOp::ShiftLeft)
        emitShiftImmediate<ModRmMode::Register>(store_, reg, 0, value, opBits, MODRM_REG_4);

    ///////////////////////////////////////////

    else if (op == MicroOp::ShiftArithmeticLeft)
        emitShiftImmediate<ModRmMode::Register>(store_, reg, 0, value, opBits, MODRM_REG_4);

    ///////////////////////////////////////////

    else if (op == MicroOp::ShiftRight)
        emitShiftImmediate<ModRmMode::Register>(store_, reg, 0, value, opBits, MODRM_REG_5);

    ///////////////////////////////////////////

    else if (op == MicroOp::RotateLeft)
        emitShiftImmediate<ModRmMode::Register>(store_, reg, 0, value, opBits, MODRM_REG_0);

    ///////////////////////////////////////////

    else if (op == MicroOp::RotateRight)
        emitShiftImmediate<ModRmMode::Register>(store_, reg, 0, value, opBits, MODRM_REG_1);

    ///////////////////////////////////////////

    else if (op == MicroOp::ShiftArithmeticRight)
        emitShiftImmediate<ModRmMode::Register>(store_, reg, 0, value, opBits, MODRM_REG_7);

    ///////////////////////////////////////////

    else
    {
        SWC_INTERNAL_ERROR();
    }
}

void X64Encoder::encodeOpBinaryMemImm(MicroReg memReg, uint64_t memOffset, const ApInt& valueInt, MicroOp op, MicroOpBits opBits)
{
    const uint64_t value = immediateToU64(valueInt);
    SWC_ASSERT(!memReg.isFloat());
    SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(memOffset));
    SWC_ASSERT(!(op == MicroOp::ModuloSigned || op == MicroOp::ModuloUnsigned || op == MicroOp::DivideUnsigned || op == MicroOp::DivideSigned || op == MicroOp::MultiplySigned || op == MicroOp::MultiplyUnsigned || op == MicroOp::MultiplyWideSigned || op == MicroOp::MultiplyWideUnsigned));

    ///////////////////////////////////////////
    if (op == MicroOp::ShiftArithmeticRight)
        emitShiftImmediate<ModRmMode::Memory>(store_, memReg, memOffset, value, opBits, MODRM_REG_7);

    ///////////////////////////////////////////

    else if (op == MicroOp::ShiftArithmeticLeft)
        emitShiftImmediate<ModRmMode::Memory>(store_, memReg, memOffset, value, opBits, MODRM_REG_4);

    ///////////////////////////////////////////

    else if (op == MicroOp::ShiftRight)
        emitShiftImmediate<ModRmMode::Memory>(store_, memReg, memOffset, value, opBits, MODRM_REG_5);

    ///////////////////////////////////////////

    else if (op == MicroOp::RotateLeft)
        emitShiftImmediate<ModRmMode::Memory>(store_, memReg, memOffset, value, opBits, MODRM_REG_0);

    ///////////////////////////////////////////

    else if (op == MicroOp::RotateRight)
        emitShiftImmediate<ModRmMode::Memory>(store_, memReg, memOffset, value, opBits, MODRM_REG_1);

    ///////////////////////////////////////////

    else if (op == MicroOp::ShiftLeft)
        emitShiftImmediate<ModRmMode::Memory>(store_, memReg, memOffset, value, opBits, MODRM_REG_4);

    ///////////////////////////////////////////

    else if (op == MicroOp::Add)
        emitGroup1Immediate<ModRmMode::Memory>(store_, memReg, memOffset, value, opBits, MODRM_REG_0);

    ///////////////////////////////////////////

    else if (op == MicroOp::Subtract)
        emitGroup1Immediate<ModRmMode::Memory>(store_, memReg, memOffset, value, opBits, MODRM_REG_5);

    ///////////////////////////////////////////

    else if (op == MicroOp::Or)
        emitGroup1Immediate<ModRmMode::Memory>(store_, memReg, memOffset, value, opBits, MODRM_REG_1);

    ///////////////////////////////////////////

    else if (op == MicroOp::And)
        emitGroup1Immediate<ModRmMode::Memory>(store_, memReg, memOffset, value, opBits, MODRM_REG_4);

    ///////////////////////////////////////////

    else if (op == MicroOp::Xor)
        emitGroup1Immediate<ModRmMode::Memory>(store_, memReg, memOffset, value, opBits, MODRM_REG_6);

    ///////////////////////////////////////////

    else
    {
        SWC_INTERNAL_ERROR();
    }
}

void X64Encoder::encodeOpBinaryRegRegMem(MicroReg regDst, MicroReg regLeft, MicroReg memBase, uint64_t memOffset, MicroOp op, MicroOpBits opBits)
{
    SWC_ASSERT(regDst.isFloat() && regLeft.isFloat());
    SWC_ASSERT(memBase.isInt() || memBase.isInstructionPointer());
    SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(memOffset));
    if (isPackedBinaryMemoryMicroOp(op) || (opBits == MicroOpBits::B256 && op == MicroOp::VecPermB))
    {
        SWC_ASSERT(opBits >= MicroOpBits::B128);
        const VecOpEncoding encoding = vecOpEncoding(op);
        emitVex(store_, encoding.prefix, encoding.map, microRegToX64Reg(regDst), microRegToX64Reg(regLeft), microRegToX64Reg(memBase), false, false, opBits == MicroOpBits::B256);
        emitCpuOp(store_, encoding.opcode);
        emitMemoryOperand(store_, memOffset, encodeReg(regDst), memBase);
        return;
    }
    SWC_ASSERT(opBits == MicroOpBits::B32 || opBits == MicroOpBits::B64);
    SWC_ASSERT(op == MicroOp::FloatAdd || op == MicroOp::FloatSubtract || op == MicroOp::FloatMultiply ||
               op == MicroOp::FloatDivide || op == MicroOp::FloatMin || op == MicroOp::FloatMax);

    const uint8_t prefix = opBits == MicroOpBits::B64 ? 0xF2 : 0xF3;
    emitVex(store_, prefix, VEX_MAP_0F, microRegToX64Reg(regDst), microRegToX64Reg(regLeft), microRegToX64Reg(memBase));
    emitCpuOp(store_, op);
    emitMemoryOperand(store_, memOffset, encodeReg(regDst), memBase);
}

void X64Encoder::encodeOpBinaryRegRegAmcMem(MicroReg regDst, MicroReg regLeft, MicroReg memBase, MicroReg memIndex, uint64_t scale, uint64_t offset, MicroOp op, MicroOpBits opBits)
{
    SWC_ASSERT(regDst.isFloat() && regLeft.isFloat());
    SWC_ASSERT(memBase.isInt() || memBase.isNoBase());
    SWC_ASSERT(memIndex.isInt());
    SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(offset));
    bool noBase = memBase.isNoBase();
    auto base   = noBase ? X64Reg::Rax : microRegToX64Reg(memBase);
    auto index  = microRegToX64Reg(memIndex);
    if (index == X64Reg::Rsp)
    {
        SWC_ASSERT(scale == 1);
        if (noBase)
        {
            base   = X64Reg::Rsp;
            noBase = false;
        }
        else
            std::swap(base, index);
    }
    if (isPackedBinaryMemoryMicroOp(op) || (opBits == MicroOpBits::B256 && op == MicroOp::VecPermB))
    {
        SWC_ASSERT(opBits >= MicroOpBits::B128);
        const VecOpEncoding encoding = vecOpEncoding(op);
        emitVex(store_, encoding.prefix, encoding.map, microRegToX64Reg(regDst), microRegToX64Reg(regLeft), base, false, isExtendedReg(index), opBits == MicroOpBits::B256);
        emitCpuOp(store_, encoding.opcode);
    }
    else
    {
        SWC_ASSERT(opBits == MicroOpBits::B32 || opBits == MicroOpBits::B64);
        SWC_ASSERT(op == MicroOp::FloatAdd || op == MicroOp::FloatSubtract || op == MicroOp::FloatMultiply ||
                   op == MicroOp::FloatDivide || op == MicroOp::FloatMin || op == MicroOp::FloatMax);
        const uint8_t prefix = opBits == MicroOpBits::B64 ? 0xF2 : 0xF3;
        emitVex(store_, prefix, VEX_MAP_0F, microRegToX64Reg(regDst), microRegToX64Reg(regLeft), base, false, isExtendedReg(index));
        emitCpuOp(store_, op);
    }
    emitAmcAddress(store_, encodeReg(regDst), base, index, noBase, scale, offset);
}

void X64Encoder::encodeOpBinaryRegRegReg(MicroReg regDst, MicroReg regSrc1, MicroReg regSrc2, MicroOp op, MicroOpBits opBits)
{
    // SHLX/SHRX/SARX: the shift whose count comes from any register and whose
    // source it does not overwrite. The legacy form asks for its count in one
    // named register and writes its result over its own operand, so a shift
    // whose value is still needed costs a copy, and a count anywhere else
    // costs a move into that register - two instructions around a shift that
    // is one. This form takes neither, and touches no flags.
    if (!regDst.isFloat())
    {
        SWC_ASSERT(!regSrc1.isFloat() && !regSrc2.isFloat());
        SWC_ASSERT(opBits == MicroOpBits::B32 || opBits == MicroOpBits::B64);

        // ANDN r, r(vvvv), r/m (VEX.LZ.0F38.W0/W1 F2 /r): dst = ~src1 & src2, the inverted
        // operand named in vvvv. The 32-bit form zero-extends like any 32-bit write.
        if (op == MicroOp::AndNot)
        {
            const auto    x64Dst  = microRegToX64Reg(regDst);
            const auto    x64Src2 = microRegToX64Reg(regSrc2);
            const uint8_t vvvv    = static_cast<uint8_t>(~x64RegNumber(microRegToX64Reg(regSrc1)) & 0x0F);
            store_.pushU8(0xC4);
            store_.pushU8(static_cast<uint8_t>((isExtendedReg(x64Dst) ? 0 : 0x80) | 0x40 | (isExtendedReg(x64Src2) ? 0 : 0x20) | VEX_MAP_0F38));
            store_.pushU8(static_cast<uint8_t>((opBits == MicroOpBits::B64 ? 0x80 : 0x00) | (vvvv << 3)));
            emitCpuOp(store_, 0xF2);
            emitModRm(store_, regDst, regSrc2);
            return;
        }

        uint8_t pp = 0;
        switch (op)
        {
            case MicroOp::ShiftLeft:
            case MicroOp::ShiftArithmeticLeft:
                pp = 0b01; // 66
                break;
            case MicroOp::ShiftRight:
                pp = 0b11; // F2
                break;
            case MicroOp::ShiftArithmeticRight:
                pp = 0b10; // F3
                break;
            default:
                SWC_UNREACHABLE();
        }

        const auto    x64Dst   = microRegToX64Reg(regDst);
        const auto    x64Src   = microRegToX64Reg(regSrc1);
        const auto    x64Count = microRegToX64Reg(regSrc2);
        const uint8_t vvvv     = static_cast<uint8_t>(~x64RegNumber(x64Count) & 0x0F);

        store_.pushU8(0xC4);
        store_.pushU8(static_cast<uint8_t>((isExtendedReg(x64Dst) ? 0 : 0x80) | 0x40 | (isExtendedReg(x64Src) ? 0 : 0x20) | VEX_MAP_0F38));
        store_.pushU8(static_cast<uint8_t>((opBits == MicroOpBits::B64 ? 0x80 : 0x00) | (vvvv << 3) | pp));
        emitCpuOp(store_, 0xF7);
        emitModRm(store_, regDst, regSrc1);
        return;
    }

    SWC_ASSERT(regDst.isFloat() && regSrc1.isFloat() && regSrc2.isFloat());

    // Naming the untouched source in vvvv avoids a copy into the destination.
    if (isVecMicroOp(op))
    {
        SWC_ASSERT(opBits >= MicroOpBits::B128);
        const VecOpEncoding enc = vecOpEncoding(op);
        emitVex(store_, enc.prefix, enc.map, microRegToX64Reg(regDst), microRegToX64Reg(regSrc1), microRegToX64Reg(regSrc2), false, false, opBits == MicroOpBits::B256);
        emitCpuOp(store_, enc.opcode);
        emitModRm(store_, regDst, regSrc2);
        return;
    }

    SWC_ASSERT(opBits == MicroOpBits::B32 || opBits == MicroOpBits::B64);

    // Same mandatory prefix the two-operand form would carry: F2/F3 select the
    // scalar arithmetic shapes, 66/none the bitwise ones.
    const bool    isBitwise       = op == MicroOp::FloatAnd || op == MicroOp::FloatXor;
    const uint8_t mandatoryPrefix = floatArithmeticPrefix(opBits, isBitwise);

    // No 0F byte: the VEX prefix already carries the escape.
    emitVex(store_, mandatoryPrefix, VEX_MAP_0F, microRegToX64Reg(regDst), microRegToX64Reg(regSrc1), microRegToX64Reg(regSrc2));
    emitCpuOp(store_, op);
    emitModRm(store_, regDst, regSrc2);
}

void X64Encoder::encodeOpBinaryRegRegImm(MicroReg regDst, MicroReg regSrc, MicroOp op, MicroOpBits opBits, uint64_t value)
{
    ///////////////////////////////////////////
    // imul r16/32/64, r/m, imm (69 /r id, or 6B /r ib for a signed byte): the
    // one integer arithmetic form that names its destination separately.
    if (op == MicroOp::MultiplySigned && regDst.isInt())
    {
        SWC_ASSERT(regSrc.isInt());
        SWC_ASSERT(opBits == MicroOpBits::B16 || opBits == MicroOpBits::B32 || opBits == MicroOpBits::B64);
        SWC_INTERNAL_CHECK(canEncodeOpImmediate(value, opBits));
        const bool small = canEncodeSigned8(value);
        if (opBits == MicroOpBits::B16)
            emitCpuOp(store_, 0x66);
        emitRex(store_, opBits, regDst, regSrc);
        emitCpuOp(store_, small ? 0x6B : 0x69);
        emitModRm(store_, regDst, regSrc);
        emitValue(store_, value, small ? MicroOpBits::B8 : std::min(opBits, MicroOpBits::B32));
        return;
    }

    ///////////////////////////////////////////
    // rorx r32/64, r/m, imm8 (VEX.LZ.F2.0F3A.W0/W1 F0 /r ib): a rotate by a constant that
    // names its destination separately and leaves the flags alone. A left rotate is the right
    // rotate by the complementary count.
    if ((op == MicroOp::RotateRight || op == MicroOp::RotateLeft) && regDst.isInt())
    {
        SWC_ASSERT(regSrc.isInt());
        SWC_ASSERT(opBits == MicroOpBits::B32 || opBits == MicroOpBits::B64);
        const uint64_t width  = opBits == MicroOpBits::B64 ? 64 : 32;
        const uint64_t count  = (op == MicroOp::RotateRight ? value : width - (value & (width - 1))) & (width - 1);
        const auto     x64Dst = microRegToX64Reg(regDst);
        const auto     x64Src = microRegToX64Reg(regSrc);

        store_.pushU8(0xC4);
        store_.pushU8(static_cast<uint8_t>((isExtendedReg(x64Dst) ? 0 : 0x80) | 0x40 | (isExtendedReg(x64Src) ? 0 : 0x20) | VEX_MAP_0F3A));
        store_.pushU8(static_cast<uint8_t>((opBits == MicroOpBits::B64 ? 0x80 : 0x00) | (0x0F << 3) | 0b11));
        emitCpuOp(store_, 0xF0);
        emitModRm(store_, regDst, regSrc);
        emitValue(store_, count, MicroOpBits::B8);
        return;
    }

    SWC_ASSERT(opBits >= MicroOpBits::B128 && regDst.isFloat() && regSrc.isFloat());
    SWC_ASSERT(value <= 0xFF);

    // VPRORD/Q uses ModRM.reg /0. The destination occupies EVEX.vvvv.
    if (op == MicroOp::VecRotateRight32 || op == MicroOp::VecRotateRight64)
    {
        const auto length = opBits == MicroOpBits::B256 ? EvexVectorLength::Ymm : EvexVectorLength::Xmm;
        emitEvex(store_, 0x66, VEX_MAP_0F, X64Reg::Rax, microRegToX64Reg(regDst), microRegToX64Reg(regSrc), length, op == MicroOp::VecRotateRight64);
        emitCpuOp(store_, 0x72);
        emitModRm(store_, 0, regSrc);
        emitValue(store_, value, MicroOpBits::B8);
        return;
    }

    // pshuflw/pshufhw each permute one 64-bit half and preserve the other.
    // Together with control B1 they rotate every 32-bit lane by 16 bits.
    if (op == MicroOp::VecShuffleLow16 || op == MicroOp::VecShuffleHigh16)
    {
        emitVex(store_, op == MicroOp::VecShuffleLow16 ? 0xF2 : 0xF3, VEX_MAP_0F, microRegToX64Reg(regDst), X64Reg::Rax, microRegToX64Reg(regSrc));
        emitCpuOp(store_, 0x70);
        emitModRm(store_, regDst, regSrc);
        emitValue(store_, value, MicroOpBits::B8);
        return;
    }

    // vroundps/vroundpd xmm1, xmm2, imm8 (VEX.128.66.0F3A 08|09 /r ib): plain
    // destination-in-reg shape, vvvv unused.
    if (op == MicroOp::VecRoundF32 || op == MicroOp::VecRoundF64)
    {
        const VecOpEncoding enc = vecOpEncoding(op);
        emitVex(store_, enc.prefix, enc.map, microRegToX64Reg(regDst), X64Reg::Rax, microRegToX64Reg(regSrc));
        emitCpuOp(store_, enc.opcode);
        emitModRm(store_, regDst, regSrc);
        emitValue(store_, value, MicroOpBits::B8);
        return;
    }

    // The shift-by-immediate group (VEX.NDD.128.66.0F 71|72|73 /n ib) puts its
    // opcode extension in the ModRM.reg field, so the destination travels in
    // vvvv and the source in r/m - the reverse of the three-operand
    // arithmetic form.
    uint8_t    opcode   = 0;
    uint8_t    modRmReg = 0;
    const bool isShift  = vecShiftImmEncoding(op, opcode, modRmReg);
    SWC_ASSERT(isShift);
    emitVex(store_, 0x66, VEX_MAP_0F, X64Reg::Rax, microRegToX64Reg(regDst), microRegToX64Reg(regSrc), false, false, opBits == MicroOpBits::B256);
    emitCpuOp(store_, opcode);
    emitModRm(store_, modRmReg, regSrc);
    emitValue(store_, value, MicroOpBits::B8);
}

void X64Encoder::encodeVecUnaryRegReg(MicroReg regDst, MicroReg regSrc, MicroOp op, MicroOpBits opBits)
{
    SWC_ASSERT(opBits >= MicroOpBits::B128 && regSrc.isFloat());
    // The movemask forms write lane sign bits into an integer register; every
    // other packed unary writes a float one. vvvv is unused in all of them.
    SWC_ASSERT(regDst.isFloat() || op == MicroOp::VecMoveMaskB || op == MicroOp::VecMoveMaskF32 || op == MicroOp::VecMoveMaskF64);

    const VecOpEncoding enc = vecOpEncoding(op);
    emitVex(store_, enc.prefix, enc.map, microRegToX64Reg(regDst), X64Reg::Rax, microRegToX64Reg(regSrc), false, false, opBits == MicroOpBits::B256);
    emitCpuOp(store_, enc.opcode);
    emitModRm(store_, regDst, regSrc);
}

void X64Encoder::encodeOpTernaryRegRegRegImm(MicroReg regDst, MicroReg regSrc1, MicroReg regSrc2, MicroOp op, MicroOpBits opBits, uint64_t value)
{
    // Two sources and a trailing immediate: vcmpps/vcmppd carry a predicate
    // and answer all-ones/all-zeros lanes, vshufps a four-lane control,
    // vpalignr a byte offset into the concatenation of both sources, and
    // vpclmulqdq the half selector of a carry-less multiplication. The lane
    // inserts (vpinsrb/w/d/q) name the lane in the immediate and read their
    // second source from an integer register, which rides in r/m like any
    // other.
    const bool insert = op == MicroOp::VecInsert8 || op == MicroOp::VecInsert16 || op == MicroOp::VecInsert32 || op == MicroOp::VecInsert64;
    const bool wide   = op == MicroOp::VecPermute128 || op == MicroOp::VecBlend32 || (op == MicroOp::VecClmul && opBits == MicroOpBits::B256);
    SWC_ASSERT(wide || insert || op == MicroOp::VecCmpF32 || op == MicroOp::VecCmpF64 || op == MicroOp::VecShufF32 || op == MicroOp::VecAlignR || op == MicroOp::VecClmul);
    SWC_ASSERT(opBits == (wide ? MicroOpBits::B256 : MicroOpBits::B128));
    SWC_ASSERT(regDst.isFloat() && regSrc1.isFloat() && (insert ? regSrc2.isInt() : regSrc2.isFloat()));
    SWC_ASSERT(value <= 0xFF);

    const VecOpEncoding enc = vecOpEncoding(op);
    emitVex(store_, enc.prefix, enc.map, microRegToX64Reg(regDst), microRegToX64Reg(regSrc1), microRegToX64Reg(regSrc2), op == MicroOp::VecInsert64, false, wide);
    emitCpuOp(store_, enc.opcode);
    emitModRm(store_, regDst, regSrc2);
    emitValue(store_, value, MicroOpBits::B8);
}

static uint8_t fusedFloatOpcode(MicroOp op)
{
    const uint8_t packed = isVecMicroOp(op) ? 1 : 0;
    switch (scalarFusedFloatOp(op))
    {
        case MicroOp::FloatAddProduct: return static_cast<uint8_t>(0xB9 - packed);
        case MicroOp::FloatSubtractProduct: return static_cast<uint8_t>(0xBD - packed);
        case MicroOp::FloatProductAdd: return static_cast<uint8_t>(0xA9 - packed);
        case MicroOp::FloatProductSubtractFrom: return static_cast<uint8_t>(0xAD - packed);
        default: return 0;
    }
}

void X64Encoder::encodeOpTernaryRegRegMem(MicroReg regDst, MicroReg regLeft, MicroReg memBase, uint64_t memOffset, MicroOp op, MicroOpBits opBits)
{
    SWC_ASSERT(regDst.isFloat() && regLeft.isFloat());
    SWC_ASSERT(memBase.isInt() || memBase.isInstructionPointer());
    SWC_ASSERT(isVecMicroOp(op) ? opBits == MicroOpBits::B128 || opBits == MicroOpBits::B256 : opBits == MicroOpBits::B32 || opBits == MicroOpBits::B64);
    SWC_ASSERT(isFusedFloatMicroOp(op));
    SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(memOffset));

    emitVex(store_, 0x66, VEX_MAP_0F38, microRegToX64Reg(regDst), microRegToX64Reg(regLeft), microRegToX64Reg(memBase), fusedFloatElementBits(op, opBits) == MicroOpBits::B64, false, opBits == MicroOpBits::B256);
    emitCpuOp(store_, fusedFloatOpcode(op));
    emitMemoryOperand(store_, memOffset, encodeReg(regDst), memBase);
}

void X64Encoder::encodeOpTernaryRegRegReg(MicroReg reg0, MicroReg reg1, MicroReg reg2, MicroOp op, MicroOpBits opBits)
{
    if (op == MicroOp::VecMultiplyAdd52Low || op == MicroOp::VecMultiplyAdd52High)
    {
        SWC_ASSERT((opBits == MicroOpBits::B128 || opBits == MicroOpBits::B256) && reg0.isFloat() && reg1.isFloat() && reg2.isFloat());
        const auto length = opBits == MicroOpBits::B256 ? EvexVectorLength::Ymm : EvexVectorLength::Xmm;
        emitEvex(store_, 0x66, VEX_MAP_0F38, microRegToX64Reg(reg0), microRegToX64Reg(reg1), microRegToX64Reg(reg2), length, true);
        emitCpuOp(store_, op == MicroOp::VecMultiplyAdd52Low ? 0xB4 : 0xB5);
        emitModRm(store_, reg0, reg2);
        return;
    }

    if (op == MicroOp::VecMultiplyAddF32 || op == MicroOp::VecMultiplyAddF64)
    {
        SWC_ASSERT(opBits == MicroOpBits::B128 && reg0.isFloat() && reg1.isFloat() && reg2.isFloat());
        SWC_ASSERT(reg0 != reg2);
        const MicroOp mulOp = op == MicroOp::VecMultiplyAddF32 ? MicroOp::VecMulF32 : MicroOp::VecMulF64;
        const MicroOp addOp = op == MicroOp::VecMultiplyAddF32 ? MicroOp::VecAddF32 : MicroOp::VecAddF64;
        encodeOpBinaryRegRegReg(reg0, reg0, reg1, mulOp, opBits);
        encodeOpBinaryRegRegReg(reg0, reg0, reg2, addOp, opBits);
        return;
    }

    // vpblendvb xmm1, xmm2, xmm3, xmm4 (VEX.128.66.0F3A 4C /r /is4): the
    // destination doubles as the first source in vvvv, the second source
    // rides in r/m, and the mask register sits in the high nibble of the
    // trailing immediate.
    if (op == MicroOp::VecBlendVB)
    {
        SWC_ASSERT(opBits == MicroOpBits::B128 && reg0.isFloat() && reg1.isFloat() && reg2.isFloat());
        const VecOpEncoding enc = vecOpEncoding(op);
        emitVex(store_, enc.prefix, enc.map, microRegToX64Reg(reg0), microRegToX64Reg(reg0), microRegToX64Reg(reg1));
        emitCpuOp(store_, enc.opcode);
        emitModRm(store_, reg0, reg1);
        emitValue(store_, static_cast<uint64_t>(x64RegNumber(microRegToX64Reg(reg2))) << 4, MicroOpBits::B8);
        return;
    }

    ///////////////////////////////////////////

    const uint8_t fusedOpcode = fusedFloatOpcode(op);
    if (fusedOpcode)
    {
        // The 231 forms keep the addend in dst; the 213 forms keep a factor there.
        // Scalar forms retain the destination's upper lanes; packed forms use all lanes.
        // The x86-64-v3 target includes FMA; W selects the element width.
        SWC_ASSERT(reg0.isFloat() && reg1.isFloat() && reg2.isFloat());
        SWC_ASSERT(isVecMicroOp(op) ? opBits == MicroOpBits::B128 || opBits == MicroOpBits::B256 : opBits == MicroOpBits::B32 || opBits == MicroOpBits::B64);
        emitVex(store_, 0x66, VEX_MAP_0F38, microRegToX64Reg(reg0), microRegToX64Reg(reg1), microRegToX64Reg(reg2), fusedFloatElementBits(op, opBits) == MicroOpBits::B64, false, opBits == MicroOpBits::B256);
        emitCpuOp(store_, fusedOpcode);
        emitModRm(store_, reg0, reg2);
        return;
    }

    if (op == MicroOp::MultiplyAdd)
    {
        SWC_ASSERT(reg0.isFloat() && reg1.isFloat() && reg2.isFloat());
        emitVex(store_, opBits == MicroOpBits::B64 ? 0xF2 : 0xF3, VEX_MAP_0F, microRegToX64Reg(reg0), microRegToX64Reg(reg0), microRegToX64Reg(reg1));
        emitCpuOp(store_, MicroOp::FloatMultiply);
        emitModRm(store_, reg0, reg1);

        emitVex(store_, opBits == MicroOpBits::B64 ? 0xF2 : 0xF3, VEX_MAP_0F, microRegToX64Reg(reg0), microRegToX64Reg(reg0), microRegToX64Reg(reg2));
        emitCpuOp(store_, MicroOp::FloatAdd);
        emitModRm(store_, reg0, reg2);
    }

    ///////////////////////////////////////////

    else
    {
        SWC_INTERNAL_ERROR();
    }
}

void X64Encoder::encodeCompareExchangeRegMemReg(MicroReg reg0, MicroReg memReg, uint64_t memOffset, MicroReg reg2, MicroOpBits opBits)
{
    // lock cmpxchg [mem], reg2 compares the memory word with rax, stores reg2
    // on a match, and leaves the value it saw in rax either way.
    SWC_ASSERT(microRegToX64Reg(reg0) == X64Reg::Rax);
    SWC_ASSERT(!memReg.isFloat() && !reg2.isFloat());
    SWC_INTERNAL_CHECK(X64Immediate::canEncodeSigned32(memOffset));

    emitCpuOp(store_, 0xF0);
    emitRex(store_, opBits, reg2, memReg);
    emitCpuOp(store_, 0x0F);
    emitSpecCpuOp(store_, 0xB1, opBits);
    emitModRm(store_, memOffset, reg2, memReg);
}

void X64Encoder::encodeJump(MicroJump& jump, MicroCond cpuCond, MicroOpBits opBits)
{
    SWC_ASSERT(opBits == MicroOpBits::B8 || opBits == MicroOpBits::B32);

    if (opBits == MicroOpBits::B8)
    {
        switch (cpuCond)
        {
            case MicroCond::Overflow:
                emitCpuOp(store_, 0x70);
                break;
            case MicroCond::NotOverflow:
                emitCpuOp(store_, 0x71);
                break;
            case MicroCond::Below:
                emitCpuOp(store_, 0x72);
                break;
            case MicroCond::AboveOrEqual:
                emitCpuOp(store_, 0x73);
                break;
            case MicroCond::Zero:
                emitCpuOp(store_, 0x74);
                break;
            case MicroCond::Equal:
                emitCpuOp(store_, 0x74);
                break;
            case MicroCond::NotZero:
                emitCpuOp(store_, 0x75);
                break;
            case MicroCond::NotEqual:
                emitCpuOp(store_, 0x75);
                break;
            case MicroCond::BelowOrEqual:
                emitCpuOp(store_, 0x76);
                break;
            case MicroCond::Above:
                store_.pushU8(0x77);
                break;
            case MicroCond::Sign:
                emitCpuOp(store_, 0x78);
                break;
            case MicroCond::NotSign:
                emitCpuOp(store_, 0x79);
                break;
            case MicroCond::Parity:
                emitCpuOp(store_, 0x7A);
                break;
            case MicroCond::NotParity:
                emitCpuOp(store_, 0x7B);
                break;
            case MicroCond::Less:
                emitCpuOp(store_, 0x7C);
                break;
            case MicroCond::GreaterOrEqual:
                emitCpuOp(store_, 0x7D);
                break;
            case MicroCond::LessOrEqual:
                emitCpuOp(store_, 0x7E);
                break;
            case MicroCond::Greater:
                emitCpuOp(store_, 0x7F);
                break;
            case MicroCond::Unconditional:
                emitCpuOp(store_, 0xEB);
                break;
            default:
                SWC_UNREACHABLE();
        }

        store_.pushU8(0);

        jump.patchOffsetAddr = store_.seekPtr() - 1;
        jump.offsetStart     = store_.size();
        jump.opBits          = opBits;
        return;
    }

    switch (cpuCond)
    {
        case MicroCond::Overflow:
            emitCpuOp(store_, 0x0F);
            emitCpuOp(store_, 0x80);
            break;
        case MicroCond::NotOverflow:
            emitCpuOp(store_, 0x0F);
            emitCpuOp(store_, 0x81);
            break;
        case MicroCond::Below:
            emitCpuOp(store_, 0x0F);
            emitCpuOp(store_, 0x82);
            break;
        case MicroCond::AboveOrEqual:
            emitCpuOp(store_, 0x0F);
            emitCpuOp(store_, 0x83);
            break;
        case MicroCond::Zero:
        case MicroCond::Equal:
            emitCpuOp(store_, 0x0F);
            emitCpuOp(store_, 0x84);
            break;
        case MicroCond::NotZero:
        case MicroCond::NotEqual:
            emitCpuOp(store_, 0x0F);
            emitCpuOp(store_, 0x85);
            break;
        case MicroCond::BelowOrEqual:
            emitCpuOp(store_, 0x0F);
            emitCpuOp(store_, 0x86);
            break;
        case MicroCond::Above:
            emitCpuOp(store_, 0x0F);
            emitCpuOp(store_, 0x87);
            break;
        case MicroCond::Parity:
            emitCpuOp(store_, 0x0F);
            emitCpuOp(store_, 0x8A);
            break;
        case MicroCond::Sign:
            emitCpuOp(store_, 0x0F);
            emitCpuOp(store_, 0x88);
            break;
        case MicroCond::NotSign:
            emitCpuOp(store_, 0x0F);
            emitCpuOp(store_, 0x89);
            break;
        case MicroCond::NotParity:
            emitCpuOp(store_, 0x0F);
            emitCpuOp(store_, 0x8B);
            break;
        case MicroCond::Less:
            emitCpuOp(store_, 0x0F);
            emitCpuOp(store_, 0x8C);
            break;
        case MicroCond::GreaterOrEqual:
            emitCpuOp(store_, 0x0F);
            emitCpuOp(store_, 0x8D);
            break;
        case MicroCond::LessOrEqual:
            emitCpuOp(store_, 0x0F);
            emitCpuOp(store_, 0x8E);
            break;
        case MicroCond::Greater:
            emitCpuOp(store_, 0x0F);
            emitCpuOp(store_, 0x8F);
            break;
        case MicroCond::Unconditional:
            emitCpuOp(store_, 0xE9);
            break;
        default:
            SWC_UNREACHABLE();
    }

    store_.pushU32(0);

    jump.patchOffsetAddr = store_.seekPtr() - sizeof(uint32_t);
    jump.offsetStart     = store_.size();
    jump.opBits          = opBits;
}

void X64Encoder::encodePatchJump(const MicroJump& jump, uint64_t offsetDestination)
{
    const auto offset = static_cast<int32_t>(offsetDestination - jump.offsetStart);
    if (jump.opBits == MicroOpBits::B8)
    {
        SWC_ASSERT(offset >= -128 && offset <= 127);
        *static_cast<uint8_t*>(jump.patchOffsetAddr) = static_cast<int8_t>(offset);
    }
    else
    {
        *static_cast<uint32_t*>(jump.patchOffsetAddr) = static_cast<int32_t>(offset);
    }
}

void X64Encoder::encodePatchJump(const MicroJump& jump)
{
    return encodePatchJump(jump, store_.size());
}

void X64Encoder::encodeJumpReg(MicroReg reg)
{
    emitRex(store_, MicroOpBits::Zero, MicroReg{}, reg);
    emitCpuOp(store_, 0xFF);
    emitModRm(store_, ModRmMode::Register, MODRM_REG_4, encodeReg(reg));
}

// ============================================================================

void X64Encoder::encodeCallExtern(Symbol* targetSymbol, uint64_t targetAddress, CallConvKind callConv)
{
    // External address calls are lowered as mov target -> temp, then indirect call.
    SWC_UNUSED(targetSymbol);
    const CallConv& conv = CallConv::get(callConv);
    encodeLoadRegImm(conv.intReturn, ApInt(targetAddress, 64), MicroOpBits::B64);
    encodeCallReg(conv.intReturn, callConv);
}

void X64Encoder::encodeCallRelative(Symbol* targetSymbol, CallConvKind callConv)
{
    // Direct calls use E8 + relocation patched later by the linker/JIT relocation pass.
    SWC_UNUSED(targetSymbol);
    SWC_UNUSED(callConv);

    emitCpuOp(store_, 0xE8);
    store_.pushU32(0);
}

void X64Encoder::encodeCallReg(MicroReg reg, CallConvKind callConv)
{
    // FF /2 encodes `call r/m64`.
    SWC_UNUSED(callConv);
    emitRex(store_, MicroOpBits::Zero, MicroReg{}, reg);
    emitCpuOp(store_, 0xFF);
    emitModRm(store_, MODRM_REG_2, reg);
}

void X64Encoder::encodeAlignedCallReg(const MicroReg reg, const CallConvKind callConv, const AlignedCallStack stack)
{
    const CallConv& conv    = CallConv::get(callConv);
    const MicroReg  base    = MicroReg::intReg(10);
    const MicroReg  scratch = MicroReg::intReg(11);
    const MicroReg  sp      = conv.stackPointer;
    SWC_ASSERT(reg != sp);
    SWC_ASSERT(microRegSpanContains(conv.intTransientRegs, base) && microRegSpanContains(conv.intTransientRegs, scratch));
    SWC_ASSERT(!conv.isIntArgReg(base) && !conv.isIntArgReg(scratch));
    SWC_ASSERT(stack.alignment > conv.stackAlignment && std::has_single_bit(stack.alignment));
    SWC_ASSERT(stack.copySize % sizeof(uint64_t) == 0);

    // Save the target before either scratch register is reused. Reserve the lower aligned
    // stack before writing it: memory below RSP need not survive an interrupt on every ABI.
    // The destination can overlap the source, so copy forwards before saving the old RSP.
    encodeLoadMemReg(sp, stack.copySize + sizeof(uint64_t), reg, MicroOpBits::B64);
    encodeLoadRegReg(base, sp, MicroOpBits::B64);
    encodeOpBinaryRegImm(sp, ApInt(~(static_cast<uint64_t>(stack.alignment) - 1), 64), MicroOp::And, MicroOpBits::B64);
    for (uint32_t offset = 0; offset < stack.copySize; offset += sizeof(uint64_t))
    {
        encodeLoadRegMem(scratch, base, offset, MicroOpBits::B64);
        encodeLoadMemReg(sp, offset, scratch, MicroOpBits::B64);
    }
    encodeLoadMemReg(sp, stack.copySize, base, MicroOpBits::B64);
    encodeLoadRegMem(scratch, base, stack.copySize + sizeof(uint64_t), MicroOpBits::B64);
    encodeCallReg(scratch, callConv);
    encodeLoadRegMem(sp, sp, stack.copySize, MicroOpBits::B64);
}

void X64Encoder::encodeNop()
{
    emitCpuOp(store_, 0x90);
}

// Fills numBytes with the fewest long NOPs, from the sequences the Intel optimization
// manual recommends. Ten bytes is the longest form every x86-64 decodes at full speed,
// which is also the cap LLVM uses for a generic 64-bit target.
void X64Encoder::encodeNopPadding(uint32_t numBytes)
{
    static constexpr uint8_t NOPS[10][10] = {
        {0x90},
        {0x66, 0x90},
        {0x0F, 0x1F, 0x00},
        {0x0F, 0x1F, 0x40, 0x00},
        {0x0F, 0x1F, 0x44, 0x00, 0x00},
        {0x66, 0x0F, 0x1F, 0x44, 0x00, 0x00},
        {0x0F, 0x1F, 0x80, 0x00, 0x00, 0x00, 0x00},
        {0x0F, 0x1F, 0x84, 0x00, 0x00, 0x00, 0x00, 0x00},
        {0x66, 0x0F, 0x1F, 0x84, 0x00, 0x00, 0x00, 0x00, 0x00},
        {0x66, 0x2E, 0x0F, 0x1F, 0x84, 0x00, 0x00, 0x00, 0x00, 0x00},
    };

    while (numBytes)
    {
        const uint32_t length = std::min(numBytes, 10u);
        for (uint32_t i = 0; i < length; ++i)
            emitCpuOp(store_, NOPS[length - 1][i]);
        numBytes -= length;
    }
}

void X64Encoder::encodeTrap()
{
    // UD2 cannot return to a success path if a terminal runtime helper returns.
    emitCpuOp(store_, 0x0F);
    emitCpuOp(store_, 0x0B);
}

void X64Encoder::encodeBreakpoint()
{
    emitCpuOp(store_, 0xCC);
}

void X64Encoder::encodeCpuId()
{
    emitCpuOp(store_, 0x0F);
    emitCpuOp(store_, 0xA2);
}

// prefetcht0 [memReg]: 0F 18 /1, the hint FFmpeg's prefetch_motion uses.
void X64Encoder::encodeXGetBv()
{
    store_.pushU8(0x0F);
    store_.pushU8(0x01);
    store_.pushU8(0xD0);
}

void X64Encoder::encodePrefetch(MicroReg memReg)
{
    SWC_ASSERT(memReg.isInt());
    emitRex(store_, MicroOpBits::Zero, MicroReg{}, memReg);
    emitCpuOp(store_, 0x0F);
    emitCpuOp(store_, 0x18);
    emitModRm(store_, 0, MODRM_REG_1, memReg);
}

SWC_END_NAMESPACE();
