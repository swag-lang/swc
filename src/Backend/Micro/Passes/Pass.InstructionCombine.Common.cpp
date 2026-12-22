#include "pch.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroControlFlowGraph.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/Passes/Pass.InstructionCombine.Internal.h"

SWC_BEGIN_NAMESPACE();

namespace InstructionCombine
{
    //===-- Math / opcode helpers ------------------------------------------===//

    bool isSameOpBitsInt(MicroOpBits a, MicroOpBits b)
    {
        return a == b && a != MicroOpBits::Zero && a != MicroOpBits::B128;
    }

    bool isRightIdentity(MicroOp op, MicroOpBits opBits, uint64_t imm)
    {
        const uint64_t mask = getBitsMask(opBits);
        switch (op)
        {
            case MicroOp::Add:
            case MicroOp::Subtract:
            case MicroOp::Or:
            case MicroOp::Xor:
            case MicroOp::ShiftLeft:
            case MicroOp::ShiftRight:
            case MicroOp::ShiftArithmeticRight:
            case MicroOp::ShiftArithmeticLeft:
            case MicroOp::RotateLeft:
            case MicroOp::RotateRight:
                return (imm & mask) == 0;

            case MicroOp::MultiplySigned:
            case MicroOp::MultiplyUnsigned:
                return (imm & mask) == 1;

            case MicroOp::And:
                return (imm & mask) == mask;

            default:
                return false;
        }
    }

    bool isRightAbsorbing(MicroOp op, MicroOpBits opBits, uint64_t imm, uint64_t& outResult)
    {
        const uint64_t mask = getBitsMask(opBits);
        switch (op)
        {
            case MicroOp::And:
            case MicroOp::MultiplySigned:
            case MicroOp::MultiplyUnsigned:
                if ((imm & mask) == 0)
                {
                    outResult = 0;
                    return true;
                }
                break;

            case MicroOp::Or:
                if ((imm & mask) == mask)
                {
                    outResult = mask;
                    return true;
                }
                break;

            default:
                break;
        }

        return false;
    }

    bool tryReassociate(MicroOp firstOp, uint64_t firstImm, MicroOp secondOp, uint64_t secondImm, MicroOpBits opBits, MicroOp& outOp, uint64_t& outImm)
    {
        return MicroPassHelpers::tryReassociateBinaryImmediate(firstOp, firstImm, secondOp, secondImm, opBits, outOp, outImm);
    }

    bool isMemFoldableOp(MicroOp op)
    {
        switch (op)
        {
            case MicroOp::Add:
            case MicroOp::Subtract:
            case MicroOp::And:
            case MicroOp::Or:
            case MicroOp::Xor:
            case MicroOp::ShiftLeft:
            case MicroOp::ShiftArithmeticLeft:
            case MicroOp::ShiftRight:
            case MicroOp::ShiftArithmeticRight:
            case MicroOp::RotateLeft:
            case MicroOp::RotateRight:
                return true;
            default:
                return false;
        }
    }

    bool isControlOrCall(const MicroInstr& inst)
    {
        const auto& info = MicroInstr::info(inst.op);
        return info.flags.has(MicroInstrFlagsE::IsCallInstruction) ||
               info.flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
               info.flags.has(MicroInstrFlagsE::JumpInstruction) ||
               inst.op == MicroInstrOpcode::Label;
    }

    bool writesMemory(const MicroInstr& inst)
    {
        return MicroInstr::info(inst.op).flags.has(MicroInstrFlagsE::WritesMemory);
    }

    MicroOpBits useReadBits(const MicroInstr& useInst, const MicroInstrOperand* useOps, MicroReg reg)
    {
        if (!useOps)
            return MicroOpBits::Zero;

        // A byte or word operation on a register keeps the rest of it: the
        // result carries the upper bits through, so they are read too.
        const auto partialDestination = [&](const MicroOpBits bits) {
            return useOps[0].reg == reg && getNumBits(bits) < 32 ? MicroOpBits::B64 : bits;
        };

        switch (useInst.op)
        {
            case MicroInstrOpcode::LoadRegReg:
            case MicroInstrOpcode::CmpRegReg:
            case MicroInstrOpcode::TestRegReg:
                return useOps[2].opBits;

            // The base of the store is a whole address.
            case MicroInstrOpcode::LoadMemReg:
                return useOps[0].reg == reg ? MicroOpBits::B64 : useOps[2].opBits;

            case MicroInstrOpcode::CmpRegImm:
            case MicroInstrOpcode::TestRegImm:
                return useOps[1].opBits;

            case MicroInstrOpcode::CmpMemReg:
                return useOps[0].reg == reg ? MicroOpBits::B64 : useOps[2].opBits;

            // Indexed memory: [base, index, value, address bits, value bits, ...].
            // The address registers are read whole, the value at its width.
            case MicroInstrOpcode::LoadAmcMemReg:
            case MicroInstrOpcode::CmpAmcReg:
            case MicroInstrOpcode::OpBinaryAmcMemReg:
                if (useOps[0].reg == reg || useOps[1].reg == reg)
                    return MicroOpBits::B64;
                return useOps[2].reg == reg ? useOps[4].opBits : MicroOpBits::Zero;

            // A left shift by a constant pushes the top bits out: only the
            // bits that stay are read.
            case MicroInstrOpcode::OpBinaryRegImm:
                if (useOps[0].reg == reg && (useOps[2].microOp == MicroOp::ShiftLeft || useOps[2].microOp == MicroOp::ShiftArithmeticLeft) &&
                    !useOps[3].hasWideImmediateValue() && getNumBits(useOps[1].opBits) >= 32 && useOps[3].valueU64 > 0 &&
                    useOps[3].valueU64 < getNumBits(useOps[1].opBits))
                {
                    const uint64_t kept = getNumBits(useOps[1].opBits) - useOps[3].valueU64;
                    return kept <= 8 ? MicroOpBits::B8 : kept <= 16 ? MicroOpBits::B16
                                                     : kept <= 32   ? MicroOpBits::B32
                                                                    : MicroOpBits::B64;
                }
                return partialDestination(useOps[1].opBits);

            case MicroInstrOpcode::OpUnaryReg:
                return partialDestination(useOps[1].opBits);

            // A shift or a rotation reads the low byte of its count: the
            // processor masks it, and a count outside the width is unspecified.
            case MicroInstrOpcode::OpBinaryRegReg:
                if (useOps[1].reg == reg && useOps[0].reg != reg && reg.isAnyInt())
                {
                    if (MicroPassHelpers::isVariableScalarShiftOp(useOps[3].microOp))
                        return MicroOpBits::B8;
                }
                // An integer-to-float conversion names the float width: its
                // integer source has a width of its own.
                if (useOps[1].reg == reg && useOps[0].reg != reg)
                    return partialDestination(MicroPassHelpers::binarySourceReadBits(useOps[3].microOp, useOps[2].opBits));
                return partialDestination(useOps[2].opBits);

            // The three-operand shift reads its count the same way, and writes its
            // destination whole. The other three-operand forms are left unknown.
            case MicroInstrOpcode::OpBinaryRegRegReg:
                if (!reg.isAnyInt() || !MicroPassHelpers::isVariableScalarShiftOp(useOps[4].microOp))
                    return MicroOpBits::Zero;
                return useOps[1].reg == reg ? useOps[3].opBits : MicroOpBits::B8;

            case MicroInstrOpcode::LoadCondRegReg:
                return partialDestination(useOps[3].opBits);

            // The register operand of a memory-source op is its destination; the
            // address registers are read whole.
            case MicroInstrOpcode::OpBinaryRegMem:
                return useOps[0].reg == reg ? partialDestination(useOps[2].opBits) : MicroOpBits::B64;
            case MicroInstrOpcode::OpBinaryRegAmcMem:
                return useOps[0].reg == reg ? partialDestination(useOps[3].opBits) : MicroOpBits::B64;

            case MicroInstrOpcode::LoadSignedExtRegReg:
            case MicroInstrOpcode::LoadZeroExtRegReg:
                return useOps[1].reg == reg ? useOps[3].opBits : MicroOpBits::Zero;

            // An address computed at 32 bits is truncated to them, so only the
            // low half of its base and index reaches the result. A memory
            // access above reads them whole: the address it forms is not.
            case MicroInstrOpcode::LoadAddrRegMem:
                return useOps[1].reg == reg ? useOps[2].opBits : MicroOpBits::Zero;

            case MicroInstrOpcode::LoadAddrAmcRegMem:
                return useOps[1].reg == reg || useOps[2].reg == reg ? useOps[3].opBits : MicroOpBits::Zero;

            default:
                return MicroOpBits::Zero;
        }
    }

    // Counted through phis nothing reads: a value defined in a loop body
    // flows into a phi at the header whether or not the next iteration reads
    // it, and that phi kept every single-consumer fold out of loops.
    bool valueHasSingleUse(const MicroSsaState& ssa, MicroReg reg, MicroInstrRef defInstRef)
    {
        uint32_t valueId = 0;
        if (!ssa.defValue(reg, defInstRef, valueId))
            return false;
        return ssa.transitiveInstructionUseCount(valueId, 2) == 1;
    }

    MicroInstrRef singleDirectInstructionUse(const MicroSsaState& ssa, uint32_t valueId)
    {
        const auto* info = ssa.valueInfo(valueId);
        if (!info)
            return MicroInstrRef::invalid();
        MicroInstrRef found     = MicroInstrRef::invalid();
        bool          hasPhiUse = false;
        for (const auto& use : info->uses)
        {
            if (use.isPhi())
            {
                hasPhiUse = true;
                continue;
            }
            if (found.isValid())
                return MicroInstrRef::invalid();
            found = use.instRef;
        }
        // A phi path matters only after finding exactly one direct reader.
        if (found.isValid() && hasPhiUse && ssa.transitiveInstructionUseCount(valueId, 2) != 1)
            return MicroInstrRef::invalid();
        return found;
    }

    namespace
    {
        bool traceFrameDerivedAddress(const Context& ctx, MicroReg reg, MicroInstrRef atRef)
        {
            using MicroOptimizationLimits::InstructionCombineCommon::K_MAX_ADDRESS_CHAIN;

            for (uint32_t depth = 0; depth < K_MAX_ADDRESS_CHAIN; ++depth)
            {
                if (!reg.isValid())
                    return false;
                if (reg == ctx.stackPointer)
                    return true;
                if (!reg.isVirtualInt() || !ctx.ssa)
                    return false;

                const MicroSsaState::ReachingDef def = ctx.ssa->reachingDef(reg, atRef);
                if (!def.valid() || def.isPhi || !def.inst)
                    return false;

                const MicroInstrOperand* ops = def.inst->ops(*ctx.operands);
                if (!ops)
                    return false;

                switch (def.inst->op)
                {
                    case MicroInstrOpcode::LoadRegReg:
                    case MicroInstrOpcode::LoadAddrRegMem:
                    case MicroInstrOpcode::LoadAddrAmcRegMem:
                        reg   = ops[1].reg;
                        atRef = def.instRef;
                        break;
                    default:
                        return false;
                }
            }

            return false;
        }

        // Repeats the last answer when the same register is asked about at the same point.
        template<bool (*Trace)(const Context&, MicroReg, MicroInstrRef)>
        bool cachedAddressAnswer(Context::AddressAnswer& last, const Context& ctx, MicroReg reg, MicroInstrRef atRef)
        {
            if (last.atRef.isValid() && last.atRef == atRef && last.reg == reg)
                return last.value;
            last.reg   = reg;
            last.atRef = atRef;
            last.value = Trace(ctx, reg, atRef);
            return last.value;
        }

        bool traceRelocatedAddress(const Context& ctx, MicroReg reg, MicroInstrRef atRef)
        {
            for (uint32_t depth = 0; depth < K_MAX_COPY_CHAIN; ++depth)
            {
                if (!reg.isVirtualInt() || !ctx.ssa)
                    return false;

                const MicroSsaState::ReachingDef def = ctx.ssa->reachingDef(reg, atRef);
                if (!def.valid() || def.isPhi || !def.inst)
                    return false;
                if (def.inst->op == MicroInstrOpcode::LoadRegPtrReloc)
                    return true;
                if (def.inst->op != MicroInstrOpcode::LoadRegReg)
                    return false;

                const MicroInstrOperand* ops = def.inst->ops(*ctx.operands);
                if (!ops)
                    return false;
                reg   = ops[1].reg;
                atRef = def.instRef;
            }

            return false;
        }
    }

    bool isFrameDerivedAddress(const Context& ctx, MicroReg reg, MicroInstrRef atRef)
    {
        return cachedAddressAnswer<traceFrameDerivedAddress>(ctx.lastFrameDerivedAddress, ctx, reg, atRef);
    }

    bool isRelocatedAddress(const Context& ctx, MicroReg reg, MicroInstrRef atRef)
    {
        return cachedAddressAnswer<traceRelocatedAddress>(ctx.lastRelocatedAddress, ctx, reg, atRef);
    }

    // A read in a loop through the frame, a relocated address or immutable storage
    // stays a load of its own: loop-invariant code motion hoists a load, never a
    // memory operand folded into an operation that also reads a carried register.
    bool keepAccessScalar(Context& ctx, MicroInstrRef ref, MicroReg base)
    {
        if (!isFrameDerivedAddress(ctx, base, ref) && !isRelocatedAddress(ctx, base, ref) && !ctx.isImmutableStorageBase(base))
            return false;
        return ctx.isInsideLoop(ref);
    }

    //===-- Context methods -------------------------------------------------===//

    bool Context::areCpuFlagsDeadAfter(const MicroInstrRef ref) const
    {
        return MicroPassHelpers::cachedCpuFlagsDeadAfter(*this, ref);
    }

    bool Context::isImmutableStorageBase(const MicroReg reg)
    {
        if (!reg.isVirtualInt() || !passContext || !builder || builder->immutableStorageBases().empty())
            return false;
        if (!immutableBasesReady)
        {
            immutableBasesReady = true;
            MicroPassHelpers::collectImmutableStorageBases(immutableBases, *passContext);
        }
        return immutableBases.contains(reg.packed);
    }

    bool Context::isInsideLoop(const MicroInstrRef ref)
    {
        if (!loopSlotsReady)
        {
            loopSlotsReady = true;
            loopSlotsAll   = true;
            if (builder)
            {
                const MicroControlFlowGraph& cfg   = builder->controlFlowGraph();
                const uint32_t               entry = MicroPassHelpers::findSingleCfgEntry(cfg);
                if (entry != MicroPassHelpers::MicroDomTree::K_INVALID_NODE && !cfg.hasUnsupportedControlFlowForCfgLiveness())
                {
                    if (cfg.hasLoop())
                    {
                        const MicroPassHelpers::MicroDomTree dom   = MicroPassHelpers::computeInstructionDominators(cfg, entry, ssa);
                        const auto&                          loops = MicroPassHelpers::naturalLoopsFor(passContext ? passContext->ssaState : nullptr, cfg, dom);
                        const auto                           refs  = cfg.instructionRefs();
                        for (const auto& loop : loops | std::views::values)
                        {
                            for (uint32_t i = loop.bodyBegin; i < loop.bodyEnd && i < refs.size(); ++i)
                            {
                                if (loop.inBody[i])
                                    loopSlots.insert(refs[i].get());
                            }
                        }
                    }
                    loopSlotsAll = false;
                }
            }
        }

        return loopSlotsAll || loopSlots.contains(ref.get());
    }

    const MicroPassHelpers::MicroDomTree* Context::guardDominators()
    {
        if (!guardDominatorsReady)
        {
            guardDominatorsReady = true;
            guardDominatorsValid = false;
            if (builder)
            {
                const MicroControlFlowGraph& cfg   = builder->controlFlowGraph();
                const uint32_t               entry = MicroPassHelpers::findSingleCfgEntry(cfg);
                if (entry != MicroPassHelpers::MicroDomTree::K_INVALID_NODE && !cfg.hasUnsupportedControlFlowForCfgLiveness())
                {
                    guardDominatorTree   = MicroPassHelpers::computeInstructionDominators(cfg, entry, ssa);
                    guardDominatorsValid = true;
                }
            }
        }

        return guardDominatorsValid ? &guardDominatorTree : nullptr;
    }

    bool Context::isReportCall(const MicroInstrRef ref)
    {
        if (!reportCallsReady)
        {
            reportCalls      = builder ? MicroPassHelpers::collectReportCallRefs(*builder) : FlatKeySet{};
            reportCallsReady = true;
        }
        return reportCalls.contains(ref.get());
    }

    bool Context::claimAll(std::span<const MicroInstrRef> refs, bool allowRelocated)
    {
        for (const MicroInstrRef ref : refs)
            if (isClaimed(ref) || (!allowRelocated && isRelocated(ref)))
                return false;
        for (const MicroInstrRef ref : refs)
            claimed.insert(ref.get());
        return true;
    }

    bool Context::claimLaneRewrite(MicroInstrRef rewrittenRef, MicroInstrRef sourceDef)
    {
        if (!sourceDef.isValid() || laneSourcePins.contains(sourceDef.get()))
            return claimAll({rewrittenRef});
        if (!claimAll({rewrittenRef, sourceDef}))
            return false;
        laneSourcePins.insert(sourceDef.get());
        return true;
    }
}

SWC_END_NAMESPACE();
