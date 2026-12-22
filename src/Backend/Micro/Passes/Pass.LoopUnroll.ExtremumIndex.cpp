#include "pch.h"
#include "Backend/Encoder/Immediate.X64.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroInstr.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroStorage.h"
#include "Backend/Micro/Passes/Pass.LoopUnroll.Internal.h"

// The smallest or largest element of an array together with where it is:
//
//   H:  v = load [base + i * 4 + d]
//       cmp    v, best
//       cmovcc best, v
//       cmovcc at, i
//       i += 1 ; cmp i, bound ; jb H
//
// Each trip waits for the compare and the move of the one before, whatever the machine can
// issue. Eight lanes run eight independent searches: each keeps its own best and the trip that
// gave it, and the winner is picked once after the loop. A strict compare keeps the first of
// equal elements, so the winner is the smallest index among the lanes that hold the best value;
// 'le' and 'ge' keep the last one, the largest index. The scalar loop stays for the remainder
// and for short arrays.
//
// A lane starts from the scalar best and the index -1, "none yet". A lane that never found
// better holds the initial best: when that is the result, no lane improved on it - a strict
// winner is better than the initial value - and 'at' is left alone. Under 'le' and 'ge' an equal
// element does replace the initial one, and any index is larger than -1.

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr uint64_t    K_LANES       = 8;
    constexpr uint64_t    K_LANE_BYTES  = 4;
    constexpr uint64_t    K_MIN_TRIPS   = 24;         // Below it the setup and the final pick cost more than the lanes save.
    constexpr uint64_t    K_MAX_BOUND   = 0x7FFFFFF0; // Indices are 32-bit lanes, and -1 stands for none.
    constexpr MicroOpBits K_VECTOR_BITS = MicroOpBits::B256;

    struct ExtremumLoop
    {
        MicroReg base;
        MicroReg counter;
        MicroReg bound;
        MicroReg value;
        MicroReg best;
        MicroReg at;
        uint64_t disp     = 0;
        uint64_t start    = 0;
        bool     isMin    = false;
        bool     isSigned = false;
        bool     isStrict = false;
    };

    bool matchExtremumLoop(ExtremumLoop& out, const MicroPassContext& context, const std::vector<MicroInstrRef>& order, const uint32_t header, const uint32_t jump)
    {
        const MicroStorage&        storage  = *context.instructions;
        const MicroOperandStorage& operands = *context.operands;
        if (jump != header + 7 || jump + 1 >= order.size())
            return false;

        const MicroInstr*        insts[7] = {};
        const MicroInstrOperand* ops[7]   = {};
        for (uint32_t i = 0; i < 7; ++i)
        {
            insts[i] = storage.ptr(order[header + 1 + i]);
            ops[i]   = insts[i] ? insts[i]->ops(operands) : nullptr;
            if (!ops[i])
                return false;
        }

        if (insts[0]->op != MicroInstrOpcode::LoadAmcRegMem || insts[1]->op != MicroInstrOpcode::CmpRegReg ||
            insts[2]->op != MicroInstrOpcode::LoadCondRegReg || insts[3]->op != MicroInstrOpcode::LoadCondRegReg ||
            insts[4]->op != MicroInstrOpcode::OpBinaryRegImm || insts[5]->op != MicroInstrOpcode::CmpRegReg ||
            insts[6]->op != MicroInstrOpcode::JumpCond || ops[6][0].cpuCond != MicroCond::Below)
            return false;

        const MicroInstrOperand* load    = ops[0];
        const MicroInstrOperand* compare = ops[1];
        const MicroInstrOperand* step    = ops[4];
        const MicroInstrOperand* latch   = ops[5];
        out.value                        = load[0].reg;
        out.base                         = load[1].reg;
        out.counter                      = load[2].reg;
        out.bound                        = latch[1].reg;
        out.disp                         = load[6].valueU64;
        if (load[3].opBits != MicroOpBits::B32 || load[4].opBits != MicroOpBits::B64 || load[5].valueU64 != K_LANE_BYTES ||
            load[6].hasWideImmediateValue() || !X64Immediate::canEncodeSigned32(out.disp))
            return false;
        if (step[0].reg != out.counter || step[1].opBits != MicroOpBits::B64 || step[2].microOp != MicroOp::Add ||
            step[3].hasWideImmediateValue() || step[3].valueU64 != 1 || latch[0].reg != out.counter || latch[2].opBits != MicroOpBits::B64)
            return false;

        // The compare tests the element against the running best, in either order.
        if (compare[2].opBits != MicroOpBits::B32)
            return false;
        const bool swapped = compare[1].reg == out.value;
        if (!swapped && compare[0].reg != out.value)
            return false;
        out.best = compare[swapped ? 0 : 1].reg;

        const MicroInstrOperand* select = ops[2];
        const MicroInstrOperand* index  = ops[3];
        if (select[0].reg != out.best)
            std::swap(select, index);
        MicroCond cond = select[2].cpuCond;
        if (index[2].cpuCond != cond || select[0].reg != out.best || select[1].reg != out.value || select[3].opBits != MicroOpBits::B32 ||
            index[1].reg != out.counter || (index[3].opBits != MicroOpBits::B32 && index[3].opBits != MicroOpBits::B64))
            return false;
        out.at = index[0].reg;
        if (swapped && !MicroPassHelpers::swapCompareCondition(cond, cond))
            return false;

        switch (cond)
        {
            case MicroCond::Less:
            case MicroCond::LessOrEqual:
            case MicroCond::Below:
            case MicroCond::BelowOrEqual:
                out.isMin = true;
                break;
            case MicroCond::Greater:
            case MicroCond::GreaterOrEqual:
            case MicroCond::Above:
            case MicroCond::AboveOrEqual:
                break;
            default:
                return false;
        }
        out.isSigned = cond == MicroCond::Less || cond == MicroCond::LessOrEqual || cond == MicroCond::Greater || cond == MicroCond::GreaterOrEqual;
        out.isStrict = cond == MicroCond::Less || cond == MicroCond::Below || cond == MicroCond::Greater || cond == MicroCond::Above;

        const std::array regs = {out.base, out.counter, out.bound, out.value, out.best, out.at};
        for (size_t i = 0; i < regs.size(); ++i)
        {
            if (!regs[i].isVirtualInt() || std::ranges::contains(std::span(regs).first(i), regs[i]))
                return false;
        }

        // The last element read stays in the scalar loop: nothing may read it afterwards.
        for (uint32_t i = 0; i < order.size(); ++i)
        {
            if (i > header && i <= jump)
                continue;
            const auto uses = storage.ptr(order[i])->collectUseDef(operands, context.encoder).uses;
            if (std::ranges::contains(uses, out.value))
                return false;
        }

        return true;
    }
}

bool LoopUnroll::vectorizeExtremumIndex(MicroPassContext& context, const std::vector<MicroInstrRef>& order, const uint32_t header, const uint32_t jump, const uint64_t start)
{
    if (!context.builder->backendBuildCfg().vectorize)
        return false;

    ExtremumLoop loop;
    if (start > MicroOptimizationLimits::LoopUnroll::K_MAX_COUNTED_BOUND || !matchExtremumLoop(loop, context, order, header, jump))
        return false;

    MicroStorage&        storage  = *context.instructions;
    MicroOperandStorage& operands = *context.operands;
    MicroBuilder&        builder  = *context.builder;

    uint32_t nextInt   = 0;
    uint32_t nextFloat = 0;
    MicroPassHelpers::computeNextVirtualRegIndices(context, nextInt, nextFloat);
    if (nextInt > MicroReg::K_MAX_INDEX - 8 || nextFloat > MicroReg::K_MAX_INDEX - 24)
        return false;
    const auto freshInt = [&] {
        return MicroReg::virtualIntReg(nextInt++);
    };
    const auto freshVec = [&] {
        return MicroReg::virtualFloatReg(nextFloat++);
    };

    MicroInstrRef insertRef = order[header];
    const auto    emit      = [&](const MicroInstrOpcode op, const std::span<const MicroInstrOperand> args) {
        storage.insertDerivedBefore(operands, insertRef, op, args);
    };
    const auto emitCopy = [&](const MicroReg dst, const MicroReg src, const MicroOpBits bits) {
        MicroInstrOperand args[3];
        args[0].reg    = dst;
        args[1].reg    = src;
        args[2].opBits = bits;
        emit(MicroInstrOpcode::LoadRegReg, args);
    };
    const auto emitLoadImm = [&](const MicroReg dst, const uint64_t value) {
        MicroInstrOperand args[3];
        args[0].reg    = dst;
        args[1].opBits = MicroOpBits::B64;
        args[2].setImmediateValue(ApInt(value, 64));
        emit(MicroInstrOpcode::LoadRegImm, args);
    };
    const auto emitBinaryImm = [&](const MicroReg dst, const MicroOp op, const uint64_t value) {
        MicroInstrOperand args[4];
        args[0].reg     = dst;
        args[1].opBits  = MicroOpBits::B64;
        args[2].microOp = op;
        args[3].setImmediateValue(ApInt(value, 64));
        emit(MicroInstrOpcode::OpBinaryRegImm, args);
    };
    const auto emitCompareImm = [&](const MicroReg reg, const uint64_t value, const MicroOpBits bits) {
        MicroInstrOperand args[3];
        args[0].reg    = reg;
        args[1].opBits = bits;
        args[2].setImmediateValue(ApInt(value, getNumBits(bits)));
        emit(MicroInstrOpcode::CmpRegImm, args);
    };
    const auto emitCompare = [&](const MicroReg lhs, const MicroReg rhs) {
        MicroInstrOperand args[3];
        args[0].reg    = lhs;
        args[1].reg    = rhs;
        args[2].opBits = MicroOpBits::B64;
        emit(MicroInstrOpcode::CmpRegReg, args);
    };
    const auto emitJump = [&](const MicroCond cond, const uint64_t target) {
        MicroInstrOperand args[3];
        args[0].cpuCond  = cond;
        args[1].opBits   = MicroOpBits::B32;
        args[2].valueU64 = target;
        emit(MicroInstrOpcode::JumpCond, args);
    };
    const auto emitLabel = [&](const uint64_t id) {
        MicroInstrOperand args[1];
        args[0].valueU64 = id;
        emit(MicroInstrOpcode::Label, args);
    };
    const auto emitVec = [&](const MicroReg dst, const MicroReg lhs, const MicroReg rhs, const MicroOp op, const MicroOpBits bits) {
        MicroInstrOperand args[5];
        args[0].reg     = dst;
        args[1].reg     = lhs;
        args[2].reg     = rhs;
        args[3].opBits  = bits;
        args[4].microOp = op;
        emit(MicroInstrOpcode::OpBinaryRegRegReg, args);
    };
    const auto emitUnary = [&](const MicroReg dst, const MicroReg src, const MicroOp op) {
        MicroInstrOperand args[4];
        args[0].reg     = dst;
        args[1].reg     = src;
        args[2].opBits  = K_VECTOR_BITS;
        args[3].microOp = op;
        emit(MicroInstrOpcode::VecUnaryRegReg, args);
    };
    // Every lane holds the integer register.
    const auto emitSplat = [&](const MicroReg src) {
        const MicroReg seed = freshVec();
        const MicroReg dst  = freshVec();
        emitCopy(seed, src, MicroOpBits::B32);
        emitUnary(dst, seed, MicroOp::VecBroadcast32);
        return dst;
    };
    // The lanes folded two by two into the lowest one.
    const auto emitReduce = [&](const MicroReg lanes, const MicroOp op) {
        MicroReg          total   = freshVec();
        const MicroReg    swapped = freshVec();
        MicroInstrOperand upper[6];
        upper[0].reg      = swapped;
        upper[1].reg      = lanes;
        upper[2].reg      = lanes;
        upper[3].opBits   = K_VECTOR_BITS;
        upper[4].microOp  = MicroOp::VecPermute128;
        upper[5].valueU64 = 1;
        emit(MicroInstrOpcode::OpTernaryRegRegRegImm, upper);
        emitVec(total, lanes, swapped, op, MicroOpBits::B128);
        for (const uint8_t control : {uint8_t{0x4E}, uint8_t{0xB1}})
        {
            const MicroReg    folded = freshVec();
            const MicroReg    turned = freshVec();
            MicroInstrOperand args[4];
            args[0].reg      = turned;
            args[1].reg      = total;
            args[2].opBits   = MicroOpBits::B128;
            args[3].valueU64 = control;
            emit(MicroInstrOpcode::VecShuffleRegRegImm, args);
            emitVec(folded, total, turned, op, MicroOpBits::B128);
            total = folded;
        }
        return total;
    };

    const uint64_t scalarId = storage.ptr(order[jump])->ops(operands)[2].valueU64;
    const uint64_t groupId  = builder.createLabel().get();
    const uint64_t doneId   = builder.createLabel().get();
    const MicroOp  pick     = loop.isSigned ? (loop.isMin ? MicroOp::VecMinS32 : MicroOp::VecMaxS32) : (loop.isMin ? MicroOp::VecMinU32 : MicroOp::VecMaxU32);

    emitCompareImm(loop.bound, start + K_MIN_TRIPS, MicroOpBits::B64);
    emitJump(MicroCond::Below, scalarId);
    emitCompareImm(loop.bound, K_MAX_BOUND, MicroOpBits::B64);
    emitJump(MicroCond::Above, scalarId);

    const MicroReg groupEnd = freshInt();
    emitCopy(groupEnd, loop.bound, MicroOpBits::B64);
    emitBinaryImm(groupEnd, MicroOp::Subtract, K_LANES - 1);

    const MicroReg bests = emitSplat(loop.best);
    const MicroReg found = freshVec();
    emitVec(found, found, found, MicroOp::VecCmpEq32, K_VECTOR_BITS);
    const MicroReg none = freshVec();
    emitCopy(none, found, K_VECTOR_BITS);

    // The trips of the first group, 0 to 7 past the start, and the step to the next one.
    const MicroReg seed  = freshInt();
    const MicroReg bytes = freshVec();
    const MicroReg trips = freshVec();
    emitLoadImm(seed, 0x0706050403020100);
    emitCopy(bytes, seed, MicroOpBits::B64);
    const MicroReg words = freshVec();
    {
        MicroInstrOperand args[4];
        args[0].reg     = words;
        args[1].reg     = bytes;
        args[2].opBits  = MicroOpBits::B128;
        args[3].microOp = MicroOp::VecWidenLoU8;
        emit(MicroInstrOpcode::VecUnaryRegReg, args);
    }
    emitUnary(trips, words, MicroOp::VecWidenLoU16);
    if (start)
    {
        const MicroReg first = freshInt();
        emitLoadImm(first, start);
        emitVec(trips, trips, emitSplat(first), MicroOp::VecAdd32, K_VECTOR_BITS);
    }
    const MicroReg lanes = freshInt();
    emitLoadImm(lanes, K_LANES);
    const MicroReg steps = emitSplat(lanes);

    emitLabel(groupId);
    const MicroReg values = freshVec();
    const MicroReg mask   = freshVec();
    {
        MicroInstrOperand args[7];
        args[0].reg      = values;
        args[1].reg      = loop.base;
        args[2].reg      = loop.counter;
        args[3].opBits   = K_VECTOR_BITS;
        args[4].opBits   = MicroOpBits::B64;
        args[5].valueU64 = K_LANE_BYTES;
        args[6].valueU64 = loop.disp;
        emit(MicroInstrOpcode::LoadAmcRegMem, args);
    }
    const auto emitBlend = [&](const MicroReg dst, const MicroReg taken) {
        MicroInstrOperand args[5];
        args[0].reg     = dst;
        args[1].reg     = taken;
        args[2].reg     = mask;
        args[3].opBits  = K_VECTOR_BITS;
        args[4].microOp = MicroOp::VecBlendVB;
        emit(MicroInstrOpcode::OpTernaryRegRegReg, args);
    };
    if (loop.isStrict)
    {
        // A lane whose best did not change keeps its trip.
        const MicroReg next = freshVec();
        emitVec(values, values, bests, pick, K_VECTOR_BITS);
        emitVec(mask, values, bests, MicroOp::VecCmpEq32, K_VECTOR_BITS);
        emitCopy(next, trips, K_VECTOR_BITS);
        emitBlend(next, found);
        emitCopy(found, next, K_VECTOR_BITS);
        emitCopy(bests, values, K_VECTOR_BITS);
    }
    else
    {
        // A lane whose best is now the element takes the trip.
        emitVec(bests, values, bests, pick, K_VECTOR_BITS);
        emitVec(mask, values, bests, MicroOp::VecCmpEq32, K_VECTOR_BITS);
        emitBlend(found, trips);
    }
    emitVec(trips, trips, steps, MicroOp::VecAdd32, K_VECTOR_BITS);
    emitBinaryImm(loop.counter, MicroOp::Add, K_LANES);
    emitCompare(loop.counter, groupEnd);
    emitJump(MicroCond::Below, groupId);

    // The lanes that do not hold the winner are set to -1, the largest unsigned index and the
    // smallest signed one.
    const MicroReg winner = emitReduce(bests, pick);
    const MicroReg all    = freshVec();
    const MicroReg others = freshVec();
    emitUnary(all, winner, MicroOp::VecBroadcast32);
    emitVec(others, bests, all, MicroOp::VecCmpEq32, K_VECTOR_BITS);
    emitVec(others, others, none, MicroOp::VecXor, K_VECTOR_BITS);
    emitVec(others, others, found, MicroOp::VecOr, K_VECTOR_BITS);
    const MicroReg winnerTrip = emitReduce(others, loop.isStrict ? MicroOp::VecMinU32 : MicroOp::VecMaxS32);
    const MicroReg trip       = freshInt();
    const MicroReg wideTrip   = freshInt();
    emitCopy(loop.best, winner, MicroOpBits::B32);
    emitCopy(trip, winnerTrip, MicroOpBits::B32);
    {
        MicroInstrOperand args[4];
        args[0].reg    = wideTrip;
        args[1].reg    = trip;
        args[2].opBits = MicroOpBits::B64;
        args[3].opBits = MicroOpBits::B32;
        emit(MicroInstrOpcode::LoadZeroExtRegReg, args);
    }
    emitCompareImm(trip, 0xFFFFFFFF, MicroOpBits::B32);
    {
        MicroInstrOperand args[4];
        args[0].reg     = loop.at;
        args[1].reg     = wideTrip;
        args[2].cpuCond = MicroCond::NotEqual;
        args[3].opBits  = MicroOpBits::B64;
        emit(MicroInstrOpcode::LoadCondRegReg, args);
    }
    emitCompare(loop.counter, loop.bound);
    emitJump(MicroCond::AboveOrEqual, doneId);

    insertRef = order[jump + 1];
    emitLabel(doneId);

    builder.invalidateControlFlowGraph();
    context.passChanged = true;
    return true;
}

SWC_END_NAMESPACE();
