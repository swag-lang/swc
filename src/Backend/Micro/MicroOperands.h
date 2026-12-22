#pragma once
#include "Backend/Micro/MicroInstr.h"

SWC_BEGIN_NAMESPACE();

// Builds the operand list of the instruction layouts that passes emit most. Each name follows the
// operand order of the layout, which is also the order of its parameters.
namespace MicroOperands
{
    template<size_t N>
    using List = std::array<MicroInstrOperand, N>;

    // A label or another plain number.
    inline List<1> value(uint64_t value)
    {
        List<1> ops;
        ops[0].valueU64 = value;
        return ops;
    }

    inline List<2> reg(MicroReg reg, MicroOpBits bits)
    {
        List<2> ops;
        ops[0].reg    = reg;
        ops[1].opBits = bits;
        return ops;
    }

    inline List<2> regCond(MicroReg reg, MicroCond cond)
    {
        List<2> ops;
        ops[0].reg     = reg;
        ops[1].cpuCond = cond;
        return ops;
    }

    inline List<3> regReg(MicroReg dst, MicroReg src, MicroOpBits bits)
    {
        List<3> ops;
        ops[0].reg    = dst;
        ops[1].reg    = src;
        ops[2].opBits = bits;
        return ops;
    }

    inline List<4> regRegCond(MicroReg dst, MicroReg src, MicroCond cond, MicroOpBits bits)
    {
        List<4> ops;
        ops[0].reg     = dst;
        ops[1].reg     = src;
        ops[2].cpuCond = cond;
        ops[3].opBits  = bits;
        return ops;
    }

    inline List<4> regRegExtend(MicroReg dst, MicroReg src, MicroOpBits dstBits, MicroOpBits srcBits)
    {
        List<4> ops;
        ops[0].reg    = dst;
        ops[1].reg    = src;
        ops[2].opBits = dstBits;
        ops[3].opBits = srcBits;
        return ops;
    }

    inline List<4> regRegOp(MicroReg dst, MicroReg src, MicroOpBits bits, MicroOp op)
    {
        List<4> ops;
        ops[0].reg     = dst;
        ops[1].reg     = src;
        ops[2].opBits  = bits;
        ops[3].microOp = op;
        return ops;
    }

    inline List<5> regRegRegOp(MicroReg dst, MicroReg lhs, MicroReg rhs, MicroOpBits bits, MicroOp op)
    {
        List<5> ops;
        ops[0].reg     = dst;
        ops[1].reg     = lhs;
        ops[2].reg     = rhs;
        ops[3].opBits  = bits;
        ops[4].microOp = op;
        return ops;
    }

    inline List<3> regOp(MicroReg reg, MicroOpBits bits, MicroOp op)
    {
        List<3> ops;
        ops[0].reg     = reg;
        ops[1].opBits  = bits;
        ops[2].microOp = op;
        return ops;
    }

    inline List<3> regImm(MicroReg dst, MicroOpBits bits, uint64_t value)
    {
        List<3> ops;
        ops[0].reg      = dst;
        ops[1].opBits   = bits;
        ops[2].valueU64 = value;
        return ops;
    }

    inline List<3> regImm(MicroReg dst, MicroOpBits bits, const ApInt& value)
    {
        List<3> ops;
        ops[0].reg    = dst;
        ops[1].opBits = bits;
        ops[2].setImmediateValue(value);
        return ops;
    }

    inline List<4> regOpImm(MicroReg reg, MicroOpBits bits, MicroOp op, uint64_t value)
    {
        List<4> ops;
        ops[0].reg      = reg;
        ops[1].opBits   = bits;
        ops[2].microOp  = op;
        ops[3].valueU64 = value;
        return ops;
    }

    inline List<4> regOpImm(MicroReg reg, MicroOpBits bits, MicroOp op, const ApInt& value)
    {
        List<4> ops;
        ops[0].reg     = reg;
        ops[1].opBits  = bits;
        ops[2].microOp = op;
        ops[3].setImmediateValue(value);
        return ops;
    }

    // A register and a based memory slot; the opcode decides which one is written. Address
    // computations use the same layout.
    inline List<4> regMem(MicroReg first, MicroReg second, MicroOpBits bits, uint64_t offset)
    {
        List<4> ops;
        ops[0].reg      = first;
        ops[1].reg      = second;
        ops[2].opBits   = bits;
        ops[3].valueU64 = offset;
        return ops;
    }

    inline List<5> regMemOp(MicroReg first, MicroReg second, MicroOpBits bits, MicroOp op, uint64_t offset)
    {
        List<5> ops;
        ops[0].reg      = first;
        ops[1].reg      = second;
        ops[2].opBits   = bits;
        ops[3].microOp  = op;
        ops[4].valueU64 = offset;
        return ops;
    }

    inline List<3> jump(MicroCond cond, MicroOpBits bits, uint64_t label)
    {
        List<3> ops;
        ops[0].cpuCond  = cond;
        ops[1].opBits   = bits;
        ops[2].valueU64 = label;
        return ops;
    }

    inline List<5> regRegOpImm(MicroReg dst, MicroReg src, MicroOpBits bits, MicroOp op, const ApInt& value)
    {
        List<5> ops;
        ops[0].reg     = dst;
        ops[1].reg     = src;
        ops[2].opBits  = bits;
        ops[3].microOp = op;
        ops[4].setImmediateValue(value);
        return ops;
    }

    inline List<6> regRegRegOpImm(MicroReg dst, MicroReg lhs, MicroReg rhs, MicroOpBits bits, MicroOp op, uint64_t value)
    {
        List<6> ops;
        ops[0].reg      = dst;
        ops[1].reg      = lhs;
        ops[2].reg      = rhs;
        ops[3].opBits   = bits;
        ops[4].microOp  = op;
        ops[5].valueU64 = value;
        return ops;
    }

    inline List<5> regMemExtend(MicroReg dst, MicroReg base, MicroOpBits dstBits, MicroOpBits srcBits, uint64_t offset)
    {
        List<5> ops;
        ops[0].reg      = dst;
        ops[1].reg      = base;
        ops[2].opBits   = dstBits;
        ops[3].opBits   = srcBits;
        ops[4].valueU64 = offset;
        return ops;
    }

    // The indexed layouts, for the address 'base + index * scale + offset'. The register that is
    // loaded, stored or compared comes first when there is one. 'N' is the size of the list some
    // passes reserve, whose last operand stays empty.
    template<size_t N = 7>
    List<N> regAmc(MicroReg first, MicroReg second, MicroReg third, MicroOpBits bits, MicroOpBits otherBits, uint64_t scale, uint64_t offset)
    {
        static_assert(N >= 7);
        List<N> ops;
        ops[0].reg      = first;
        ops[1].reg      = second;
        ops[2].reg      = third;
        ops[3].opBits   = bits;
        ops[4].opBits   = otherBits;
        ops[5].valueU64 = scale;
        ops[6].valueU64 = offset;
        return ops;
    }

    inline List<8> regAmcOp(MicroReg first, MicroReg second, MicroReg third, MicroOpBits bits, MicroOpBits otherBits, uint64_t scale, uint64_t offset, MicroOp op)
    {
        List<8> ops    = regAmc<8>(first, second, third, bits, otherBits, scale, offset);
        ops[7].microOp = op;
        return ops;
    }

    inline List<7> amcImm(MicroReg base, MicroReg index, MicroOpBits bits, MicroOpBits indexBits, uint64_t scale, uint64_t offset, const ApInt& value)
    {
        List<7> ops;
        ops[0].reg      = base;
        ops[1].reg      = index;
        ops[2].opBits   = bits;
        ops[3].opBits   = indexBits;
        ops[4].valueU64 = scale;
        ops[5].valueU64 = offset;
        ops[6].setImmediateValue(value);
        return ops;
    }
}

SWC_END_NAMESPACE();
