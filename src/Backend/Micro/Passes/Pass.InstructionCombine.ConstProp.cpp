#include "pch.h"
#include "Backend/Encoder/Immediate.X64.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroCompare.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroReg.h"
#include "Backend/Micro/MicroStorage.h"
#include "Backend/Micro/Passes/Pass.InstructionCombine.Internal.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Constant/ConstantStorageLayout.h"
#include "Main/CompilerInstance.h"
#include "Main/TaskContext.h"

// Forward a LoadRegImm into its consumer so the materializing register
// disappears. We rewrite only the consumer; when every use of the
// LoadRegImm has been forwarded its result becomes dead and the
// companion DeadCodeElimination pass removes the LoadRegImm itself on
// the next iteration of the pre-RA optimization loop.
//
//   LoadRegImm    vt, bitsImm, imm
//   LoadMemReg    [base], vt, storeBits, off    -> LoadMemImm      [base], storeBits, off, imm
//   CmpRegReg     a, vt, bits                   -> CmpRegImm       a, bits, imm
//   OpBinaryRegReg dst, vt, bits, microOp       -> OpBinaryRegImm  dst, bits, microOp, imm
//   LoadRegReg    dst, vt, bits                 -> LoadRegImm      dst, bits, imm

SWC_BEGIN_NAMESPACE();

namespace InstructionCombine
{
    namespace
    {
        using MicroOptimizationLimits::InstructionCombineConstProp::K_MAX_PHI_DEPTH;

        bool resolveConstValue(uint64_t& outImm, const Context& ctx, uint32_t valueId, MicroOpBits readBits, int depth)
        {
            if (depth <= 0)
                return false;

            const auto* info = ctx.ssa->valueInfo(valueId);
            if (!info)
                return false;

            if (info->isPhi())
            {
                const auto* phi = ctx.ssa->phiInfo(info->phiIndex);
                if (!phi || phi->incomingValueIds.empty())
                    return false;

                uint64_t candidate    = 0;
                bool     hasCandidate = false;
                for (const uint32_t incomingId : phi->incomingValueIds)
                {
                    uint64_t incomingImm = 0;
                    if (!resolveConstValue(incomingImm, ctx, incomingId, readBits, depth - 1))
                        return false;
                    if (!hasCandidate)
                    {
                        candidate    = incomingImm;
                        hasCandidate = true;
                    }
                    else if (incomingImm != candidate)
                        return false;
                }

                if (!hasCandidate)
                    return false;
                outImm = candidate;
                return true;
            }

            if (!info->instRef.isValid())
                return false;

            const MicroInstr* inst = ctx.storage->ptr(info->instRef);
            if (!inst)
                return false;

            if (inst->op != MicroInstrOpcode::ClearReg && inst->op != MicroInstrOpcode::LoadRegImm)
                return false;

            const MicroInstrOperand* immOps = inst->ops(*ctx.operands);
            if (!immOps)
                return false;
            const MicroOpBits writeBits = immOps[1].opBits;
            // Byte and word writes leave the remaining register bits unknown.
            // A dword write defines all 64 bits, with a zero upper half.
            if (getNumBits(writeBits) < 32 && getNumBits(readBits) > getNumBits(writeBits))
                return false;
            if (inst->op == MicroInstrOpcode::ClearReg)
                outImm = 0;
            else
            {
                if (immOps[2].hasWideImmediateValue())
                    return false;
                outImm = immOps[2].valueU64 & getBitsMask(writeBits) & getBitsMask(readBits);
            }
            return true;
        }
    }

    bool resolveIntConstant(uint64_t& outImm, const Context& ctx, MicroReg useReg, MicroInstrRef useRef, MicroOpBits readBits)
    {
        if (!useReg.isVirtualInt())
            return false;

        const auto rd = ctx.ssa->reachingDef(useReg, useRef);
        if (!rd.valid())
            return false;

        return resolveConstValue(outImm, ctx, rd.valueId, readBits, K_MAX_PHI_DEPTH);
    }

    // Materialize small constant selects from a boolean with a scale, negation,
    // or address computation. Flag-writing forms require dead original flags.
    // Reuse the adjacent single-use source materialization, then widen its byte:
    // the use/def model must not mistake setcc for a full-register definition.
    bool tryFoldBooleanSelect(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.ssa)
            return false;
        const MicroInstrOperand* ops  = inst.ops(*ctx.operands);
        const MicroReg           dst  = ops[0].reg;
        const MicroReg           src  = ops[1].reg;
        const MicroOpBits        bits = ops[3].opBits;
        if (!dst.isVirtualInt() || !src.isVirtualInt() || dst == src ||
            (bits != MicroOpBits::B32 && bits != MicroOpBits::B64))
            return false;

        const MicroInstrRef sourceRef = ctx.previousRef(ref);
        const MicroInstr*   source    = ctx.instruction(sourceRef);
        if (!source || source->op != MicroInstrOpcode::LoadRegImm)
            return false;
        const MicroInstrOperand* sourceOps = source->ops(*ctx.operands);
        if (sourceOps[0].reg != src || sourceOps[1].opBits != bits ||
            sourceOps[2].hasWideImmediateValue())
            return false;
        const uint64_t sourceValue = sourceOps[2].valueU64 & getBitsMask(bits);

        const auto destinationDef = ctx.ssa->reachingDef(dst, ref);
        if (!destinationDef.valid() || destinationDef.isPhi)
            return false;
        const MicroInstr* initial = destinationDef.inst;
        if (!initial || initial->op != MicroInstrOpcode::LoadRegImm)
            return false;
        const MicroInstrOperand* initialOps = initial->ops(*ctx.operands);
        if (initialOps[1].opBits != bits || initialOps[2].hasWideImmediateValue())
            return false;
        const uint64_t initialValue = initialOps[2].valueU64 & getBitsMask(bits);
        const bool     zeroMask     = (sourceValue == 0) != (initialValue == 0);
        const uint64_t mask         = sourceValue ? sourceValue : initialValue;
        const bool     negate       = mask == getBitsMask(bits);
        const uint64_t byteMask     = static_cast<uint64_t>(static_cast<int64_t>(static_cast<int8_t>(mask))) & getBitsMask(bits);
        const uint64_t magnitude    = (mask & (1ull << (getNumBits(bits) - 1))) ? (0ull - mask) & getBitsMask(bits) : mask;
        // Keep the existing one-instruction scale/address forms when available.
        const bool masked = zeroMask && byteMask == mask && !std::has_single_bit(magnitude) &&
                            magnitude != 3 && magnitude != 5 && magnitude != 9;
        const bool affine  = !zeroMask || (!negate && !masked && !std::has_single_bit(mask));
        uint64_t   base    = initialValue;
        uint64_t   delta   = (sourceValue - initialValue) & getBitsMask(bits);
        bool       inverse = sourceValue == 0;
        if (affine)
        {
            const auto encodable = [bits](uint64_t candidateBase, uint64_t candidateDelta) {
                if (candidateDelta != 1 && candidateDelta != 2 && candidateDelta != 3 &&
                    candidateDelta != 4 && candidateDelta != 5 && candidateDelta != 8 && candidateDelta != 9)
                    return false;
                const uint64_t extended = static_cast<uint64_t>(static_cast<int64_t>(static_cast<int32_t>(candidateBase)));
                return (extended & getBitsMask(bits)) == candidateBase;
            };
            inverse = false;
            if (!encodable(base, delta))
            {
                base    = sourceValue;
                delta   = (initialValue - sourceValue) & getBitsMask(bits);
                inverse = true;
                if (!encodable(base, delta))
                    return false;
            }
        }
        else if (mask != 1 && !ctx.areCpuFlagsDeadAfter(ref))
            return false;
        if (!valueHasSingleUse(*ctx.ssa, src, sourceRef))
            return false;

        MicroCond condition = ops[2].cpuCond;
        if (condition == MicroCond::Unconditional ||
            (inverse && !MicroPassHelpers::invertCondition(condition, condition)))
            return false;
        if (!ctx.claimAll({sourceRef, ref}))
            return false;

        MicroInstrOperand setOps[2];
        setOps[0].reg     = src;
        setOps[1].cpuCond = condition;
        ctx.emitRewrite(sourceRef, MicroInstrOpcode::SetCondReg, setOps);
        MicroInstrOperand extendOps[4];
        extendOps[0].reg    = dst;
        extendOps[1].reg    = src;
        extendOps[2].opBits = bits;
        extendOps[3].opBits = MicroOpBits::B8;
        if (affine)
        {
            ctx.emitInsertBefore(ref, MicroInstrOpcode::LoadZeroExtRegReg, extendOps);
            const uint64_t offset = static_cast<uint64_t>(static_cast<int64_t>(static_cast<int32_t>(base)));
            if (delta == 1)
            {
                MicroInstrOperand address[4] = {};
                address[0].reg               = dst;
                address[1].reg               = dst;
                address[2].opBits            = bits;
                address[3].valueU64          = offset;
                ctx.emitRewrite(ref, MicroInstrOpcode::LoadAddrRegMem, address, true);
            }
            else
            {
                MicroInstrOperand address[8] = {};
                address[0].reg               = dst;
                // A repeated base avoids the mandatory disp32 of an index-only
                // address for scales two, three, five and nine.
                const bool repeated = delta == 2 || delta == 3 || delta == 5 || delta == 9;
                address[1].reg      = repeated ? dst : MicroReg::noBase();
                address[2].reg      = dst;
                address[3].opBits   = bits;
                address[4].opBits   = MicroOpBits::B64;
                address[5].valueU64 = repeated ? delta - 1 : delta;
                address[6].valueU64 = offset;
                ctx.emitRewrite(ref, MicroInstrOpcode::LoadAddrAmcRegMem, address, true);
            }
        }
        else if (masked)
        {
            ctx.emitInsertBefore(ref, MicroInstrOpcode::LoadZeroExtRegReg, extendOps);
            MicroInstrOperand negateOps[3];
            negateOps[0].reg     = dst;
            negateOps[1].opBits  = bits;
            negateOps[2].microOp = MicroOp::Negate;
            ctx.emitInsertBefore(ref, MicroInstrOpcode::OpUnaryReg, negateOps);
            MicroInstrOperand maskOps[4];
            maskOps[0].reg      = dst;
            maskOps[1].opBits   = mask <= 0xFFFFFFFF ? MicroOpBits::B32 : bits;
            maskOps[2].microOp  = MicroOp::And;
            maskOps[3].valueU64 = mask;
            ctx.emitRewrite(ref, MicroInstrOpcode::OpBinaryRegImm, maskOps);
        }
        else if (mask == 1)
            ctx.emitRewrite(ref, MicroInstrOpcode::LoadZeroExtRegReg, extendOps);
        else
        {
            ctx.emitInsertBefore(ref, MicroInstrOpcode::LoadZeroExtRegReg, extendOps);
            MicroInstrOperand scale[4];
            scale[0].reg     = dst;
            scale[1].opBits  = bits;
            scale[2].microOp = negate ? MicroOp::Negate : MicroOp::ShiftLeft;
            if (negate)
                ctx.emitRewrite(ref, MicroInstrOpcode::OpUnaryReg, std::span{scale, 3});
            else
            {
                scale[1].opBits   = mask <= 0xFFFFFFFF ? MicroOpBits::B32 : bits;
                scale[3].valueU64 = std::countr_zero(mask);
                ctx.emitRewrite(ref, MicroInstrOpcode::OpBinaryRegImm, scale);
            }
        }
        return true;
    }

    bool tryFoldConstStore(Context& ctx, MicroInstrRef storeRef, const MicroInstr& storeInst)
    {
        if (ctx.isClaimed(storeRef) || !ctx.ssa)
            return false;

        const MicroInstrOperand* storeOps = storeInst.ops(*ctx.operands);
        if (!storeOps)
            return false;

        const MicroReg    base      = storeOps[0].reg;
        const MicroReg    srcReg    = storeOps[1].reg;
        const MicroOpBits storeBits = storeOps[2].opBits;
        const uint64_t    storeOff  = storeOps[3].valueU64;

        uint64_t rawImm = 0;
        if (!resolveIntConstant(rawImm, ctx, srcReg, storeRef, storeBits))
            return false;

        if (!ctx.claimAll({storeRef}))
            return false;

        const uint64_t imm = rawImm & getBitsMask(storeBits);

        MicroInstrOperand newOps[4];
        newOps[0].reg      = base;
        newOps[1].opBits   = storeBits;
        newOps[2].valueU64 = storeOff;
        newOps[3].setImmediateValue(ApInt(imm, getNumBits(storeBits)));

        ctx.emitRewrite(storeRef, MicroInstrOpcode::LoadMemImm, newOps);
        return true;
    }

    namespace
    {
        bool collectFlagConsumersForSwap(SmallVector<FlagConsumer, 4>& out, const Context& ctx, MicroInstrRef cmpRef)
        {
            if (!ctx.storage->ptr(cmpRef))
                return false;
            MicroStorage::Iterator walker{ctx.storage, cmpRef};
            ++walker;

            const auto endIt = ctx.storage->view().end();
            for (uint32_t step = 0; step < MicroOptimizationLimits::InstructionCombineConstProp::K_MAX_SWAP_FLAG_SCAN && walker != endIt; ++step, ++walker)
            {
                const MicroInstr&    inst = *walker;
                const MicroInstrDef& info = MicroInstr::info(inst.op);

                const bool usesFlags = info.flags.has(MicroInstrFlagsE::UsesCpuFlags);
                if (usesFlags)
                {
                    uint8_t condIdx = 0;
                    if (!MicroPassHelpers::conditionOperandIndex(inst.op, condIdx))
                        return false;

                    const MicroInstrOperand* ops = inst.ops(*ctx.operands);
                    if (!ops)
                        return false;

                    const MicroCond srcCond = ops[condIdx].cpuCond;
                    if (srcCond == MicroCond::Unconditional)
                        continue;

                    MicroCond dstCond;
                    if (!MicroPassHelpers::swapCompareCondition(dstCond, srcCond))
                        return false;

                    if (ctx.isClaimed(walker.current))
                        return false;

                    FlagConsumer consumer;
                    consumer.ref         = walker.current;
                    consumer.swappedCond = dstCond;
                    consumer.condIdx     = condIdx;
                    out.push_back(consumer);
                }

                // Once the flags are clobbered we can stop scanning: later
                // instructions don't observe our cmp's flags.
                if (info.flags.has(MicroInstrFlagsE::DefinesCpuFlags) &&
                    MicroPassHelpers::instructionActuallyDefinesCpuFlags(
                        inst, MicroPassHelpers::instructionCpuFlagsDependOnOperands(inst) ? inst.ops(*ctx.operands) : nullptr))
                    return true;

                // Control flow other than a conditional jump we already
                // recorded above invalidates the flag-liveness window.
                if (info.flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
                    inst.op == MicroInstrOpcode::Label)
                    return true;
            }

            // Ran out of instructions before finding a flag clobber: that's
            // fine, every consumer we saw was captured.
            return true;
        }
    }

    void emitSwappedFlagConsumers(Context& ctx, std::span<const FlagConsumer> consumers)
    {
        for (const FlagConsumer& consumer : consumers)
        {
            const MicroInstr* consumerInst = ctx.storage->ptr(consumer.ref);
            if (!consumerInst)
                continue;
            const MicroInstrOperand* consumerOps = consumerInst->ops(*ctx.operands);
            if (!consumerOps)
                continue;

            MicroInstrOperand rewritten[Action::K_MAX_OPS] = {};
            const uint8_t     numOps                       = consumerInst->numOperands;
            for (uint8_t i = 0; i < numOps; ++i)
                rewritten[i] = consumerOps[i];
            rewritten[consumer.condIdx].cpuCond = consumer.swappedCond;

            const std::span rewrittenOps(rewritten, numOps);
            ctx.emitRewrite(consumer.ref, consumerInst->op, rewrittenOps);
        }
    }

    bool tryFoldConstCompare(Context& ctx, MicroInstrRef cmpRef, const MicroInstr& cmpInst)
    {
        if (ctx.isClaimed(cmpRef) || !ctx.ssa)
            return false;

        const MicroInstrOperand* cmpOps = cmpInst.ops(*ctx.operands);
        if (!cmpOps)
            return false;

        const MicroReg    lhs    = cmpOps[0].reg;
        const MicroReg    rhs    = cmpOps[1].reg;
        const MicroOpBits opBits = cmpOps[2].opBits;

        uint64_t rawImm    = 0;
        MicroReg keepReg   = MicroReg::invalid();
        bool     needsSwap = false;

        if (resolveIntConstant(rawImm, ctx, rhs, cmpRef, opBits))
        {
            keepReg = lhs;
        }
        else if (resolveIntConstant(rawImm, ctx, lhs, cmpRef, opBits))
        {
            keepReg   = rhs;
            needsSwap = true;
        }
        else
        {
            return false;
        }

        SmallVector<FlagConsumer, 4> consumers;
        if (needsSwap && !collectFlagConsumersForSwap(consumers, ctx, cmpRef))
            return false;

        if (ctx.isClaimed(cmpRef))
            return false;
        for (const FlagConsumer& c : consumers)
            if (ctx.isClaimed(c.ref))
                return false;
        ctx.claimed.insert(cmpRef.get());
        for (const FlagConsumer& c : consumers)
            ctx.claimed.insert(c.ref.get());

        const uint64_t imm = rawImm & getBitsMask(opBits);

        MicroInstrOperand newOps[3];
        newOps[0].reg    = keepReg;
        newOps[1].opBits = opBits;
        newOps[2].setImmediateValue(ApInt(imm, getNumBits(opBits)));
        ctx.emitRewrite(cmpRef, MicroInstrOpcode::CmpRegImm, newOps);

        emitSwappedFlagConsumers(ctx, consumers.span());

        return true;
    }

    // A compare of a known constant against an immediate decides every
    // condition, so the setcc bytes reading it are constants too:
    //
    //     v = 1 ; cmp v, 0 ; setne d        ->        v = 1 ; d = 1 (b8)
    //
    // The lowering of `b = true` in a branch arm leaves this shape, and the
    // arm only becomes a candidate for if-conversion once the compare is gone.
    // The bytes are written with the setcc width, so the upper bits of each
    // destination are left as setcc leaves them. Only a run of setcc directly
    // after the compare is folded, and only when the flags die behind it.
    bool tryFoldKnownCompareIntoSetcc(Context& ctx, MicroInstrRef cmpRef, const MicroInstr& cmpInst)
    {
        if (!ctx.ssa || ctx.isClaimed(cmpRef) || ctx.isRelocated(cmpRef))
            return false;
        const MicroInstrOperand* cmp = cmpInst.ops(*ctx.operands);
        if (!cmp || !cmp[0].reg.isVirtualInt() || cmp[2].hasWideImmediateValue())
            return false;

        const MicroOpBits opBits = cmp[1].opBits;
        uint64_t          lhs    = 0;
        if (!resolveIntConstant(lhs, ctx, cmp[0].reg, cmpRef, opBits))
            return false;
        const MicroCompare compare = MicroCompare::evaluate(lhs, cmp[2].valueU64, opBits);

        SmallVector<MicroInstrRef, 4> setRefs;
        SmallVector<uint8_t, 4>       setValues;
        MicroStorage::Iterator        cursor{ctx.storage, cmpRef};
        for (++cursor; cursor.current.isValid() && setRefs.size() < 4; ++cursor)
        {
            const MicroInstr&        set    = *cursor;
            const MicroInstrOperand* setOps = set.ops(*ctx.operands);
            if (set.op != MicroInstrOpcode::SetCondReg || !setOps || !setOps[0].reg.isVirtualInt() ||
                ctx.isClaimed(cursor.current) || ctx.isRelocated(cursor.current))
                break;
            bool taken = false;
            if (!compare.tryCondition(taken, setOps[1].cpuCond))
                return false;
            setRefs.push_back(cursor.current);
            setValues.push_back(taken ? 1 : 0);
        }
        if (setRefs.empty() || !ctx.areCpuFlagsDeadAfter(setRefs.back()))
            return false;

        SmallVector<MicroInstrRef, 5> claimed;
        claimed.push_back(cmpRef);
        for (const MicroInstrRef setRef : setRefs)
            claimed.push_back(setRef);
        if (!ctx.claimAll(claimed.span()))
            return false;

        ctx.emitErase(cmpRef);
        for (size_t i = 0; i < setRefs.size(); ++i)
        {
            const MicroInstrOperand* setOps = ctx.storage->ptr(setRefs[i])->ops(*ctx.operands);
            MicroInstrOperand        immOps[3];
            immOps[0].reg    = setOps[0].reg;
            immOps[1].opBits = MicroOpBits::B8;
            immOps[2].setImmediateValue(ApInt(setValues[i], 8));
            ctx.emitRewrite(setRefs[i], MicroInstrOpcode::LoadRegImm, immOps);
        }
        return true;
    }

    // CmpAmcReg [base + index*scale + disp], constant
    // -> CmpAmcImm [base + index*scale + disp], constant.
    //
    // Indexed compares are formed after the load/comparison fold, so their
    // constant operand needs the same forwarding as a plain CmpRegReg. A
    // 64-bit x64 memory immediate is sign-extended from 32 bits; wider values
    // stay in a register and are legalized exactly as before.
    bool tryFoldConstAmcCompare(Context& ctx, MicroInstrRef cmpRef, const MicroInstr& cmpInst)
    {
        if (ctx.isClaimed(cmpRef) || !ctx.ssa || cmpInst.op != MicroInstrOpcode::CmpAmcReg)
            return false;

        const MicroInstrOperand* cmpOps = cmpInst.ops(*ctx.operands);
        if (!cmpOps)
            return false;

        const MicroOpBits opBits = cmpOps[4].opBits;
        uint64_t          rawImm = 0;
        if (!resolveIntConstant(rawImm, ctx, cmpOps[2].reg, cmpRef, opBits))
            return false;

        const uint64_t imm = rawImm & getBitsMask(opBits);
        if (opBits == MicroOpBits::B64 && imm != static_cast<uint64_t>(static_cast<int64_t>(static_cast<int32_t>(imm))))
            return false;
        if (!ctx.claimAll({cmpRef}))
            return false;

        MicroInstrOperand newOps[7];
        newOps[0] = cmpOps[0];
        newOps[1] = cmpOps[1];
        newOps[2] = cmpOps[4];
        newOps[3] = cmpOps[3];
        newOps[4] = cmpOps[5];
        newOps[5] = cmpOps[6];
        newOps[6].setImmediateValue(ApInt(imm, getNumBits(opBits)));
        ctx.emitRewrite(cmpRef, MicroInstrOpcode::CmpAmcImm, newOps);
        return true;
    }

    bool isWideLoopImmediate(Context& ctx, MicroInstrRef ref, MicroOpBits opBits, uint64_t value)
    {
        return opBits == MicroOpBits::B64 && !X64Immediate::canEncodeSigned32(value) && ctx.isInsideLoop(ref);
    }

    // An operation in a loop on a qword constant no instruction takes as an
    // immediate reads it from a register: legalization would load it before
    // the operation on every trip, after loop-invariant code motion has run,
    // while a register load here is hoisted. An FNV-1a loop multiplies by its
    // 64-bit prime held in a register, as gcc and clang emit it.
    bool trySplitWideLoopImmediate(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref))
            return false;
        // OpBinaryRegImm: [dst, opBits, microOp, imm].
        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops || !ops[0].reg.isVirtualInt() || ops[1].opBits != MicroOpBits::B64 || ops[3].hasWideImmediateValue())
            return false;
        switch (ops[2].microOp)
        {
            case MicroOp::Add:
            case MicroOp::Subtract:
            case MicroOp::And:
            case MicroOp::Or:
            case MicroOp::Xor:
            case MicroOp::MultiplySigned:
            case MicroOp::MultiplyUnsigned:
                break;
            default:
                return false;
        }
        const uint64_t value = ops[3].valueU64;
        if (!isWideLoopImmediate(ctx, ref, MicroOpBits::B64, value))
            return false;
        if (!ctx.ensureAvailableVirtualIntReg() || !ctx.claimAll({ref}))
            return false;

        const MicroReg    constant = MicroReg::virtualIntReg(ctx.nextVirtualIntRegIndex++);
        MicroInstrOperand load[3]  = {};
        load[0].reg                = constant;
        load[1].opBits             = MicroOpBits::B64;
        load[2]                    = ops[3];
        MicroInstrOperand op[4]    = {};
        op[0].reg                  = ops[0].reg;
        op[1].reg                  = constant;
        op[2].opBits               = MicroOpBits::B64;
        op[3].microOp              = ops[2].microOp;
        ctx.emitInsertBefore(ref, MicroInstrOpcode::LoadRegImm, load);
        ctx.emitRewrite(ref, MicroInstrOpcode::OpBinaryRegReg, op);
        return true;
    }

    bool tryFoldConstBinaryRhs(Context& ctx, MicroInstrRef binRef, const MicroInstr& binInst)
    {
        if (ctx.isClaimed(binRef) || !ctx.ssa)
            return false;

        const MicroInstrOperand* binOps = binInst.ops(*ctx.operands);
        if (!binOps)
            return false;

        const MicroReg    dst     = binOps[0].reg;
        const MicroReg    rhs     = binOps[1].reg;
        const MicroOpBits opBits  = binOps[2].opBits;
        const MicroOp     microOp = binOps[3].microOp;

        // Only integer ops have a meaningful immediate form.
        if (!dst.isVirtualInt())
            return false;

        uint64_t rawImm = 0;
        if (!resolveIntConstant(rawImm, ctx, rhs, binRef, useReadBits(binInst, binOps, rhs)))
            return false;

        // Keep wide loop constants in registers for hoisting. A dword mask
        // with dead flags becomes a zero extension on the next sweep.
        const uint64_t imm = rawImm & getBitsMask(opBits);
        if (isWideLoopImmediate(ctx, binRef, opBits, imm) &&
            (microOp != MicroOp::And || imm != UINT32_MAX || !ctx.areCpuFlagsDeadAfter(binRef)))
            return false;

        if (!ctx.claimAll({binRef}))
            return false;

        MicroInstrOperand newOps[4];
        newOps[0].reg     = dst;
        newOps[1].opBits  = opBits;
        newOps[2].microOp = microOp;
        newOps[3].setImmediateValue(ApInt(imm, getNumBits(opBits)));

        ctx.emitRewrite(binRef, MicroInstrOpcode::OpBinaryRegImm, newOps);
        return true;
    }

    // A byte or word immediate load defines the whole register and leaves its
    // upper bits undefined, so a wider copy of it may read them as zero. This
    // is how a `u8` or `bool` constant reaches a 64-bit argument register.
    bool resolveNarrowImmediateCopy(uint64_t& outImm, const Context& ctx, MicroReg src, MicroInstrRef copyRef, MicroOpBits readBits)
    {
        if (!src.isVirtualInt())
            return false;
        const auto rd = ctx.ssa->reachingDef(src, copyRef);
        if (!rd.valid())
            return false;
        const auto* info = ctx.ssa->valueInfo(rd.valueId);
        if (!info || info->isPhi() || !info->instRef.isValid())
            return false;
        const MicroInstr* inst = ctx.storage->ptr(info->instRef);
        if (!inst || inst->op != MicroInstrOpcode::LoadRegImm)
            return false;
        const MicroInstrOperand* immOps = inst->ops(*ctx.operands);
        if (!immOps || immOps[0].reg != src || immOps[2].hasWideImmediateValue())
            return false;
        const MicroOpBits writeBits = immOps[1].opBits;
        if (getNumBits(writeBits) >= 32 || getNumBits(readBits) <= getNumBits(writeBits))
            return false;
        outImm = immOps[2].valueU64 & getBitsMask(writeBits);
        return true;
    }

    // LoadRegReg dst, src, bits where src = LoadRegImm imm  -> LoadRegImm dst, bits, imm.
    // Breaks constant-carrying copies (e.g. from narrowing reg-reg moves
    // that CopyElimination skips when the source/destination widths differ).
    bool tryFoldConstCopy(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst)
    {
        if (ctx.isClaimed(copyRef) || !ctx.ssa)
            return false;

        const MicroInstrOperand* copyOps = copyInst.ops(*ctx.operands);
        if (!copyOps)
            return false;

        const MicroReg    dst    = copyOps[0].reg;
        const MicroReg    src    = copyOps[1].reg;
        const MicroOpBits opBits = copyOps[2].opBits;

        // A physical destination keeps its copy of a full-width constant:
        // later passes match the argument setup of runtime guard calls in
        // that form. A byte or word constant widened into an argument
        // register is loaded directly, which saves its staging register.
        uint64_t rawImm = 0;
        if (dst.isVirtual())
        {
            if (!resolveIntConstant(rawImm, ctx, src, copyRef, opBits) && !resolveNarrowImmediateCopy(rawImm, ctx, src, copyRef, opBits))
                return false;
        }
        else if (!dst.isInt() || !resolveNarrowImmediateCopy(rawImm, ctx, src, copyRef, opBits))
            return false;

        const uint64_t imm = rawImm & getBitsMask(opBits);

        // Moving a zero into a float register is a two-instruction detour
        // through a general-purpose one — the constant has to be staged there
        // first. Clearing the float register directly is one instruction and
        // costs no integer register, which is what the comparison against a
        // literal zero every float `if` lowers to needs.
        if (dst.isVirtualFloat())
        {
            if (imm != 0 || !ctx.claimAll({copyRef}))
                return false;

            MicroInstrOperand clearOps[2];
            clearOps[0].reg    = dst;
            clearOps[1].opBits = opBits;
            ctx.emitRewrite(copyRef, MicroInstrOpcode::ClearReg, clearOps);
            return true;
        }

        if (!ctx.claimAll({copyRef}))
            return false;

        MicroInstrOperand newOps[3];
        newOps[0].reg    = dst;
        newOps[1].opBits = opBits;
        newOps[2].setImmediateValue(ApInt(imm, getNumBits(opBits)));

        ctx.emitRewrite(copyRef, MicroInstrOpcode::LoadRegImm, newOps);
        return true;
    }

    // An indexed address whose index is a compile-time constant is a plain
    // base+displacement address: fold the index into the displacement and
    // rewrite to the base+offset form of the same operation. This is what
    // turns an unrolled `a[i]` into `[base + K*scale]` once the counter has
    // been substituted per copy, and it frees the index register on the spot.
    bool tryFoldConstIndexAmc(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.ssa)
            return false;

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops)
            return false;

        // Per-opcode operand shape: where the addressing pieces live, and
        // what the base+offset rewrite looks like.
        int baseIdx = 1, indexIdx = 2, mulIdx = 5, addIdx = 6;
        switch (inst.op)
        {
            case MicroInstrOpcode::LoadAmcRegMem:
            case MicroInstrOpcode::LoadSignedExtAmcRegMem:
            case MicroInstrOpcode::LoadZeroExtAmcRegMem:
            case MicroInstrOpcode::LoadAddrAmcRegMem:
            case MicroInstrOpcode::VecUnaryAmcRegMem:
            case MicroInstrOpcode::OpBinaryRegAmcMem:
                break;
            case MicroInstrOpcode::LoadAmcMemReg:
            case MicroInstrOpcode::LoadAmcMemImm:
            case MicroInstrOpcode::OpBinaryAmcMemReg:
            case MicroInstrOpcode::OpUnaryAmcMem:
            case MicroInstrOpcode::CmpAmcReg:
                baseIdx  = 0;
                indexIdx = 1;
                break;
            case MicroInstrOpcode::OpBinaryAmcMemImm:
            case MicroInstrOpcode::CmpAmcImm:
                baseIdx  = 0;
                indexIdx = 1;
                mulIdx   = 4;
                addIdx   = 5;
                break;
            default:
                return false;
        }

        const MicroReg base  = ops[baseIdx].reg;
        const MicroReg index = ops[indexIdx].reg;
        if (!base.isValid() || base.isNoBase() || !index.isVirtualInt())
            return false;

        // Folding the index into the displacement assumes 64-bit address
        // arithmetic; the sign/zero-extending loads have no addressing-width
        // operand because they are 64-bit by construction.
        switch (inst.op)
        {
            case MicroInstrOpcode::LoadAmcRegMem:
            case MicroInstrOpcode::LoadAddrAmcRegMem:
            case MicroInstrOpcode::VecUnaryAmcRegMem:
            case MicroInstrOpcode::OpBinaryRegAmcMem:
                if (ops[4].opBits != MicroOpBits::B64)
                    return false;
                break;
            case MicroInstrOpcode::LoadAmcMemReg:
            case MicroInstrOpcode::LoadAmcMemImm:
            case MicroInstrOpcode::CmpAmcImm:
            case MicroInstrOpcode::OpBinaryAmcMemReg:
            case MicroInstrOpcode::OpBinaryAmcMemImm:
            case MicroInstrOpcode::OpUnaryAmcMem:
            case MicroInstrOpcode::CmpAmcReg:
                if (ops[3].opBits != MicroOpBits::B64)
                    return false;
                break;
            default:
                break;
        }

        uint64_t indexValue = 0;
        if (!resolveIntConstant(indexValue, ctx, index, ref, MicroOpBits::B64))
            return false;

        // The folded displacement must stay a signed 32-bit quantity.
        const uint64_t mulValue = ops[mulIdx].valueU64;
        const uint64_t addValue = ops[addIdx].valueU64;
        if (indexValue > 0x0FFFFFFFull)
            return false;
        const int64_t offset = static_cast<int64_t>(addValue) + static_cast<int64_t>(indexValue * mulValue);
        if (offset != static_cast<int64_t>(static_cast<int32_t>(offset)))
            return false;

        if (!ctx.claimAll({ref}))
            return false;

        const uint64_t offsetU64 = static_cast<uint64_t>(offset);
        switch (inst.op)
        {
            case MicroInstrOpcode::LoadAmcRegMem:
            {
                // [dst, base, index, loadBits, addrBits, mul, add] -> [dst, base, opBits, off]
                MicroInstrOperand newOps[4];
                newOps[0].reg      = ops[0].reg;
                newOps[1].reg      = base;
                newOps[2].opBits   = ops[3].opBits;
                newOps[3].valueU64 = offsetU64;
                ctx.emitRewrite(ref, MicroInstrOpcode::LoadRegMem, newOps);
                return true;
            }
            case MicroInstrOpcode::LoadSignedExtAmcRegMem:
            case MicroInstrOpcode::LoadZeroExtAmcRegMem:
            {
                // [dst, base, index, dstBits, srcBits, mul, add] -> [dst, base, dstBits, srcBits, off]
                MicroInstrOperand newOps[5];
                newOps[0].reg      = ops[0].reg;
                newOps[1].reg      = base;
                newOps[2].opBits   = ops[3].opBits;
                newOps[3].opBits   = ops[4].opBits;
                newOps[4].valueU64 = offsetU64;
                ctx.emitRewrite(ref, inst.op == MicroInstrOpcode::LoadSignedExtAmcRegMem ? MicroInstrOpcode::LoadSignedExtRegMem : MicroInstrOpcode::LoadZeroExtRegMem, newOps);
                return true;
            }
            case MicroInstrOpcode::LoadAddrAmcRegMem:
            {
                // [dst, base, index, dstBits, addrBits, mul, add] -> [dst, base, opBits, off]
                MicroInstrOperand newOps[4];
                newOps[0].reg      = ops[0].reg;
                newOps[1].reg      = base;
                newOps[2].opBits   = ops[3].opBits;
                newOps[3].valueU64 = offsetU64;
                ctx.emitRewrite(ref, MicroInstrOpcode::LoadAddrRegMem, newOps);
                return true;
            }
            case MicroInstrOpcode::VecUnaryAmcRegMem:
            {
                // [dst, base, index, opBits, addrBits, mul, add, microOp] -> [dst, base, opBits, off, microOp]
                MicroInstrOperand newOps[5];
                newOps[0].reg      = ops[0].reg;
                newOps[1].reg      = base;
                newOps[2].opBits   = ops[3].opBits;
                newOps[3].valueU64 = offsetU64;
                newOps[4].microOp  = ops[7].microOp;
                ctx.emitRewrite(ref, MicroInstrOpcode::VecUnaryRegMem, newOps);
                return true;
            }
            case MicroInstrOpcode::LoadAmcMemReg:
            {
                // [base, index, src, addrBits, srcBits, mul, add] -> [mem, src, opBits, off]
                MicroInstrOperand newOps[4];
                newOps[0].reg      = base;
                newOps[1].reg      = ops[2].reg;
                newOps[2].opBits   = ops[4].opBits;
                newOps[3].valueU64 = offsetU64;
                ctx.emitRewrite(ref, MicroInstrOpcode::LoadMemReg, newOps);
                return true;
            }
            case MicroInstrOpcode::LoadAmcMemImm:
            {
                // [base, index, _, addrBits, valBits, mul, add, imm] -> [mem, opBits, off, imm]
                MicroInstrOperand newOps[4];
                newOps[0].reg      = base;
                newOps[1].opBits   = ops[4].opBits;
                newOps[2].valueU64 = offsetU64;
                newOps[3]          = ops[7];
                ctx.emitRewrite(ref, MicroInstrOpcode::LoadMemImm, newOps);
                return true;
            }
            case MicroInstrOpcode::CmpAmcImm:
            {
                // [base, index, cmpBits, addrBits, mul, add, imm] -> [mem, opBits, off, imm]
                MicroInstrOperand newOps[4];
                newOps[0].reg      = base;
                newOps[1].opBits   = ops[2].opBits;
                newOps[2].valueU64 = offsetU64;
                newOps[3]          = ops[6];
                ctx.emitRewrite(ref, MicroInstrOpcode::CmpMemImm, newOps);
                return true;
            }
            case MicroInstrOpcode::CmpAmcReg:
            {
                MicroInstrOperand newOps[4];
                newOps[0].reg      = base;
                newOps[1]          = ops[2];
                newOps[2]          = ops[4];
                newOps[3].valueU64 = offsetU64;
                ctx.emitRewrite(ref, MicroInstrOpcode::CmpMemReg, newOps);
                return true;
            }
            case MicroInstrOpcode::OpBinaryRegAmcMem:
            {
                MicroInstrOperand newOps[5];
                newOps[0]          = ops[0];
                newOps[1].reg      = base;
                newOps[2]          = ops[3];
                newOps[3]          = ops[7];
                newOps[4].valueU64 = offsetU64;
                ctx.emitRewrite(ref, MicroInstrOpcode::OpBinaryRegMem, newOps);
                return true;
            }
            case MicroInstrOpcode::OpBinaryAmcMemReg:
            {
                MicroInstrOperand newOps[5];
                newOps[0].reg      = base;
                newOps[1]          = ops[2];
                newOps[2]          = ops[4];
                newOps[3]          = ops[7];
                newOps[4].valueU64 = offsetU64;
                ctx.emitRewrite(ref, MicroInstrOpcode::OpBinaryMemReg, newOps);
                return true;
            }
            case MicroInstrOpcode::OpBinaryAmcMemImm:
            {
                MicroInstrOperand newOps[5];
                newOps[0].reg      = base;
                newOps[1]          = ops[2];
                newOps[2]          = ops[7];
                newOps[3].valueU64 = offsetU64;
                newOps[4]          = ops[6];
                ctx.emitRewrite(ref, MicroInstrOpcode::OpBinaryMemImm, newOps);
                return true;
            }
            case MicroInstrOpcode::OpUnaryAmcMem:
            {
                MicroInstrOperand newOps[4];
                newOps[0].reg      = base;
                newOps[1]          = ops[4];
                newOps[2]          = ops[7];
                newOps[3].valueU64 = offsetU64;
                ctx.emitRewrite(ref, MicroInstrOpcode::OpUnaryMem, newOps);
                return true;
            }
            default:
                return false;
        }
    }

    // A scalar global or constant accessed through its materialized address
    // folds into a single RIP-relative access:
    //
    //     LoadRegPtrReloc %a, <segment + K>            (Absolute64 reloc)
    //     dst = [%a + off]   or   [%a + off] = src
    //   ->
    //     dst = [rip]        or   [rip] = src          (Relative32 reloc, K + off)
    //
    // The proximity arena is what makes this legal under the JIT: code and
    // the constant and global segments carve from one reserved region, so the
    // displacement always fits, and the JIT patches it straight to the real
    // storage. Constant storage is immutable, so only reads fold for it. Each
    // consumer folds independently; the materializing load dies through DCE
    // once its last consumer is gone, and its relocation is pruned with it.
    bool tryFoldRelocatedAddressIntoAccess(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.ssa || !ctx.builder)
            return false;

        uint8_t baseIdx = 0;
        uint8_t offIdx  = 0;
        switch (inst.op)
        {
            case MicroInstrOpcode::LoadRegMem:
            case MicroInstrOpcode::LoadVecRegMem:
                baseIdx = 1;
                offIdx  = 3;
                break;
            case MicroInstrOpcode::LoadMemReg:
                baseIdx = 0;
                offIdx  = 3;
                break;
            default:
                return false;
        }

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops)
            return false;

        // Sixteen bytes read into a vector register are the one wide form the
        // instruction-pointer-relative encoding covers, and the form every
        // vector constant arrives in: a broadcast lane, a rounding term, a
        // mask, each built once in the constant pool and read through an
        // address a general register had to hold. A sixteen-byte store keeps
        // its address register.
        const bool isVectorLoad = ops[2].opBits >= MicroOpBits::B128 && inst.op != MicroInstrOpcode::LoadMemReg;
        if (ops[2].opBits >= MicroOpBits::B128 && !isVectorLoad)
            return false;

        const MicroReg base = ops[baseIdx].reg;
        if (!base.isVirtualInt())
            return false;

        const auto reaching = ctx.ssa->reachingDef(base, ref);
        if (!reaching.valid() || reaching.isPhi || !reaching.inst)
            return false;
        if (reaching.inst->op != MicroInstrOpcode::LoadRegPtrReloc)
            return false;

        // The address materialization owns the relocation naming the segment.
        const MicroRelocation* sourceReloc = nullptr;
        for (const MicroRelocation& reloc : ctx.builder->codeRelocations())
        {
            if (reloc.instructionRef == reaching.instRef)
            {
                sourceReloc = &reloc;
                break;
            }
        }
        if (!sourceReloc)
            return false;
        const bool isGlobal = sourceReloc->kind == MicroRelocation::Kind::GlobalZeroAddress || sourceReloc->kind == MicroRelocation::Kind::GlobalInitAddress;

        // Constants fold into executable images. The fold was once gated after a generated image
        // came back rendering black: the hazard was never the address arithmetic but the
        // relocation the fold hands to the access, which another rule could
        // then rewrite into an encoding the emitter does not bind - leaving
        // the patch site at zero, and the image writer overwriting the first
        // bytes of a function. Every rewriting pass now refuses a relocated
        // access, and the emitter fails the build if a relocation it still
        // carries goes unbound.
        const bool isConstant = sourceReloc->kind == MicroRelocation::Kind::ConstantAddress && sourceReloc->hasConstantSource();
        if (!isGlobal && !isConstant)
            return false;
        if (isConstant && inst.op == MicroInstrOpcode::LoadMemReg)
            return false;

        const uint64_t accessOffset = ops[offIdx].valueU64;
        if (accessOffset > 0x7FFFFFFFull)
            return false;

        uint32_t constantAccessOffset = INVALID_REF;
        if (isConstant)
        {
            if (sourceReloc->constantShard >= ConstantStorageLayout::SHARD_COUNT)
                return false;

            const uint64_t offsetU64 = static_cast<uint64_t>(sourceReloc->constantOffset) + accessOffset;
            if (offsetU64 > std::numeric_limits<uint32_t>::max())
                return false;

            const uint64_t        accessSize = getNumBits(ops[2].opBits) / 8;
            const DataSegment&    segment    = ctx.builder->ctx().cstMgr().shardDataSegment(sourceReloc->constantShard);
            DataSegmentAllocation allocation;
            if (!segment.findAllocation(allocation, sourceReloc->constantOffset))
                return false;
            if (offsetU64 < allocation.offset || offsetU64 + accessSize > static_cast<uint64_t>(allocation.offset) + allocation.size)
                return false;

            constantAccessOffset = static_cast<uint32_t>(offsetU64);
        }

        if (!ctx.claimAll({ref}))
            return false;

        // Copy before addRelocation: growth invalidates the pointer.
        MicroRelocation newReloc = *sourceReloc;
        newReloc.form            = MicroRelocation::Form::Relative32;
        newReloc.instructionRef  = ref;
        newReloc.targetAddress   = sourceReloc->targetAddress + accessOffset;
        if (isConstant)
            newReloc.constantOffset = constantAccessOffset;
        newReloc.codeOffset        = 0;
        newReloc.relativeEndOffset = 0;
        ctx.builder->addRelocation(newReloc);

        // The access now carries a relocation, so it is opaque to every rule
        // for the rest of this run as well: the set the pass built at entry
        // knows nothing of a relocation made since.
        ctx.relocated.emplace(ref.get(), Context::K_NO_UNIQUE_RELOCATION);

        MicroInstrOperand newOps[4];
        for (uint8_t i = 0; i < 4; ++i)
            newOps[i] = ops[i];
        newOps[baseIdx].reg     = MicroReg::instructionPointer();
        newOps[offIdx].valueU64 = 0;

        // Both loads move the same vector width into the same register; the
        // general form is the one whose displacement the emitter binds, and it
        // encodes the unaligned vector move when its destination is a vector
        // register.
        const MicroInstrOpcode newOp = inst.op == MicroInstrOpcode::LoadVecRegMem ? MicroInstrOpcode::LoadRegMem : inst.op;
        ctx.emitRewrite(ref, newOp, newOps);
        return true;
    }

    namespace
    {
        using MicroOptimizationLimits::InstructionCombineConstProp::K_MAX_BOUND_DEPTH;

        // The smallest all-ones value covering `value`: what an exclusive or of values up to
        // `value` cannot exceed.
        uint64_t smearRight(uint64_t value)
        {
            value |= value >> 1;
            value |= value >> 2;
            value |= value >> 4;
            value |= value >> 8;
            value |= value >> 16;
            value |= value >> 32;
            return value;
        }

        bool unsignedUpperBound(uint64_t& outBound, const Context& ctx, MicroReg reg, MicroInstrRef useRef, int depth);

        // A phi holds one of its incoming values, so the largest of their bounds bounds it.
        // A loop-carried value bounds only when its update does on its own: following the
        // back edge to the phi itself runs out of depth and proves nothing.
        bool phiUpperBound(uint64_t& outBound, const Context& ctx, uint32_t phiValueId, int depth)
        {
            if (depth <= 0)
                return false;
            const auto* phi = ctx.ssa->phiInfoForValue(phiValueId);
            if (!phi || phi->incomingValueIds.empty())
                return false;

            uint64_t bound = 0;
            for (const uint32_t incomingId : phi->incomingValueIds)
            {
                const auto* incoming = ctx.ssa->valueInfo(incomingId);
                if (!incoming)
                    return false;

                uint64_t incomingBound = 0;
                if (incoming->isPhi())
                {
                    if (!phiUpperBound(incomingBound, ctx, incomingId, depth - 1))
                        return false;
                }
                else
                {
                    const MicroInstrRef afterDef = ctx.nextRef(incoming->instRef);
                    if (afterDef.isInvalid() || ctx.ssa->reachingValueId(incoming->reg, afterDef) != incomingId ||
                        !unsignedUpperBound(incomingBound, ctx, incoming->reg, afterDef, depth - 1))
                        return false;
                }
                bound = std::max(bound, incomingBound);
            }

            outBound = bound;
            return true;
        }

        // Proves an inclusive unsigned upper bound for the full value of 'reg' at
        // 'useRef', by walking its reaching definitions. Only definitions whose
        // write zero-extends to the full register width participate (32- and
        // 64-bit forms); a narrower write merges with stale upper bits and proves
        // nothing.
        bool unsignedUpperBound(uint64_t& outBound, const Context& ctx, MicroReg reg, MicroInstrRef useRef, int depth)
        {
            if (depth <= 0 || !reg.isVirtualInt())
                return false;

            const auto rd = ctx.ssa->reachingDef(reg, useRef);
            if (!rd.valid())
                return false;
            if (rd.isPhi)
                return phiUpperBound(outBound, ctx, rd.valueId, depth - 1);
            if (!rd.inst)
                return false;

            const MicroInstrOperand* defOps = rd.inst->ops(*ctx.operands);
            if (!defOps || defOps[0].reg != reg)
                return false;

            switch (rd.inst->op)
            {
                case MicroInstrOpcode::LoadRegImm:
                    if (getNumBits(defOps[1].opBits) < 32)
                        return false;
                    outBound = defOps[2].valueU64 & getBitsMask(defOps[1].opBits);
                    return true;

                case MicroInstrOpcode::ClearReg:
                    if (getNumBits(defOps[1].opBits) < 32)
                        return false;
                    outBound = 0;
                    return true;

                // A 32-bit load clears the upper half; a byte or word load keeps it.
                case MicroInstrOpcode::LoadRegMem:
                    if (defOps[2].opBits != MicroOpBits::B32)
                        return false;
                    outBound = getBitsMask(MicroOpBits::B32);
                    return true;

                case MicroInstrOpcode::LoadAmcRegMem:
                    if (defOps[3].opBits != MicroOpBits::B32)
                        return false;
                    outBound = getBitsMask(MicroOpBits::B32);
                    return true;

                case MicroInstrOpcode::LoadZeroExtRegMem:
                    if (getNumBits(defOps[2].opBits) < 32)
                        return false;
                    outBound = getBitsMask(defOps[3].opBits);
                    return true;

                case MicroInstrOpcode::LoadZeroExtAmcRegMem:
                    if (getNumBits(defOps[3].opBits) < 32)
                        return false;
                    outBound = getBitsMask(defOps[4].opBits);
                    return true;

                case MicroInstrOpcode::LoadRegReg:
                    if (getNumBits(defOps[2].opBits) < 32)
                        return false;
                    return unsignedUpperBound(outBound, ctx, defOps[1].reg, rd.instRef, depth - 1);

                case MicroInstrOpcode::LoadZeroExtRegReg:
                {
                    if (getNumBits(defOps[2].opBits) < 32)
                        return false;
                    const uint64_t srcMask = getBitsMask(defOps[3].opBits);
                    uint64_t       inner   = 0;
                    if (unsignedUpperBound(inner, ctx, defOps[1].reg, rd.instRef, depth - 1))
                        outBound = std::min(inner, srcMask);
                    else
                        outBound = srcMask;
                    return true;
                }

                case MicroInstrOpcode::OpBinaryRegImm:
                {
                    if (getNumBits(defOps[1].opBits) < 32)
                        return false;
                    const uint64_t opMask = getBitsMask(defOps[1].opBits);
                    const uint64_t imm    = defOps[3].valueU64 & opMask;
                    if (defOps[2].microOp == MicroOp::And)
                    {
                        outBound = imm;
                        return true;
                    }
                    if (defOps[2].microOp == MicroOp::ShiftRight)
                    {
                        uint64_t inner = 0;
                        if (!unsignedUpperBound(inner, ctx, reg, rd.instRef, depth - 1))
                            inner = opMask;
                        outBound = imm >= 64 ? 0 : inner >> imm;
                        return true;
                    }
                    if (defOps[2].microOp == MicroOp::Add || defOps[2].microOp == MicroOp::Or)
                    {
                        // x|imm never exceeds x+imm, so one saturating sum
                        // bounds both, as long as the sum stays in the width.
                        uint64_t inner = 0;
                        if (!unsignedUpperBound(inner, ctx, reg, rd.instRef, depth - 1))
                            return false;
                        if (inner + imm < inner || inner + imm > opMask)
                            return false;
                        outBound = inner + imm;
                        return true;
                    }
                    if (defOps[2].microOp == MicroOp::Xor)
                    {
                        uint64_t inner = 0;
                        if (!unsignedUpperBound(inner, ctx, reg, rd.instRef, depth - 1))
                            return false;
                        outBound = smearRight(std::max(inner, imm)) & opMask;
                        return true;
                    }
                    return false;
                }

                case MicroInstrOpcode::OpBinaryRegReg:
                {
                    if (getNumBits(defOps[2].opBits) < 32)
                        return false;
                    if (defOps[1].reg == reg)
                        return false;
                    if (defOps[3].microOp != MicroOp::Add && defOps[3].microOp != MicroOp::Or && defOps[3].microOp != MicroOp::Xor)
                        return false;
                    const uint64_t opMask = getBitsMask(defOps[2].opBits);
                    uint64_t       lhs    = 0;
                    uint64_t       rhs    = 0;
                    if (!unsignedUpperBound(lhs, ctx, reg, rd.instRef, depth - 1))
                        return false;
                    if (!unsignedUpperBound(rhs, ctx, defOps[1].reg, rd.instRef, depth - 1))
                        return false;
                    if (defOps[3].microOp == MicroOp::Xor)
                    {
                        outBound = smearRight(std::max(lhs, rhs)) & opMask;
                        return true;
                    }
                    if (lhs + rhs < lhs || lhs + rhs > opMask)
                        return false;
                    outBound = lhs + rhs;
                    return true;
                }

                default:
                    return false;
            }
        }
    }

    // cmp reg, imm whose outcome the operand's provable range decides.
    //
    // The shift legalizer guards every variable-count shift with
    // 'cmp count, width' + 'cmov value, 0 if ae', but the count usually reaches
    // the compare through 'and count, mask' with mask < width. The compare then
    // never takes its AboveOrEqual arm, and a Huffman or bit-stream loop pays
    // four dead instructions per shift for it. When an unsigned upper bound
    // proves the register below the immediate, resolve every conditional-move
    // consumer of the flags and drop the compare.
    bool tryDropRangeProvedCompare(Context& ctx, MicroInstrRef cmpRef, const MicroInstr& cmpInst)
    {
        if (ctx.isClaimed(cmpRef) || !ctx.ssa)
            return false;

        const MicroInstrOperand* cmpOps = cmpInst.ops(*ctx.operands);
        if (!cmpOps)
            return false;

        const MicroReg reg      = cmpOps[0].reg;
        const uint64_t cmpMask  = getBitsMask(cmpOps[1].opBits);
        const uint64_t immValue = cmpOps[2].valueU64 & cmpMask;
        if (immValue == 0)
            return false;

        uint64_t bound = 0;
        if (!unsignedUpperBound(bound, ctx, reg, cmpRef, K_MAX_BOUND_DEPTH))
            return false;
        if (bound >= immValue)
            return false;

        // The register is provably Below the immediate. Collect every consumer
        // of the compare's flags up to the next flag write; anything but a
        // conditional move on a decided unsigned condition keeps the compare.
        struct ResolvedUse
        {
            MicroInstrRef ref;
            bool          taken;
        };
        SmallVector<ResolvedUse, 4> uses;

        if (!ctx.storage->ptr(cmpRef))
            return false;
        MicroStorage::Iterator walker{ctx.storage, cmpRef};
        ++walker;

        const auto endIt        = ctx.storage->view().end();
        bool       windowClosed = false;
        for (uint32_t step = 0; step < MicroOptimizationLimits::InstructionCombineConstProp::K_MAX_RESOLVED_FLAG_SCAN && walker != endIt; ++step, ++walker)
        {
            const MicroInstr&    inst = *walker;
            const MicroInstrDef& info = MicroInstr::info(inst.op);

            if (info.flags.has(MicroInstrFlagsE::UsesCpuFlags))
            {
                if (inst.op != MicroInstrOpcode::LoadCondRegReg || ctx.isClaimed(walker.current))
                    return false;
                const MicroInstrOperand* useOps = inst.ops(*ctx.operands);
                if (!useOps)
                    return false;

                bool taken = false;
                switch (useOps[2].cpuCond)
                {
                    case MicroCond::Above:
                    case MicroCond::AboveOrEqual:
                    case MicroCond::Equal:
                        taken = false;
                        break;
                    case MicroCond::Below:
                    case MicroCond::BelowOrEqual:
                    case MicroCond::NotEqual:
                        taken = true;
                        break;
                    default:
                        return false;
                }

                uses.push_back({walker.current, taken});
            }

            if (info.flags.has(MicroInstrFlagsE::DefinesCpuFlags) &&
                MicroPassHelpers::instructionActuallyDefinesCpuFlags(
                    inst, MicroPassHelpers::instructionCpuFlagsDependOnOperands(inst) ? inst.ops(*ctx.operands) : nullptr))
            {
                windowClosed = true;
                break;
            }

            // A return or a call ends the flags' life; any jump or label can
            // leak them to code this scan does not see.
            if (inst.op == MicroInstrOpcode::Ret || info.flags.has(MicroInstrFlagsE::IsCallInstruction))
            {
                windowClosed = true;
                break;
            }
            if (info.flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
                info.flags.has(MicroInstrFlagsE::JumpInstruction) ||
                inst.op == MicroInstrOpcode::Label)
                return false;
        }

        if (!windowClosed)
            return false;

        if (!ctx.claimAll({cmpRef}))
            return false;
        for (const ResolvedUse& use : uses)
        {
            if (!ctx.claimAll({use.ref}))
                return false;
        }

        ctx.emitErase(cmpRef);
        for (const ResolvedUse& use : uses)
        {
            if (!use.taken)
            {
                ctx.emitErase(use.ref);
                continue;
            }

            const MicroInstr*        useInst = ctx.storage->ptr(use.ref);
            const MicroInstrOperand* useOps  = useInst->ops(*ctx.operands);
            MicroInstrOperand        moveOps[3];
            moveOps[0].reg    = useOps[0].reg;
            moveOps[1].reg    = useOps[1].reg;
            moveOps[2].opBits = useOps[3].opBits;
            ctx.emitRewrite(use.ref, MicroInstrOpcode::LoadRegReg, moveOps);
        }

        return true;
    }

    namespace
    {
        enum class BranchVerdict : uint8_t
        {
            Unknown,
            Always,
            Never,
        };

        // What a compare of a value in [0, bound] against `constant` decides, at a width
        // whose all-ones value is `mask`. The signed conditions read like the unsigned ones
        // while both sides keep their sign bit clear.
        BranchVerdict compareVerdict(const MicroCond cond, const uint64_t bound, const uint64_t constant, const uint64_t mask)
        {
            MicroCond unsignedCond = cond;
            switch (cond)
            {
                case MicroCond::Less: unsignedCond = MicroCond::Below; break;
                case MicroCond::LessOrEqual: unsignedCond = MicroCond::BelowOrEqual; break;
                case MicroCond::Greater: unsignedCond = MicroCond::Above; break;
                case MicroCond::GreaterOrEqual: unsignedCond = MicroCond::AboveOrEqual; break;
                default: break;
            }
            if (unsignedCond != cond && (bound > mask >> 1 || constant > mask >> 1))
                return BranchVerdict::Unknown;

            switch (unsignedCond)
            {
                case MicroCond::Below:
                    if (bound < constant)
                        return BranchVerdict::Always;
                    return constant == 0 ? BranchVerdict::Never : BranchVerdict::Unknown;
                case MicroCond::AboveOrEqual:
                    if (bound < constant)
                        return BranchVerdict::Never;
                    return constant == 0 ? BranchVerdict::Always : BranchVerdict::Unknown;
                case MicroCond::BelowOrEqual:
                    return bound <= constant ? BranchVerdict::Always : BranchVerdict::Unknown;
                case MicroCond::Above:
                    return bound <= constant ? BranchVerdict::Never : BranchVerdict::Unknown;
                case MicroCond::NotEqual:
                    return bound < constant ? BranchVerdict::Always : BranchVerdict::Unknown;
                case MicroCond::Equal:
                    return bound < constant ? BranchVerdict::Never : BranchVerdict::Unknown;
                default:
                    return BranchVerdict::Unknown;
            }
        }

        // What the flags of a sum that cannot exceed `bound` decide.
        BranchVerdict sumVerdict(const MicroCond cond, const uint64_t bound, const uint64_t mask)
        {
            switch (cond)
            {
                case MicroCond::Below:
                    return BranchVerdict::Never;
                case MicroCond::AboveOrEqual:
                    return BranchVerdict::Always;
                case MicroCond::Overflow:
                    return bound <= mask >> 1 ? BranchVerdict::Never : BranchVerdict::Unknown;
                case MicroCond::NotOverflow:
                    return bound <= mask >> 1 ? BranchVerdict::Always : BranchVerdict::Unknown;
                default:
                    return BranchVerdict::Unknown;
            }
        }
    }

    // A jump on flags whose outcome the ranges of the operands decide.
    //
    // A runtime guard is a test and a jump around its report. When the test cannot fail the
    // jump is no jump at all: the sum of two 32-bit values held in 64 bits never carries, and
    // a value masked to 32 bits never exceeds the 32-bit maximum its conversion is checked
    // against. ChaCha20's `cast(u32) ((cast(u64) left + right) & M32)` paid both guards on
    // every addition. The jump that always passes becomes unconditional, the one that never
    // fails goes away, and the report nothing reaches any more is dead code.
    bool tryResolveRangeProvedBranch(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (!ctx.ssa)
            return false;

        const MicroInstrRef jumpRef = ctx.nextRef(ref);
        const MicroInstr*   jump    = jumpRef.isValid() ? ctx.instruction(jumpRef) : nullptr;
        if (!jump || jump->op != MicroInstrOpcode::JumpCond || ctx.isClaimed(jumpRef))
            return false;
        const MicroInstrOperand* jumpOps = jump->ops(*ctx.operands);
        if (!jumpOps || jumpOps[0].cpuCond == MicroCond::Unconditional)
            return false;

        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops)
            return false;

        bool     isSum       = false;
        bool     hasConstant = false;
        auto     bits        = MicroOpBits::Zero;
        uint64_t constant    = 0;
        MicroReg right       = MicroReg::invalid();
        switch (inst.op)
        {
            case MicroInstrOpcode::CmpRegImm:
                bits        = ops[1].opBits;
                constant    = ops[2].valueU64;
                hasConstant = !ops[2].hasWideImmediateValue();
                break;
            case MicroInstrOpcode::CmpRegReg:
                bits        = ops[2].opBits;
                hasConstant = resolveIntConstant(constant, ctx, ops[1].reg, ref, bits);
                break;
            case MicroInstrOpcode::OpBinaryRegImm:
                isSum       = ops[2].microOp == MicroOp::Add;
                bits        = ops[1].opBits;
                constant    = ops[3].valueU64;
                hasConstant = !ops[3].hasWideImmediateValue();
                break;
            case MicroInstrOpcode::OpBinaryRegReg:
                isSum = ops[3].microOp == MicroOp::Add;
                bits  = ops[2].opBits;
                right = ops[1].reg;
                break;
            default:
                return false;
        }

        if (bits != MicroOpBits::B32 && bits != MicroOpBits::B64)
            return false;
        if (inst.op != MicroInstrOpcode::CmpRegImm && inst.op != MicroInstrOpcode::CmpRegReg && !isSum)
            return false;

        const uint64_t mask  = getBitsMask(bits);
        uint64_t       bound = 0;
        if (!unsignedUpperBound(bound, ctx, ops[0].reg, ref, K_MAX_BOUND_DEPTH) || bound > mask)
            return false;

        auto verdict = BranchVerdict::Unknown;
        if (isSum)
        {
            uint64_t rightBound = constant & mask;
            if (!hasConstant && (!unsignedUpperBound(rightBound, ctx, right, ref, K_MAX_BOUND_DEPTH) || rightBound > mask))
                return false;
            if (rightBound > mask - bound)
                return false;
            verdict = sumVerdict(jumpOps[0].cpuCond, bound + rightBound, mask);
        }
        else if (hasConstant)
        {
            verdict = compareVerdict(jumpOps[0].cpuCond, bound, constant & mask, mask);
        }

        if (verdict == BranchVerdict::Unknown || !ctx.claimAll({jumpRef}))
            return false;

        if (verdict == BranchVerdict::Never)
        {
            ctx.emitErase(jumpRef);
            return true;
        }

        MicroInstrOperand newOps[3] = {jumpOps[0], jumpOps[1], jumpOps[2]};
        newOps[0].cpuCond           = MicroCond::Unconditional;
        ctx.emitRewrite(jumpRef, MicroInstrOpcode::JumpCond, newOps);
        return true;
    }
}

SWC_END_NAMESPACE();
