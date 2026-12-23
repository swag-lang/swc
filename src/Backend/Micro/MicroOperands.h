#pragma once
#include "Backend/Micro/MicroInstr.h"

SWC_BEGIN_NAMESPACE();

// Builds the operand list of the instruction layouts that passes emit most. Each name follows the
// operand order of the layout, which is also the order of its parameters.
namespace MicroOperands
{
    template<size_t N>
    using List = std::array<MicroInstrOperand, N>;

    // An operand its layout leaves empty.
    struct Unused
    {
    };

    inline void set(MicroInstrOperand&, Unused) {}
    inline void set(MicroInstrOperand& out, const MicroInstrOperand& value) { out = value; }
    inline void set(MicroInstrOperand& out, MicroReg value) { out.reg = value; }
    inline void set(MicroInstrOperand& out, MicroOpBits value) { out.opBits = value; }
    inline void set(MicroInstrOperand& out, MicroCond value) { out.cpuCond = value; }
    inline void set(MicroInstrOperand& out, MicroOp value) { out.microOp = value; }
    inline void set(MicroInstrOperand& out, const ApInt& value) { out.setImmediateValue(value); }
    inline void set(MicroInstrOperand& out, std::unsigned_integral auto value) { out.valueU64 = value; }

    // Fills consecutive operands, each through the field its type names.
    template<typename... VALUES>
    void assign(MicroInstrOperand* ops, const VALUES&... values)
    {
        (set(*ops++, values), ...);
    }

    template<typename... VALUES>
    List<sizeof...(VALUES)> list(const VALUES&... values)
    {
        List<sizeof...(VALUES)> ops;
        assign(ops.data(), values...);
        return ops;
    }

    // The first 'N' operands of an instruction, with some of them replaced: each replacement is an
    // index followed by the new value.
    template<size_t N, typename SOURCE, typename... EDITS>
    List<N> with(const SOURCE& source, const EDITS&... edits)
    {
        static_assert(sizeof...(EDITS) % 2 == 0);
        List<N> ops;
        for (size_t i = 0; i < N; ++i)
            ops[i] = source[i];
        if constexpr (sizeof...(EDITS) != 0)
        {
            const auto replace = [&](auto& self, size_t index, const auto& value, const auto&... others) -> void {
                SWC_ASSERT(index < N);
                set(ops[index], value);
                if constexpr (sizeof...(others) != 0)
                    self(self, others...);
            };
            replace(replace, edits...);
        }
        return ops;
    }

    // A label or another plain number.
    inline List<1> value(uint64_t value)
    {
        return list(value);
    }

    inline List<2> reg(MicroReg reg, MicroOpBits bits)
    {
        return list(reg, bits);
    }

    inline List<2> regCond(MicroReg reg, MicroCond cond)
    {
        return list(reg, cond);
    }

    inline List<3> regReg(MicroReg dst, MicroReg src, MicroOpBits bits)
    {
        return list(dst, src, bits);
    }

    inline List<4> regRegCond(MicroReg dst, MicroReg src, MicroCond cond, MicroOpBits bits)
    {
        return list(dst, src, cond, bits);
    }

    inline List<4> regRegExtend(MicroReg dst, MicroReg src, MicroOpBits dstBits, MicroOpBits srcBits)
    {
        return list(dst, src, dstBits, srcBits);
    }

    inline List<4> regRegOp(MicroReg dst, MicroReg src, MicroOpBits bits, MicroOp op)
    {
        return list(dst, src, bits, op);
    }

    inline List<5> regRegRegOp(MicroReg dst, MicroReg lhs, MicroReg rhs, MicroOpBits bits, MicroOp op)
    {
        return list(dst, lhs, rhs, bits, op);
    }

    inline List<3> regOp(MicroReg reg, MicroOpBits bits, MicroOp op)
    {
        return list(reg, bits, op);
    }

    inline List<3> regImm(MicroReg dst, MicroOpBits bits, uint64_t value)
    {
        return list(dst, bits, value);
    }

    inline List<3> regImm(MicroReg dst, MicroOpBits bits, const ApInt& value)
    {
        return list(dst, bits, value);
    }

    inline List<4> regOpImm(MicroReg reg, MicroOpBits bits, MicroOp op, uint64_t value)
    {
        return list(reg, bits, op, value);
    }

    inline List<4> regOpImm(MicroReg reg, MicroOpBits bits, MicroOp op, const ApInt& value)
    {
        return list(reg, bits, op, value);
    }

    // A register and a based memory slot; the opcode decides which one is written. Address
    // computations use the same layout.
    inline List<4> regMem(MicroReg first, MicroReg second, MicroOpBits bits, uint64_t offset)
    {
        return list(first, second, bits, offset);
    }

    inline List<5> regMemOp(MicroReg first, MicroReg second, MicroOpBits bits, MicroOp op, uint64_t offset)
    {
        return list(first, second, bits, op, offset);
    }

    inline List<3> jump(MicroCond cond, MicroOpBits bits, uint64_t label)
    {
        return list(cond, bits, label);
    }

    inline List<5> regRegOpImm(MicroReg dst, MicroReg src, MicroOpBits bits, MicroOp op, const ApInt& value)
    {
        return list(dst, src, bits, op, value);
    }

    inline List<6> regRegRegOpImm(MicroReg dst, MicroReg lhs, MicroReg rhs, MicroOpBits bits, MicroOp op, uint64_t value)
    {
        return list(dst, lhs, rhs, bits, op, value);
    }

    inline List<5> regMemExtend(MicroReg dst, MicroReg base, MicroOpBits dstBits, MicroOpBits srcBits, uint64_t offset)
    {
        return list(dst, base, dstBits, srcBits, offset);
    }

    // The indexed layouts, for the address 'base + index * scale + offset'. The register that is
    // loaded, stored or compared comes first when there is one. 'N' is the size of the list some
    // passes reserve, whose last operand stays empty.
    template<size_t N = 7>
    List<N> regAmc(MicroReg first, MicroReg second, MicroReg third, MicroOpBits bits, MicroOpBits otherBits, uint64_t scale, uint64_t offset)
    {
        static_assert(N >= 7);
        List<N> ops;
        assign(ops.data(), first, second, third, bits, otherBits, scale, offset);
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
        return list(base, index, bits, indexBits, scale, offset, value);
    }
}

SWC_END_NAMESPACE();
