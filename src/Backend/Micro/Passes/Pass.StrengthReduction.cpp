#include "pch.h"
#include "Backend/Micro/Passes/Pass.StrengthReduction.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroControlFlowGraph.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroSsaState.h"
#include "Support/Math/ApInt.h"
#include "Support/Math/Helpers.h"
#include "Support/Report/Assert.h"

// Pre-RA strength reduction on virtual registers.
//
// Rewrites OpBinaryRegImm into a cheaper form when the immediate exposes a
// pattern the target can encode in fewer / faster instructions:
//
//   v *  0    -> v &  0          (Multiply by zero  -> bitwise mask zero)
//   v *  1    -> v +  0          (Multiply by one   -> identity, dropped by InstCombine)
//   v *  pow2 -> v << log2       (Multiply by power of two -> shift left)
//   v /u pow2 -> v >> log2       (Unsigned divide by pow2 -> logical shift right)
//   v %u pow2 -> v &  (pow2-1)   (Unsigned modulo by pow2 -> bitwise mask)
//   v +/- 0   -> erase if dead   (handled defensively; InstCombine also matches it)
//   v *u w    -> v *s w          (Unsigned multiply -> signed, when flags are dead)
//
// Division and modulo by any other non-zero constant expand into the classic
// multiply-high sequences (Hacker's Delight 10-4 / 10-9): a hardware divide
// costs tens of cycles while the replacement runs in a handful, and every
// mainstream optimizing compiler performs this rewrite. Signed division by a
// power of two gets the dedicated sign-bias sequence. Only B32/B64 operands
// are expanded; B8/B16 divides are too rare to justify the extra forms.
//
// A signed division or remainder by a positive constant is the unsigned one
// when the dividend cannot be negative, and the unsigned forms are the cheap
// ones: a mask, a shift, a multiply-high with no sign correction. The dividend
// is proved non-negative by what defines it (a zero extension, a mask, a
// logical shift, a 32-bit result read at 64 bits) or by a test that every
// path to the division has passed, as the `cand >= 0` of a loop condition is
// for the `cand % size` of its body.

SWC_BEGIN_NAMESPACE();

namespace
{
    // Only x86's one-operand `mul` computes the full double-width product, and
    // it pays for that by hard-wiring rax:rdx and refusing an immediate: a
    // multiply by a constant becomes materialize-constant, save rax, move,
    // multiply, move back, restore rax. `imul` has neither restriction, and its
    // low half is bit-identical whatever the signedness - the wide product lives
    // in MultiplyHigh{Signed,Unsigned}, which this never touches.
    //
    // The one observable difference is the overflow flag: `mul` raises it when
    // the high half is non-zero, `imul` when the signed product does not fit.
    // The arithmetic-overflow safety check reads exactly that, so the rewrite
    // only applies where the flags provably die first.
    // Whether the flags an instruction defines die before anything reads them. Several rules ask
    // it of the same instruction, and none rewrites the instructions after it before asking, so
    // the first answer stands for the others.
    class CpuFlagsDeadAfter
    {
    public:
        CpuFlagsDeadAfter(MicroPassContext& context, MicroInstrRef instRef) :
            context_(context),
            instRef_(instRef)
        {
        }

        bool operator()()
        {
            if (!answer_)
                answer_ = MicroPassHelpers::areCpuFlagsDeadAfter(*context_.instructions, *context_.operands, instRef_, context_.builder);
            return *answer_;
        }

    private:
        MicroPassContext&   context_;
        MicroInstrRef       instRef_;
        std::optional<bool> answer_;
    };

    bool tryUseSignedMultiply(CpuFlagsDeadAfter& flagsDead, MicroInstrOperand* ops, const uint8_t microOpSlot)
    {
        if (ops[microOpSlot].microOp != MicroOp::MultiplyUnsigned)
            return false;
        if (!flagsDead())
            return false;

        ops[microOpSlot].microOp = MicroOp::MultiplySigned;
        return true;
    }

    bool tryGetShiftAmount(uint32_t& outShift, MicroOpBits opBits, uint64_t immediate)
    {
        const uint32_t bitCount = getNumBits(opBits);
        if (!bitCount)
            return false;
        if (!Math::isPowerOfTwo(immediate))
            return false;
        outShift = Math::integerLog2(immediate);
        return outShift < bitCount;
    }

    void reduceMultiplyToShift(MicroInstrOperand* ops, uint32_t shift)
    {
        ops[2].microOp  = MicroOp::ShiftLeft;
        ops[3].valueU64 = shift;
    }

    bool tryReduceMultiplyByZero(MicroInstrOperand* ops, uint64_t immediate)
    {
        if (immediate != 0)
            return false;

        ops[2].microOp  = MicroOp::And;
        ops[3].valueU64 = 0;
        return true;
    }

    bool tryReduceMultiplyByOne(MicroInstrOperand* ops, uint64_t immediate)
    {
        if (immediate != 1)
            return false;

        ops[2].microOp  = MicroOp::Add;
        ops[3].valueU64 = 0;
        return true;
    }

    bool tryReduceUnsignedDivideToShift(MicroInstrOperand* ops, MicroOpBits opBits, uint64_t immediate)
    {
        uint32_t shift;
        if (immediate == 0 || !tryGetShiftAmount(shift, opBits, immediate))
            return false;

        ops[2].microOp  = MicroOp::ShiftRight;
        ops[3].valueU64 = shift;
        return true;
    }

    bool tryReduceUnsignedModuloToMask(MicroInstrOperand* ops, MicroOpBits opBits, uint64_t immediate)
    {
        uint32_t shift;
        if (immediate == 0 || !tryGetShiftAmount(shift, opBits, immediate))
            return false;

        ops[2].microOp  = MicroOp::And;
        ops[3].valueU64 = immediate - 1;
        return true;
    }

    ///////////////////////////////////////////
    // `x % C == 0` -> divisibility test.

    // The flag reader of `cmp`, when it only asks for equality.
    MicroInstr* findEqualityReader(MicroStorage& storage, MicroOperandStorage& operands, MicroInstrRef cmpRef, MicroInstrRef& outRef, MicroCond*& outCond)
    {
        outRef             = storage.findNextInstructionRef(cmpRef);
        MicroInstr* reader = outRef.isValid() ? storage.ptr(outRef) : nullptr;
        if (!reader)
            return nullptr;
        MicroInstrOperand* readerOps = reader->ops(operands);
        switch (reader->op)
        {
            case MicroInstrOpcode::SetCondReg:
                outCond = &readerOps[1].cpuCond;
                break;
            case MicroInstrOpcode::JumpCond:
                outCond = &readerOps[0].cpuCond;
                break;
            case MicroInstrOpcode::LoadCondRegReg:
                outCond = &readerOps[2].cpuCond;
                break;
            default:
                return nullptr;
        }
        return *outCond == MicroCond::Equal || *outCond == MicroCond::NotEqual ? reader : nullptr;
    }

    // Whether the remainder `instRef` leaves in `value` is only ever compared
    // with zero for equality: the compare follows, its one reader asks for
    // equal or not equal, and nothing else reads the remainder or the flags.
    bool isOnlyTestedAgainstZero(MicroPassContext& context, MicroStorage& storage, MicroOperandStorage& operands, const MicroSsaState*& ssaState, MicroSsaState& localSsaState, MicroInstrRef instRef, const MicroReg value, const MicroOpBits opBits, MicroInstrRef& outCmpRef)
    {
        // The compare may follow a few moves that leave the flags alone, as
        // the zero it reads being loaded.
        using MicroOptimizationLimits::StrengthReduction::K_MAX_MOVES;
        auto cmpIt = instRef.isInvalid() ? storage.view().begin() : MicroStorage::Iterator{&storage, instRef};
        if (instRef.isValid())
            ++cmpIt;
        MicroInstrRef     cmpRef = cmpIt.current;
        const MicroInstr* cmp    = cmpRef.isValid() ? &*cmpIt : nullptr;
        for (uint32_t step = 0; step < K_MAX_MOVES && cmp && (cmp->op == MicroInstrOpcode::LoadRegImm || cmp->op == MicroInstrOpcode::LoadRegReg); ++step)
        {
            if (cmp->ops(operands)[0].reg == value)
                return false;
            ++cmpIt;
            cmpRef = cmpIt.current;
            cmp    = cmpRef.isValid() ? &*cmpIt : nullptr;
        }
        if (!cmp || cmp->op != MicroInstrOpcode::CmpRegImm)
            return false;
        const MicroInstrOperand* cmpOps = cmp->ops(operands);
        if (cmpOps[0].reg != value || cmpOps[1].opBits != opBits || cmpOps[2].hasWideImmediateValue() || (cmpOps[2].valueU64 & getBitsMask(opBits)) != 0)
            return false;

        MicroInstrRef readerRef;
        MicroCond*    cond = nullptr;
        if (!findEqualityReader(storage, operands, cmpRef, readerRef, cond))
            return false;
        if (!MicroPassHelpers::areCpuFlagsDeadAfter(storage, operands, readerRef, context.builder))
            return false;
        // Only the matching compare and reader need SSA to prove unique use.
        if (!ssaState)
            ssaState = MicroSsaState::ensureFor(context, localSsaState);
        if (!ssaState || !ssaState->isValid())
            return false;
        // The compare is the remainder's only reader.
        uint32_t remainderId = MicroSsaState::K_INVALID_VALUE;
        if (!ssaState->defValue(value, instRef, remainderId) || ssaState->transitiveInstructionUseCount(remainderId, 2) != 1)
            return false;

        outCmpRef = cmpRef;
        return true;
    }

    // A signed remainder by a power of two is zero exactly when the low bits
    // of the dividend are, whatever its sign: `x % 8 == 0` tests `x & 7`.
    // The sign correction only matters to a reader of the remainder's value.
    bool tryReduceSignedModuloPow2Equality(MicroPassContext& context, MicroStorage& storage, MicroOperandStorage& operands, const MicroSsaState*& ssaState, MicroSsaState& localSsaState, MicroInstrRef instRef, MicroInstrOperand* ops, CpuFlagsDeadAfter& flagsDead)
    {
        const MicroOpBits opBits  = ops[1].opBits;
        const uint64_t    divisor = ops[3].valueU64 & getBitsMask(opBits);
        // Masking already keeps a power of two within the accepted operand width.
        if ((opBits != MicroOpBits::B32 && opBits != MicroOpBits::B64) || ops[3].hasWideImmediateValue() || divisor < 2 ||
            !Math::isPowerOfTwo(divisor) || !ops[0].reg.isVirtualInt())
            return false;
        if (!flagsDead())
            return false;

        MicroInstrRef cmpRef;
        if (!isOnlyTestedAgainstZero(context, storage, operands, ssaState, localSsaState, instRef, ops[0].reg, opBits, cmpRef))
            return false;

        ops[2].microOp  = MicroOp::And;
        ops[3].valueU64 = divisor - 1;
        return true;
    }

    // The inverse of an odd value modulo 2^64, by Newton's iteration: each step
    // doubles the correct low bits, from the three an odd value starts with.
    uint64_t oddInverse(uint64_t value)
    {
        uint64_t inverse = value;
        for (uint32_t step = 0; step < 5; ++step)
            inverse *= 2 - value * inverse;
        return inverse;
    }

    // An unsigned remainder by a constant only compared with zero is a
    // divisibility test, as LLVM's urem-seteq fold builds it:
    //
    //     r = x % C; cmp r, 0; sete      ->    x *= inv(C0); x = rotr(x, k)
    //                                          cmp x, (2^N - 1) / C; setbe
    //
    // with C = C0 * 2^k and C0 odd. Multiplying by the inverse maps the
    // multiples of C0 onto [0, (2^N - 1) / C0], and the rotation also sends
    // anything with a low bit set among the k low bits above the limit.
    bool tryReduceUnsignedModuloEquality(MicroPassContext& context, MicroStorage& storage, MicroOperandStorage& operands, const MicroSsaState*& ssaState, MicroSsaState& localSsaState, MicroInstrRef instRef, MicroInstrOperand* ops, uint32_t& nextVirtualIntRegIndex)
    {
        const MicroOpBits opBits  = ops[1].opBits;
        const uint32_t    bits    = getNumBits(opBits);
        const uint64_t    mask    = getBitsMask(opBits);
        const uint64_t    divisor = ops[3].valueU64 & mask;
        const MicroReg    value   = ops[0].reg;
        if ((opBits != MicroOpBits::B32 && opBits != MicroOpBits::B64) || divisor < 3 || Math::isPowerOfTwo(divisor) || !value.isVirtualInt())
            return false;

        MicroInstrRef cmpRef;
        if (!isOnlyTestedAgainstZero(context, storage, operands, ssaState, localSsaState, instRef, value, opBits, cmpRef))
            return false;

        const uint32_t shift   = static_cast<uint32_t>(std::countr_zero(divisor));
        const uint64_t odd     = divisor >> shift;
        const uint64_t inverse = oddInverse(odd) & mask;
        const uint64_t limit   = mask / divisor;
        if (opBits == MicroOpBits::B64 && limit > static_cast<uint64_t>(std::numeric_limits<int32_t>::max()))
            return false;

        if (opBits == MicroOpBits::B32)
        {
            ops[2].microOp = MicroOp::MultiplySigned;
            ops[3].setImmediateValue(ApInt(inverse, 32));
        }
        else
        {
            if (!nextVirtualIntRegIndex)
                nextVirtualIntRegIndex = MicroPassHelpers::computeNextVirtualIntRegIndex(context);
            const MicroReg    inverseReg = MicroReg::virtualIntReg(nextVirtualIntRegIndex++);
            MicroInstrOperand loadOps[3];
            loadOps[0].reg    = inverseReg;
            loadOps[1].opBits = MicroOpBits::B64;
            loadOps[2].setImmediateValue(ApInt(inverse, 64));
            storage.insertDerivedBefore(operands, instRef, MicroInstrOpcode::LoadRegImm, loadOps);
            MicroInstrOperand mulOps[4];
            mulOps[0].reg     = value;
            mulOps[1].reg     = inverseReg;
            mulOps[2].opBits  = MicroOpBits::B64;
            mulOps[3].microOp = MicroOp::MultiplySigned;
            storage.insertDerivedBefore(operands, instRef, MicroInstrOpcode::OpBinaryRegReg, mulOps);
            storage.erase(instRef);
        }

        if (shift)
        {
            MicroInstrOperand rotateOps[4];
            rotateOps[0].reg     = value;
            rotateOps[1].opBits  = opBits;
            rotateOps[2].microOp = MicroOp::RotateRight;
            rotateOps[3].setImmediateValue(ApInt(shift, bits));
            storage.insertDerivedBefore(operands, cmpRef, MicroInstrOpcode::OpBinaryRegImm, rotateOps);
        }

        MicroInstrOperand* cmpOps = storage.ptr(cmpRef)->ops(operands);
        cmpOps[2].setImmediateValue(ApInt(limit, bits));
        MicroInstrRef ignored;
        MicroCond*    cond = nullptr;
        findEqualityReader(storage, operands, cmpRef, ignored, cond);
        *cond = *cond == MicroCond::Equal ? MicroCond::BelowOrEqual : MicroCond::Above;
        return true;
    }

    ///////////////////////////////////////////
    // Division by constant -> multiply-high expansion.

    struct UnsignedDivisionMagic
    {
        uint64_t multiplier = 0;
        uint32_t shift      = 0;
        uint8_t  preShift   = 0;
        bool     addFixup   = false; // multiplier does not fit N bits: use the add/shr fixup sequence
    };

    // Hacker's Delight figure 10-9, generalized to the operand width. Requires a
    // non-power-of-two divisor >= 3. All arithmetic stays within N bits.
    UnsignedDivisionMagic computeUnsignedDivisionMagic(uint64_t divisor, uint32_t bits, uint32_t leadingZeros = 0)
    {
        SWC_ASSERT(divisor >= 3 && !Math::isPowerOfTwo(divisor));
        SWC_ASSERT(bits == 32 || bits == 64);

        const uint64_t twoNm1 = 1ull << (bits - 1);
        const uint64_t maxU   = (bits == 64) ? ~0ull : (1ull << bits) - 1;

        UnsignedDivisionMagic magic;
        SWC_ASSERT(leadingZeros < bits);
        const uint64_t maxDividend = maxU >> leadingZeros;
        SWC_ASSERT(divisor <= maxDividend);
        const uint64_t nc = maxDividend - (maxDividend - divisor + 1) % divisor;
        uint32_t       p  = bits - 1;
        uint64_t       q1 = twoNm1 / nc;
        uint64_t       r1 = twoNm1 - q1 * nc;
        uint64_t       q2 = (twoNm1 - 1) / divisor;
        uint64_t       r2 = (twoNm1 - 1) - q2 * divisor;
        uint64_t       delta;

        do
        {
            ++p;
            if (r1 >= nc - r1)
            {
                q1 = 2 * q1 + 1;
                r1 = 2 * r1 - nc;
            }
            else
            {
                q1 = 2 * q1;
                r1 = 2 * r1;
            }

            if (r2 + 1 >= divisor - r2)
            {
                if (q2 >= twoNm1 - 1)
                    magic.addFixup = true;
                q2 = 2 * q2 + 1;
                r2 = 2 * r2 + 1 - divisor;
            }
            else
            {
                if (q2 >= twoNm1)
                    magic.addFixup = true;
                q2 = 2 * q2;
                r2 = 2 * r2 + 1;
            }

            delta = divisor - 1 - r2;
        } while (p < bits * 2 && (q1 < delta || (q1 == delta && r1 == 0)));

        // An even divisor that needs the correction is cheaper after its
        // power-of-two factor is removed. The shift also proves those high
        // dividend bits zero when computing the odd divisor's multiplier.
        if (magic.addFixup && !(divisor & 1))
        {
            const uint32_t preShift = std::countr_zero(divisor);
            magic                   = computeUnsignedDivisionMagic(divisor >> preShift, bits, leadingZeros + preShift);
            SWC_ASSERT(!magic.addFixup && magic.preShift == 0);
            magic.preShift = static_cast<uint8_t>(preShift);
            return magic;
        }
        magic.multiplier = (q2 + 1) & maxU;
        magic.shift      = p - bits;
        return magic;
    }

    struct SignedDivisionMagic
    {
        uint64_t multiplier = 0; // N-bit two's-complement pattern
        uint32_t shift      = 0;
    };

    // Hacker's Delight figure 10-4, generalized to the operand width. Requires a
    // non-power-of-two divisor >= 2 (negative divisors are not expanded).
    SignedDivisionMagic computeSignedDivisionMagic(uint64_t divisor, uint32_t bits)
    {
        SWC_ASSERT(divisor >= 2 && !Math::isPowerOfTwo(divisor));
        SWC_ASSERT(bits == 32 || bits == 64);

        const uint64_t twoNm1 = 1ull << (bits - 1);
        const uint64_t maxU   = (bits == 64) ? ~0ull : (1ull << bits) - 1;

        const uint64_t anc = twoNm1 - 1 - (twoNm1 % divisor);
        uint32_t       p   = bits - 1;
        uint64_t       q1  = twoNm1 / anc;
        uint64_t       r1  = twoNm1 - q1 * anc;
        uint64_t       q2  = twoNm1 / divisor;
        uint64_t       r2  = twoNm1 - q2 * divisor;
        uint64_t       delta;

        do
        {
            ++p;
            q1 = 2 * q1;
            r1 = 2 * r1;
            if (r1 >= anc)
            {
                q1 += 1;
                r1 -= anc;
            }

            q2 = 2 * q2;
            r2 = 2 * r2;
            if (r2 >= divisor)
            {
                q2 += 1;
                r2 -= divisor;
            }

            delta = divisor - r2;
        } while (q1 < delta || (q1 == delta && r1 == 0));

        SignedDivisionMagic magic;
        magic.multiplier = (q2 + 1) & maxU;
        magic.shift      = p - bits;
        return magic;
    }

    // Inserts the replacement instructions right before the div/mod being expanded,
    // deriving their debug info from it.
    struct DivisionExpansionEmitter
    {
        MicroStorage*        storage;
        MicroOperandStorage* operands;
        MicroInstrRef        beforeRef;
        MicroOpBits          opBits;
        uint32_t*            nextVirtualIntRegIndex;

        MicroReg allocVirtualReg() const
        {
            SWC_ASSERT(*nextVirtualIntRegIndex < MicroReg::K_MAX_INDEX);
            return MicroReg::virtualIntReg((*nextVirtualIntRegIndex)++);
        }

        void emitLoadImm(MicroReg reg, uint64_t value) const
        {
            MicroInstrOperand ops[3];
            ops[0].reg    = reg;
            ops[1].opBits = opBits;
            ops[2].setImmediateValue(ApInt(value, getNumBits(opBits)));
            storage->insertDerivedBefore(*operands, beforeRef, MicroInstrOpcode::LoadRegImm, ops);
        }

        void emitCopy(MicroReg dst, MicroReg src) const
        {
            MicroInstrOperand ops[3];
            ops[0].reg    = dst;
            ops[1].reg    = src;
            ops[2].opBits = opBits;
            storage->insertDerivedBefore(*operands, beforeRef, MicroInstrOpcode::LoadRegReg, ops);
        }

        void emitOpRegImm(MicroReg reg, MicroOp op, uint64_t value) const
        {
            MicroInstrOperand ops[4];
            ops[0].reg     = reg;
            ops[1].opBits  = opBits;
            ops[2].microOp = op;
            ops[3].setImmediateValue(ApInt(value, getNumBits(opBits)));
            storage->insertDerivedBefore(*operands, beforeRef, MicroInstrOpcode::OpBinaryRegImm, ops);
        }

        void emitOpRegReg(MicroReg dst, MicroReg src, MicroOp op) const
        {
            MicroInstrOperand ops[4];
            ops[0].reg     = dst;
            ops[1].reg     = src;
            ops[2].opBits  = opBits;
            ops[3].microOp = op;
            storage->insertDerivedBefore(*operands, beforeRef, MicroInstrOpcode::OpBinaryRegReg, ops);
        }

        // dst = (zext(src) * multiplier) >> shift, the 64-bit product of a
        // 32-bit value and a 32-bit multiplier, which cannot overflow.
        void emitWideHigh32(MicroReg dst, MicroReg src, uint64_t multiplier, uint32_t shift) const
        {
            const MicroReg wideReg  = allocVirtualReg();
            const MicroReg magicReg = allocVirtualReg();
            emitCopy(wideReg, src);
            MicroInstrOperand loadOps[3];
            loadOps[0].reg    = magicReg;
            loadOps[1].opBits = MicroOpBits::B64;
            loadOps[2].setImmediateValue(ApInt(multiplier, 64));
            storage->insertDerivedBefore(*operands, beforeRef, MicroInstrOpcode::LoadRegImm, loadOps);
            MicroInstrOperand mulOps[4];
            mulOps[0].reg     = wideReg;
            mulOps[1].reg     = magicReg;
            mulOps[2].opBits  = MicroOpBits::B64;
            mulOps[3].microOp = MicroOp::MultiplySigned;
            storage->insertDerivedBefore(*operands, beforeRef, MicroInstrOpcode::OpBinaryRegReg, mulOps);
            MicroInstrOperand shiftOps[4];
            shiftOps[0].reg     = wideReg;
            shiftOps[1].opBits  = MicroOpBits::B64;
            shiftOps[2].microOp = MicroOp::ShiftRight;
            shiftOps[3].setImmediateValue(ApInt(shift, 64));
            storage->insertDerivedBefore(*operands, beforeRef, MicroInstrOpcode::OpBinaryRegImm, shiftOps);
            emitCopy(dst, wideReg);
        }

        // dst = (sext(dst) * sext(multiplier)) >> shift, arithmetic, in 64 bits.
        void emitWideSignedHigh32(MicroReg dst, uint64_t multiplier, uint32_t shift) const
        {
            const MicroReg    wideReg  = allocVirtualReg();
            const MicroReg    magicReg = allocVirtualReg();
            MicroInstrOperand extendOps[4];
            extendOps[0].reg    = wideReg;
            extendOps[1].reg    = dst;
            extendOps[2].opBits = MicroOpBits::B64;
            extendOps[3].opBits = MicroOpBits::B32;
            storage->insertDerivedBefore(*operands, beforeRef, MicroInstrOpcode::LoadSignedExtRegReg, extendOps);
            MicroInstrOperand loadOps[3];
            loadOps[0].reg    = magicReg;
            loadOps[1].opBits = MicroOpBits::B64;
            loadOps[2].setImmediateValue(ApInt(static_cast<uint64_t>(static_cast<int64_t>(static_cast<int32_t>(multiplier))), 64));
            storage->insertDerivedBefore(*operands, beforeRef, MicroInstrOpcode::LoadRegImm, loadOps);
            MicroInstrOperand mulOps[4];
            mulOps[0].reg     = wideReg;
            mulOps[1].reg     = magicReg;
            mulOps[2].opBits  = MicroOpBits::B64;
            mulOps[3].microOp = MicroOp::MultiplySigned;
            storage->insertDerivedBefore(*operands, beforeRef, MicroInstrOpcode::OpBinaryRegReg, mulOps);
            MicroInstrOperand shiftOps[4];
            shiftOps[0].reg     = wideReg;
            shiftOps[1].opBits  = MicroOpBits::B64;
            shiftOps[2].microOp = MicroOp::ShiftArithmeticRight;
            shiftOps[3].setImmediateValue(ApInt(shift, 64));
            storage->insertDerivedBefore(*operands, beforeRef, MicroInstrOpcode::OpBinaryRegImm, shiftOps);
            emitCopy(dst, wideReg);
        }

        // dst = dst / C for a non-power-of-two unsigned constant.
        // With the fixup: q = ((n - mulhi(n, M)) >> 1 + mulhi(n, M)) >> (shift - 1).
        void emitUnsignedDivide(MicroReg dst, const UnsignedDivisionMagic& magic) const
        {
            if (magic.preShift)
                emitOpRegImm(dst, MicroOp::ShiftRight, magic.preShift);
            // A 32-bit dividend times a 32-bit multiplier fits in 64 bits: the
            // plain 64-bit product shifted down is the high half, as LLVM emits
            // it, and needs neither rax nor rdx.
            if (opBits == MicroOpBits::B32)
            {
                if (!magic.addFixup)
                {
                    emitWideHigh32(dst, dst, magic.multiplier, 32 + magic.shift);
                    return;
                }

                SWC_ASSERT(magic.shift >= 1);
                const MicroReg dividendReg = allocVirtualReg();
                emitCopy(dividendReg, dst);
                emitWideHigh32(dst, dividendReg, magic.multiplier, 32);
                const MicroReg fixupReg = allocVirtualReg();
                emitCopy(fixupReg, dividendReg);
                emitOpRegReg(fixupReg, dst, MicroOp::Subtract);
                emitOpRegImm(fixupReg, MicroOp::ShiftRight, 1);
                emitOpRegReg(fixupReg, dst, MicroOp::Add);
                if (magic.shift > 1)
                    emitOpRegImm(fixupReg, MicroOp::ShiftRight, magic.shift - 1);
                emitCopy(dst, fixupReg);
                return;
            }

            const MicroReg magicReg = allocVirtualReg();
            emitLoadImm(magicReg, magic.multiplier);

            if (!magic.addFixup)
            {
                emitOpRegReg(dst, magicReg, MicroOp::MultiplyHighUnsigned);
                if (magic.shift)
                    emitOpRegImm(dst, MicroOp::ShiftRight, magic.shift);
                return;
            }

            SWC_ASSERT(magic.shift >= 1);
            const MicroReg dividendReg = allocVirtualReg();
            emitCopy(dividendReg, dst);
            emitOpRegReg(dst, magicReg, MicroOp::MultiplyHighUnsigned);
            const MicroReg fixupReg = allocVirtualReg();
            emitCopy(fixupReg, dividendReg);
            emitOpRegReg(fixupReg, dst, MicroOp::Subtract);
            emitOpRegImm(fixupReg, MicroOp::ShiftRight, 1);
            emitOpRegReg(fixupReg, dst, MicroOp::Add);
            if (magic.shift > 1)
                emitOpRegImm(fixupReg, MicroOp::ShiftRight, magic.shift - 1);
            emitCopy(dst, fixupReg);
        }

        // Keep the original dividend when it is non-negative. The biased value
        // may wrap for a positive dividend, but that value is never selected.
        MicroReg emitRoundedSignedDividend(MicroReg dividend, uint32_t log2Divisor) const
        {
            const MicroReg roundedReg = allocVirtualReg();
            emitCopy(roundedReg, dividend);
            emitOpRegImm(roundedReg, MicroOp::Add, (1ull << log2Divisor) - 1);
            MicroInstrOperand cmpOps[3];
            cmpOps[0].reg    = dividend;
            cmpOps[1].opBits = opBits;
            cmpOps[2].setImmediateValue(ApInt(uint64_t{0}, getNumBits(opBits)));
            storage->insertDerivedBefore(*operands, beforeRef, MicroInstrOpcode::CmpRegImm, cmpOps);
            MicroInstrOperand selectOps[4];
            selectOps[0].reg     = roundedReg;
            selectOps[1].reg     = dividend;
            selectOps[2].cpuCond = MicroCond::GreaterOrEqual;
            selectOps[3].opBits  = opBits;
            storage->insertDerivedBefore(*operands, beforeRef, MicroInstrOpcode::LoadCondRegReg, selectOps);
            return roundedReg;
        }

        // dst = dst / C for a positive signed constant power of two (C = 2^k, k >= 1):
        // q = (n + ((n >> N-1) >>u N-k)) >> k, all shifts arithmetic except the bias.
        // From C = 4, as LLVM's x86 lowering does, the rounding bias is
        // selected instead: q = (n >= 0 ? n : n + C - 1) >> k, a `lea`, a
        // compare, a `cmov` and the shift.
        void emitSignedDividePow2(MicroReg dst, uint32_t log2Divisor) const
        {
            const uint32_t bits = getNumBits(opBits);
            if (log2Divisor > 1 && log2Divisor < 32)
            {
                const MicroReg roundedReg = emitRoundedSignedDividend(dst, log2Divisor);
                emitOpRegImm(roundedReg, MicroOp::ShiftArithmeticRight, log2Divisor);
                emitCopy(dst, roundedReg);
                return;
            }

            const MicroReg biasReg = allocVirtualReg();
            emitCopy(biasReg, dst);
            // Division by two needs only the sign bit as its rounding bias.
            if (log2Divisor > 1)
                emitOpRegImm(biasReg, MicroOp::ShiftArithmeticRight, bits - 1);
            emitOpRegImm(biasReg, MicroOp::ShiftRight, bits - log2Divisor);
            emitOpRegReg(dst, biasReg, MicroOp::Add);
            emitOpRegImm(dst, MicroOp::ShiftArithmeticRight, log2Divisor);
        }

        // Round to a multiple of C, then subtract it from the original dividend.
        // Small encodable biases use a select; the other cases construct sign bits.
        void emitSignedModuloPow2(MicroReg dst, uint32_t log2Divisor) const
        {
            const uint32_t bits = getNumBits(opBits);
            if (log2Divisor > 1 && log2Divisor < 32)
            {
                // n - ((n < 0 ? n + C - 1 : n) & -C) keeps truncation
                // toward zero with one less instruction than a shift-built bias.
                const MicroReg roundedReg = emitRoundedSignedDividend(dst, log2Divisor);
                emitOpRegImm(roundedReg, MicroOp::And, getBitsMask(opBits) & ~((uint64_t{1} << log2Divisor) - 1));
                emitOpRegReg(dst, roundedReg, MicroOp::Subtract);
                return;
            }

            const MicroReg biasReg = allocVirtualReg();
            emitCopy(biasReg, dst);
            if (log2Divisor > 1)
                emitOpRegImm(biasReg, MicroOp::ShiftArithmeticRight, bits - 1);
            emitOpRegImm(biasReg, MicroOp::ShiftRight, bits - log2Divisor);
            emitOpRegReg(dst, biasReg, MicroOp::Add);
            emitOpRegImm(dst, MicroOp::And, (1ull << log2Divisor) - 1);
            emitOpRegReg(dst, biasReg, MicroOp::Subtract);
        }

        // dst = dst / C for a positive non-power-of-two signed constant:
        // t = mulhi_s(n, M); if M < 0 then t += n; t >>= shift (arithmetic);
        // q = t + (t >>u N-1). The dividend must be provided when M is negative.
        void emitSignedDivideMagic(MicroReg dst, MicroReg dividendReg, const SignedDivisionMagic& magic) const
        {
            const uint32_t bits          = getNumBits(opBits);
            const bool     negativeMagic = (magic.multiplier >> (bits - 1)) & 1;
            if (opBits == MicroOpBits::B32)
            {
                // The 64-bit product of two sign-extended 32-bit values holds
                // the signed high half; with a positive multiplier the magic
                // shift folds into the one that extracts it.
                const uint32_t shift = negativeMagic ? 32 : 32 + magic.shift;
                emitWideSignedHigh32(dst, magic.multiplier, shift);
                if (negativeMagic)
                {
                    emitOpRegReg(dst, dividendReg, MicroOp::Add);
                    if (magic.shift)
                        emitOpRegImm(dst, MicroOp::ShiftArithmeticRight, magic.shift);
                }
            }
            else
            {
                const MicroReg magicReg = allocVirtualReg();
                emitLoadImm(magicReg, magic.multiplier);
                emitOpRegReg(dst, magicReg, MicroOp::MultiplyHighSigned);
                if (negativeMagic)
                    emitOpRegReg(dst, dividendReg, MicroOp::Add);
                if (magic.shift)
                    emitOpRegImm(dst, MicroOp::ShiftArithmeticRight, magic.shift);
            }
            const MicroReg signReg = allocVirtualReg();
            emitCopy(signReg, dst);
            emitOpRegImm(signReg, MicroOp::ShiftRight, bits - 1);
            emitOpRegReg(dst, signReg, MicroOp::Add);
        }

        // Rewrites the quotient already in dst into the remainder: r = n - q * C.
        void emitRemainderFromQuotient(MicroReg dst, MicroReg dividendReg, uint64_t divisor) const
        {
            emitOpRegImm(dst, MicroOp::MultiplySigned, divisor);
            const MicroReg remainderReg = allocVirtualReg();
            emitCopy(remainderReg, dividendReg);
            emitOpRegReg(remainderReg, dst, MicroOp::Subtract);
            emitCopy(dst, remainderReg);
        }
    };

    // A compare with a constant whose following jump leaves, on one of its two
    // edges, a value that cannot be negative. `proven` is the first instruction
    // of that edge and is reached through it alone, so whatever it dominates
    // has passed the test.
    struct SignTest
    {
        uint32_t    valueId = MicroSsaState::K_INVALID_VALUE;
        uint32_t    proven  = 0;
        MicroOpBits bits    = MicroOpBits::Zero;
    };

    void collectSignTests(std::vector<SignTest>& outTests, const MicroSsaState& ssa, const MicroControlFlowGraph& cfg, const MicroStorage& storage, const MicroOperandStorage& operands)
    {
        const auto     refs = cfg.instructionRefs();
        const uint32_t n    = cfg.instructionCount();
        for (uint32_t i = 0; i + 2 < n; ++i)
        {
            const MicroInstr* cmp  = storage.ptr(refs[i]);
            const MicroInstr* jump = storage.ptr(refs[i + 1]);
            if (!cmp || !jump || cmp->op != MicroInstrOpcode::CmpRegImm || jump->op != MicroInstrOpcode::JumpCond || jump->numOperands < 3)
                continue;
            const MicroInstrOperand* cmpOps  = cmp->ops(operands);
            const MicroInstrOperand* jumpOps = jump->ops(operands);
            if (!cmpOps || !jumpOps || !cmpOps[0].reg.isVirtualInt() || cmpOps[2].hasWideImmediateValue())
                continue;
            const MicroOpBits bits = cmpOps[1].opBits;
            if (bits != MicroOpBits::B32 && bits != MicroOpBits::B64)
                continue;

            // The immediate as a signed value of the compared width.
            const uint32_t width = getNumBits(bits);
            const int64_t  bound = static_cast<int64_t>(cmpOps[2].valueU64 << (64 - width)) >> (64 - width);

            // Not below `bound` on one edge; that edge proves the sign when
            // `bound` is not negative, or is minus one for a strict test.
            uint32_t proven = MicroSsaState::K_INVALID_VALUE;
            switch (jumpOps[0].cpuCond)
            {
                case MicroCond::Less:
                    if (bound >= 0)
                        proven = i + 2;
                    break;
                case MicroCond::LessOrEqual:
                    if (bound >= -1)
                        proven = i + 2;
                    break;
                case MicroCond::GreaterOrEqual:
                    if (bound >= 0)
                        proven = cfg.indexOfLabel(jumpOps[2].valueU64);
                    break;
                case MicroCond::Greater:
                    if (bound >= -1)
                        proven = cfg.indexOfLabel(jumpOps[2].valueU64);
                    break;
                default:
                    break;
            }
            // A jump to the very next instruction proves nothing on either edge.
            const uint32_t target = cfg.indexOfLabel(jumpOps[2].valueU64);
            if (proven >= n || target == i + 2 || cfg.predecessors(proven).size() != 1 || cfg.predecessors(proven)[0] != i + 1)
                continue;

            // The test also bounds every value the compared register was copied from.
            MicroSsaState::ReachingDef tested = ssa.reachingDef(cmpOps[0].reg, refs[i]);
            for (uint32_t depth = 0; depth < MicroOptimizationLimits::StrengthReduction::K_MAX_TEST_COPY_DEPTH && tested.valid(); ++depth)
            {
                outTests.push_back({.valueId = tested.valueId, .proven = proven, .bits = bits});
                if (tested.isPhi || !tested.inst || tested.inst->op != MicroInstrOpcode::LoadRegReg)
                    break;
                const MicroInstrOperand* copyOps = tested.inst->ops(operands);
                if (!copyOps || getNumBits(copyOps[2].opBits) < getNumBits(bits) || !copyOps[1].reg.isVirtualInt())
                    break;
                tested = ssa.reachingDef(copyOps[1].reg, tested.instRef);
            }
        }
    }

    // Whether the value `reg` holds when `atRef` reads it cannot be negative at
    // `bits`. Copies are followed back to the value they forward.
    bool isKnownNonNegative(const MicroSsaState& ssa, const MicroPassHelpers::MicroDomTree& dom, std::span<const SignTest> tests, const MicroOperandStorage& operands, MicroReg reg, MicroInstrRef atRef, const uint32_t atIndex, const MicroOpBits bits)
    {
        MicroSsaState::ReachingDef reach = ssa.reachingDef(reg, atRef);
        for (uint32_t depth = 0; depth < MicroOptimizationLimits::StrengthReduction::K_MAX_VALUE_COPY_DEPTH && reach.valid(); ++depth)
        {
            for (const SignTest& test : tests)
            {
                if (test.valueId == reach.valueId && test.bits == bits && dom.dominates(test.proven, atIndex))
                    return true;
            }

            if (reach.isPhi || !reach.inst)
                return false;
            const MicroInstrOperand* defOps = reach.inst->ops(operands);
            if (!defOps)
                return false;

            switch (reach.inst->op)
            {
                case MicroInstrOpcode::LoadZeroExtRegReg:
                case MicroInstrOpcode::LoadZeroExtRegMem:
                case MicroInstrOpcode::LoadZeroExtAmcRegMem:
                {
                    // Zero bits from the source width up: the top bit read here is one of them.
                    const bool        indexed = reach.inst->op == MicroInstrOpcode::LoadZeroExtAmcRegMem;
                    const MicroOpBits dstBits = defOps[indexed ? 3 : 2].opBits;
                    const MicroOpBits srcBits = defOps[indexed ? 4 : 3].opBits;
                    return getNumBits(dstBits) >= 32 && getNumBits(srcBits) < getNumBits(bits);
                }

                case MicroInstrOpcode::LoadRegImm:
                    if (defOps[1].opBits == MicroOpBits::B32 && bits == MicroOpBits::B64)
                        return true;
                    return defOps[1].opBits == bits && !defOps[2].hasWideImmediateValue() &&
                           ((defOps[2].valueU64 >> (getNumBits(bits) - 1)) & 1) == 0;

                case MicroInstrOpcode::OpBinaryRegImm:
                    if (defOps[1].opBits != bits || defOps[3].hasWideImmediateValue())
                        return bits == MicroOpBits::B64 && MicroPassHelpers::definesZeroHighBits(*reach.inst, defOps);
                    if (defOps[2].microOp == MicroOp::And)
                        return ((defOps[3].valueU64 >> (getNumBits(bits) - 1)) & 1) == 0;
                    if (defOps[2].microOp == MicroOp::ShiftRight)
                        return defOps[3].valueU64 >= 1 && defOps[3].valueU64 < getNumBits(bits);
                    return false;

                case MicroInstrOpcode::LoadRegReg:
                {
                    // A full-width copy forwards its source unchanged; a
                    // 32-bit one read at 64 bits has a clear upper half.
                    if (getNumBits(defOps[2].opBits) < getNumBits(bits))
                        return defOps[2].opBits == MicroOpBits::B32 && bits == MicroOpBits::B64;
                    if (!defOps[1].reg.isVirtualInt())
                        return false;
                    reach = ssa.reachingDef(defOps[1].reg, reach.instRef);
                    continue;
                }

                default:
                    // A 32-bit result clears the upper half of its register.
                    return bits == MicroOpBits::B64 && MicroPassHelpers::definesZeroHighBits(*reach.inst, defOps);
            }
        }
        return false;
    }

    bool isUsedOnlyThroughLowBits(const MicroSsaState& ssa, const MicroStorage& storage, const MicroOperandStorage& operands, const uint32_t firstValueId, const uint32_t maxObservedBits)
    {
        SmallVector<uint32_t> pending;
        FlatKeySet            visited;
        bool                  hasNarrowUse = false;
        pending.push_back(firstValueId);
        while (!pending.empty())
        {
            const uint32_t valueId = pending.back();
            pending.pop_back();
            if (!visited.insert(valueId))
                continue;
            const MicroSsaState::ValueInfo* value = ssa.valueInfo(valueId);
            if (!value || value->uses.empty())
                return false;

            for (const MicroSsaState::UseSite& useSite : value->uses)
            {
                if (useSite.isPhi())
                {
                    const MicroSsaState::PhiInfo* phi = ssa.phiInfo(useSite.phiIndex);
                    if (!phi || phi->resultValueId == MicroSsaState::K_INVALID_VALUE)
                        return false;
                    pending.push_back(phi->resultValueId);
                    continue;
                }
                const MicroInstr*        use    = storage.ptr(useSite.instRef);
                const MicroInstrOperand* useOps = use ? use->ops(operands) : nullptr;
                if (!use || !useOps)
                    return false;

                if (use->op == MicroInstrOpcode::LoadZeroExtRegReg && useOps[1].reg == value->reg)
                {
                    if (getNumBits(useOps[3].opBits) > maxObservedBits)
                        return false;
                    hasNarrowUse = true;
                    continue;
                }

                if ((use->op == MicroInstrOpcode::LoadMemReg && useOps[0].reg != value->reg && useOps[1].reg == value->reg && getNumBits(useOps[2].opBits) <= maxObservedBits) ||
                    (use->op == MicroInstrOpcode::LoadAmcMemReg && useOps[0].reg != value->reg && useOps[1].reg != value->reg && useOps[2].reg == value->reg && getNumBits(useOps[4].opBits) <= maxObservedBits))
                {
                    hasNarrowUse = true;
                    continue;
                }

                if (use->op != MicroInstrOpcode::LoadRegReg || useOps[1].reg != value->reg)
                    return false;
                const uint32_t copyBits = getNumBits(useOps[2].opBits);
                if (copyBits == 32 && copyBits <= maxObservedBits)
                {
                    hasNarrowUse = true;
                    continue;
                }
                if (copyBits != 8 && copyBits != 16 && copyBits != 32 && copyBits != 64)
                    return false;

                uint32_t copiedValueId = MicroSsaState::K_INVALID_VALUE;
                if (!ssa.defValue(useOps[0].reg, useSite.instRef, copiedValueId))
                    return false;
                pending.push_back(copiedValueId);
            }
        }
        return hasNarrowUse;
    }

    // A signed remainder by 2^k has the same low k bits as its dividend,
    // including for negative dividends. When every use eventually observes
    // only those bits, avoid materializing the signed remainder's sign correction.
    bool useLowBitsOfNarrowSignedRemainder(MicroPassContext& context, MicroStorage& storage, MicroOperandStorage& operands, MicroSsaState& ssaScratch)
    {
        std::vector<MicroInstrRef> candidates;
        for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
        {
            if (it->op != MicroInstrOpcode::OpBinaryRegImm)
                continue;
            const MicroInstrOperand* ops = it->ops(operands);
            if (!ops || !ops[0].reg.isVirtualInt() || ops[1].opBits != MicroOpBits::B64 || ops[2].microOp != MicroOp::ModuloSigned || ops[3].hasWideImmediateValue())
                continue;
            const uint64_t divisor = ops[3].valueU64;
            if (divisor <= 1 || !Math::isPowerOfTwo(divisor) || divisor >= (uint64_t{1} << (getNumBits(ops[1].opBits) - 1)))
                continue;
            candidates.push_back(it.current);
        }
        if (candidates.empty())
            return false;

        const MicroSsaState* ssa = MicroSsaState::ensureFor(context, ssaScratch);
        if (!ssa || !ssa->isValid())
            return false;

        bool changed = false;
        for (const MicroInstrRef ref : candidates)
        {
            MicroInstr*        inst    = storage.ptr(ref);
            MicroInstrOperand* ops     = inst ? inst->ops(operands) : nullptr;
            uint32_t           valueId = MicroSsaState::K_INVALID_VALUE;
            if (!ops || !ssa->defValue(ops[0].reg, ref, valueId))
                continue;
            const bool lowOnly = isUsedOnlyThroughLowBits(*ssa, storage, operands, valueId, Math::integerLog2(ops[3].valueU64));
            if (!lowOnly)
                continue;

            ops[2].microOp = MicroOp::And;
            ops[3].setImmediateValue(ApInt(ops[3].valueU64 - 1, 64));
            changed = true;
        }
        return changed;
    }

    // Finite signed counter ranges for a loop with one straight-line body.
    // Shape and SSA identities are checked together.
    struct CountedRange
    {
        uint64_t    upper = 0;
        MicroOpBits bits  = MicroOpBits::Zero;
    };

    class CountedLoopRanges
    {
    public:
        CountedLoopRanges(MicroPassContext& context, const MicroSsaState& ssa, const MicroPassHelpers::MicroDomTree& dom) :
            context_(&context),
            ssa_(&ssa),
            dom_(&dom)
        {
        }

        std::optional<uint64_t> upperBound(MicroReg reg, MicroInstrRef at, MicroOpBits bits)
        {
            if (!built_)
            {
                collect();
                built_ = true;
            }
            auto value = ssa_->reachingDef(reg, at);
            for (uint32_t depth = 0; depth < MicroOptimizationLimits::StrengthReduction::K_MAX_VALUE_COPY_DEPTH && value.valid(); ++depth)
            {
                // A 64-bit counter whose bound fits a non-negative 32-bit value
                // bounds the low half a 32-bit copy of it reads.
                if (const auto* range = ranges_.find(value.valueId);
                    range && (range->bits == bits || (bits == MicroOpBits::B32 && range->bits == MicroOpBits::B64 && range->upper <= (getBitsMask(MicroOpBits::B32) >> 1))))
                    return range->upper;
                if (value.isPhi || !value.inst || value.inst->op != MicroInstrOpcode::LoadRegReg)
                    break;
                // A copy at least as wide as the read forwards the bits read.
                const auto* copy = value.inst->ops(*context_->operands);
                if (!copy || getNumBits(copy[2].opBits) < getNumBits(bits) || !copy[1].reg.isVirtualInt())
                    break;
                value = ssa_->reachingDef(copy[1].reg, value.instRef);
            }
            return {};
        }

    private:
        std::optional<uint64_t> seedValue(uint32_t valueId, MicroOpBits bits) const
        {
            const auto* value = ssa_->valueInfo(valueId);
            if (!value || value->isPhi())
                return {};
            const auto* inst = context_->instructions->ptr(value->instRef);
            const auto* ops  = inst ? inst->ops(*context_->operands) : nullptr;
            if (!ops || (inst->op != MicroInstrOpcode::ClearReg && inst->op != MicroInstrOpcode::LoadRegImm))
                return {};
            const MicroOpBits writeBits = ops[1].opBits;
            if (writeBits != MicroOpBits::B32 && writeBits != MicroOpBits::B64)
                return {};
            if (inst->op == MicroInstrOpcode::ClearReg)
                return 0;
            if (ops[2].hasWideImmediateValue())
                return {};
            const uint64_t constant = ops[2].valueU64 & getBitsMask(writeBits) & getBitsMask(bits);
            return constant <= (getBitsMask(bits) >> 1) ? std::optional<uint64_t>{constant} : std::nullopt;
        }

        void collect()
        {
            const auto& cfg = context_->builder->controlFlowGraph();
            if (!cfg.hasLoop() || cfg.hasUnsupportedControlFlowForCfgLiveness() || !cfg.supportsDeadCodeLiveness())
                return;
            const auto  refs  = cfg.instructionRefs();
            const auto& loops = MicroPassHelpers::naturalLoopsFor(context_->ssaState, cfg, *dom_);
            for (const auto& [header, loop] : loops)
            {
                if (loop.tails.size() != 1 || loop.bodyBegin != header || loop.bodySize != loop.bodyEnd - header || loop.bodyEnd < header + 3)
                    continue;
                bool hasIndirectEntry = false;
                for (const uint32_t label : cfg.addressTakenLabelIndices())
                    hasIndirectEntry |= label >= header && label < loop.bodyEnd;
                if (hasIndirectEntry)
                    continue;
                const uint32_t tail = loop.tails[0];
                if (tail + 1 != loop.bodyEnd)
                    continue;
                const auto* jump    = context_->instructions->ptr(refs[tail]);
                const auto* cmp     = context_->instructions->ptr(refs[tail - 1]);
                const auto* jumpOps = jump ? jump->ops(*context_->operands) : nullptr;
                const auto* cmpOps  = cmp ? cmp->ops(*context_->operands) : nullptr;
                if (!jump || jump->op != MicroInstrOpcode::JumpCond || !jumpOps || jumpOps[0].cpuCond != MicroCond::Less ||
                    cfg.indexOfLabel(jumpOps[2].valueU64) != header || !cmp || cmp->op != MicroInstrOpcode::CmpRegImm || !cmpOps ||
                    !cmpOps[0].reg.isVirtualInt() || cmpOps[2].hasWideImmediateValue())
                    continue;
                const MicroOpBits bits = cmpOps[1].opBits;
                if (bits != MicroOpBits::B32 && bits != MicroOpBits::B64)
                    continue;
                const uint64_t signedMax = getBitsMask(bits) >> 1;
                const uint64_t limit     = cmpOps[2].valueU64 & getBitsMask(bits);
                if (!limit || limit > signedMax)
                    continue;
                const MicroReg counter = cmpOps[0].reg;
                const uint32_t phiId   = ssa_->reachingValueId(counter, refs[header]);
                const auto*    phi     = ssa_->phiInfoForValue(phiId);
                if (!phi || phi->incomingValueIds.empty())
                    continue;
                SmallVector<std::pair<uint32_t, uint64_t>> steps;
                uint32_t                                   previousValue = phiId;
                uint64_t                                   total         = 0;
                bool                                       valid         = true;
                for (uint32_t at = header; at < tail; ++at)
                {
                    const auto& successors = cfg.successors(at);
                    if (successors.size() != 1 || successors[0] != at + 1)
                    {
                        valid = false;
                        break;
                    }
                    if (at != header)
                    {
                        for (const uint32_t pred : cfg.predecessors(at))
                            valid &= pred >= header && pred <= tail;
                    }
                    const auto* useDef = ssa_->instrUseDef(refs[at]);
                    if (!useDef)
                    {
                        valid = false;
                        break;
                    }
                    if (std::ranges::find(useDef->defs, counter) == useDef->defs.end())
                        continue;
                    const auto* inst = context_->instructions->ptr(refs[at]);
                    const auto* ops  = inst ? inst->ops(*context_->operands) : nullptr;
                    if (!inst || inst->op != MicroInstrOpcode::OpBinaryRegImm || !ops || ops[0].reg != counter ||
                        ops[1].opBits != bits || ops[2].microOp != MicroOp::Add || ops[3].hasWideImmediateValue() ||
                        ssa_->reachingValueId(counter, refs[at]) != previousValue)
                    {
                        valid = false;
                        break;
                    }
                    const uint64_t step = ops[3].valueU64 & getBitsMask(bits);
                    if (!step || step > signedMax - total || !ssa_->defValue(counter, refs[at], previousValue))
                    {
                        valid = false;
                        break;
                    }
                    total += step;
                    steps.push_back({previousValue, total});
                }
                if (!valid || steps.empty() || ssa_->reachingValueId(counter, refs[tail - 1]) != previousValue)
                    continue;
                bool     backInput = false;
                bool     seedInput = false;
                uint64_t seedMax   = 0;
                for (const uint32_t incoming : phi->incomingValueIds)
                {
                    if (incoming == previousValue)
                    {
                        backInput = true;
                        continue;
                    }
                    const auto seed = seedValue(incoming, bits);
                    if (!seed)
                    {
                        valid = false;
                        break;
                    }
                    seedInput = true;
                    seedMax   = std::max(seedMax, *seed);
                }
                // Entry uses a literal seed; every back edge carries a value
                // below the signed limit. Bounding the whole positive step also
                // covers the final trip, so no intermediate value can wrap.
                const uint64_t upper = std::max(seedMax, limit - 1);
                if (!valid || !backInput || !seedInput || total > signedMax - upper)
                    continue;
                ranges_.emplace(phiId, CountedRange{upper, bits});
                for (const auto& [valueId, prefix] : steps)
                    ranges_.emplace(valueId, CountedRange{upper + prefix, bits});
            }
        }

        MicroPassContext*                     context_;
        const MicroSsaState*                  ssa_;
        const MicroPassHelpers::MicroDomTree* dom_;
        FlatKeyMap<CountedRange>              ranges_;
        bool                                  built_ = false;
    };

    // Signed counter ranges over guarded recurrences. Every back-edge value is
    // either an unchanged counter or one nonnegative step. A dominating signed
    // upper guard bounds that step before overflow can occur. Pure merge/copy
    // cycles may carry the resulting range through selections such as `best`.
    class GuardedCounterRanges
    {
        struct Bound
        {
            int64_t upper       = 0;
            bool    nonnegative = false;
        };
        struct Answer
        {
            std::optional<Bound> bound;
            bool                 identity = false;
        };
        struct Guard
        {
            uint32_t               value = MicroSsaState::K_INVALID_VALUE;
            uint32_t               rhs   = MicroSsaState::K_INVALID_VALUE;
            std::optional<int64_t> constant;
            uint32_t               comparedAt = 0;
            uint32_t               provenAt   = 0;
            MicroOpBits            bits       = MicroOpBits::Zero;
            bool                   strict     = false;
            bool                   exclusive  = false;
        };
        struct CounterRange
        {
            Bound       bound;
            MicroOpBits bits = MicroOpBits::Zero;
        };
        struct Update
        {
            uint32_t value = MicroSsaState::K_INVALID_VALUE;
            uint32_t at    = 0;
            uint64_t step  = 0;
        };
        struct Recurrence
        {
            uint32_t                  root    = MicroSsaState::K_INVALID_VALUE;
            MicroOpBits               bits    = MicroOpBits::Zero;
            uint64_t                  seedMax = 0;
            bool                      hasSeed = false;
            SmallVector<Update, 4>    updates;
            SmallVector<uint32_t, 16> merges;
        };

    public:
        GuardedCounterRanges(MicroPassContext& context, const MicroSsaState& ssa, const MicroPassHelpers::MicroDomTree& dom) :
            context_(context),
            ssa_(ssa),
            dom_(dom),
            cfg_(context.builder->controlFlowGraph()),
            refs_(cfg_.instructionRefs())
        {
        }
        std::optional<uint64_t> upperBound(MicroReg reg, MicroInstrRef at, MicroOpBits bits)
        {
            if (!cfg_.supportsDeadCodeLiveness() || cfg_.hasUnsupportedControlFlowForCfgLiveness())
                return {};
            if (!built_)
            {
                collectGuards();
                collectCounters();
                built_ = true;
            }
            const auto result = query(ssa_.reachingValueId(reg, at), cfg_.indexOf(at), bits);
            if (!result.bound || !result.bound->nonnegative)
                return {};
            return static_cast<uint64_t>(result.bound->upper);
        }

    private:
        uint32_t canonical(uint32_t id, MicroOpBits bits) const
        {
            for (uint32_t depth = 0; depth < MicroOptimizationLimits::StrengthReduction::K_MAX_VALUE_COPY_DEPTH; ++depth)
            {
                const auto* value = ssa_.valueInfo(id);
                const auto* inst  = value && !value->isPhi() ? context_.instructions->ptr(value->instRef) : nullptr;
                const auto* ops   = inst ? inst->ops(*context_.operands) : nullptr;
                if (!ops || inst->op != MicroInstrOpcode::LoadRegReg || getNumBits(ops[2].opBits) < getNumBits(bits))
                    break;
                id = ssa_.reachingValueId(ops[1].reg, value->instRef);
            }
            return id;
        }
        std::optional<int64_t> literal(uint32_t id, MicroOpBits bits) const
        {
            id                = canonical(id, bits);
            const auto* value = ssa_.valueInfo(id);
            const auto* inst  = value && !value->isPhi() ? context_.instructions->ptr(value->instRef) : nullptr;
            const auto* ops   = inst ? inst->ops(*context_.operands) : nullptr;
            if (!ops || (inst->op != MicroInstrOpcode::ClearReg && inst->op != MicroInstrOpcode::LoadRegImm) ||
                (ops[1].opBits != bits && !(ops[1].opBits == MicroOpBits::B32 && bits == MicroOpBits::B64)))
                return {};
            if (inst->op == MicroInstrOpcode::ClearReg)
                return 0;
            if (ops[2].hasWideImmediateValue())
                return {};
            const uint64_t raw   = ops[2].valueU64 & getBitsMask(ops[1].opBits);
            const uint32_t shift = 64 - getNumBits(bits);
            return static_cast<int64_t>(raw << shift) >> shift;
        }
        void collectGuards()
        {
            for (uint32_t at = 0; at + 2 < refs_.size(); ++at)
            {
                const auto* cmp  = context_.instructions->ptr(refs_[at]);
                const auto* jump = context_.instructions->ptr(refs_[at + 1]);
                if ((cmp->op != MicroInstrOpcode::CmpRegImm && cmp->op != MicroInstrOpcode::CmpRegReg) || jump->op != MicroInstrOpcode::JumpCond)
                    continue;
                const auto* c    = cmp->ops(*context_.operands);
                const auto* j    = jump->ops(*context_.operands);
                const auto  bits = c[cmp->op == MicroInstrOpcode::CmpRegImm ? 1 : 2].opBits;
                if (bits != MicroOpBits::B32 && bits != MicroOpBits::B64)
                    continue;
                if (!c[0].reg.isVirtualInt() || (cmp->op == MicroInstrOpcode::CmpRegReg && !c[1].reg.isVirtualInt()))
                    continue;
                Guard forward;
                forward.value      = canonical(ssa_.reachingValueId(c[0].reg, refs_[at]), bits);
                forward.comparedAt = at;
                forward.bits       = bits;
                if (cmp->op == MicroInstrOpcode::CmpRegImm)
                {
                    if (c[2].hasWideImmediateValue())
                        continue;
                    const uint32_t shift = 64 - getNumBits(bits);
                    forward.constant     = static_cast<int64_t>(c[2].valueU64 << shift) >> shift;
                }
                else
                    forward.rhs = canonical(ssa_.reachingValueId(c[1].reg, refs_[at]), bits);
                const uint32_t target = cfg_.indexOfLabel(j[2].valueU64);
                for (const bool taken : {false, true})
                {
                    Guard guard    = forward;
                    guard.provenAt = taken ? target : at + 2;
                    bool reverse   = false;
                    switch (j[0].cpuCond)
                    {
                        case MicroCond::Less:
                            reverse      = !taken;
                            guard.strict = taken;
                            break;
                        case MicroCond::LessOrEqual:
                            reverse      = !taken;
                            guard.strict = !taken;
                            break;
                        case MicroCond::Greater:
                            reverse      = taken;
                            guard.strict = taken;
                            break;
                        case MicroCond::GreaterOrEqual:
                            reverse      = taken;
                            guard.strict = !taken;
                            break;
                        default: continue;
                    }
                    if (reverse)
                    {
                        if (guard.constant)
                            continue;
                        std::swap(guard.value, guard.rhs);
                    }
                    if (guard.provenAt >= refs_.size() || target == at + 2)
                        continue;
                    guard.exclusive = cfg_.predecessors(guard.provenAt).size() == 1 && cfg_.predecessors(guard.provenAt)[0] == at + 1;
                    guards_.push_back(guard);
                }
            }
        }
        Answer query(uint32_t id, uint32_t at, MicroOpBits bits)
        {
            uint32_t                  budget = MicroOptimizationLimits::StrengthReduction::K_MAX_RANGE_QUERY_NODES;
            SmallVector<uint32_t, 16> active;
            return valueBound(id, at, bits, budget, active);
        }
        Answer valueBound(uint32_t id, uint32_t at, MicroOpBits bits, uint32_t& budget, SmallVector<uint32_t, 16>& active)
        {
            if (!budget || at >= refs_.size() || id == MicroSsaState::K_INVALID_VALUE)
                return {};
            --budget;
            id = canonical(id, bits);
            std::optional<Bound> upper;
            for (const auto& guard : guards_)
            {
                if (!guard.exclusive || guard.value != id || guard.bits != bits || !dom_.dominates(guard.provenAt, at))
                    continue;
                auto bound = guard.constant;
                if (!bound)
                {
                    const auto rhs = valueBound(guard.rhs, guard.comparedAt, bits, budget, active);
                    if (rhs.bound)
                        bound = rhs.bound->upper;
                }
                if (!bound || (guard.strict && *bound == INT64_MIN))
                    continue;
                const int64_t maximum = *bound - (guard.strict ? 1 : 0);
                if (!upper || maximum < upper->upper)
                    upper = Bound{maximum, false};
            }
            std::optional<Bound> result;
            if (const auto* known = ranges_.find(id); known && known->bits == bits)
                result = known->bound;
            else if (const auto constant = literal(id, bits))
                result = Bound{*constant, *constant >= 0};
            else
            {
                const auto* value = ssa_.valueInfo(id);
                if (value && value->isPhi())
                {
                    if (std::ranges::find(active, id) != active.end())
                        return {upper, !upper.has_value()};
                    active.push_back(id);
                    const auto* phi   = ssa_.phiInfo(value->phiIndex);
                    bool        valid = phi && phi->predecessorBlocks.size() == phi->incomingValueIds.size();
                    for (uint32_t input = 0; valid && input < phi->incomingValueIds.size(); ++input)
                    {
                        const auto block = ssa_.blockInstructions(phi->predecessorBlocks[input]);
                        if (block.empty())
                        {
                            valid = false;
                            break;
                        }
                        const auto incoming = valueBound(phi->incomingValueIds[input], cfg_.indexOf(block.back()), bits, budget, active);
                        if (incoming.identity)
                            continue;
                        if (!incoming.bound)
                        {
                            valid = false;
                            break;
                        }
                        if (!result)
                            result = incoming.bound;
                        else
                        {
                            result->upper = std::max(result->upper, incoming.bound->upper);
                            result->nonnegative &= incoming.bound->nonnegative;
                        }
                    }
                    active.pop_back();
                    if (!valid)
                        result.reset();
                    else if (!result)
                        return {upper, !upper.has_value()};
                }
                else if (value)
                {
                    const auto* inst = context_.instructions->ptr(value->instRef);
                    const auto* ops  = inst ? inst->ops(*context_.operands) : nullptr;
                    if (ops && inst->op == MicroInstrOpcode::LoadCondRegReg && ops[3].opBits == bits)
                    {
                        const uint32_t site   = cfg_.indexOf(value->instRef);
                        const auto     old    = valueBound(ssa_.reachingValueId(ops[0].reg, value->instRef), site, bits, budget, active);
                        const auto     source = valueBound(ssa_.reachingValueId(ops[1].reg, value->instRef), site, bits, budget, active);
                        // A conditional move is a pure selection, so recursive
                        // merge identities cannot grow a bounded incoming value.
                        if (old.identity && source.identity)
                            return {upper, !upper.has_value()};
                        if (old.bound && source.bound)
                            result = Bound{std::max(old.bound->upper, source.bound->upper), old.bound->nonnegative && source.bound->nonnegative};
                        else if (old.identity && source.bound)
                            result = source.bound;
                        else if (source.identity && old.bound)
                            result = old.bound;
                        if ((old.bound || source.bound) && isSignedMinimum(*value, *inst, bits))
                        {
                            const int64_t maximum = old.bound && source.bound ? std::min(old.bound->upper, source.bound->upper) : old.bound ? old.bound->upper
                                                                                                                                            : source.bound->upper;
                            result                = Bound{maximum, result && result->nonnegative};
                        }
                    }
                    else if (ops && (inst->op == MicroInstrOpcode::LoadZeroExtRegReg || inst->op == MicroInstrOpcode::LoadZeroExtRegMem || inst->op == MicroInstrOpcode::LoadZeroExtAmcRegMem))
                    {
                        const bool        indexed         = inst->op == MicroInstrOpcode::LoadZeroExtAmcRegMem;
                        const MicroOpBits destinationBits = ops[indexed ? 3 : 2].opBits;
                        const MicroOpBits sourceBits      = ops[indexed ? 4 : 3].opBits;
                        if (getNumBits(destinationBits) >= 32 && getNumBits(sourceBits) < getNumBits(bits))
                            result = Bound{static_cast<int64_t>(getBitsMask(sourceBits)), true};
                    }
                    else if (ops)
                    {
                        uint32_t base;
                        uint64_t step;
                        if (affine(id, MicroSsaState::K_INVALID_VALUE, bits, base, step))
                        {
                            const auto     previous  = valueBound(base, cfg_.indexOf(value->instRef), bits, budget, active);
                            const uint64_t signedMax = getBitsMask(bits) >> 1;
                            if (previous.bound && previous.bound->nonnegative && step <= signedMax - static_cast<uint64_t>(previous.bound->upper))
                                result = Bound{previous.bound->upper + static_cast<int64_t>(step), true};
                        }
                        else
                            result = sumBound(*value, *inst, bits, budget, active);
                    }
                }
            }
            if (upper && (!result || upper->upper < result->upper))
            {
                upper->nonnegative = result && result->nonnegative;
                result             = upper;
            }
            if (result && result->nonnegative && result->upper < 0)
                return {};
            return {result, false};
        }
        bool isSignedMinimum(const MicroSsaState::ValueInfo& value, const MicroInstr& select, MicroOpBits bits) const
        {
            const auto*    selected = select.ops(*context_.operands);
            const uint32_t old      = canonical(ssa_.reachingValueId(selected[0].reg, value.instRef), bits);
            const uint32_t source   = canonical(ssa_.reachingValueId(selected[1].reg, value.instRef), bits);
            uint32_t       at       = cfg_.indexOf(value.instRef);
            for (uint32_t step = 0; step < MicroOptimizationLimits::StrengthReduction::K_MAX_TEST_COPY_DEPTH && at; ++step)
            {
                const auto* inst = context_.instructions->ptr(refs_[--at]);
                const auto* ops  = inst->ops(*context_.operands);
                if (inst->op == MicroInstrOpcode::Label || MicroInstr::info(inst->op).flags.has(MicroInstrFlagsE::IsCallInstruction))
                    return false;
                if (!MicroPassHelpers::instructionActuallyDefinesCpuFlags(*inst, ops))
                    continue;
                if (inst->op != MicroInstrOpcode::CmpRegReg && inst->op != MicroInstrOpcode::CmpRegImm)
                    return false;
                if (ops[inst->op == MicroInstrOpcode::CmpRegImm ? 1 : 2].opBits != bits)
                    return false;
                const uint32_t lhs          = canonical(ssa_.reachingValueId(ops[0].reg, refs_[at]), bits);
                auto           matchesRight = [&](uint32_t id) {
                    if (inst->op == MicroInstrOpcode::CmpRegReg)
                        return canonical(ssa_.reachingValueId(ops[1].reg, refs_[at]), bits) == id;
                    if (ops[2].hasWideImmediateValue())
                        return false;
                    const auto constant = literal(id, bits);
                    return constant && (static_cast<uint64_t>(*constant) & getBitsMask(bits)) == (ops[2].valueU64 & getBitsMask(bits));
                };
                const MicroCond cond    = selected[2].cpuCond;
                const bool      minimum = ((cond == MicroCond::Less || cond == MicroCond::LessOrEqual) && source == lhs && matchesRight(old)) ||
                                     ((cond == MicroCond::Greater || cond == MicroCond::GreaterOrEqual) && old == lhs && matchesRight(source));
                if (!minimum)
                    return false;
                return true;
            }
            return false;
        }
        // Only retain a sum when its entire mathematical range fits the signed
        // destination. A recursive phi identity is not a bounded addend.
        std::optional<Bound> sumBound(const MicroSsaState::ValueInfo& value, const MicroInstr& inst, MicroOpBits bits, uint32_t& budget, SmallVector<uint32_t, 16>& active)
        {
            const auto* ops = inst.ops(*context_.operands);
            MicroReg    left;
            MicroReg    right;
            uint64_t    scale  = 1;
            uint64_t    offset = 0;
            if (inst.op == MicroInstrOpcode::OpBinaryRegReg && ops[2].opBits == bits && ops[3].microOp == MicroOp::Add)
            {
                left  = ops[0].reg;
                right = ops[1].reg;
            }
            else if (inst.op == MicroInstrOpcode::OpBinaryRegRegReg && ops[3].opBits == bits && ops[4].microOp == MicroOp::Add)
            {
                left  = ops[1].reg;
                right = ops[2].reg;
            }
            else if (inst.op == MicroInstrOpcode::LoadAddrAmcRegMem && ops[3].opBits == bits)
            {
                left   = ops[1].reg;
                right  = ops[2].reg;
                scale  = ops[5].valueU64;
                offset = ops[6].valueU64;
            }
            else
                return {};
            const uint32_t site = cfg_.indexOf(value.instRef);
            const auto     a    = valueBound(ssa_.reachingValueId(left, value.instRef), site, bits, budget, active);
            const auto     b    = valueBound(ssa_.reachingValueId(right, value.instRef), site, bits, budget, active);
            if (!a.bound || !b.bound || !a.bound->nonnegative || !b.bound->nonnegative)
                return {};
            const uint64_t maximum = getBitsMask(bits) >> 1;
            const uint64_t lhs     = static_cast<uint64_t>(a.bound->upper);
            const uint64_t rhs     = static_cast<uint64_t>(b.bound->upper);
            if (lhs > maximum || rhs > maximum || offset > maximum || (rhs && scale > maximum / rhs))
                return {};
            const uint64_t scaled = rhs * scale;
            if (scaled > maximum - lhs || offset > maximum - lhs - scaled)
                return {};
            return Bound{static_cast<int64_t>(lhs + scaled + offset), true};
        }
        // A nonnegative constant affine step, optionally relative to one root.
        bool affine(uint32_t id, uint32_t root, MicroOpBits bits, uint32_t& base, uint64_t& step) const
        {
            id = canonical(id, bits);
            if (id == root)
            {
                base = id;
                step = 0;
                return true;
            }
            const auto* value = ssa_.valueInfo(id);
            const auto* inst  = value && !value->isPhi() ? context_.instructions->ptr(value->instRef) : nullptr;
            const auto* ops   = inst ? inst->ops(*context_.operands) : nullptr;
            if (!ops)
                return false;
            if (inst->op == MicroInstrOpcode::OpBinaryRegImm && ops[1].opBits == bits && ops[2].microOp == MicroOp::Add && !ops[3].hasWideImmediateValue())
            {
                base = canonical(ssa_.reachingValueId(ops[0].reg, value->instRef), bits);
                step = ops[3].valueU64 & getBitsMask(bits);
            }
            else if (inst->op == MicroInstrOpcode::LoadAddrRegMem && ops[2].opBits == bits)
            {
                base = canonical(ssa_.reachingValueId(ops[1].reg, value->instRef), bits);
                step = ops[3].valueU64;
            }
            else if (inst->op == MicroInstrOpcode::OpUnaryReg && ops[1].opBits == bits && ops[2].microOp == MicroOp::Add)
            {
                base = canonical(ssa_.reachingValueId(ops[0].reg, value->instRef), bits);
                step = 1;
            }
            else
                return false;
            return step <= (getBitsMask(bits) >> 1) && (root == MicroSsaState::K_INVALID_VALUE || base == root);
        }
        bool recurrence(Recurrence& out, uint32_t id, const MicroPassHelpers::NaturalLoop& loop, uint32_t at, uint32_t& budget)
        {
            if (!budget)
                return false;
            --budget;
            id = canonical(id, out.bits);
            if (id == out.root)
                return true;
            const auto* value = ssa_.valueInfo(id);
            if (!value)
                return false;
            const auto block = ssa_.blockInstructions(value->blockIndex);
            if (block.empty())
                return false;
            const uint32_t definedAt = value->isPhi() ? cfg_.indexOf(block.front()) : cfg_.indexOf(value->instRef);
            if (definedAt >= loop.inBody.size() || !loop.inBody[definedAt])
            {
                const auto seed = query(id, at, out.bits);
                if (!seed.bound || !seed.bound->nonnegative)
                    return false;
                out.hasSeed = true;
                out.seedMax = std::max(out.seedMax, static_cast<uint64_t>(seed.bound->upper));
                return true;
            }
            if (value->isPhi())
            {
                if (std::ranges::find(out.merges, id) != out.merges.end())
                    return true;
                out.merges.push_back(id);
                const auto* phi = ssa_.phiInfo(value->phiIndex);
                if (!phi || phi->incomingValueIds.size() != phi->predecessorBlocks.size())
                    return false;
                for (uint32_t input = 0; input < phi->incomingValueIds.size(); ++input)
                {
                    const auto pred = ssa_.blockInstructions(phi->predecessorBlocks[input]);
                    if (pred.empty() || !recurrence(out, phi->incomingValueIds[input], loop, cfg_.indexOf(pred.back()), budget))
                        return false;
                }
                return true;
            }
            uint32_t base;
            uint64_t step;
            if (!affine(id, out.root, out.bits, base, step))
            {
                const auto* inst   = context_.instructions->ptr(value->instRef);
                const auto* ops    = inst ? inst->ops(*context_.operands) : nullptr;
                uint32_t    stepId = MicroSsaState::K_INVALID_VALUE;
                if (ops && inst->op == MicroInstrOpcode::OpBinaryRegReg && ops[2].opBits == out.bits && ops[3].microOp == MicroOp::Add)
                {
                    base   = canonical(ssa_.reachingValueId(ops[0].reg, value->instRef), out.bits);
                    stepId = ssa_.reachingValueId(ops[1].reg, value->instRef);
                }
                else if (ops && inst->op == MicroInstrOpcode::LoadAddrAmcRegMem && ops[3].opBits == out.bits && ops[5].valueU64 == 1 && ops[6].valueU64 == 0)
                {
                    base   = canonical(ssa_.reachingValueId(ops[1].reg, value->instRef), out.bits);
                    stepId = ssa_.reachingValueId(ops[2].reg, value->instRef);
                    if (base != out.root && canonical(stepId, out.bits) == out.root)
                        std::swap(base, stepId);
                }
                else
                    return false;
                const auto amount = query(stepId, definedAt, out.bits);
                if (base != out.root || !amount.bound || !amount.bound->nonnegative)
                    return false;
                step = static_cast<uint64_t>(amount.bound->upper);
            }
            out.updates.push_back({id, definedAt, step});
            return true;
        }
        // A rotated loop can test the updated value on its back edge. The
        // header is also reached by the seed, so this is an edge fact, never a
        // fact that dominates the body. Prove the induction before the addition:
        // every header value is a bounded seed or a guarded back-edge value,
        // and even the largest such value plus the step cannot wrap.
        std::optional<uint64_t> backEdgeRange(const Recurrence& candidate, const MicroSsaState::PhiInfo& phi, const MicroPassHelpers::NaturalLoop& loop, uint32_t header)
        {
            if (candidate.updates.size() != 1)
                return {};
            const auto& update    = candidate.updates.front();
            uint64_t    maximum   = candidate.seedMax;
            bool        backInput = false;
            for (uint32_t input = 0; input < phi.incomingValueIds.size(); ++input)
            {
                const auto pred = ssa_.blockInstructions(phi.predecessorBlocks[input]);
                if (pred.empty())
                    return {};
                const uint32_t predecessor = cfg_.indexOf(pred.back());
                if (!loop.inBody[predecessor])
                    continue;
                if (canonical(phi.incomingValueIds[input], candidate.bits) != update.value)
                    return {};
                std::optional<uint64_t> upper;
                for (const auto& guard : guards_)
                {
                    if (guard.bits != candidate.bits || guard.provenAt != header || guard.comparedAt + 1 != predecessor || guard.value != update.value)
                        continue;
                    auto bound = guard.constant;
                    if (!bound)
                    {
                        const auto rhs = query(guard.rhs, guard.comparedAt, candidate.bits);
                        if (rhs.bound)
                            bound = rhs.bound->upper;
                    }
                    if (!bound || *bound < (guard.strict ? 1 : 0))
                        continue;
                    const uint64_t limit = static_cast<uint64_t>(*bound) - (guard.strict ? 1u : 0u);
                    if (!upper || limit < *upper)
                        upper = limit;
                }
                if (!upper)
                    return {};
                maximum   = std::max(maximum, *upper);
                backInput = true;
            }
            const uint64_t signedMax = getBitsMask(candidate.bits) >> 1;
            if (!backInput || maximum > signedMax || update.step > signedMax - maximum)
                return {};
            return maximum + update.step;
        }
        void collectCounters()
        {
            const auto& loops = MicroPassHelpers::naturalLoopsFor(context_.ssaState, cfg_, dom_);
            for (uint32_t round = 0; round < MicroOptimizationLimits::StrengthReduction::K_MAX_RANGE_ROUNDS; ++round)
            {
                bool changed = false;
                for (const auto& phi : ssa_.phis())
                {
                    if (!phi.reg.isVirtualInt())
                        continue;
                    if (ranges_.find(phi.resultValueId))
                        continue;
                    const auto block = ssa_.blockInstructions(phi.blockIndex);
                    if (block.empty())
                        continue;
                    const auto found = loops.find(cfg_.indexOf(block.front()));
                    if (found == loops.end())
                        continue;
                    const auto& loop     = found->second;
                    bool        indirect = false;
                    for (const auto label : cfg_.addressTakenLabelIndices())
                        indirect |= label < loop.inBody.size() && loop.inBody[label];
                    if (indirect)
                        continue;
                    for (const auto bits : {MicroOpBits::B32, MicroOpBits::B64})
                    {
                        Recurrence candidate;
                        candidate.root  = phi.resultValueId;
                        candidate.bits  = bits;
                        uint32_t budget = MicroOptimizationLimits::StrengthReduction::K_MAX_RANGE_QUERY_NODES;
                        // Every incoming edge must be a seed, an unchanged
                        // value, or a step bounded by a dominating guard.
                        for (uint32_t input = 0; input < phi.incomingValueIds.size(); ++input)
                        {
                            const auto pred = ssa_.blockInstructions(phi.predecessorBlocks[input]);
                            if (pred.empty() || !recurrence(candidate, phi.incomingValueIds[input], loop, cfg_.indexOf(pred.back()), budget))
                            {
                                candidate.hasSeed = false;
                                break;
                            }
                        }
                        if (!candidate.hasSeed || candidate.updates.empty())
                            continue;
                        const uint64_t signedMax = getBitsMask(bits) >> 1;
                        uint64_t       maximum   = candidate.seedMax;
                        uint64_t       maxAffine = 0;
                        bool           valid     = true;
                        for (const auto& update : candidate.updates)
                        {
                            std::optional<uint64_t> best;
                            uint64_t                affineOffset = 0;
                            for (const auto& guard : guards_)
                            {
                                uint32_t base;
                                uint64_t offset;
                                if (!guard.exclusive || guard.bits != bits || !dom_.dominates(guard.provenAt, update.at) ||
                                    !affine(guard.value, candidate.root, bits, base, offset))
                                    continue;
                                auto bound = guard.constant;
                                if (!bound)
                                {
                                    const auto rhs = query(guard.rhs, guard.comparedAt, bits);
                                    if (rhs.bound)
                                        bound = rhs.bound->upper;
                                }
                                if (!bound || *bound < 0 || static_cast<uint64_t>(*bound) < offset + (guard.strict ? 1u : 0u))
                                    continue;
                                const uint64_t upper = static_cast<uint64_t>(*bound) - offset - (guard.strict ? 1u : 0u);
                                if (!best || upper < *best)
                                {
                                    best         = upper;
                                    affineOffset = offset;
                                }
                            }
                            if (!best || update.step > signedMax - *best)
                            {
                                valid = false;
                                break;
                            }
                            maximum   = std::max(maximum, *best + update.step);
                            maxAffine = std::max(maxAffine, affineOffset);
                        }
                        if (!valid)
                        {
                            const auto edgeRange = backEdgeRange(candidate, phi, loop, cfg_.indexOf(block.front()));
                            if (!edgeRange)
                                continue;
                            maximum   = *edgeRange;
                            maxAffine = 0;
                        }
                        if (maximum > signedMax || maxAffine > signedMax - maximum)
                            continue;
                        ranges_.emplace(candidate.root, CounterRange{{static_cast<int64_t>(maximum), true}, bits});
                        for (const auto& update : candidate.updates)
                            ranges_.emplace(update.value, CounterRange{{static_cast<int64_t>(maximum), true}, bits});
                        changed = true;
                        break;
                    }
                }
                if (!changed)
                    break;
            }
        }
        MicroPassContext&                     context_;
        const MicroSsaState&                  ssa_;
        const MicroPassHelpers::MicroDomTree& dom_;
        const MicroControlFlowGraph&          cfg_;
        std::span<const MicroInstrRef>        refs_;
        std::vector<Guard>                    guards_;
        FlatKeyMap<CounterRange>              ranges_;
        bool                                  built_ = false;
    };

    // Turn every signed division or remainder of a provably non-negative
    // dividend by a positive constant into its unsigned form, before the
    // reductions below look at them. Signedness and proved zero high bits
    // may change; register use/def identities and control flow stay valid.
    bool useUnsignedDivisionWhereProven(MicroPassContext& context, FlatKeyMap<uint8_t>& outLeadingZeros, MicroStorage& storage, MicroOperandStorage& operands, MicroSsaState& ssaScratch)
    {
        std::vector<MicroInstrRef> candidates;
        const auto                 view = storage.view();
        for (auto it = view.begin(), endIt = view.end(); it != endIt; ++it)
        {
            if (it->op != MicroInstrOpcode::OpBinaryRegImm)
                continue;
            const MicroInstrOperand* ops = it->ops(operands);
            if (!ops || !ops[0].reg.isVirtualInt() || ops[3].hasWideImmediateValue() ||
                (ops[2].microOp != MicroOp::DivideSigned && ops[2].microOp != MicroOp::ModuloSigned) ||
                (ops[1].opBits != MicroOpBits::B32 && ops[1].opBits != MicroOpBits::B64))
                continue;
            const uint64_t immediate = ops[3].valueU64 & getBitsMask(ops[1].opBits);
            if (immediate != 0 && ((immediate >> (getNumBits(ops[1].opBits) - 1)) & 1) == 0)
                candidates.push_back(it.current);
        }
        if (candidates.empty() || !context.builder)
            return false;

        const MicroSsaState* ssa = MicroSsaState::ensureFor(context, ssaScratch);
        if (!ssa || !ssa->isValid())
            return false;
        const MicroControlFlowGraph& cfg   = context.builder->controlFlowGraph();
        const uint32_t               entry = MicroPassHelpers::findSingleCfgEntry(cfg);
        if (entry == MicroPassHelpers::MicroDomTree::K_INVALID_NODE)
            return false;
        const MicroPassHelpers::MicroDomTree dom = MicroPassHelpers::computeInstructionDominators(cfg, entry, ssa);

        std::vector<SignTest> tests;
        collectSignTests(tests, *ssa, cfg, storage, operands);
        CountedLoopRanges    countedRanges(context, *ssa, dom);
        GuardedCounterRanges guardedRanges(context, *ssa, dom);

        bool changed = false;
        for (const MicroInstrRef ref : candidates)
        {
            MicroInstr*        inst = storage.ptr(ref);
            MicroInstrOperand* ops  = inst ? inst->ops(operands) : nullptr;
            if (!ops)
                continue;
            if (!isKnownNonNegative(*ssa, dom, tests, operands, ops[0].reg, ref, cfg.indexOf(ref), ops[1].opBits))
            {
                auto upper = countedRanges.upperBound(ops[0].reg, ref, ops[1].opBits);
                if (!upper)
                    upper = guardedRanges.upperBound(ops[0].reg, ref, ops[1].opBits);
                if (!upper || !MicroPassHelpers::areCpuFlagsDeadAfter(storage, operands, ref, context.builder))
                    continue;
                const uint64_t divisor = ops[3].valueU64;
                if (ops[1].opBits == MicroOpBits::B64 && *upper <= UINT32_MAX && divisor <= UINT32_MAX)
                {
                    ops[1].opBits = MicroOpBits::B32;
                    ops[3].setImmediateValue(ApInt(divisor, 32));
                }
                const uint32_t width   = getNumBits(ops[1].opBits);
                const uint32_t leading = std::min(width - 1, static_cast<uint32_t>(std::countl_zero(*upper)) - (64 - width));
                outLeadingZeros.emplace(ref.get(), static_cast<uint8_t>(leading));
            }
            ops[2].microOp = ops[2].microOp == MicroOp::DivideSigned ? MicroOp::DivideUnsigned : MicroOp::ModuloUnsigned;
            changed        = true;
        }
        return changed;
    }

    struct DivisionExpansionState
    {
        FlatKeyMap<uint8_t> dividendLeadingZeros;
        uint32_t            nextVirtualIntRegIndex = 0; // computed lazily on the first expansion
    };

    bool tryExpandDivisionByConstant(MicroPassContext& context, MicroStorage& storage, MicroOperandStorage& operands, MicroInstrRef instRef, MicroInstrOperand* ops, DivisionExpansionState& expansion)
    {
        const MicroOpBits opBits = ops[1].opBits;
        if (opBits != MicroOpBits::B32 && opBits != MicroOpBits::B64)
            return false;

        const uint32_t bits      = getNumBits(opBits);
        const uint64_t bitsMask  = getBitsMask(opBits);
        const MicroOp  microOp   = ops[2].microOp;
        uint64_t       immediate = ops[3].valueU64 & bitsMask;
        const MicroReg dstReg    = ops[0].reg;

        const bool isSigned = microOp == MicroOp::DivideSigned || microOp == MicroOp::ModuloSigned;
        const bool isModulo = microOp == MicroOp::ModuloUnsigned || microOp == MicroOp::ModuloSigned;

        if (immediate == 0)
            return false; // preserve the hardware divide-by-zero behavior

        const bool signBitSet = (immediate >> (bits - 1)) & 1;
        if (isSigned && signBitSet)
        {
            // The divisor's sign does not affect a remainder. Only -2 produces
            // a smaller sequence than IDIV; wider powers of two grow the code.
            // Keeping -1 on IDIV also preserves the INT_MIN % -1 trap.
            const uint64_t magnitude = (~immediate + 1) & bitsMask;
            if (!isModulo || magnitude != 2)
                return false;
            immediate = magnitude;
        }

        // These cases never need a fresh register. Powers of two (and 1) are
        // normally reduced earlier; a masked immediate can still become one
        // when its stored value carried bits above the operand width.
        if (!isSigned && Math::isPowerOfTwo(immediate))
            return false;
        if (isSigned && immediate == 1)
        {
            // n / 1 == n, n % 1 == 0, for any signed n.
            ops[2].microOp  = isModulo ? MicroOp::And : MicroOp::Add;
            ops[3].valueU64 = 0;
            return true;
        }

        const auto*    knownLeading = expansion.dividendLeadingZeros.find(instRef.get());
        const uint32_t leadingZeros = knownLeading ? *knownLeading : 0;
        if (!isSigned && leadingZeros && immediate > (bitsMask >> leadingZeros))
        {
            ops[2].microOp = isModulo ? MicroOp::Add : MicroOp::And;
            ops[3].setImmediateValue(ApInt(0, bits));
            return true;
        }
        if (expansion.nextVirtualIntRegIndex == 0)
            expansion.nextVirtualIntRegIndex = MicroPassHelpers::computeNextVirtualIntRegIndex(context);

        const DivisionExpansionEmitter emitter{&storage, &operands, instRef, opBits, &expansion.nextVirtualIntRegIndex};

        if (!isSigned)
        {
            const UnsignedDivisionMagic magic = computeUnsignedDivisionMagic(immediate, bits, leadingZeros);
            if (isModulo)
            {
                const MicroReg dividendReg = emitter.allocVirtualReg();
                emitter.emitCopy(dividendReg, dstReg);
                emitter.emitUnsignedDivide(dstReg, magic);
                emitter.emitRemainderFromQuotient(dstReg, dividendReg, immediate);
            }
            else
            {
                emitter.emitUnsignedDivide(dstReg, magic);
            }

            storage.erase(instRef);
            return true;
        }

        if (isModulo && Math::isPowerOfTwo(immediate))
        {
            emitter.emitSignedModuloPow2(dstReg, Math::integerLog2(immediate));
            storage.erase(instRef);
            return true;
        }

        const MicroReg dividendReg = emitter.allocVirtualReg();
        emitter.emitCopy(dividendReg, dstReg);

        if (Math::isPowerOfTwo(immediate))
            emitter.emitSignedDividePow2(dstReg, Math::integerLog2(immediate));
        else
            emitter.emitSignedDivideMagic(dstReg, dividendReg, computeSignedDivisionMagic(immediate, bits));

        if (isModulo)
            emitter.emitRemainderFromQuotient(dstReg, dividendReg, immediate);

        storage.erase(instRef);
        return true;
    }
}

Result MicroStrengthReductionPass::run(MicroPassContext& context)
{
    SWC_ASSERT(context.instructions != nullptr);
    SWC_ASSERT(context.operands != nullptr);
    if (context.instructions->count() == 0)
        return Result::Continue;

    MicroStorage&                storage  = *context.instructions;
    MicroOperandStorage&         operands = *context.operands;
    std::optional<MicroSsaState> localSsaState;
    MicroSsaState&               ssaScratch = context.ssaState ? *context.ssaState : localSsaState.emplace();
    const MicroSsaState*         ssaState   = nullptr;
    DivisionExpansionState       expansion;

    if (useLowBitsOfNarrowSignedRemainder(context, storage, operands, ssaScratch))
        context.passChanged = true;

    if (useUnsignedDivisionWhereProven(context, expansion.dividendLeadingZeros, storage, operands, ssaScratch))
        context.passChanged = true;

    const auto view  = storage.view();
    const auto endIt = view.end();
    for (auto it = view.begin(); it != endIt;)
    {
        const MicroInstrRef instRef = it.current;
        const MicroInstr&   inst    = *it;
        ++it;

        const bool isRegImm = inst.op == MicroInstrOpcode::OpBinaryRegImm;
        const bool isRegReg = inst.op == MicroInstrOpcode::OpBinaryRegReg;
        if (!isRegImm && !isRegReg)
            continue;

        MicroInstrOperand* ops = inst.ops(operands);
        if (!ops)
            continue;

        if (!ops[0].reg.isAnyInt())
            continue;

        // Changing signedness is safe only when nobody observes the multiply's flags.
        // Test the operation before scanning the flags: only unsigned multiply
        // has a signed replacement. RegImm keeps the operation in slot 2, RegReg in 3.
        CpuFlagsDeadAfter flagsDead(context, instRef);
        if (tryUseSignedMultiply(flagsDead, ops, isRegImm ? 2 : 3))
            context.passChanged = true;

        if (!isRegImm)
            continue;

        const MicroOpBits opBits    = ops[1].opBits;
        const MicroOp     microOp   = ops[2].microOp;
        const uint64_t    immediate = ops[3].valueU64;
        bool              changed   = false;
        switch (microOp)
        {
            case MicroOp::MultiplySigned:
            case MicroOp::MultiplyUnsigned:
            {
                uint32_t shift = 0;
                if (immediate > 1 && !tryGetShiftAmount(shift, opBits, immediate))
                    break;
                if (!flagsDead())
                    break;
                // The guard above already checked every nontrivial shift candidate.
                if (!tryReduceMultiplyByZero(ops, immediate) && !tryReduceMultiplyByOne(ops, immediate))
                    reduceMultiplyToShift(ops, shift);
                changed = true;
                break;
            }

            case MicroOp::Add:
            case MicroOp::Subtract:
                if (immediate == 0)
                {
                    if (!flagsDead())
                        break;
                    if (!ssaState)
                        ssaState = MicroSsaState::ensureFor(context, ssaScratch);
                    if (ssaState && ssaState->isValid() && !ssaState->isRegUsedAfter(ops[0].reg, instRef))
                        changed = storage.erase(instRef);
                }
                break;

            case MicroOp::DivideUnsigned:
                if (!flagsDead())
                    break;
                changed = tryReduceUnsignedDivideToShift(ops, opBits, immediate) ||
                          tryExpandDivisionByConstant(context, storage, operands, instRef, ops, expansion);
                break;

            case MicroOp::ModuloUnsigned:
                if (!flagsDead())
                    break;
                if (tryReduceUnsignedModuloToMask(ops, opBits, immediate))
                {
                    changed = true;
                    break;
                }
                changed = tryReduceUnsignedModuloEquality(context, storage, operands, ssaState, ssaScratch, instRef, ops, expansion.nextVirtualIntRegIndex) ||
                          tryExpandDivisionByConstant(context, storage, operands, instRef, ops, expansion);
                break;

            case MicroOp::DivideSigned:
            case MicroOp::ModuloSigned:
                if (microOp == MicroOp::ModuloSigned &&
                    tryReduceSignedModuloPow2Equality(context, storage, operands, ssaState, ssaScratch, instRef, ops, flagsDead))
                {
                    changed = true;
                    break;
                }
                if (deferSignedDivision_)
                    break;
                if (!flagsDead())
                    break;
                changed = tryExpandDivisionByConstant(context, storage, operands, instRef, ops, expansion);
                break;

            default:
                break;
        }

        if (changed)
            context.passChanged = true;
    }

    return Result::Continue;
}

SWC_END_NAMESPACE();
