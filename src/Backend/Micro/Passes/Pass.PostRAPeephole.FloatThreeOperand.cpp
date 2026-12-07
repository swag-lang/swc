#include "pch.h"
#include "Backend/Encoder/Encoder.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/Passes/Pass.PostRAPeephole.ForwardRegTouch.h"
#include "Backend/Micro/Passes/Pass.PostRAPeephole.Internal.h"

// Fold the copy that legacy SSE forces in front of every float binary operation
// into the operation itself.
//
// SSE only writes its result back into one of its inputs, so `c = a * b` is
// built as `c = a` followed by `c *= b`. The copy is not an artifact of register
// allocation - no allocator can remove it, because the destination genuinely has
// to start out holding one of the operands. Each such operation in a hot loop
// would otherwise execute the copy again.
//
// AVX's VEX encoding names all three registers, so the copy disappears.

SWC_BEGIN_NAMESPACE();

namespace PostRaPeephole
{
    namespace
    {
        using MicroOptimizationLimits::PostRAPeepholeFloatThreeOperand::K_MAX_COPY_FOLD_LOOKAHEAD;
        using MicroOptimizationLimits::PostRAPeepholeFloatThreeOperand::K_MAX_COPY_FOLD_SCAN;

        bool hasThreeOperandForm(const MicroOp op)
        {
            switch (op)
            {
                case MicroOp::FloatAdd:
                case MicroOp::FloatSubtract:
                case MicroOp::FloatMultiply:
                case MicroOp::FloatDivide:
                case MicroOp::FloatMin:
                case MicroOp::FloatMax:
                case MicroOp::FloatAnd:
                case MicroOp::FloatXor:
                    return true;
                default:
                    return false;
            }
        }

        // The 128-bit packed integer operations the vectorizer emits are in the
        // same position as the scalar float ones: legacy SSE writes the result
        // back into one of its inputs, VEX names all three registers. Their
        // three-operand forms are AVX1, like the float ones, so one encoder
        // capability covers both.
        bool foldableIntoThreeOperand(const MicroOp op, const MicroOpBits opBits)
        {
            if (opBits == MicroOpBits::B128)
                return isVecMicroOp(op) && !isShaMicroOp(op);
            return (opBits == MicroOpBits::B32 || opBits == MicroOpBits::B64) && hasThreeOperandForm(op);
        }

        // The integer operations whose two-operand form reads its source from
        // memory. The forms that name a fixed register - a multiply through
        // rax, a shift by cl, the one-operand byte multiply - would hand the
        // encoder a legalization nothing runs any more, so they keep the load.
        bool hasIntegerMemoryOperandForm(const MicroOp op, const MicroOpBits opBits)
        {
            switch (op)
            {
                case MicroOp::Add:
                case MicroOp::Subtract:
                case MicroOp::And:
                case MicroOp::Or:
                case MicroOp::Xor:
                    return true;
                case MicroOp::MultiplySigned:
                    return opBits != MicroOpBits::B8;
                default:
                    return false;
            }
        }

        bool isStandardIntBits(const MicroOpBits opBits)
        {
            return opBits == MicroOpBits::B8 || opBits == MicroOpBits::B16 || opBits == MicroOpBits::B32 || opBits == MicroOpBits::B64;
        }

        // Whether the encoder takes the rewritten form as it stands. The
        // legalization sweep already ran, so a form it would have to rewrite
        // again has nobody left to rewrite it.
        bool encoderAcceptsAsIs(const Context& ctx, const MicroInstrOpcode op, std::span<const MicroInstrOperand> ops)
        {
            MicroInstr probe;
            probe.op          = op;
            probe.numOperands = static_cast<uint8_t>(ops.size());

            MicroConformanceIssue issue;
            return !ctx.encoder->queryConformanceIssue(issue, probe, ops.data());
        }

        // The consumer a reload folds into: a binary operation reading the
        // loaded register as its source, or a compare reading it on the left,
        // which is the side `cmp [mem], reg` names.
        bool isFoldableConsumer(const MicroInstr& inst, const MicroInstrOperand* ops, const MicroReg loaded, const bool isFloat, bool lateFloatMemory)
        {
            if (!ops)
                return false;
            if (!lateFloatMemory && inst.op == MicroInstrOpcode::OpBinaryRegReg && inst.numOperands >= 4)
                return ops[1].reg == loaded && ops[0].reg != loaded;
            if (lateFloatMemory && isFloat && inst.op == MicroInstrOpcode::OpBinaryRegReg && inst.numOperands >= 4 &&
                ((ops[2].opBits == MicroOpBits::B128 && isPackedBinaryMemoryMicroOp(ops[3].microOp) && !isPackedFloatBinaryMicroOp(ops[3].microOp)) ||
                 ((ops[2].opBits == MicroOpBits::B32 || ops[2].opBits == MicroOpBits::B64) && hasThreeOperandForm(ops[3].microOp))))
                return ops[0].reg == loaded && ops[1].reg != loaded;
            if (isFloat && inst.op == MicroInstrOpcode::OpBinaryRegRegReg && inst.numOperands >= 5)
            {
                if (lateFloatMemory)
                {
                    return (ops[3].opBits >= MicroOpBits::B128 || ops[0].reg != ops[1].reg) &&
                           ((ops[2].reg == loaded && ops[1].reg != loaded) || (ops[1].reg == loaded && ops[2].reg != loaded));
                }
                return ops[2].reg == loaded &&
                       ((ops[0].reg == ops[1].reg && ops[0].reg != loaded) || (ops[0].reg == loaded && ops[1].reg != loaded));
            }
            if (lateFloatMemory && isFloat && inst.op == MicroInstrOpcode::OpTernaryRegRegReg && inst.numOperands >= 5 && isFusedFloatMicroOp(ops[4].microOp))
                return ops[2].reg == loaded && ops[0].reg != loaded && ops[1].reg != loaded;
            if (!lateFloatMemory && !isFloat && inst.op == MicroInstrOpcode::CmpRegReg && inst.numOperands >= 3)
                return ops[0].reg == loaded && ops[1].reg != loaded;
            return false;
        }

        struct FloatLaneDemand
        {
            // One bit per 32-bit lane. Unknown control flow preserves all lanes.
            std::array<uint8_t, 32> lanes;

            void reset() { lanes.fill(15); }

            static uint8_t mask(MicroOpBits bits)
            {
                if (bits == MicroOpBits::B32)
                    return 1;
                if (bits == MicroOpBits::B64)
                    return 3;
                return 15;
            }

            void read(MicroReg reg, uint8_t mask)
            {
                if (reg.isFloat())
                    lanes[reg.index()] |= mask;
            }

            void clear(MicroReg reg)
            {
                if (reg.isFloat())
                    lanes[reg.index()] = 0;
            }
        };

        // Set while the backward walk passes over an instruction that one of its own rewrites
        // claimed. A separated product with a memory operand reserves every instruction up to its
        // accumulation, and those stay in place and are walked next, so their claim is no unknown
        // rewrite: the demand is the one of the instruction itself. Treating it as unknown resets
        // the demand of every register, which hides the next product above from fusion until the
        // following sweep, and a run of contractions then settles one per sweep.
        thread_local bool g_walkOwnClaim = false;

        void transferFloatLaneDemand(FloatLaneDemand& demand, const Context& ctx, MicroInstrRef ref)
        {
            const MicroInstr& inst = *ctx.storage->ptr(ref);
            const auto&       info = MicroInstr::info(inst.op);
            if (inst.op == MicroInstrOpcode::Ret && !ctx.isClaimed(ref) && ctx.passContext)
            {
                // Only return values and callee-saved registers survive a return.
                // A scalar result exposes its own width; every other value, including
                // a vector or a second System V result register, keeps all lanes.
                demand.lanes.fill(0);
                const auto& conv = CallConv::get(ctx.passContext->callConvKind);
                if (ctx.passContext->usesFloatReturnRegOnRet)
                    demand.read(conv.floatReturn, ctx.passContext->floatReturnLaneMask);
                for (uint32_t index = 0; index < demand.lanes.size(); ++index)
                {
                    const MicroReg reg = MicroReg::floatReg(index);
                    if (ctx.passContext->extraReturnRegsOnRet & MicroPassHelpers::MicroPhysLiveness::maskOf(reg))
                        demand.read(reg, 15);
                }
                for (const MicroReg reg : conv.floatPersistentRegs)
                    demand.read(reg, 15);
                return;
            }
            if (inst.op == MicroInstrOpcode::Trap)
            {
                // Nothing runs after a trap to read any register.
                demand.lanes.fill(0);
                return;
            }
            if (info.flags.has(MicroInstrFlagsE::IsCallInstruction) && !ctx.isClaimed(ref))
            {
                // The call replaces transient values and reads its argument widths.
                // Presence-only calls still preserve every argument lane.
                // Nonvolatile registers carry their actual later demand across it.
                const auto  useDef    = inst.collectUseDef(*ctx.operands, ctx.encoder);
                const auto  floatArgs = inst.callFloatArgs(*ctx.operands);
                const auto& conv      = CallConv::get(useDef.callConv);
                for (const MicroReg defined : useDef.defs)
                    demand.clear(defined);
                for (const MicroReg used : useDef.uses)
                {
                    if (!used.isFloat())
                        continue;
                    const auto    argument = std::ranges::find(conv.floatArgRegs, used);
                    const uint8_t lanes    = argument == conv.floatArgRegs.end() ? 15 : floatArgs.laneMask(static_cast<uint32_t>(argument - conv.floatArgRegs.begin()));
                    demand.read(used, lanes);
                }
                return;
            }
            if ((ctx.isClaimed(ref) && !g_walkOwnClaim) ||
                (info.flags.has(MicroInstrFlagsE::TerminatorInstruction) && !info.flags.has(MicroInstrFlagsE::JumpInstruction)))
            {
                demand.reset();
                return;
            }
            const auto* ops = inst.ops(*ctx.operands);
            if (!ops)
                return;

            if (inst.op == MicroInstrOpcode::LoadRegReg)
            {
                const uint8_t mask = FloatLaneDemand::mask(ops[2].opBits);
                if (ops[0].reg.isFloat() && ops[1].reg.isFloat())
                {
                    const uint8_t needed = demand.lanes[ops[0].reg.index()];
                    demand.lanes[ops[0].reg.index()] &= ~mask;
                    demand.read(ops[1].reg, needed & mask);
                }
                else
                {
                    demand.clear(ops[0].reg);
                    demand.read(ops[1].reg, mask);
                }
                return;
            }

            if (inst.op == MicroInstrOpcode::ClearReg || inst.op == MicroInstrOpcode::LoadRegMem ||
                inst.op == MicroInstrOpcode::LoadVolatileRegMem || inst.op == MicroInstrOpcode::LoadAmcRegMem ||
                inst.op == MicroInstrOpcode::LoadVecRegMem)
            {
                demand.clear(ops[0].reg);
                return;
            }
            if (inst.op == MicroInstrOpcode::LoadMemReg || inst.op == MicroInstrOpcode::StoreVolatileMemReg ||
                inst.op == MicroInstrOpcode::StoreVecMemReg)
            {
                demand.read(ops[1].reg, FloatLaneDemand::mask(ops[2].opBits));
                return;
            }
            if (inst.op == MicroInstrOpcode::LoadAmcMemReg)
            {
                // An indexed store reads only the stored width of its value;
                // its base and index are general registers.
                demand.read(ops[2].reg, FloatLaneDemand::mask(ops[4].opBits));
                return;
            }
            if (inst.op == MicroInstrOpcode::CmpRegReg)
            {
                const uint8_t mask = FloatLaneDemand::mask(ops[2].opBits);
                demand.read(ops[0].reg, mask);
                demand.read(ops[1].reg, mask);
                return;
            }
            if (inst.op == MicroInstrOpcode::OpBinaryRegReg && ops[1].reg.isFloat() &&
                ops[3].microOp == MicroOp::ConvertFloatToInt)
            {
                // Scalar conversion consumes only the low source lane. Treating
                // the whole XMM register as live blocks otherwise safe scalar
                // rewrites across ordinary float-to-integer conversions.
                demand.read(ops[1].reg, FloatLaneDemand::mask(ops[2].opBits));
                return;
            }

            const bool unpackPair   = inst.op == MicroInstrOpcode::OpBinaryRegRegReg && ops[3].opBits == MicroOpBits::B128 && ops[4].microOp == MicroOp::VecUnpackLo64;
            const bool unpackLegacy = inst.op == MicroInstrOpcode::OpBinaryRegReg && ops[2].opBits == MicroOpBits::B128 && ops[3].microOp == MicroOp::VecUnpackLo64;
            if (unpackPair || unpackLegacy)
            {
                const uint8_t  needed = demand.lanes[ops[0].reg.index()];
                const MicroReg left   = unpackPair ? ops[1].reg : ops[0].reg;
                const MicroReg right  = unpackPair ? ops[2].reg : ops[1].reg;
                demand.clear(ops[0].reg);
                demand.read(left, needed & 3);
                demand.read(right, (needed >> 2) & 3);
                return;
            }
            if (inst.op == MicroInstrOpcode::VecShuffleRegRegImm && ops[2].opBits == MicroOpBits::B128)
            {
                const uint8_t needed = demand.lanes[ops[0].reg.index()];
                uint8_t       source = 0;
                for (uint32_t lane = 0; lane < 4; ++lane)
                    if (needed & (1u << lane))
                        source |= 1u << ((ops[3].valueU64 >> (lane * 2)) & 3);
                demand.clear(ops[0].reg);
                demand.read(ops[1].reg, source);
                return;
            }
            if (inst.op == MicroInstrOpcode::VecUnaryRegReg && ops[0].reg.isFloat() && ops[1].reg.isFloat() &&
                (ops[3].microOp == MicroOp::VecBroadcast32 || ops[3].microOp == MicroOp::VecBroadcast64))
            {
                // A broadcast defines every lane of its destination from the low
                // element of its source.
                demand.clear(ops[0].reg);
                demand.read(ops[1].reg, ops[3].microOp == MicroOp::VecBroadcast64 ? 3 : 1);
                return;
            }
            if (inst.op == MicroInstrOpcode::OpBinaryRegRegReg && ops[0].reg.isFloat() && (ops[3].opBits == MicroOpBits::B128 || ops[3].opBits == MicroOpBits::B256))
            {
                // A packed three-operand result defines the whole destination.
                // Its inputs remain fully demanded, including when they alias it.
                demand.clear(ops[0].reg);
                demand.read(ops[1].reg, 15);
                demand.read(ops[2].reg, 15);
                return;
            }
            if (inst.op == MicroInstrOpcode::VecUnaryRegReg && ops[0].reg.isFloat() && ops[2].opBits == MicroOpBits::B128)
            {
                // A packed unary (square root, absolute value, widening) is VEX encoded: it
                // defines every lane of its destination from its source alone.
                demand.clear(ops[0].reg);
                demand.read(ops[1].reg, 15);
                return;
            }
            if (inst.op == MicroInstrOpcode::OpTernaryRegRegRegImm && ops[0].reg.isFloat() && ops[3].opBits == MicroOpBits::B128 &&
                (ops[4].microOp == MicroOp::VecCmpF32 || ops[4].microOp == MicroOp::VecCmpF64))
            {
                // A packed compare writes a mask over the whole destination from every lane of
                // both sources.
                demand.clear(ops[0].reg);
                demand.read(ops[1].reg, 15);
                demand.read(ops[2].reg, 15);
                return;
            }
            if (inst.op == MicroInstrOpcode::OpBinaryRegRegImm && ops[2].opBits == MicroOpBits::B128 &&
                ops[3].microOp == MicroOp::VecShiftRightBytes && ops[4].valueU64 % 4 == 0)
            {
                const uint8_t  needed = demand.lanes[ops[0].reg.index()];
                const uint64_t words  = (ops[4].valueU64 & 0xFF) / 4;
                demand.clear(ops[0].reg);
                demand.read(ops[1].reg, words < 4 ? (needed << words) & 15 : 0);
                return;
            }

            if ((inst.op == MicroInstrOpcode::OpTernaryRegRegReg || inst.op == MicroInstrOpcode::OpTernaryRegRegMem) && isFusedFloatMicroOp(ops[4].microOp))
            {
                const uint8_t mask = FloatLaneDemand::mask(ops[3].opBits);
                demand.read(ops[0].reg, mask);
                demand.read(ops[1].reg, mask);
                if (inst.op == MicroInstrOpcode::OpTernaryRegRegReg)
                    demand.read(ops[2].reg, mask);
                return;
            }

            if (inst.op == MicroInstrOpcode::OpBinaryRegRegReg && ops[0].reg.isFloat() &&
                (ops[3].opBits == MicroOpBits::B32 || ops[3].opBits == MicroOpBits::B64) &&
                hasThreeOperandForm(ops[4].microOp))
            {
                if (ops[4].microOp == MicroOp::FloatAnd || ops[4].microOp == MicroOp::FloatXor)
                {
                    // Bitwise operations have no cross-lane or exception effects.
                    // Capture the output demand before clearing an aliased input.
                    const uint8_t needed = demand.lanes[ops[0].reg.index()];
                    demand.clear(ops[0].reg);
                    demand.read(ops[1].reg, needed);
                    demand.read(ops[2].reg, needed);
                    return;
                }
                const uint8_t mask  = FloatLaneDemand::mask(ops[3].opBits);
                const uint8_t upper = demand.lanes[ops[0].reg.index()] & ~mask;
                demand.clear(ops[0].reg);
                demand.read(ops[1].reg, mask | upper);
                demand.read(ops[2].reg, mask);
                return;
            }
            if (inst.op == MicroInstrOpcode::OpBinaryRegRegMem || inst.op == MicroInstrOpcode::OpBinaryRegRegAmcMem)
            {
                const uint8_t mask  = FloatLaneDemand::mask(ops[inst.op == MicroInstrOpcode::OpBinaryRegRegAmcMem ? 4 : 3].opBits);
                const uint8_t upper = demand.lanes[ops[0].reg.index()] & ~mask;
                demand.clear(ops[0].reg);
                demand.read(ops[1].reg, mask | upper);
                return;
            }
            const bool indexedBinary = inst.op == MicroInstrOpcode::OpBinaryRegAmcMem;
            const bool scalarBinary  = inst.op == MicroInstrOpcode::OpBinaryRegReg || inst.op == MicroInstrOpcode::OpBinaryRegMem || indexedBinary;
            const auto binaryBits    = scalarBinary ? ops[indexedBinary ? 3 : 2].opBits : MicroOpBits::Zero;
            if (scalarBinary && ops[0].reg.isFloat() && (binaryBits == MicroOpBits::B32 || binaryBits == MicroOpBits::B64))
            {
                const uint8_t mask = FloatLaneDemand::mask(binaryBits);
                const MicroOp op   = ops[info.microOpIndex].microOp;
                if (op == MicroOp::FloatAnd || op == MicroOp::FloatXor)
                {
                    if (inst.op == MicroInstrOpcode::OpBinaryRegReg)
                        demand.read(ops[1].reg, demand.lanes[ops[0].reg.index()]);
                    return;
                }
                if (op == MicroOp::FloatSqrt)
                {
                    const uint8_t upper = demand.lanes[ops[0].reg.index()] & ~mask;
                    demand.clear(ops[0].reg);
                    if (inst.op == MicroInstrOpcode::OpBinaryRegReg)
                        demand.read(ops[1].reg, mask | upper);
                    return;
                }
                if (hasThreeOperandForm(op))
                {
                    demand.read(ops[0].reg, mask);
                    if (inst.op == MicroInstrOpcode::OpBinaryRegReg)
                        demand.read(ops[1].reg, mask);
                    return;
                }
            }

            if (inst.op == MicroInstrOpcode::OpBinaryRegImm && ops[0].reg.isFloat() && ops[2].microOp == MicroOp::FloatRound)
            {
                // Scalar rounding rewrites the low lane in place and retains the others.
                demand.read(ops[0].reg, FloatLaneDemand::mask(ops[1].opBits));
                return;
            }

            // Unknown partial writes cannot kill an upper-lane demand.
            const auto useDef = inst.collectUseDef(*ctx.operands, ctx.encoder);
            for (const MicroReg used : useDef.uses)
                demand.read(used, 15);
        }
    }

    namespace
    {
        struct FloatLaneAnalysis
        {
            struct Block
            {
                uint32_t        begin;
                uint32_t        end;
                FloatLaneDemand input{};
            };

            const MicroControlFlowGraph*   cfg = nullptr;
            std::span<const MicroInstrRef> refs;
            std::vector<Block>             blocks;
            std::vector<uint32_t>          blockFor;
            std::vector<uint32_t>          pending;
            std::vector<bool>              queued;

            FloatLaneDemand outputDemand(const Block& block) const
            {
                FloatLaneDemand demand{};
                const auto&     successors = cfg->successors(block.end - 1);
                if (successors.empty())
                    demand.reset();
                for (const uint32_t successor : successors)
                    for (size_t reg = 0; reg < demand.lanes.size(); ++reg)
                        demand.lanes[reg] |= blocks[blockFor[successor]].input.lanes[reg];
                return demand;
            }

            bool build(Context& ctx)
            {
                if (!ctx.builder)
                    return false;
                cfg = &ctx.builder->controlFlowGraph();
                if (!cfg->supportsDeadCodeLiveness() || cfg->hasUnsupportedControlFlowForCfgLiveness())
                    return false;
                refs = cfg->instructionRefs();
                blocks.clear();
                blockFor.resize(refs.size());
                uint32_t begin = 0;
                for (uint32_t i = 0; i < refs.size(); ++i)
                {
                    blockFor[i]            = static_cast<uint32_t>(blocks.size());
                    const auto& successors = cfg->successors(i);
                    if (i + 1 < refs.size() && successors.size() == 1 && successors[0] == i + 1 &&
                        cfg->predecessors(i + 1).size() == 1)
                        continue;
                    blocks.push_back({begin, i + 1});
                    begin = i + 1;
                }
                pending.clear();
                queued.assign(blocks.size(), true);
                for (uint32_t i = 0; i < blocks.size(); ++i)
                    pending.push_back(i);
                while (!pending.empty())
                {
                    const uint32_t index = pending.back();
                    pending.pop_back();
                    queued[index] = false;
                    auto& block   = blocks[index];
                    auto  demand  = outputDemand(block);
                    for (uint32_t i = block.end; i > block.begin;)
                        transferFloatLaneDemand(demand, ctx, refs[--i]);
                    if (demand.lanes == block.input.lanes)
                        continue;
                    block.input = demand;
                    for (const uint32_t predecessor : cfg->predecessors(block.begin))
                    {
                        const uint32_t predecessorBlock = blockFor[predecessor];
                        if (!queued[predecessorBlock])
                        {
                            queued[predecessorBlock] = true;
                            pending.push_back(predecessorBlock);
                        }
                    }
                }
                return true;
            }

            FloatLaneDemand after(Context& ctx, MicroInstrRef ref) const
            {
                const uint32_t index = cfg->indexOf(ref);
                SWC_ASSERT(index < refs.size());
                const auto& block  = blocks[blockFor[index]];
                auto        demand = outputDemand(block);
                for (uint32_t i = block.end; i > index + 1;)
                    transferFloatLaneDemand(demand, ctx, refs[--i]);
                return demand;
            }
        };

        uint8_t floatLanesReadAfter(Context& ctx, MicroInstrRef afterRef, MicroReg reg, uint8_t requested = 15)
        {
            if (!reg.isFloat() || ctx.isClaimed(afterRef))
                return 15;
            // Stop where another edge may enter or leave. Unknown successors keep
            // every lane live; intervening complete definitions can still kill it.
            // Pending rewrites are opaque, as in the function-wide lane analysis.
            thread_local std::vector<MicroInstrRef> suffix;
            suffix.clear();
            auto walker = afterRef.isInvalid() ? ctx.storage->view().begin() : MicroStorage::Iterator{ctx.storage, afterRef};
            if (afterRef.isValid())
                ++walker;
            for (; walker.current.isValid(); ++walker)
            {
                const MicroInstrRef ref  = walker.current;
                const auto*         inst = &*walker;
                if (!inst || inst->op == MicroInstrOpcode::Label)
                    break;
                suffix.push_back(ref);
                const auto flags = MicroInstr::info(inst->op).flags;
                if (flags.has(MicroInstrFlagsE::JumpInstruction) || flags.has(MicroInstrFlagsE::TerminatorInstruction))
                    break;
            }
            FloatLaneDemand demand;
            demand.reset();
            for (const auto ref : std::views::reverse(suffix))
                transferFloatLaneDemand(demand, ctx, ref);
            if (!(demand.lanes[reg.index()] & requested))
                return 0;
            // A branch is not itself a use. Reuse the full lane solver when the
            // local suffix cannot decide, rebuilding against current queued claims.
            thread_local FloatLaneAnalysis analysis;
            if (analysis.build(ctx))
                return analysis.after(ctx, afterRef).lanes[reg.index()] & requested;
            return demand.lanes[reg.index()] & requested;
        }
    }

    bool areFloatUpperLanesDeadAfter(Context& ctx, MicroInstrRef afterRef, MicroReg reg, MicroOpBits copiedBits)
    {
        if (copiedBits == MicroOpBits::B128)
            return true;
        return !floatLanesReadAfter(ctx, afterRef, reg, static_cast<uint8_t>(15 & ~FloatLaneDemand::mask(copiedBits)));
    }

    namespace
    {
        bool findUniqueMemoryRelocation(Context& ctx, MicroRelocation*& out, MicroInstrRef ref, MicroReg base, MicroInstrRef withoutRelocation = MicroInstrRef::invalid())
        {
            out = nullptr;
            if (!base.isInstructionPointer())
                return true;
            if (!ctx.builder)
                return false;
            for (MicroRelocation& relocation : ctx.builder->codeRelocations())
            {
                if (withoutRelocation.isValid() && relocation.instructionRef == withoutRelocation)
                    return false;
                if (relocation.instructionRef != ref)
                    continue;
                if (out || relocation.form != MicroRelocation::Form::Relative32)
                    return false;
                out = &relocation;
            }
            return out != nullptr;
        }

        struct FloatBinary
        {
            MicroReg    dst;
            MicroReg    left;
            MicroReg    right;
            MicroOpBits bits;
            MicroOp     op;
            bool        memory      = false;
            uint64_t    offset      = 0;
            MicroOpBits elementBits = MicroOpBits::Zero;
        };

        bool floatBinary(FloatBinary& out, const MicroInstr& inst, const MicroOperandStorage& operands, bool allowMemory = false)
        {
            const auto* ops = inst.ops(operands);
            if (inst.op == MicroInstrOpcode::OpBinaryRegReg)
                out = {ops[0].reg, ops[0].reg, ops[1].reg, ops[2].opBits, ops[3].microOp};
            else if (inst.op == MicroInstrOpcode::OpBinaryRegRegReg)
                out = {ops[0].reg, ops[1].reg, ops[2].reg, ops[3].opBits, ops[4].microOp};
            else if (allowMemory && inst.op == MicroInstrOpcode::OpBinaryRegMem)
                out = {ops[0].reg, ops[0].reg, ops[1].reg, ops[2].opBits, ops[3].microOp, true, ops[4].valueU64};
            else if (allowMemory && inst.op == MicroInstrOpcode::OpBinaryRegRegMem)
                out = {ops[0].reg, ops[1].reg, ops[2].reg, ops[3].opBits, ops[4].microOp, true, ops[5].valueU64};
            else
                return false;
            out.elementBits = out.bits;
            if (out.bits == MicroOpBits::B128 || out.bits == MicroOpBits::B256)
            {
                if (out.memory || inst.op != MicroInstrOpcode::OpBinaryRegRegReg)
                    return false;
                switch (out.op)
                {
                    case MicroOp::VecAddF32:
                        out.op          = MicroOp::FloatAdd;
                        out.elementBits = MicroOpBits::B32;
                        break;
                    case MicroOp::VecAddF64:
                        out.op          = MicroOp::FloatAdd;
                        out.elementBits = MicroOpBits::B64;
                        break;
                    case MicroOp::VecSubF32:
                        out.op          = MicroOp::FloatSubtract;
                        out.elementBits = MicroOpBits::B32;
                        break;
                    case MicroOp::VecSubF64:
                        out.op          = MicroOp::FloatSubtract;
                        out.elementBits = MicroOpBits::B64;
                        break;
                    case MicroOp::VecMulF32:
                        out.op          = MicroOp::FloatMultiply;
                        out.elementBits = MicroOpBits::B32;
                        break;
                    case MicroOp::VecMulF64:
                        out.op          = MicroOp::FloatMultiply;
                        out.elementBits = MicroOpBits::B64;
                        break;
                    default: return false;
                }
            }
            return out.dst.isFloat() && out.left.isFloat() &&
                   (out.memory ? out.right.isAnyInt() || out.right.isInstructionPointer() : out.right.isFloat()) &&
                   (out.elementBits == MicroOpBits::B32 || out.elementBits == MicroOpBits::B64);
        }

        bool tryFuseFloatProduct(Context& ctx, FloatLaneDemand& demand, MicroInstrRef multiplyRef, MicroInstrRef accumulateRef)
        {
            if (ctx.isClaimed(multiplyRef) || ctx.isClaimed(accumulateRef))
                return false;
            FloatBinary multiply;
            FloatBinary accumulate;
            if (!floatBinary(multiply, *ctx.storage->ptr(multiplyRef), *ctx.operands, true) ||
                !floatBinary(accumulate, *ctx.storage->ptr(accumulateRef), *ctx.operands) ||
                multiply.op != MicroOp::FloatMultiply || (accumulate.op != MicroOp::FloatAdd && accumulate.op != MicroOp::FloatSubtract) || multiply.bits != accumulate.bits || multiply.elementBits != accumulate.elementBits)
                return false;

            MicroReg addend;
            if (accumulate.right == multiply.dst)
                addend = accumulate.left;
            else if (accumulate.op == MicroOp::FloatAdd && accumulate.left == multiply.dst)
                addend = accumulate.right;
            else
                return false;
            if (addend == multiply.dst)
                return false;

            const auto        opcode      = multiply.memory ? MicroInstrOpcode::OpTernaryRegRegMem : MicroInstrOpcode::OpTernaryRegRegReg;
            const uint32_t    numOperands = multiply.memory ? 6 : 5;
            MicroInstrOperand fused[6]    = {};
            fused[5].valueU64             = multiply.offset;
            fused[0].reg                  = accumulate.dst;
            fused[3].opBits               = accumulate.bits;
            if (accumulate.dst == addend)
            {
                fused[1].reg     = multiply.left;
                fused[2].reg     = multiply.right;
                fused[4].microOp = accumulate.op == MicroOp::FloatAdd ? MicroOp::FloatAddProduct : MicroOp::FloatSubtractProduct;
            }
            else if (!multiply.memory && (accumulate.dst == multiply.left || accumulate.dst == multiply.right))
            {
                fused[1].reg     = accumulate.dst == multiply.left ? multiply.right : multiply.left;
                fused[2].reg     = addend;
                fused[4].microOp = accumulate.op == MicroOp::FloatAdd ? MicroOp::FloatProductAdd : MicroOp::FloatProductSubtractFrom;
            }
            else
                return false;

            if (multiply.bits == MicroOpBits::B128 || multiply.bits == MicroOpBits::B256)
            {
                // Contraction can change which NaN payload wins. Keep packed
                // expressions with observable NaNs in their original form.
                if (!ctx.builder->backendBuildCfg().math.noNaN)
                    return false;
                const bool wide = multiply.elementBits == MicroOpBits::B64;
                switch (fused[4].microOp)
                {
                    case MicroOp::FloatAddProduct: fused[4].microOp = wide ? MicroOp::VecAddProductF64 : MicroOp::VecAddProductF32; break;
                    case MicroOp::FloatSubtractProduct: fused[4].microOp = wide ? MicroOp::VecSubtractProductF64 : MicroOp::VecSubtractProductF32; break;
                    case MicroOp::FloatProductAdd: fused[4].microOp = wide ? MicroOp::VecProductAddF64 : MicroOp::VecProductAddF32; break;
                    case MicroOp::FloatProductSubtractFrom: fused[4].microOp = wide ? MicroOp::VecProductSubtractFromF64 : MicroOp::VecProductSubtractFromF32; break;
                    default: SWC_UNREACHABLE();
                }
            }

            // A distinct product must die in every lane, including lanes retained by
            // later scalar writes. Reusing its register for the final result is safe.
            if (multiply.dst != accumulate.dst && demand.lanes[multiply.dst.index()])
                return false;
            // Scalar binary forms copy upper lanes from their first input. Fused
            // forms retain dst instead, so any different upper source must die.
            const MicroReg upperSource = accumulate.left == multiply.dst ? multiply.left : accumulate.left;
            if (upperSource != accumulate.dst && (demand.lanes[accumulate.dst.index()] & ~FloatLaneDemand::mask(accumulate.bits)))
                return false;
            MicroRelocation* relocation = nullptr;
            if (multiply.memory && !findUniqueMemoryRelocation(ctx, relocation, multiplyRef, multiply.right, accumulateRef))
                return false;
            if (!encoderAcceptsAsIs(ctx, opcode, std::span{fused, numOperands}))
                return false;
            auto before = demand;
            transferFloatLaneDemand(before, ctx, accumulateRef);
            transferFloatLaneDemand(before, ctx, multiplyRef);
            if (multiply.memory)
            {
                // The memory read moves to the accumulation. Reserve every
                // intervening instruction so pending rewrites cannot change it.
                SmallVector<MicroInstrRef, 8> window;
                for (auto it = MicroStorage::Iterator{ctx.storage, multiplyRef};; ++it)
                {
                    window.push_back(it.current);
                    if (it.current == accumulateRef)
                        break;
                }
                if (!ctx.claimAll(window.span()))
                    return false;
            }
            else if (!ctx.claimAll({multiplyRef, accumulateRef}))
                return false;
            if (relocation)
                relocation->instructionRef = accumulateRef;
            demand = before;
            ctx.emitErase(multiplyRef);
            ctx.emitRewrite(accumulateRef, opcode, std::span{fused, numOperands}, true);
            return true;
        }
    }

    namespace
    {
        // A product and the accumulation that consumes it are often separated by the load of
        // the accumulator, which the allocator schedules right before its use: `p = a * b`,
        // `v = [m]`, `v -= p`. The pair still contracts when nothing in between reads or writes
        // the product or writes either factor - the fused form reads the factors where the
        // accumulation stands. Look a few instructions back for such a product. Given `only`,
        // look for the product of that operand, the adjacent instruction included; never take
        // `excluded`, the product a loop recurrence keeps apart.
        using MicroOptimizationLimits::PostRAPeepholeFloatThreeOperand::K_MAX_PRODUCT_GAP;

        bool findSeparatedProduct(Context& ctx, std::span<const MicroInstrRef> refs, uint32_t blockBegin, uint32_t accumulateIndex, uint32_t& outMultiplyIndex, MicroReg only = MicroReg{}, MicroReg excluded = MicroReg{})
        {
            FloatBinary accumulate;
            if (!floatBinary(accumulate, *ctx.storage->ptr(refs[accumulateIndex]), *ctx.operands) ||
                (accumulate.op != MicroOp::FloatAdd && accumulate.op != MicroOp::FloatSubtract))
                return false;

            MicroInstrUseDef useDef;
            for (uint32_t back = only.isValid() ? 1 : 2; back <= K_MAX_PRODUCT_GAP && accumulateIndex >= blockBegin + back; ++back)
            {
                const uint32_t    candidateIndex = accumulateIndex - back;
                const MicroInstr* candidate      = ctx.storage->ptr(refs[candidateIndex]);
                FloatBinary       multiply;
                if (!candidate || ctx.isClaimed(refs[candidateIndex]) || !floatBinary(multiply, *candidate, *ctx.operands, true) ||
                    multiply.op != MicroOp::FloatMultiply || (multiply.dst != accumulate.left && multiply.dst != accumulate.right) ||
                    (only.isValid() && multiply.dst != only) || (excluded.isValid() && multiply.dst == excluded))
                    continue;

                for (uint32_t gap = candidateIndex + 1; gap < accumulateIndex; ++gap)
                {
                    const MicroInstr* inst = ctx.storage->ptr(refs[gap]);
                    if (!inst || ctx.isClaimed(refs[gap]))
                        return false;
                    const auto flags = MicroInstr::info(inst->op).flags;
                    if (flags.has(MicroInstrFlagsE::JumpInstruction) || flags.has(MicroInstrFlagsE::TerminatorInstruction) || flags.has(MicroInstrFlagsE::IsCallInstruction) ||
                        (multiply.memory && flags.has(MicroInstrFlagsE::WritesMemory)))
                        return false;
                    inst->collectUseDef(useDef, *ctx.operands, ctx.encoder);
                    if (std::ranges::find(useDef.uses, multiply.dst) != useDef.uses.end())
                        return false;
                    for (const MicroReg def : useDef.defs)
                    {
                        if (def == multiply.dst || def == multiply.left || def == multiply.right)
                            return false;
                    }
                }

                outMultiplyIndex = candidateIndex;
                return true;
            }

            return false;
        }

        // The allocator often loads the accumulator into the register of a factor that
        // dies at the product, which leaves the pair nothing to contract into: the factor
        // is gone by the accumulation. The product register still holds the other factor,
        // so it can take the whole operation, reading the accumulator from memory, and hand
        // the result over with a move the renamer absorbs.
        //
        //     fmul  a, a, m          vfmadd213  a, m, [b + o]
        //     load  m, [b + o]   ->  mov        m, a
        //     fadd  m, a
        //
        // When the accumulation already writes the product register, the result needs no
        // move, and the reloaded factor disappears with it when nothing reads it later.
        //
        //     fmul  a, m, a
        //     load  m, [b + o]   ->  vfmadd213  a, m, [b + o]
        //     fadd  a, m, a
        bool tryFuseProductIntoReloadedFactor(Context& ctx, FloatLaneDemand& demand, std::span<const MicroInstrRef> refs, uint32_t blockBegin, uint32_t accumulateIndex)
        {
            if (accumulateIndex < blockBegin + 2)
                return false;
            const MicroInstrRef accumulateRef = refs[accumulateIndex];
            const MicroInstrRef loadRef       = refs[accumulateIndex - 1];
            const MicroInstrRef multiplyRef   = refs[accumulateIndex - 2];
            if (ctx.isClaimed(accumulateRef) || ctx.isClaimed(loadRef) || ctx.isClaimed(multiplyRef))
                return false;

            FloatBinary accumulate;
            FloatBinary multiply;
            if (!floatBinary(accumulate, *ctx.storage->ptr(accumulateRef), *ctx.operands) ||
                !floatBinary(multiply, *ctx.storage->ptr(multiplyRef), *ctx.operands) ||
                (accumulate.op != MicroOp::FloatAdd && accumulate.op != MicroOp::FloatSubtract) ||
                accumulate.bits == MicroOpBits::B128 || multiply.op != MicroOp::FloatMultiply || multiply.bits != accumulate.bits)
                return false;

            // [reg, base, opBits, offset]
            const MicroInstr*        load    = ctx.storage->ptr(loadRef);
            const MicroInstrOperand* loadOps = load->ops(*ctx.operands);
            if (load->op != MicroInstrOpcode::LoadRegMem || loadOps[2].opBits != accumulate.bits || !loadOps[1].reg.isAnyInt())
                return false;
            const MicroReg factor  = loadOps[0].reg;
            const MicroReg product = multiply.dst;
            if (!factor.isFloat() || factor == product ||
                !((multiply.left == product && multiply.right == factor) || (multiply.left == factor && multiply.right == product)))
                return false;

            MicroOp fusedOp;
            if (accumulate.dst != factor && accumulate.dst != product)
                return false;
            if (accumulate.left == factor && accumulate.right == product)
                fusedOp = accumulate.op == MicroOp::FloatAdd ? MicroOp::FloatProductAdd : MicroOp::FloatProductSubtractFrom;
            else if (accumulate.op == MicroOp::FloatAdd && accumulate.left == product && accumulate.right == factor)
                fusedOp = MicroOp::FloatProductAdd;
            else
                return false;

            // The product register now ends holding the result. Handing it to the factor gives
            // the accumulator the product register's upper lanes instead of the load's zeros;
            // keeping it in place leaves the factor without the reloaded value.
            const bool    intoProduct = accumulate.dst == product;
            const uint8_t upperLanes  = ~FloatLaneDemand::mask(accumulate.bits);
            if (intoProduct ? (demand.lanes[factor.index()] || (demand.lanes[product.index()] & upperLanes))
                            : (demand.lanes[product.index()] || (demand.lanes[factor.index()] & upperLanes)))
                return false;

            MicroInstrOperand fused[6] = {};
            fused[0].reg               = product;
            fused[1].reg               = factor;
            fused[2].reg               = loadOps[1].reg;
            fused[3].opBits            = accumulate.bits;
            fused[4].microOp           = fusedOp;
            fused[5].valueU64          = loadOps[3].valueU64;
            MicroInstrOperand copy[3]  = {};
            copy[0].reg                = factor;
            copy[1].reg                = product;
            copy[2].opBits             = MicroOpBits::B128;
            if (!encoderAcceptsAsIs(ctx, MicroInstrOpcode::OpTernaryRegRegMem, fused) ||
                (!intoProduct && !encoderAcceptsAsIs(ctx, MicroInstrOpcode::LoadRegReg, copy)))
                return false;
            if (!ctx.claimAll({multiplyRef, loadRef, accumulateRef}))
                return false;

            transferFloatLaneDemand(demand, ctx, accumulateRef);
            transferFloatLaneDemand(demand, ctx, loadRef);
            transferFloatLaneDemand(demand, ctx, multiplyRef);
            ctx.emitErase(multiplyRef);
            ctx.emitRewrite(loadRef, MicroInstrOpcode::OpTernaryRegRegMem, fused, true);
            if (intoProduct)
                ctx.emitErase(accumulateRef);
            else
                ctx.emitRewrite(accumulateRef, MicroInstrOpcode::LoadRegReg, copy, true);
            return true;
        }

        // A product with a register of its own can lose its accumulation the same way: the
        // allocator loads the accumulator into a factor that dies at the product. The product
        // register is free before the product, so it takes the load and the whole operation,
        // and a move hands the result over. Any load form works, an indexed one included,
        // because the fused form reads only registers.
        //
        //     fmul  p, a, b          load        p, [m]
        //     load  a, [m]       ->  vfmadd231   p, a, b
        //     fadd  a, p             mov         a, p
        //
        // When the addition writes the product register, the result is already where it
        // belongs, and the load disappears from the accumulator register when nothing reads
        // it later. That register may be of its own or a factor, which then keeps the value
        // the fused operation reads.
        //
        //     fmul  p, a, b          load        p, [m]
        //     load  v, [m]       ->  vfmadd231   p, a, b
        //     fadd  p, v, p
        bool tryFuseProductIntoItsOwnRegister(Context& ctx, FloatLaneDemand& demand, std::span<const MicroInstrRef> refs, uint32_t blockBegin, uint32_t accumulateIndex)
        {
            if (accumulateIndex < blockBegin + 2)
                return false;
            const MicroInstrRef accumulateRef = refs[accumulateIndex];
            const MicroInstrRef loadRef       = refs[accumulateIndex - 1];
            const MicroInstrRef multiplyRef   = refs[accumulateIndex - 2];
            if (ctx.isClaimed(accumulateRef) || ctx.isClaimed(loadRef) || ctx.isClaimed(multiplyRef))
                return false;

            FloatBinary accumulate;
            FloatBinary multiply;
            if (!floatBinary(accumulate, *ctx.storage->ptr(accumulateRef), *ctx.operands) ||
                !floatBinary(multiply, *ctx.storage->ptr(multiplyRef), *ctx.operands) ||
                (accumulate.op != MicroOp::FloatAdd && accumulate.op != MicroOp::FloatSubtract) ||
                accumulate.bits == MicroOpBits::B128 || multiply.op != MicroOp::FloatMultiply || multiply.bits != accumulate.bits)
                return false;
            const MicroReg product = multiply.dst;
            if (product == multiply.left || product == multiply.right)
                return false;

            // [reg, base, opBits, offset] or [reg, base, index, dstBits, srcBits, scale, disp]
            const MicroInstr*        load    = ctx.storage->ptr(loadRef);
            const MicroInstrOperand* loadOps = load->ops(*ctx.operands);
            if (load->op == MicroInstrOpcode::LoadRegMem)
            {
                if (loadOps[2].opBits != accumulate.bits || !loadOps[1].reg.isAnyInt())
                    return false;
            }
            else if (load->op == MicroInstrOpcode::LoadAmcRegMem)
            {
                if (loadOps[3].opBits != accumulate.bits || loadOps[4].opBits != accumulate.bits || !loadOps[1].reg.isAnyInt() || !loadOps[2].reg.isAnyInt())
                    return false;
            }
            else
                return false;
            const MicroReg factor = loadOps[0].reg;
            if (!factor.isFloat() || factor == product)
                return false;
            const bool    intoProduct = accumulate.dst == product;
            const uint8_t upperLanes  = ~FloatLaneDemand::mask(accumulate.bits);

            MicroOp fusedOp;
            if (!intoProduct && (accumulate.dst != factor || (factor != multiply.left && factor != multiply.right)))
                return false;
            if (accumulate.left == factor && accumulate.right == product)
                fusedOp = accumulate.op == MicroOp::FloatAdd ? MicroOp::FloatAddProduct : MicroOp::FloatSubtractProduct;
            else if (accumulate.op == MicroOp::FloatAdd && accumulate.left == product && accumulate.right == factor)
                fusedOp = MicroOp::FloatAddProduct;
            else
                return false;

            // The product register must die, and the move gives the accumulator the zeroed upper
            // lanes of the load whatever the addition would have kept. Ending in the product
            // register instead, the accumulator register must die, and the result keeps the
            // load's zeroed upper lanes where the addition took them from the product.
            if (intoProduct ? (demand.lanes[factor.index()] || (accumulate.left == product && (demand.lanes[product.index()] & upperLanes)))
                            : (demand.lanes[product.index()] || (demand.lanes[factor.index()] & upperLanes)))
                return false;

            MicroInstrOperand moved[7] = {};
            const uint32_t    numLoad  = load->op == MicroInstrOpcode::LoadRegMem ? 4 : 7;
            for (uint32_t k = 0; k < numLoad; ++k)
                moved[k] = loadOps[k];
            moved[0].reg               = product;
            MicroInstrOperand fused[5] = {};
            fused[0].reg               = product;
            fused[1].reg               = multiply.left;
            fused[2].reg               = multiply.right;
            fused[3].opBits            = accumulate.bits;
            fused[4].microOp           = fusedOp;
            MicroInstrOperand copy[3]  = {};
            copy[0].reg                = factor;
            copy[1].reg                = product;
            copy[2].opBits             = MicroOpBits::B128;
            if (!encoderAcceptsAsIs(ctx, load->op, std::span{moved, numLoad}) ||
                !encoderAcceptsAsIs(ctx, MicroInstrOpcode::OpTernaryRegRegReg, fused) ||
                (!intoProduct && !encoderAcceptsAsIs(ctx, MicroInstrOpcode::LoadRegReg, copy)))
                return false;
            if (!ctx.claimAll({multiplyRef, loadRef, accumulateRef}))
                return false;

            transferFloatLaneDemand(demand, ctx, accumulateRef);
            transferFloatLaneDemand(demand, ctx, loadRef);
            transferFloatLaneDemand(demand, ctx, multiplyRef);
            const MicroInstrOpcode loadOp = load->op;
            ctx.emitRewrite(multiplyRef, loadOp, std::span{moved, numLoad}, true);
            ctx.emitRewrite(loadRef, MicroInstrOpcode::OpTernaryRegRegReg, fused, true);
            if (intoProduct)
                ctx.emitErase(accumulateRef);
            else
                ctx.emitRewrite(accumulateRef, MicroInstrOpcode::LoadRegReg, copy, true);
            return true;
        }
    }

    namespace
    {
        // A fused multiply-add puts its whole latency on the addend, while a separate
        // multiplication runs ahead of the addition it feeds. On a scalar accumulator carried
        // around a single-block loop, `acc += a * b` therefore costs one addition per iteration
        // unfused and one FMA fused, which most x64 cores make twice as long. The product only
        // shortens the chain when it depends on the recurrence itself. Mark the in-place
        // accumulations of such a block whose accumulator is carried from an earlier iteration
        // and whose other operand, the product, is computed from values of this iteration only.
        //
        // The same sets tell which product of `a * b + c * d` lies on a recurrence: the one
        // computed from a carried register that the sum flows back into, directly or through
        // other carried registers. Fusing it takes its multiplication off the cycle. And when
        // only one addend of a sum is computed from such a register, the product in the other
        // addend stays separate even when the first is no product: in
        // `(acc.x * x + acc.y * y) + acc.z * z`, fusing `acc.z * z` into the outer sum would put
        // a second FMA on the `acc.x` cycle where an addition suffices.
        class LoopCarriedAccumulations
        {
        public:
            void build(Context& ctx, const FloatLaneAnalysis& analysis, uint32_t begin, uint32_t end)
            {
                begin_ = begin;
                split_.assign(end - begin, 0);
                sources_.clear();
                sinks_.clear();
                leftSources_.assign(end - begin, 0);
                rightSources_.assign(end - begin, 0);
                const auto& backEdge = analysis.cfg->successors(end - 1);
                if (std::ranges::find(backEdge, begin) == backEdge.end())
                    return;

                // Every float register the body writes enters the iteration with the value of
                // the previous one. Each register holds the set of those entering values it is
                // computed from.
                uint32_t written = 0;
                for (uint32_t i = begin; i < end; ++i)
                {
                    const MicroInstr* inst = ctx.storage->ptr(analysis.refs[i]);
                    if (!inst || MicroInstr::info(inst->op).flags.has(MicroInstrFlagsE::IsCallInstruction))
                        return;
                    inst->collectUseDef(useDef_, *ctx.operands, ctx.encoder);
                    for (const MicroReg def : useDef_.defs)
                    {
                        if (def.isFloat() && def.index() < K_FLOAT_SLOTS)
                            written |= 1u << def.index();
                    }
                }
                std::array<uint32_t, K_SLOTS> sources{};
                for (uint32_t slot = 0; slot < K_FLOAT_SLOTS; ++slot)
                    sources[slot] = written & (1u << slot);

                // A register depends on the recurrence when any value it is computed from does.
                sources_.assign(end - begin, 0);
                for (uint32_t i = begin; i < end; ++i)
                {
                    const MicroInstr* inst = ctx.storage->ptr(analysis.refs[i]);
                    FloatBinary       accumulate;
                    if (floatBinary(accumulate, *inst, *ctx.operands) && accumulate.bits != MicroOpBits::B128 &&
                        (accumulate.op == MicroOp::FloatAdd || accumulate.op == MicroOp::FloatSubtract))
                    {
                        leftSources_[i - begin]  = sourcesOf(sources, accumulate.left);
                        rightSources_[i - begin] = sourcesOf(sources, accumulate.right);
                        const bool leftCarried   = leftSources_[i - begin] != 0;
                        const bool rightCarried  = rightSources_[i - begin] != 0;
                        if (accumulate.dst == accumulate.left && leftCarried && !rightCarried)
                            split_[i - begin] = K_PRODUCT_RIGHT;
                        else if (accumulate.op == MicroOp::FloatAdd && accumulate.dst == accumulate.right && rightCarried && !leftCarried)
                            split_[i - begin] = K_PRODUCT_LEFT;
                    }

                    inst->collectUseDef(useDef_, *ctx.operands, ctx.encoder);
                    uint32_t depends = 0;
                    for (const MicroReg use : useDef_.uses)
                        depends |= sourcesOf(sources, use);
                    sources_[i - begin] = depends;
                    for (const MicroReg def : useDef_.defs)
                    {
                        if (const uint32_t slot = slotOf(def); slot < K_SLOTS)
                            sources[slot] = depends;
                    }
                }

                // The carried registers whose next value each result flows into, walking back
                // from the end of the iteration.
                std::array<uint32_t, K_SLOTS> sinks{};
                for (uint32_t slot = 0; slot < K_FLOAT_SLOTS; ++slot)
                    sinks[slot] = written & (1u << slot);
                sinks_.assign(end - begin, 0);
                for (uint32_t i = end; i > begin;)
                {
                    const MicroInstr* inst = ctx.storage->ptr(analysis.refs[--i]);
                    inst->collectUseDef(useDef_, *ctx.operands, ctx.encoder);
                    uint32_t flows = 0;
                    for (const MicroReg def : useDef_.defs)
                    {
                        if (const uint32_t slot = slotOf(def); slot < K_SLOTS)
                        {
                            flows |= sinks[slot];
                            sinks[slot] = 0;
                        }
                    }
                    sinks_[i - begin] = flows;
                    for (const MicroReg use : useDef_.uses)
                    {
                        if (const uint32_t slot = slotOf(use); slot < K_SLOTS)
                            sinks[slot] |= flows;
                    }
                }

                // A value flowing into a carried register reaches, over the next iterations,
                // every carried register computed from it.
                for (uint32_t slot = 0; slot < K_FLOAT_SLOTS; ++slot)
                {
                    reaches_[slot] = 1u << slot;
                    for (uint32_t other = 0; other < K_FLOAT_SLOTS; ++other)
                    {
                        if (sources[other] & (1u << slot))
                            reaches_[slot] |= 1u << other;
                    }
                }
                for (bool changed = true; changed;)
                {
                    changed = false;
                    for (uint32_t slot = 0; slot < K_FLOAT_SLOTS; ++slot)
                    {
                        uint32_t closure = reaches_[slot];
                        for (uint32_t other = 0; other < K_FLOAT_SLOTS; ++other)
                        {
                            if (reaches_[slot] & (1u << other))
                                closure |= reaches_[other];
                        }
                        changed        = changed || closure != reaches_[slot];
                        reaches_[slot] = closure;
                    }
                }

                // Of a sum whose one addend only is computed from a register the sum feeds
                // again, keep the other addend's product apart.
                for (uint32_t i = begin; i < end; ++i)
                {
                    if (split_[i - begin])
                        continue;
                    const uint32_t reached = reachedBy(i);
                    const bool     left    = (leftSources_[i - begin] & reached) != 0;
                    const bool     right   = (rightSources_[i - begin] & reached) != 0;
                    if (left && !right)
                        split_[i - begin] = K_PRODUCT_RIGHT;
                    else if (right && !left)
                        split_[i - begin] = K_PRODUCT_LEFT;
                }
            }

            // The operand of the accumulation at `accumulateIndex` whose product, contracted,
            // would lengthen the loop recurrence; invalid when there is none.
            MicroReg keptProduct(Context& ctx, std::span<const MicroInstrRef> refs, uint32_t accumulateIndex) const
            {
                if (accumulateIndex < begin_ || accumulateIndex - begin_ >= split_.size() || !split_[accumulateIndex - begin_])
                    return MicroReg{};
                FloatBinary accumulate;
                if (!floatBinary(accumulate, *ctx.storage->ptr(refs[accumulateIndex]), *ctx.operands))
                    return MicroReg{};
                return split_[accumulateIndex - begin_] == K_PRODUCT_RIGHT ? accumulate.right : accumulate.left;
            }

            bool tracksRecurrences() const { return !sinks_.empty(); }

            // Whether the product at `multiplyIndex` is computed from a carried value that the
            // sum at `accumulateIndex` feeds again in a later iteration.
            bool closesRecurrence(uint32_t multiplyIndex, uint32_t accumulateIndex) const
            {
                if (multiplyIndex < begin_ || accumulateIndex < begin_ || accumulateIndex - begin_ >= sinks_.size())
                    return false;
                return (sources_[multiplyIndex - begin_] & reachedBy(accumulateIndex)) != 0;
            }

        private:
            // The carried registers the result of the instruction at `index` reaches over the
            // next iterations.
            uint32_t reachedBy(uint32_t index) const
            {
                uint32_t reached = 0;
                for (uint32_t slot = 0; slot < K_FLOAT_SLOTS; ++slot)
                {
                    if (sinks_[index - begin_] & (1u << slot))
                        reached |= reaches_[slot];
                }
                return reached;
            }

            static constexpr uint32_t K_FLOAT_SLOTS   = 32;
            static constexpr uint32_t K_SLOTS         = 64;
            static constexpr uint8_t  K_PRODUCT_LEFT  = 1;
            static constexpr uint8_t  K_PRODUCT_RIGHT = 2;

            static uint32_t slotOf(MicroReg reg)
            {
                if (reg.isFloat() && reg.index() < K_FLOAT_SLOTS)
                    return reg.index();
                if (reg.isInt() && reg.index() < K_SLOTS - K_FLOAT_SLOTS)
                    return K_FLOAT_SLOTS + reg.index();
                return K_SLOTS;
            }

            static uint32_t sourcesOf(const std::array<uint32_t, K_SLOTS>& sources, MicroReg reg)
            {
                const uint32_t slot = slotOf(reg);
                return slot < K_SLOTS ? sources[slot] : 0;
            }

            MicroInstrUseDef                    useDef_;
            std::vector<uint8_t>                split_;
            std::vector<uint32_t>               sources_;
            std::vector<uint32_t>               sinks_;
            std::vector<uint32_t>               leftSources_;
            std::vector<uint32_t>               rightSources_;
            std::array<uint32_t, K_FLOAT_SLOTS> reaches_{};
            uint32_t                            begin_ = 0;
        };

        bool keepsRecurrenceShort(Context& ctx, const LoopCarriedAccumulations& loop, std::span<const MicroInstrRef> refs, uint32_t multiplyIndex, uint32_t accumulateIndex)
        {
            FloatBinary multiply;
            if (!floatBinary(multiply, *ctx.storage->ptr(refs[multiplyIndex]), *ctx.operands, true) || multiply.op != MicroOp::FloatMultiply)
                return false;
            return multiply.dst == loop.keptProduct(ctx, refs, accumulateIndex);
        }

        // In `a * b + c * d`, the walk contracts whichever product its patterns reach first.
        // When only one of the two closes a loop recurrence through the sum, name that one,
        // so the multiplication left separate runs ahead of the cycle instead of on it.
        bool findRecurrenceProduct(Context& ctx, const LoopCarriedAccumulations& loop, std::span<const MicroInstrRef> refs, uint32_t blockBegin, uint32_t accumulateIndex, uint32_t& outMultiplyIndex)
        {
            FloatBinary accumulate;
            if (!loop.tracksRecurrences() || !floatBinary(accumulate, *ctx.storage->ptr(refs[accumulateIndex]), *ctx.operands) ||
                accumulate.op != MicroOp::FloatAdd || accumulate.memory || accumulate.left == accumulate.right)
                return false;
            uint32_t leftIndex  = 0;
            uint32_t rightIndex = 0;
            if (!findSeparatedProduct(ctx, refs, blockBegin, accumulateIndex, leftIndex, accumulate.left) ||
                !findSeparatedProduct(ctx, refs, blockBegin, accumulateIndex, rightIndex, accumulate.right))
                return false;
            const bool leftOnCycle  = loop.closesRecurrence(leftIndex, accumulateIndex);
            const bool rightOnCycle = loop.closesRecurrence(rightIndex, accumulateIndex);
            if (leftOnCycle == rightOnCycle)
                return false;
            outMultiplyIndex = leftOnCycle ? leftIndex : rightIndex;
            return true;
        }
    }

    // MOVSS/MOVSD retain the old destination's upper lanes. A complete copy
    // removes that dependency whenever no reachable consumer needs those lanes.
    // Solve demands over straight-line blocks so a scalar use beyond a branch
    // does not make all four lanes live. The same proof permits contraction when
    // the product is dead in every lane and the floating policy allows FMA.
    // The lane proof also removes dead clears and in-place shuffles that leave
    // every observed lane unchanged.
    // Pending rewrites stay opaque.
    void optimizeFloatInstructions(Context& ctx, bool eraseClears)
    {
        if (!ctx.builder)
            return;
        const auto& cfg = ctx.builder->controlFlowGraph();
        if (!cfg.supportsDeadCodeLiveness() || cfg.hasUnsupportedControlFlowForCfgLiveness())
            return;
        const bool allowFusion = !eraseClears && ctx.encoder && ctx.encoder->supportsFusedFloatMultiplyAdd() && ctx.builder->backendBuildCfg().math.fma;
        const auto refs        = cfg.instructionRefs();
        bool       candidate   = false;
        for (const auto ref : refs)
        {
            const auto* inst = ctx.storage->ptr(ref);
            if (ctx.isClaimed(ref))
                continue;
            const auto* ops = inst->ops(*ctx.operands);
            if (eraseClears && inst->op == MicroInstrOpcode::ClearReg && ops && ops[0].reg.isFloat())
            {
                candidate = true;
                break;
            }
            if (eraseClears && inst->op == MicroInstrOpcode::VecShuffleRegRegImm && ops && ops[0].reg == ops[1].reg && ops[2].opBits == MicroOpBits::B128)
            {
                candidate = true;
                break;
            }
            FloatBinary binary;
            if (allowFusion && floatBinary(binary, *inst, *ctx.operands) && (binary.op == MicroOp::FloatAdd || binary.op == MicroOp::FloatSubtract))
            {
                candidate = true;
                break;
            }
            if (eraseClears || inst->op != MicroInstrOpcode::LoadRegReg)
                continue;
            if (ops[0].reg.isFloat() && ops[1].reg.isFloat() && ops[0].reg != ops[1].reg &&
                (ops[2].opBits == MicroOpBits::B32 || ops[2].opBits == MicroOpBits::B64))
            {
                candidate = true;
                break;
            }
        }
        if (!candidate)
            return;

        thread_local FloatLaneAnalysis analysis;
        if (!analysis.build(ctx))
            return;

        thread_local LoopCarriedAccumulations loop;
        // Claims made before the walk are rewrites of unknown shape; only the walk's own count.
        std::vector<uint8_t> claimedBefore(ctx.storage->slotCount(), 0);
        for (const auto ref : refs)
            claimedBefore[ref.get()] = ctx.isClaimed(ref);
        for (const auto& block : analysis.blocks)
        {
            auto demand = analysis.outputDemand(block);
            if (allowFusion)
                loop.build(ctx, analysis, block.begin, block.end);
            for (uint32_t i = block.end; i > block.begin;)
            {
                const auto  ref  = refs[--i];
                const auto* inst = ctx.storage->ptr(ref);
                const auto* ops  = inst->ops(*ctx.operands);

                uint32_t recurrenceIndex = 0;
                if (allowFusion && findRecurrenceProduct(ctx, loop, refs, block.begin, i, recurrenceIndex) &&
                    !keepsRecurrenceShort(ctx, loop, refs, recurrenceIndex, i) && tryFuseFloatProduct(ctx, demand, refs[recurrenceIndex], ref))
                {
                    // As for a separated product, the instructions in between are walked next.
                    if (recurrenceIndex == i - 1)
                        --i;
                    continue;
                }
                if (allowFusion && i > block.begin && !keepsRecurrenceShort(ctx, loop, refs, i - 1, i) && tryFuseFloatProduct(ctx, demand, refs[i - 1], ref))
                {
                    --i;
                    continue;
                }
                // The instructions between a separated product and its accumulation stay in
                // place and are walked next; the claimed product is erased.
                uint32_t multiplyIndex = 0;
                if (allowFusion && findSeparatedProduct(ctx, refs, block.begin, i, multiplyIndex, MicroReg{}, loop.keptProduct(ctx, refs, i)) &&
                    !keepsRecurrenceShort(ctx, loop, refs, multiplyIndex, i) && tryFuseFloatProduct(ctx, demand, refs[multiplyIndex], ref))
                    continue;
                if (allowFusion && tryFuseProductIntoReloadedFactor(ctx, demand, refs, block.begin, i))
                {
                    i -= 2;
                    continue;
                }
                if (allowFusion && tryFuseProductIntoItsOwnRegister(ctx, demand, refs, block.begin, i))
                {
                    i -= 2;
                    continue;
                }
                if (eraseClears && inst->op == MicroInstrOpcode::ClearReg && !ctx.isClaimed(ref) && ops[0].reg.isFloat() &&
                    !demand.lanes[ops[0].reg.index()] && ctx.claimAll({ref}))
                {
                    ctx.emitErase(ref);
                    continue;
                }
                if (eraseClears && inst->op == MicroInstrOpcode::VecShuffleRegRegImm && !ctx.isClaimed(ref) &&
                    ops[0].reg == ops[1].reg && ops[0].reg.isFloat() && ops[2].opBits == MicroOpBits::B128)
                {
                    const uint8_t needed   = demand.lanes[ops[0].reg.index()];
                    bool          identity = true;
                    for (uint32_t lane = 0; lane < 4; ++lane)
                        if ((needed & (1u << lane)) && ((ops[3].valueU64 >> (lane * 2)) & 3) != lane)
                            identity = false;
                    if (identity && ctx.claimAll({ref}))
                    {
                        // The demand before the erased shuffle is identical.
                        ctx.emitErase(ref);
                        continue;
                    }
                }
                bool widen = false;
                if (!eraseClears && inst->op == MicroInstrOpcode::LoadRegReg && !ctx.isClaimed(ref) &&
                    ops[0].reg.isFloat() && ops[1].reg.isFloat() && ops[0].reg != ops[1].reg &&
                    (ops[2].opBits == MicroOpBits::B32 || ops[2].opBits == MicroOpBits::B64))
                    widen = !(demand.lanes[ops[0].reg.index()] & ~FloatLaneDemand::mask(ops[2].opBits));
                g_walkOwnClaim = ctx.isClaimed(ref) && !claimedBefore[ref.get()];
                transferFloatLaneDemand(demand, ctx, ref);
                g_walkOwnClaim = false;
                if (widen && ctx.claimAll({ref}))
                {
                    MicroInstrOperand wide[3] = {ops[0], ops[1], ops[2]};
                    wide[2].opBits            = MicroOpBits::B128;
                    ctx.emitRewrite(ref, inst->op, wide);
                    // The walk goes backwards over the instructions as they were. A widened copy
                    // writes every lane, so nothing before it is observed through the lanes the
                    // narrow copy kept. Without this the demand a narrow copy passes up hides the
                    // widening of the copy before it until the next sweep, and a run of such
                    // copies settles one per sweep.
                    demand.clear(ops[0].reg);
                }
            }
        }
    }

    // A retained integer copy need not sit on the floating consumer's path:
    // load float first, then capture its unchanged bits in the integer cache.
    // Both values and the memory access stay in place; the immediate consumer
    // can start without waiting for a general-register-to-XMM transfer.
    bool tryLoadIntoFirstFloatConsumer(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.encoder)
            return false;
        const auto* load = inst.ops(*ctx.operands);
        if (!load || !load[0].reg.isInt() || ctx.isPrivateFrameBase(load[0].reg) ||
            (load[2].opBits != MicroOpBits::B32 && load[2].opBits != MicroOpBits::B64))
            return false;
        const auto  copyRef  = ctx.nextRef(ref);
        const auto* copyInst = ctx.instruction(copyRef);
        const auto* copy     = copyInst ? copyInst->ops(*ctx.operands) : nullptr;
        if (!copyInst || copyInst->op != MicroInstrOpcode::LoadRegReg || !copy ||
            !copy[0].reg.isFloat() || copy[1].reg != load[0].reg || copy[2].opBits != load[2].opBits)
            return false;
        const auto  consumerRef = ctx.nextRef(copyRef);
        const auto* consumer    = ctx.instruction(consumerRef);
        if (!consumer || ctx.isClaimed(consumerRef) ||
            (consumer->op != MicroInstrOpcode::OpBinaryRegReg && consumer->op != MicroInstrOpcode::OpBinaryRegMem &&
             consumer->op != MicroInstrOpcode::OpBinaryRegRegReg && consumer->op != MicroInstrOpcode::CmpRegReg))
            return false;
        const auto useDef = consumer->collectUseDef(*ctx.operands, ctx.encoder);
        if (std::ranges::find(useDef.uses, copy[0].reg) == useDef.uses.end() ||
            std::ranges::find(useDef.uses, load[0].reg) != useDef.uses.end())
            return false;

        MicroInstrOperand directLoad[4]   = {load[0], load[1], load[2], load[3]};
        directLoad[0].reg                 = copy[0].reg;
        MicroInstrOperand retainedCopy[3] = {copy[0], copy[1], copy[2]};
        retainedCopy[0].reg               = load[0].reg;
        retainedCopy[1].reg               = copy[0].reg;
        MicroConformanceIssue issue;
        if (ctx.encoder->queryConformanceIssue(issue, inst, directLoad) ||
            ctx.encoder->queryConformanceIssue(issue, *copyInst, retainedCopy) || !ctx.claimAll({ref, copyRef}))
            return false;
        ctx.emitRewrite(ref, inst.op, directLoad);
        ctx.emitRewrite(copyRef, copyInst->op, retainedCopy);
        return true;
    }

    bool tryFoldLoadIntoTest(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.encoder)
            return false;
        const auto* load = inst.ops(*ctx.operands);
        if (!load || !load[0].reg.isInt() ||
            (!load[1].reg.isInt() && !load[1].reg.isInstructionPointer()) ||
            ctx.isPrivateFrameBase(load[0].reg))
            return false;
        const MicroInstrRef testRef = ctx.nextRef(ref);
        const MicroInstr*   test    = ctx.instruction(testRef);
        if (!test || (test->op != MicroInstrOpcode::TestRegImm && test->op != MicroInstrOpcode::TestRegReg))
            return false;
        const auto* testOps = test->ops(*ctx.operands);
        const bool  regTest = test->op == MicroInstrOpcode::TestRegReg;
        if (!testOps)
            return false;
        const MicroOpBits testBits = regTest ? testOps[2].opBits : testOps[1].opBits;
        if (testOps[0].reg != load[0].reg ||
            (regTest && (!testOps[1].reg.isInt() || testOps[1].reg == load[0].reg)) ||
            getNumBits(testBits) > getNumBits(load[2].opBits) ||
            !ctx.isRegDeadAfter(load[0].reg, ctx.instructionIndex + 1))
            return false;

        MicroInstrOperand rewritten[4] = {};
        if (regTest)
        {
            rewritten[0] = load[1];
            rewritten[1] = testOps[1];
            rewritten[2] = testOps[2];
            rewritten[3] = load[3];
        }
        else
        {
            rewritten[0] = load[1];
            rewritten[1] = testOps[1];
            rewritten[2] = load[3];
            rewritten[3] = testOps[2];
        }
        MicroInstr probe  = *test;
        probe.op          = regTest ? MicroInstrOpcode::TestMemReg : MicroInstrOpcode::TestMemImm;
        probe.numOperands = 4;
        MicroConformanceIssue issue;
        if (ctx.encoder->queryConformanceIssue(issue, probe, rewritten) || !ctx.claimAll({ref, testRef}))
            return false;
        ctx.emitRewrite(ref, probe.op, rewritten);
        ctx.emitErase(testRef);
        return true;
    }

    static bool tryShareLoadWithNarrowExtract(Context& ctx, MicroInstrRef firstRef, const MicroInstrOperand* first)
    {
        const auto result = first[0].reg;
        const auto base   = first[1].reg;
        if (result == base)
            return false;

        const MicroInstrRef extractRef = ctx.nextRef(firstRef);
        const auto*         extract    = ctx.instruction(extractRef);
        if (!extract || extract->op != MicroInstrOpcode::LoadZeroExtRegReg || ctx.isClaimed(extractRef))
            return false;

        const auto* extension = extract->ops(*ctx.operands);
        if (extension[0].reg != result || extension[1].reg != result ||
            getNumBits(extension[3].opBits) >= getNumBits(first[2].opBits))
            return false;

        using MicroOptimizationLimits::PostRAPeepholeFloatThreeOperand::K_MEMORY_DESTINATION_SCAN;
        SmallVector<MicroInstrRef, K_MEMORY_DESTINATION_SCAN + 2> proof{firstRef, extractRef};
        auto                                                      it = MicroStorage::Iterator{ctx.storage, extractRef};
        ++it;
        for (uint32_t step = 0; step < K_MEMORY_DESTINATION_SCAN && it.current.isValid(); ++step, ++it)
        {
            const MicroInstrRef ref  = it.current;
            const auto&         inst = *it;
            if (ctx.isClaimed(ref))
                return false;

            if (inst.op == MicroInstrOpcode::LoadRegMem)
            {
                const auto* reload = inst.ops(*ctx.operands);
                const auto  wide   = reload[0].reg;
                if (!wide.isInt() || wide == result || wide == base || ctx.isPrivateFrameBase(wide) ||
                    reload[1].reg != base || reload[2].opBits != first[2].opBits || reload[3].valueU64 != first[3].valueU64)
                    return false;

                for (const auto between : proof.span().subspan(2))
                    if (regTouch(ctx, *ctx.instruction(between), wide).any())
                        return false;

                const std::array<MicroInstrOperand, 4> rewritten = {extension[0], reload[0], extension[2], extension[3]};
                proof.push_back(ref);
                if (!encoderAcceptsAsIs(ctx, extract->op, rewritten) || !ctx.claimAll(proof.span()))
                    return false;

                // Keep the original full-width access, which can forward from
                // a recent store. The extract and the second reader share it.
                ctx.emitRewrite(firstRef, inst.op, std::span{reload, 4});
                ctx.emitRewrite(extractRef, extract->op, rewritten);
                ctx.emitErase(ref);
                return true;
            }

            const auto flags = MicroInstr::info(inst.op).flags;
            if (inst.op == MicroInstrOpcode::Label || flags.has(MicroInstrFlagsE::JumpInstruction) ||
                flags.has(MicroInstrFlagsE::TerminatorInstruction) || flags.has(MicroInstrFlagsE::IsCallInstruction) ||
                flags.has(MicroInstrFlagsE::WritesMemory) || MicroPassHelpers::instructionReadsMemory(inst) ||
                regTouch(ctx, inst, base).def)
                return false;
            proof.push_back(ref);
        }
        return false;
    }

    bool tryFoldLoadIntoNarrowExtract(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.encoder)
            return false;
        const auto* load = inst.ops(*ctx.operands);
        if (!load || !load[0].reg.isInt() || !load[1].reg.isInt() ||
            load[1].reg.isInstructionPointer() || ctx.isPrivateFrameBase(load[0].reg) ||
            (load[2].opBits != MicroOpBits::B32 && load[2].opBits != MicroOpBits::B64))
            return false;

        if (tryShareLoadWithNarrowExtract(ctx, ref, load))
            return true;

        auto scanIt = MicroStorage::Iterator{ctx.storage, ref};
        ++scanIt;
        MicroInstrRef     extRef    = scanIt.current;
        const MicroInstr* ext       = extRef.isValid() ? &*scanIt : nullptr;
        MicroInstrRef     shiftRef  = MicroInstrRef::invalid();
        uint64_t          shiftBits = 0;
        uint32_t          extIndex  = ctx.instructionIndex + 1;
        if (ext && ext->op == MicroInstrOpcode::OpBinaryRegImm)
        {
            const auto* shift = ext->ops(*ctx.operands);
            if (!shift || shift[0].reg != load[0].reg || shift[2].microOp != MicroOp::ShiftRight ||
                shift[3].hasWideImmediateValue() || shift[3].valueU64 >= getNumBits(shift[1].opBits) ||
                (shift[3].valueU64 & 7) != 0)
                return false;
            shiftBits = shift[3].valueU64;
            shiftRef  = extRef;
            ++scanIt;
            extRef = scanIt.current;
            ext    = extRef.isValid() ? &*scanIt : nullptr;
            ++extIndex;
        }
        if (!ext || ext->op != MicroInstrOpcode::LoadZeroExtRegReg)
            return false;
        const auto* narrow = ext->ops(*ctx.operands);
        if (!narrow || narrow[1].reg != load[0].reg || !narrow[0].reg.isInt() || ctx.isPrivateFrameBase(narrow[0].reg) ||
            (narrow[2].opBits != MicroOpBits::B32 && narrow[2].opBits != MicroOpBits::B64) ||
            (narrow[3].opBits != MicroOpBits::B8 && narrow[3].opBits != MicroOpBits::B16 && narrow[3].opBits != MicroOpBits::B32) ||
            getNumBits(narrow[2].opBits) <= getNumBits(narrow[3].opBits) ||
            shiftBits + getNumBits(narrow[3].opBits) > getNumBits(load[2].opBits))
            return false;
        if (shiftRef.isValid())
        {
            const auto* shift = ctx.operandsFor(shiftRef);
            if (shiftBits + getNumBits(narrow[3].opBits) > getNumBits(shift[1].opBits) ||
                !ctx.areCpuFlagsDeadAfter(extRef))
                return false;
        }
        if (narrow[0].reg != load[0].reg && !ctx.isRegDeadAfter(load[0].reg, extIndex))
            return false;

        // Read the selected bytes at the original load's position. The x64
        // byte order turns an aligned right shift into a displacement.
        MicroInstrOperand rewritten[5] = {};
        rewritten[0]                   = narrow[0];
        rewritten[1]                   = load[1];
        rewritten[2]                   = narrow[2];
        rewritten[3]                   = narrow[3];
        rewritten[4].valueU64          = load[3].valueU64 + shiftBits / 8;
        MicroInstr probe               = inst;
        probe.op                       = MicroInstrOpcode::LoadZeroExtRegMem;
        probe.numOperands              = 5;
        MicroConformanceIssue issue;
        if (ctx.encoder->queryConformanceIssue(issue, probe, rewritten))
            return false;
        if (shiftRef.isValid() ? !ctx.claimAll({ref, shiftRef, extRef}) : !ctx.claimAll({ref, extRef}))
            return false;
        ctx.emitRewrite(ref, probe.op, rewritten, true);
        if (shiftRef.isValid())
            ctx.emitErase(shiftRef);
        ctx.emitErase(extRef);
        return true;
    }

    // A scalar integer conversion only defines the low f32/f64 lane. The IR
    // therefore models it as reading the destination and normally clears that
    // register first. At an immediate scalar ABI return the upper lanes are
    // unobservable, so the clear is pure encoding overhead.
    bool tryEraseScalarReturnConversionClear(Context& ctx, const MicroInstrRef clearRef, const MicroInstr& clearInst)
    {
        if (ctx.isClaimed(clearRef) ||
            !ctx.passContext || !ctx.passContext->usesFloatReturnRegOnRet)
            return false;
        const auto* clear = clearInst.ops(*ctx.operands);
        if (!clear || clear[0].reg != ctx.floatReturn ||
            (clear[1].opBits != MicroOpBits::B32 && clear[1].opBits != MicroOpBits::B64))
            return false;

        auto scanIt = MicroStorage::Iterator{ctx.storage, clearRef};
        ++scanIt;
        const MicroInstrRef convertRef = scanIt.current;
        const MicroInstr*   convert    = convertRef.isValid() ? &*scanIt : nullptr;
        const auto*         convertOps = convert ? convert->ops(*ctx.operands) : nullptr;
        if (!convert || convert->op != MicroInstrOpcode::OpBinaryRegReg || !convertOps ||
            convertOps[0].reg != clear[0].reg || !convertOps[1].reg.isInt() ||
            convertOps[2].opBits != clear[1].opBits ||
            (convertOps[3].microOp != MicroOp::ConvertIntToFloat && convertOps[3].microOp != MicroOp::ConvertInt64ToFloat32 &&
             convertOps[3].microOp != MicroOp::ConvertInt32ToFloat64))
            return false;

        ++scanIt;
        const MicroInstrRef retRef = scanIt.current;
        const MicroInstr*   ret    = retRef.isValid() ? &*scanIt : nullptr;
        if (!ret || ret->op != MicroInstrOpcode::Ret || !ctx.claimAll({clearRef, convertRef}))
            return false;

        ctx.emitErase(clearRef);
        return true;
    }

    // A low-qword load followed by unpack-low can insert that qword directly from
    // memory. The unpack must overwrite its first source, and the temporary dies.
    bool tryFoldIndexedHigh64Insert(Context& ctx, const MicroInstrRef loadRef, const MicroInstr& loadInst)
    {
        if (loadInst.op != MicroInstrOpcode::LoadAmcRegMem || loadInst.numOperands < 7)
            return false;
        const MicroInstrOperand* load = ctx.operandsFor(loadRef);
        if (!load || !load[0].reg.isFloat() || !load[1].reg.isInt() || !load[2].reg.isInt() ||
            load[3].opBits != MicroOpBits::B64 || load[4].opBits != MicroOpBits::B64 ||
            (load[2].reg == ctx.stackPointer && load[5].valueU64 != 1))
            return false;
        const MicroInstrRef      ref  = ctx.nextRef(loadRef);
        const MicroInstr*        inst = ctx.instruction(ref);
        const MicroInstrOperand* ops  = ctx.operandsFor(ref);
        if (!inst || inst->op != MicroInstrOpcode::OpBinaryRegRegReg || inst->numOperands < 5 || !ops ||
            ops[0].reg != ops[1].reg || ops[2].reg != load[0].reg || ops[0].reg == load[0].reg ||
            !ops[0].reg.isFloat() || ops[3].opBits != MicroOpBits::B128 || ops[4].microOp != MicroOp::VecUnpackLo64 ||
            (!regIsDeadAfter(ctx, ref, load[0].reg) && !ctx.isRegDeadAfter(load[0].reg, ctx.instructionIndex + 1)))
            return false;
        MicroInstrOperand rewritten[7] = {};
        rewritten[0]                   = ops[0];
        for (uint32_t i = 1; i < 7; ++i)
            rewritten[i] = load[i];
        if (!ctx.claimAll({loadRef, ref}))
            return false;
        ctx.emitRewrite(ref, MicroInstrOpcode::VecInsertHigh64Amc, std::span{rewritten, 7}, true);
        ctx.emitErase(loadRef);
        return true;
    }

    // Compare a scalar against its indexed source without staging that source
    // in another XMM register. The source register must die at the compare.
    bool tryFoldIndexedFloatCompare(Context& ctx, const MicroInstrRef loadRef, const MicroInstr& loadInst)
    {
        if (loadInst.op != MicroInstrOpcode::LoadAmcRegMem || loadInst.numOperands < 8)
            return false;

        const MicroInstrOperand* loadOps = ctx.operandsFor(loadRef);
        if (!loadOps || !loadOps[0].reg.isFloat() || !loadOps[1].reg.isInt() || !loadOps[2].reg.isInt() ||
            loadOps[3].opBits != loadOps[4].opBits ||
            (loadOps[3].opBits != MicroOpBits::B32 && loadOps[3].opBits != MicroOpBits::B64))
            return false;

        const MicroInstrRef      cmpRef  = ctx.nextRef(loadRef);
        const MicroInstr*        cmpInst = ctx.instruction(cmpRef);
        const MicroInstrOperand* cmpOps  = ctx.operandsFor(cmpRef);
        if (!cmpInst || cmpInst->op != MicroInstrOpcode::CmpRegReg || cmpInst->numOperands < 3 || !cmpOps ||
            !cmpOps[0].reg.isFloat() || cmpOps[1].reg != loadOps[0].reg ||
            cmpOps[0].reg == loadOps[0].reg || cmpOps[2].opBits != loadOps[3].opBits ||
            (!regIsDeadAfter(ctx, cmpRef, loadOps[0].reg) &&
             !ctx.isRegDeadAfter(loadOps[0].reg, ctx.instructionIndex + 1)))
            return false;

        MicroInstrOperand rewritten[7] = {};
        rewritten[0]                   = cmpOps[0];
        rewritten[1]                   = loadOps[1];
        rewritten[2]                   = loadOps[2];
        rewritten[3]                   = cmpOps[2];
        rewritten[4]                   = loadOps[4];
        rewritten[5]                   = loadOps[5];
        rewritten[6]                   = loadOps[6];
        if (!ctx.claimAll({loadRef, cmpRef}))
            return false;
        ctx.emitRewrite(cmpRef, MicroInstrOpcode::CmpRegAmc, std::span{rewritten, 7}, true);
        ctx.emitErase(loadRef);
        return true;
    }

    static bool mayContractFollowingAccumulation(Context& ctx, MicroInstrRef productRef);

    // Whether `addend`, read by the accumulation after `loadRef`, is a product that
    // accumulation can contract with: folding the load into the addition would leave
    // the fused form, which has no indexed memory operand, nothing to accumulate into.
    bool isContractibleProduct(Context& ctx, const MicroInstrRef loadRef, const MicroReg addend)
    {
        MicroInstrRef ref = ctx.previousRef(loadRef);
        for (uint32_t step = 0; step < MicroOptimizationLimits::PostRAPeepholeFloatThreeOperand::K_MAX_PRODUCT_GAP && ref.isValid(); ++step)
        {
            const MicroInstr* inst = ctx.instruction(ref);
            if (!inst || inst->op == MicroInstrOpcode::Label)
                return false;
            const auto flags = MicroInstr::info(inst->op).flags;
            if (flags.has(MicroInstrFlagsE::JumpInstruction) || flags.has(MicroInstrFlagsE::TerminatorInstruction) || flags.has(MicroInstrFlagsE::IsCallInstruction))
                return false;
            const auto useDef = inst->collectUseDef(*ctx.operands, ctx.encoder);
            if (std::ranges::find(useDef.defs, addend) != useDef.defs.end())
                return mayContractFollowingAccumulation(ctx, ref);
            ref = ctx.previousRef(ref);
        }
        return false;
    }

    // Add a scalar to an indexed accumulator in place. The stored result can
    // use the other addend as its destination when both values die here. A
    // product that can contract with the addition keeps the accumulator in a
    // register for the fused form instead.
    bool tryFoldIndexedFloatAccumulation(Context& ctx, const MicroInstrRef loadRef, const MicroInstr& loadInst)
    {
        if (loadInst.op != MicroInstrOpcode::LoadAmcRegMem || loadInst.numOperands < 8)
            return false;

        const MicroInstrOperand* loadOps = ctx.operandsFor(loadRef);
        if (!loadOps || !loadOps[0].reg.isFloat() ||
            loadOps[3].opBits != loadOps[4].opBits ||
            (loadOps[3].opBits != MicroOpBits::B32 && loadOps[3].opBits != MicroOpBits::B64))
            return false;

        const MicroInstrRef      addRef  = ctx.nextRef(loadRef);
        const MicroInstr*        addInst = ctx.instruction(addRef);
        const MicroInstrOperand* addOps  = ctx.operandsFor(addRef);
        if (!addInst || addInst->op != MicroInstrOpcode::OpBinaryRegReg || addInst->numOperands < 4 || !addOps ||
            addOps[0].reg != loadOps[0].reg || !addOps[1].reg.isFloat() ||
            addOps[1].reg == loadOps[0].reg || addOps[2].opBits != loadOps[3].opBits ||
            addOps[3].microOp != MicroOp::FloatAdd)
            return false;

        const MicroInstrRef      storeRef  = ctx.nextRef(addRef);
        const MicroInstr*        storeInst = ctx.instruction(storeRef);
        const MicroInstrOperand* storeOps  = ctx.operandsFor(storeRef);
        if (!storeInst || storeInst->op != MicroInstrOpcode::LoadAmcMemReg || storeInst->numOperands < 8 || !storeOps ||
            storeOps[0].reg != loadOps[1].reg || storeOps[1].reg != loadOps[2].reg ||
            storeOps[2].reg != loadOps[0].reg || storeOps[3].opBits != MicroOpBits::B64 ||
            storeOps[4].opBits != loadOps[4].opBits ||
            storeOps[5].valueU64 != loadOps[5].valueU64 ||
            storeOps[6].valueU64 != loadOps[6].valueU64)
            return false;

        const MicroReg addend     = addOps[1].reg;
        const MicroReg loaded     = loadOps[0].reg;
        const uint32_t storeIndex = ctx.instructionIndex + 2;
        if (isContractibleProduct(ctx, loadRef, addend))
            return false;
        if ((!regIsDeadAfter(ctx, storeRef, addend) && !ctx.isRegDeadAfter(addend, storeIndex)) ||
            (!regIsDeadAfter(ctx, storeRef, loaded) && !ctx.isRegDeadAfter(loaded, storeIndex)) ||
            !ctx.claimAll({loadRef, addRef, storeRef}))
            return false;

        MicroInstrOperand newAddOps[8] = {};
        newAddOps[0].reg               = addend;
        newAddOps[1].reg               = loadOps[1].reg;
        newAddOps[2].reg               = loadOps[2].reg;
        newAddOps[3].opBits            = loadOps[3].opBits;
        newAddOps[4].opBits            = storeOps[3].opBits;
        newAddOps[5]                   = loadOps[5];
        newAddOps[6]                   = loadOps[6];
        newAddOps[7].microOp           = MicroOp::FloatAdd;

        MicroInstrOperand newStoreOps[8] = {};
        for (uint32_t i = 0; i < 8; ++i)
            newStoreOps[i] = storeOps[i];
        newStoreOps[2].reg = addend;

        ctx.emitRewrite(addRef, MicroInstrOpcode::OpBinaryRegAmcMem, std::span{newAddOps, 8}, true);
        ctx.emitRewrite(storeRef, MicroInstrOpcode::LoadAmcMemReg, std::span{newStoreOps, 8}, true);
        ctx.emitErase(loadRef);
        return true;
    }

    static bool mayContractFollowingAccumulation(Context& ctx, MicroInstrRef productRef)
    {
        if (!ctx.builder || !ctx.builder->backendBuildCfg().math.fma || !ctx.encoder->supportsFusedFloatMultiplyAdd())
            return false;
        FloatBinary product;
        if (!floatBinary(product, *ctx.instruction(productRef), *ctx.operands, true) || product.op != MicroOp::FloatMultiply)
            return false;

        auto scan = MicroStorage::Iterator{ctx.storage, productRef};
        ++scan;
        for (uint32_t step = 0; step < MicroOptimizationLimits::PostRAPeepholeFloatThreeOperand::K_MAX_FMA_ACCUMULATION_SCAN && scan.current.isValid(); ++step, ++scan)
        {
            if (ctx.isClaimed(scan.current))
                return true;
            const auto flags = MicroInstr::info(scan->op).flags;
            if (scan->op == MicroInstrOpcode::Label || flags.has(MicroInstrFlagsE::JumpInstruction) ||
                flags.has(MicroInstrFlagsE::TerminatorInstruction) || flags.has(MicroInstrFlagsE::IsCallInstruction))
                return false;
            const auto useDef = scan->collectUseDef(*ctx.operands, ctx.encoder);
            if (std::ranges::find(useDef.uses, product.dst) != useDef.uses.end())
            {
                FloatBinary accumulate;
                return floatBinary(accumulate, *scan, *ctx.operands) && accumulate.bits == product.bits &&
                       ((accumulate.op == MicroOp::FloatAdd && (accumulate.left == product.dst || accumulate.right == product.dst)) ||
                        (accumulate.op == MicroOp::FloatSubtract && accumulate.right == product.dst));
            }
            if (std::ranges::find(useDef.defs, product.dst) != useDef.defs.end())
                return false;
        }
        return false;
    }

    // Ordinary fixed-offset stores through the same base cannot change an
    // operand at a disjoint byte range. Keep indexed addresses and relocations
    // outside this proof; their displacements alone do not identify the bytes.
    static bool disjointOperandStore(const MicroInstr& store, const MicroInstrOperand* ops, MicroReg base, uint64_t offset, MicroOpBits bits)
    {
        if (!ops || base.isInstructionPointer())
            return false;
        uint64_t    storeOffset;
        MicroOpBits storeBits;
        if (store.op == MicroInstrOpcode::LoadMemReg || store.op == MicroInstrOpcode::StoreVecMemReg)
        {
            storeOffset = ops[3].valueU64;
            storeBits   = ops[2].opBits;
        }
        else if (store.op == MicroInstrOpcode::LoadMemImm)
        {
            storeOffset = ops[2].valueU64;
            storeBits   = ops[1].opBits;
        }
        else
            return false;
        const int64_t loadStart  = static_cast<int64_t>(offset);
        const int64_t storeStart = static_cast<int64_t>(storeOffset);
        if (ops[0].reg != base || !getNumBytes(bits) || !getNumBytes(storeBits) ||
            loadStart < INT32_MIN || loadStart > INT32_MAX || storeStart < INT32_MIN || storeStart > INT32_MAX)
            return false;
        return loadStart + getNumBytes(bits) <= storeStart || storeStart + getNumBytes(storeBits) <= loadStart;
    }

    // Fold an operand's reload into the operation that consumes it.
    //
    // x86 arithmetic can read one operand straight from memory, but the
    // encoder only ever built the register form, so every value coming out of a
    // spill slot cost a separate load. Each fold turns two instructions into
    // one and frees the scratch register that held the value. The integer side
    // covers the same
    // shape for the operations x64 reads from memory, and a compare whose
    // left operand is the reload.
    static bool tryFoldLoadIntoBinaryForm(Context& ctx, const MicroInstrRef loadRef, const MicroInstr& loadInst, bool lateFloatMemory)
    {
        const bool indexed    = loadInst.op == MicroInstrOpcode::LoadAmcRegMem;
        const bool packedLoad = lateFloatMemory && loadInst.op == MicroInstrOpcode::LoadVecRegMem;
        if ((!indexed && loadInst.op != MicroInstrOpcode::LoadRegMem && !packedLoad) || loadInst.numOperands < (indexed ? 7 : 4))
            return false;

        const MicroInstrOperand* loadOps = ctx.operandsFor(loadRef);
        if (!loadOps)
            return false;

        const MicroReg loaded  = loadOps[0].reg;
        const MicroReg base    = loadOps[1].reg;
        const MicroReg index   = indexed ? loadOps[2].reg : MicroReg::invalid();
        const bool     isFloat = loaded.isFloat();
        if ((!isFloat && !loaded.isAnyInt()) || base.isFloat() || !base.isValid() ||
            (indexed && (!index.isValid() || index.isFloat())))
            return false;

        // A RIP-relative load carries the constant's relocation. The folded
        // arithmetic instruction can carry it instead, but only when this is
        // the one ordinary rel32 relocation the memory form expects.
        MicroRelocation* loadRelocation = nullptr;
        if (base.isInstructionPointer() && !isFloat)
            return false;

        // The integer rewrite is probed against the encoder before it lands.
        if (!isFloat && !ctx.encoder)
            return false;

        MicroOpBits opBits = loadOps[indexed ? 3 : 2].opBits;
        if (isFloat ? (opBits != MicroOpBits::B32 && opBits != MicroOpBits::B64 && !(lateFloatMemory && opBits >= MicroOpBits::B128)) : !isStandardIntBits(opBits))
            return false;

        using MicroOptimizationLimits::PostRAPeepholeFloatThreeOperand::K_LOAD_CONSUMER_SCAN;

        auto scanIt = MicroStorage::Iterator{ctx.storage, loadRef};
        ++scanIt;
        MicroInstrRef     opRef   = scanIt.current;
        const MicroInstr* opInst  = nullptr;
        uint32_t          opIndex = ctx.instructionIndex + 1;
        for (uint32_t step = 0; step < K_LOAD_CONSUMER_SCAN && scanIt.current.isValid(); ++step, ++scanIt)
        {
            opRef                       = scanIt.current;
            const MicroInstr* candidate = &*scanIt;
            if (!candidate)
                return false;

            if (isFoldableConsumer(*candidate, ctx.operandsFor(opRef), loaded, isFloat, lateFloatMemory))
            {
                opInst = candidate;
                break;
            }

            if (candidate->op == MicroInstrOpcode::Label)
                return false;

            const MicroInstrDef& info = MicroInstr::info(candidate->op);
            if (info.flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
                info.flags.has(MicroInstrFlagsE::JumpInstruction) ||
                info.flags.has(MicroInstrFlagsE::IsCallInstruction))
                return false;

            // Ordering points are barriers even when their bytes are disjoint.
            // For an ordinary store, exact fixed-offset ranges can retain the
            // loaded value without a function-wide alias or escape analysis.
            const auto* candidateOps = candidate->ops(*ctx.operands);
            if (MicroPassHelpers::isAtomicOrdering(*candidate, candidateOps))
                return false;
            if (info.flags.has(MicroInstrFlagsE::WritesMemory) &&
                !(lateFloatMemory && !indexed && disjointOperandStore(*candidate, candidateOps, base, loadOps[3].valueU64, opBits)))
                return false;

            const MicroInstrUseDef useDef = candidate->collectUseDef(*ctx.operands, ctx.encoder);
            for (const MicroReg reg : useDef.defs)
            {
                if (reg == loaded || reg == base || (indexed && reg == index))
                    return false;
            }
            for (const MicroReg reg : useDef.uses)
            {
                if (reg == loaded)
                    return false;
            }

            ++opIndex;
        }

        if (!opInst)
            return false;

        if (!findUniqueMemoryRelocation(ctx, loadRelocation, loadRef, base, opRef))
            return false;

        const MicroInstrOperand* consumerOps = ctx.operandsFor(opRef);
        if (!consumerOps)
            return false;

        if (opInst->op == MicroInstrOpcode::CmpRegReg)
        {
            // The register only existed to carry the loaded value across; if
            // anything reads it afterwards it has to keep existing.
            if (!regIsDeadAfter(ctx, opRef, loaded) && !ctx.isRegDeadAfter(loaded, opIndex))
                return false;
            if (indexed)
                return false;
            if (consumerOps[2].opBits != opBits || !consumerOps[1].reg.isAnyInt())
                return false;

            MicroInstrOperand newOps[4] = {};
            newOps[0].reg               = base;
            newOps[1].reg               = consumerOps[1].reg;
            newOps[2].opBits            = opBits;
            newOps[3].valueU64          = loadOps[3].valueU64;
            if (!encoderAcceptsAsIs(ctx, MicroInstrOpcode::CmpMemReg, std::span{newOps, 4}))
                return false;
            if (!ctx.claimAll({loadRef, opRef}))
                return false;

            ctx.emitRewrite(opRef, MicroInstrOpcode::CmpMemReg, std::span{newOps, 4}, true);
            ctx.emitErase(loadRef);
            return true;
        }

        const bool fused        = opInst->op == MicroInstrOpcode::OpTernaryRegRegReg;
        const bool threeOperand = opInst->op == MicroInstrOpcode::OpBinaryRegRegReg || fused;
        if (fused && indexed)
            return false;
        const MicroOpBits consumerBits = consumerOps[threeOperand ? 3 : 2].opBits;
        const MicroOp     op           = consumerOps[threeOperand ? 4 : 3].microOp;
        // The carrier dies below, so an integer consumer can read just its
        // original low bytes. Keep floating loads and every widening unchanged.
        if (!isFloat && isStandardIntBits(consumerBits) && getNumBits(consumerBits) < getNumBits(opBits))
        {
            // A full-width frame reload can still be carried in a register by
            // frame forwarding. A narrower memory use prevents that reuse.
            if (ctx.isPrivateFrameBase(base))
                return false;
            opBits = consumerBits;
        }
        const bool widePacked = opBits == MicroOpBits::B256 &&
                                ((!isPackedFloatBinaryMicroOp(op) && isPackedBinaryMemoryMicroOp(op)) || op == MicroOp::VecPermB);
        const bool packed        = widePacked || (opBits == MicroOpBits::B128 && isPackedBinaryMemoryMicroOp(op));
        const bool integerPacked = packed && !isPackedFloatBinaryMicroOp(op);
        if (packed && indexed && !integerPacked)
            return false;
        if (consumerBits != opBits || (opBits >= MicroOpBits::B128 && !fused && !packed))
            return false;
        if (isFloat ? (!(fused ? isFusedFloatMicroOp(op) : packed || hasThreeOperandForm(op)) || !consumerOps[0].reg.isFloat()) : (!hasIntegerMemoryOperandForm(op, opBits) || !consumerOps[0].reg.isAnyInt()))
            return false;
        // FloatAnd/FloatXor use the packed 128-bit SSE memory form even for a
        // scalar value. A scalar load may read only four or eight bytes from
        // an address that is not 16-byte aligned (including stack spills),
        // while ANDPS/ANDPD and XORPS/XORPD require an aligned full vector.
        // Keep the scalar load for these operations.
        if (op == MicroOp::FloatAnd || op == MicroOp::FloatXor)
            return false;

        const uint32_t leftIndex  = threeOperand ? 1 : 0;
        const uint32_t rightIndex = threeOperand ? 2 : 1;
        // A retained left-source copy can restore the original destination when
        // the load disappears. Let the existing destructive fold remove both.
        const auto  copyRef      = ctx.previousRef(loadRef);
        const auto* copyInst     = ctx.instruction(copyRef);
        const auto* copyOps      = copyInst ? copyInst->ops(*ctx.operands) : nullptr;
        const bool  restoredLeft = isFloat && threeOperand && !packed && consumerOps[0].reg == loaded &&
                                  copyInst && copyInst->op == MicroInstrOpcode::LoadRegReg && copyOps &&
                                  copyOps[0].reg == consumerOps[1].reg && copyOps[1].reg == loaded && copyOps[2].opBits == opBits;
        const bool vexMemory = isFloat && !restoredLeft && (packed || (threeOperand && consumerOps[0].reg != consumerOps[leftIndex].reg) || (lateFloatMemory && !threeOperand));
        if (fused || vexMemory)
        {
            // This VEX memory form uses a full-width base and index. A
            // narrowed address would wrap before dereferencing instead.
            if (indexed && loadOps[4].opBits != MicroOpBits::B64)
                return false;
            if (!ctx.encoder || (fused ? !ctx.encoder->supportsFusedFloatMultiplyAdd() : !ctx.encoder->supportsNonDestructiveFloatBinary()))
                return false;
            // A queued copy rewrite can expose contraction on the next sweep.
            // Keep that product in registers until its accumulation is settled.
            if ((op == MicroOp::FloatMultiply || op == MicroOp::VecMulF32 || op == MicroOp::VecMulF64) && mayContractFollowingAccumulation(ctx, opRef))
                return false;
            // The accumulation of such a product keeps its loaded addend in a register too:
            // the fused form reads the accumulator from a register.
            if (!fused && !packed && (op == MicroOp::FloatAdd || op == MicroOp::FloatSubtract))
            {
                const MicroReg addend = consumerOps[leftIndex].reg == loaded ? consumerOps[rightIndex].reg : consumerOps[leftIndex].reg;
                if (addend != loaded && isContractibleProduct(ctx, loadRef, addend))
                    return false;
            }
            const bool commute        = !fused && consumerOps[leftIndex].reg == loaded;
            const bool integerCommute = isPackedIntegerAddMicroOp(op) || op == MicroOp::VecAnd || op == MicroOp::VecOr || op == MicroOp::VecXor || op == MicroOp::VecMaddS16;
            if (commute && !integerCommute && ((op != MicroOp::FloatAdd && op != MicroOp::FloatMultiply && op != MicroOp::VecAddF32 && op != MicroOp::VecAddF64 && op != MicroOp::VecMulF32 && op != MicroOp::VecMulF64) || !ctx.builder || !ctx.builder->backendBuildCfg().math.noNaN || !areFloatUpperLanesDeadAfter(ctx, opRef, consumerOps[0].reg, opBits)))
                return false;
            if (consumerOps[0].reg != loaded)
            {
                // The lane-demand tracker describes XMM. Prove the full carrier dead for YMM.
                const bool readLater = widePacked ? !ctx.isRegDeadAfter(loaded, opIndex) : floatLanesReadAfter(ctx, opRef, loaded);
                if (readLater)
                    return false;
            }

            MicroInstrOperand direct[8] = {};
            direct[0]                   = consumerOps[0];
            direct[1]                   = consumerOps[commute ? rightIndex : leftIndex];
            direct[2].reg               = base;
            direct[3].opBits            = opBits;
            direct[4].microOp           = op;
            direct[5]                   = loadOps[3];
            auto opcode                 = fused ? MicroInstrOpcode::OpTernaryRegRegMem : MicroInstrOpcode::OpBinaryRegRegMem;
            if (indexed)
            {
                direct[3].reg     = index;
                direct[4].opBits  = opBits;
                direct[5].microOp = op;
                direct[6]         = loadOps[5];
                direct[7]         = loadOps[6];
                opcode            = MicroInstrOpcode::OpBinaryRegRegAmcMem;
            }
            const std::span<const MicroInstrOperand> directOps{direct, indexed ? 8u : 6u};
            if (!encoderAcceptsAsIs(ctx, opcode, directOps))
                return false;

            // Reserve the complete motion window: another queued rewrite must
            // not expose a use of the removed carrier or move a memory write in.
            SmallVector<MicroInstrRef, K_LOAD_CONSUMER_SCAN + 1> window;
            for (auto it = MicroStorage::Iterator{ctx.storage, loadRef};; ++it)
            {
                window.push_back(it.current);
                if (it.current == opRef)
                    break;
            }
            if (!ctx.claimAll(window.span()))
                return false;
            if (loadRelocation)
                loadRelocation->instructionRef = opRef;
            ctx.emitRewrite(opRef, opcode, directOps, true);
            ctx.emitErase(loadRef);
            return true;
        }

        MicroInstrRef sourceCopyRef = MicroInstrRef::invalid();
        if (threeOperand && consumerOps[0].reg == loaded)
        {
            // Allocation can preserve the original destination in a temporary,
            // load the constant over the destination, then use both in a VEX
            // operation. Removing the load restores the original destination;
            // the temporary copy and the third operand then both disappear.
            sourceCopyRef                     = ctx.previousRef(loadRef);
            const MicroInstr*        copyInst = ctx.instruction(sourceCopyRef);
            const MicroInstrOperand* copyOps  = copyInst ? copyInst->ops(*ctx.operands) : nullptr;
            if (!copyInst || copyInst->op != MicroInstrOpcode::LoadRegReg || !copyOps ||
                copyOps[0].reg != consumerOps[1].reg || copyOps[1].reg != loaded || copyOps[2].opBits != opBits)
                return false;
            const MicroReg copied = copyOps[0].reg;
            if (!regIsDeadAfter(ctx, opRef, copied) && !ctx.isRegDeadAfter(copied, opIndex))
                return false;
        }
        else if (!regIsDeadAfter(ctx, opRef, loaded) && !ctx.isRegDeadAfter(loaded, opIndex))
        {
            return false;
        }

        MicroInstrOpcode  rewrittenOp = MicroInstrOpcode::OpBinaryRegMem;
        MicroInstrOperand newOps[8]   = {};
        uint32_t          numOps      = 5;
        newOps[0].reg                 = consumerOps[0].reg;
        newOps[1].reg                 = base;
        if (indexed)
        {
            rewrittenOp       = MicroInstrOpcode::OpBinaryRegAmcMem;
            numOps            = 8;
            newOps[2].reg     = index;
            newOps[3].opBits  = opBits;
            newOps[4]         = loadOps[4];
            newOps[5]         = loadOps[5];
            newOps[6]         = loadOps[6];
            newOps[7].microOp = op;
        }
        else
        {
            newOps[2].opBits   = opBits;
            newOps[3].microOp  = op;
            newOps[4].valueU64 = loadOps[3].valueU64;
        }
        const std::span rewrittenOps(newOps, numOps);
        if (!isFloat && !encoderAcceptsAsIs(ctx, rewrittenOp, rewrittenOps))
            return false;
        MicroInstrRef clearRef = MicroInstrRef::invalid();
        if (isFloat)
        {
            const MicroInstrRef      previousRef = ctx.previousRef(loadRef);
            const MicroInstr*        previous    = ctx.instruction(previousRef);
            const MicroInstrOperand* clearOps    = previous ? previous->ops(*ctx.operands) : nullptr;
            if (previous && previous->op == MicroInstrOpcode::ClearReg && clearOps &&
                clearOps[0].reg == loaded && clearOps[1].opBits == opBits)
                clearRef = previousRef;
        }

        if (sourceCopyRef.isValid())
        {
            if (!ctx.claimAll({loadRef, opRef, sourceCopyRef}))
                return false;
        }
        else if (clearRef.isValid())
        {
            if (!ctx.claimAll({loadRef, opRef, clearRef}))
                return false;
        }
        else if (!ctx.claimAll({loadRef, opRef}))
        {
            return false;
        }

        if (loadRelocation)
            loadRelocation->instructionRef = opRef;
        ctx.emitRewrite(opRef, rewrittenOp, rewrittenOps, true);
        ctx.emitErase(loadRef);
        if (sourceCopyRef.isValid())
            ctx.emitErase(sourceCopyRef);
        if (clearRef.isValid())
            ctx.emitErase(clearRef);
        return true;
    }

    // A zero-extended byte/word contributes zero to every higher bit of OR/XOR.
    // Their narrow memory forms preserve those higher destination bits, unlike
    // a narrowed AND. A dword operation also clears the upper half, so keep it.
    static bool tryFoldZeroExtendedBitwiseMemory(Context& ctx, MicroInstrRef loadRef, const MicroInstr& loadInst)
    {
        if (!ctx.encoder)
            return false;
        const bool  indexed = loadInst.op == MicroInstrOpcode::LoadZeroExtAmcRegMem;
        const auto* load    = ctx.operandsFor(loadRef);
        if (!load || !load[0].reg.isAnyInt() ||
            (load[indexed ? 3 : 2].opBits != MicroOpBits::B32 && load[indexed ? 3 : 2].opBits != MicroOpBits::B64))
            return false;
        const MicroOpBits sourceBits = load[indexed ? 4 : 3].opBits;
        if (sourceBits != MicroOpBits::B8 && sourceBits != MicroOpBits::B16)
            return false;
        const auto  opRef = ctx.nextRef(loadRef);
        const auto* inst  = ctx.instruction(opRef);
        const auto* ops   = inst ? ctx.operandsFor(opRef) : nullptr;
        if (!inst || inst->op != MicroInstrOpcode::OpBinaryRegReg || !ops ||
            ops[1].reg != load[0].reg || ops[0].reg == load[0].reg || !ops[0].reg.isAnyInt() ||
            (ops[3].microOp != MicroOp::Xor && ops[3].microOp != MicroOp::Or) ||
            (ops[2].opBits != MicroOpBits::B64 && ops[2].opBits != MicroOpBits::B16) ||
            getNumBytes(sourceBits) > getNumBytes(ops[2].opBits) || !ctx.areCpuFlagsDeadAfter(opRef) ||
            (!regIsDeadAfter(ctx, opRef, load[0].reg) && !ctx.isRegDeadAfter(load[0].reg, ctx.instructionIndex + 1)))
            return false;
        MicroRelocation* relocation = nullptr;
        if (!findUniqueMemoryRelocation(ctx, relocation, loadRef, load[1].reg, opRef))
            return false;
        MicroInstrOperand folded[8] = {};
        folded[0]                   = ops[0];
        folded[1]                   = load[1];
        if (indexed)
        {
            folded[2]        = load[2];
            folded[3].opBits = sourceBits;
            folded[4].opBits = MicroOpBits::B64;
            folded[5]        = load[5];
            folded[6]        = load[6];
            folded[7]        = ops[3];
        }
        else
        {
            folded[2].opBits = sourceBits;
            folded[3]        = ops[3];
            folded[4]        = load[4];
        }
        const auto                               opcode = indexed ? MicroInstrOpcode::OpBinaryRegAmcMem : MicroInstrOpcode::OpBinaryRegMem;
        const std::span<const MicroInstrOperand> operands{folded, indexed ? 8u : 5u};
        if (!encoderAcceptsAsIs(ctx, opcode, operands) || !ctx.claimAll({loadRef, opRef}))
            return false;
        if (relocation)
            relocation->instructionRef = opRef;
        ctx.emitRewrite(opRef, opcode, operands, true);
        ctx.emitErase(loadRef);
        return true;
    }

    bool tryFoldLoadIntoBinary(Context& ctx, MicroInstrRef loadRef, const MicroInstr& loadInst)
    {
        if (loadInst.op == MicroInstrOpcode::LoadZeroExtRegMem || loadInst.op == MicroInstrOpcode::LoadZeroExtAmcRegMem)
            return tryFoldZeroExtendedBitwiseMemory(ctx, loadRef, loadInst);
        return tryFoldLoadIntoBinaryForm(ctx, loadRef, loadInst, false);
    }

    void foldFloatMemoryOperands(Context& ctx)
    {
        if (!ctx.encoder || !ctx.encoder->supportsNonDestructiveFloatBinary())
            return;
        ctx.instructionIndex = 0;
        for (auto it = ctx.storage->view().begin(); it.current.isValid(); ++it, ++ctx.instructionIndex)
        {
            if ((it->op != MicroInstrOpcode::LoadRegMem && it->op != MicroInstrOpcode::LoadVecRegMem && it->op != MicroInstrOpcode::LoadAmcRegMem) || ctx.isClaimed(it.current))
                continue;
            const auto* ops = it->ops(*ctx.operands);
            if (ops[0].reg.isFloat())
                tryFoldLoadIntoBinaryForm(ctx, it.current, *it, true);
        }
    }

    bool tryForwardStoredValueToIntegerOperand(Context& ctx, const MicroInstrRef storeRef, const MicroInstr& storeInst)
    {
        if (!ctx.encoder || ctx.isClaimed(storeRef))
            return false;
        const auto* store = storeInst.ops(*ctx.operands);
        const auto  base  = store[0].reg;
        const auto  value = store[1].reg;
        const auto  bits  = store[2].opBits;
        if (!base.isInt() || !value.isInt() || !isStandardIntBits(bits))
            return false;

        using MicroOptimizationLimits::PostRAPeepholeCommon::K_MAX_STORE_ARITHMETIC_SCAN;
        SmallVector<MicroInstrRef, K_MAX_STORE_ARITHMETIC_SCAN + 1> proof{storeRef};
        auto                                                        it = MicroStorage::Iterator{ctx.storage, storeRef};
        ++it;
        for (uint32_t step = 0; step < K_MAX_STORE_ARITHMETIC_SCAN && it.current.isValid(); ++step, ++it)
        {
            const auto  ref  = it.current;
            const auto& inst = *it;
            const auto* ops  = inst.ops(*ctx.operands);
            if (ctx.isClaimed(ref))
                return false;
            proof.push_back(ref);

            if (inst.op == MicroInstrOpcode::OpBinaryRegMem && ops[0].reg.isInt() &&
                ops[1].reg == base && ops[2].opBits == bits && ops[4].valueU64 == store[3].valueU64 &&
                hasIntegerMemoryOperandForm(ops[3].microOp, bits))
            {
                const std::array<MicroInstrOperand, 4> replacement = {ops[0], store[1], ops[2], ops[3]};
                if (!encoderAcceptsAsIs(ctx, MicroInstrOpcode::OpBinaryRegReg, replacement) || !ctx.claimAll(proof.span()))
                    return false;
                ctx.emitRewrite(ref, MicroInstrOpcode::OpBinaryRegReg, replacement);
                return true;
            }

            const auto flags = MicroInstr::info(inst.op).flags;
            if (flags.has(MicroInstrFlagsE::JumpInstruction) ||
                flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
                flags.has(MicroInstrFlagsE::IsCallInstruction) ||
                flags.has(MicroInstrFlagsE::WritesMemory) ||
                inst.op == MicroInstrOpcode::Label || inst.op == MicroInstrOpcode::LoadVolatileRegMem ||
                inst.op == MicroInstrOpcode::Push || inst.op == MicroInstrOpcode::Pop ||
                MicroPassHelpers::regTouch(inst, *ctx.operands, base, ctx.encoder, value).def)
                return false;
        }

        return false;
    }

    // `x * x` reads the same slot twice: once to load the destination, once as
    // the operation's memory operand. Naming the register on both sides drops
    // one of the two reads and costs nothing - no extra instruction, no extra
    // dependency, since the value is already in the register the operation is
    // about to write.
    bool tryUseSelfOperandForFloatBinary(Context& ctx, const MicroInstrRef opRef, const MicroInstr& opInst)
    {
        if (opInst.numOperands < 5)
            return false;

        const MicroInstrOperand* ops = ctx.operandsFor(opRef);
        if (!ops)
            return false;

        const MicroReg dst  = ops[0].reg;
        const MicroReg base = ops[1].reg;
        if (!dst.isFloat() || !base.isValid() || base.isInstructionPointer())
            return false;

        const MicroOpBits opBits = ops[2].opBits;
        if (!hasThreeOperandForm(ops[3].microOp))
            return false;

        const uint64_t offset = ops[4].valueU64;

        // Walk back to whatever last wrote the destination. Only a load of this
        // very address means the register already holds the memory operand;
        // running out of budget before finding that write proves nothing.
        using MicroOptimizationLimits::PostRAPeepholeFloatThreeOperand::K_MEMORY_DESTINATION_SCAN;

        bool loadFound = false;
        auto walker    = MicroStorage::Iterator{ctx.storage, opRef};
        --walker;
        for (uint32_t step = 0; step < K_MEMORY_DESTINATION_SCAN && !loadFound; ++step)
        {
            if (!walker.current.isValid())
                return false;
            const MicroInstrRef cursor    = walker.current;
            const MicroInstr*   candidate = &*walker;

            const MicroInstrDef& info = MicroInstr::info(candidate->op);
            if (candidate->op == MicroInstrOpcode::Label ||
                info.flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
                info.flags.has(MicroInstrFlagsE::JumpInstruction) ||
                info.flags.has(MicroInstrFlagsE::IsCallInstruction) ||
                info.flags.has(MicroInstrFlagsE::WritesMemory))
                return false;

            if (candidate->op == MicroInstrOpcode::LoadRegMem && candidate->numOperands >= 4)
            {
                const MicroInstrOperand* loadOps = ctx.operandsFor(cursor);
                if (loadOps && loadOps[0].reg == dst)
                {
                    if (loadOps[1].reg != base || loadOps[3].valueU64 != offset || loadOps[2].opBits != opBits)
                        return false;
                    loadFound = true;
                    continue;
                }
            }

            const MicroInstrUseDef useDef = candidate->collectUseDef(*ctx.operands, ctx.encoder);
            for (const MicroReg reg : useDef.defs)
            {
                if (reg == dst || reg == base)
                    return false;
            }

            --walker;
        }

        if (!loadFound || !ctx.claimAll({opRef}))
            return false;

        MicroInstrOperand newOps[4] = {};
        newOps[0].reg               = dst;
        newOps[1].reg               = dst;
        newOps[2].opBits            = opBits;
        newOps[3].microOp           = ops[3].microOp;

        ctx.emitRewrite(opRef, MicroInstrOpcode::OpBinaryRegReg, std::span{newOps, 4});
        return true;
    }

    namespace
    {
        struct IntegerCopy
        {
            MicroReg    dst;
            MicroReg    src;
            MicroOpBits bits;
        };

        bool tryGetIntegerCopy(Context& ctx, const MicroInstrRef copyRef, const MicroInstr& copyInst, IntegerCopy& out)
        {
            if (copyInst.numOperands < 3)
                return false;

            const MicroInstrOperand* copyOps = ctx.operandsFor(copyRef);
            if (!copyOps)
                return false;
            const MicroOpBits bits = copyOps[2].opBits;
            if (bits != MicroOpBits::B32 && bits != MicroOpBits::B64)
                return false;

            const MicroReg dst = copyOps[0].reg;
            const MicroReg src = copyOps[1].reg;
            if (!dst.isInt() || !src.isInt() || dst == src || ctx.isPrivateFrameBase(dst) || ctx.isPrivateFrameBase(src))
                return false;

            out = {dst, src, bits};
            return true;
        }
    }

    // An integer multiply by a constant names its destination separately too:
    //
    //     mov rax, rcx ; imul rax, 16843010    ->    imul rax, rcx, 16843010
    //
    // The copy the two-address form needs goes, as clang's `imul rax, rdx,
    // 16843010` shows in every magic-number division.
    bool tryFoldCopyIntoIntegerMultiply(Context& ctx, const MicroInstrRef copyRef, const MicroInstr& copyInst)
    {
        IntegerCopy copy;
        if (!tryGetIntegerCopy(ctx, copyRef, copyInst, copy))
            return false;
        const MicroReg    dst      = copy.dst;
        const MicroReg    src      = copy.src;
        const MicroOpBits copyBits = copy.bits;

        // The multiply that consumes the copy, with nothing in between that
        // touches either register.
        auto scanIt = MicroStorage::Iterator{ctx.storage, copyRef};
        ++scanIt;
        MicroInstrRef     opRef  = scanIt.current;
        const MicroInstr* opInst = nullptr;
        for (uint32_t step = 0; step < K_MAX_COPY_FOLD_SCAN && scanIt.current.isValid(); ++step, ++scanIt)
        {
            opRef                       = scanIt.current;
            const MicroInstr* candidate = &*scanIt;
            if (!candidate || candidate->op == MicroInstrOpcode::Label)
                return false;

            if (candidate->op == MicroInstrOpcode::OpBinaryRegImm && candidate->numOperands >= 4)
            {
                const MicroInstrOperand* candidateOps = ctx.operandsFor(opRef);
                if (candidateOps && candidateOps[0].reg == dst)
                {
                    opInst = candidate;
                    break;
                }
            }

            const MicroInstrFlags flags = MicroInstr::info(candidate->op).flags;
            if (flags.has(MicroInstrFlagsE::TerminatorInstruction) || flags.has(MicroInstrFlagsE::JumpInstruction) ||
                flags.has(MicroInstrFlagsE::IsCallInstruction))
                return false;

            const MicroInstrUseDef useDef = candidate->collectUseDef(*ctx.operands, ctx.encoder);
            for (const MicroReg reg : useDef.defs)
            {
                if (reg == dst || reg == src)
                    return false;
            }
            for (const MicroReg reg : useDef.uses)
            {
                if (reg == dst)
                    return false;
            }
        }

        if (!opInst || ctx.isClaimed(opRef))
            return false;
        const MicroInstrOperand* mulOps = ctx.operandsFor(opRef);
        if (!mulOps || mulOps[2].microOp != MicroOp::MultiplySigned || mulOps[1].opBits != copyBits ||
            mulOps[3].hasWideImmediateValue())
            return false;

        // The three-operand form takes a signed dword immediate.
        const uint64_t value       = mulOps[3].valueU64;
        const auto     signedValue = static_cast<int64_t>(copyBits == MicroOpBits::B32 ? static_cast<int64_t>(static_cast<int32_t>(value)) : static_cast<int64_t>(value));
        if (signedValue < INT32_MIN || signedValue > INT32_MAX)
            return false;

        if (!ctx.claimAll({copyRef, opRef}))
            return false;

        MicroInstrOperand newOps[5] = {};
        newOps[0].reg               = dst;
        newOps[1].reg               = src;
        newOps[2].opBits            = copyBits;
        newOps[3].microOp           = MicroOp::MultiplySigned;
        newOps[4].valueU64          = value;
        ctx.emitRewrite(opRef, MicroInstrOpcode::OpBinaryRegRegImm, std::span{newOps, 5}, true);
        ctx.emitErase(copyRef);
        return true;
    }

    // A rotate by a constant names its destination separately too:
    //
    //     mov r8d, r13d ; ror r8d, 6    ->    rorx r8d, r13d, 6
    //
    // The copy the two-address form needs goes, as in every SHA-256 round clang
    // compiles for a BMI2 target. RORX leaves the flags alone, so the rotate's
    // flags must be dead.
    bool tryFoldCopyIntoRotateImm(Context& ctx, const MicroInstrRef copyRef, const MicroInstr& copyInst)
    {
        IntegerCopy copy;
        if (!tryGetIntegerCopy(ctx, copyRef, copyInst, copy))
            return false;
        const MicroReg    dst      = copy.dst;
        const MicroReg    src      = copy.src;
        const MicroOpBits copyBits = copy.bits;

        // The rotate that consumes the copy, with nothing in between that touches either register.
        auto scanIt = MicroStorage::Iterator{ctx.storage, copyRef};
        ++scanIt;
        MicroInstrRef opRef = scanIt.current;
        for (uint32_t step = 0;; ++step)
        {
            if (step == K_MAX_COPY_FOLD_SCAN || !scanIt.current.isValid())
                return false;
            const MicroInstr* candidate = &*scanIt;
            if (!candidate || candidate->op == MicroInstrOpcode::Label)
                return false;
            if (candidate->op == MicroInstrOpcode::OpBinaryRegImm && candidate->numOperands >= 4)
            {
                const MicroInstrOperand* candidateOps = ctx.operandsFor(opRef);
                if (candidateOps && candidateOps[0].reg == dst)
                    break;
            }

            const MicroInstrFlags flags = MicroInstr::info(candidate->op).flags;
            if (flags.has(MicroInstrFlagsE::TerminatorInstruction) || flags.has(MicroInstrFlagsE::JumpInstruction) ||
                flags.has(MicroInstrFlagsE::IsCallInstruction))
                return false;
            const MicroInstrUseDef useDef = candidate->collectUseDef(*ctx.operands, ctx.encoder);
            for (const MicroReg reg : useDef.defs)
            {
                if (reg == dst || reg == src)
                    return false;
            }
            for (const MicroReg reg : useDef.uses)
            {
                if (reg == dst)
                    return false;
            }
            ++scanIt;
            opRef = scanIt.current;
        }

        if (ctx.isClaimed(opRef))
            return false;
        const MicroInstrOperand* rotOps = ctx.operandsFor(opRef);
        if (!rotOps || (rotOps[2].microOp != MicroOp::RotateRight && rotOps[2].microOp != MicroOp::RotateLeft) ||
            rotOps[1].opBits != copyBits || rotOps[3].hasWideImmediateValue())
            return false;
        if (!ctx.areCpuFlagsDeadAfter(opRef))
            return false;
        if (!ctx.claimAll({copyRef, opRef}))
            return false;

        MicroInstrOperand newOps[5] = {};
        newOps[0].reg               = dst;
        newOps[1].reg               = src;
        newOps[2].opBits            = copyBits;
        newOps[3].microOp           = rotOps[2].microOp;
        newOps[4].valueU64          = rotOps[3].valueU64;
        ctx.emitRewrite(opRef, MicroInstrOpcode::OpBinaryRegRegImm, std::span{newOps, 5}, true);
        ctx.emitErase(copyRef);
        return true;
    }

    // A complement consumed by an AND is one BMI1 instruction:
    //
    //     mov r12, rax ; not r12 ; and r12, r15        ->    andn r12, rax, r15
    //     not r12 ; mov r12d, r12d ; and r12, r15      ->    andn r12d, r12d, r15d
    //     not rdx ; and rcx, rdx                       ->    andn rcx, rdx, rcx
    //
    // In the last form the AND keeps its other operand, so the complement must die
    // there. The copy is optional. A zero extension from 32 bits between the complement and
    // the AND selects the 32-bit form, which zero-extends its result: (~a & M32) & b
    // equals the low 32 bits of ~a & b. ANDN leaves the parity flag undefined, so the
    // flags of the AND must be dead.
    bool tryFoldNotIntoAndNot(Context& ctx, const MicroInstrRef notRef, const MicroInstr& notInst)
    {
        const MicroInstrOperand* notOps = ctx.operandsFor(notRef);
        if (!notOps || notInst.numOperands < 3 || notOps[2].microOp != MicroOp::BitwiseNot || ctx.isClaimed(notRef))
            return false;
        const MicroReg    target  = notOps[0].reg;
        const MicroOpBits notBits = notOps[1].opBits;
        if (!target.isInt() || ctx.isPrivateFrameBase(target) || (notBits != MicroOpBits::B32 && notBits != MicroOpBits::B64))
            return false;

        // An optional zero extension of the complement from 32 bits.
        MicroInstrRef     nextRef = ctx.nextRef(notRef);
        const MicroInstr* next    = ctx.instruction(nextRef);
        MicroInstrRef     zextRef = MicroInstrRef::invalid();
        bool              narrow  = notBits == MicroOpBits::B32;
        if (next && next->op == MicroInstrOpcode::LoadZeroExtRegReg)
        {
            const MicroInstrOperand* zextOps = ctx.operandsFor(nextRef);
            if (!zextOps || zextOps[0].reg != target || zextOps[1].reg != target || zextOps[3].opBits != MicroOpBits::B32 || ctx.isClaimed(nextRef))
                return false;
            zextRef = nextRef;
            narrow  = true;
            nextRef = ctx.nextRef(nextRef);
            next    = ctx.instruction(nextRef);
        }

        // The AND that consumes it.
        if (!next || next->op != MicroInstrOpcode::OpBinaryRegReg || ctx.isClaimed(nextRef))
            return false;
        const MicroInstrOperand* andOps = ctx.operandsFor(nextRef);
        if (!andOps || andOps[3].microOp != MicroOp::And || !andOps[0].reg.isInt() || !andOps[1].reg.isInt() || andOps[0].reg == andOps[1].reg)
            return false;
        // The operand the complement is ANDed with, and where the result lands.
        const bool     intoTarget = andOps[0].reg == target;
        const MicroReg other      = intoTarget ? andOps[1].reg : andOps[0].reg;
        if (!intoTarget && (andOps[1].reg != target || ctx.isPrivateFrameBase(other) ||
                            !ctx.isRegDeadAfter(target, ctx.instructionIndex + (zextRef.isValid() ? 2 : 1))))
            return false;
        const MicroOpBits andBits = andOps[2].opBits;
        if (andBits != MicroOpBits::B32 && andBits != MicroOpBits::B64)
            return false;
        if (!narrow && (notBits != MicroOpBits::B64 || andBits != MicroOpBits::B64))
            return false;
        if (narrow && !zextRef.isValid() && andBits != MicroOpBits::B32)
            return false;
        if (!ctx.areCpuFlagsDeadAfter(nextRef))
            return false;

        // The copy that put the complemented value in place, when its source survives it.
        MicroReg            source  = target;
        const MicroInstrRef copyRef = ctx.previousRef(notRef);
        const MicroInstr*   copy    = ctx.instruction(copyRef);
        bool                useCopy = false;
        if (copy && copy->op == MicroInstrOpcode::LoadRegReg && !ctx.isClaimed(copyRef))
        {
            const MicroInstrOperand* copyOps = ctx.operandsFor(copyRef);
            if (copyOps && copyOps[0].reg == target && copyOps[1].reg.isInt() && copyOps[1].reg != target &&
                !ctx.isPrivateFrameBase(copyOps[1].reg) &&
                (copyOps[2].opBits == MicroOpBits::B64 || (narrow && copyOps[2].opBits == MicroOpBits::B32)))
            {
                source  = copyOps[1].reg;
                useCopy = true;
            }
        }

        if (!ctx.claimAll({notRef, nextRef}))
            return false;
        if (zextRef.isValid() && !ctx.claimAll({zextRef}))
            return false;
        if (useCopy && !ctx.claimAll({copyRef}))
            return false;

        MicroInstrOperand newOps[5] = {};
        newOps[0].reg               = intoTarget ? target : other;
        newOps[1].reg               = source;
        newOps[2].reg               = other;
        newOps[3].opBits            = narrow ? MicroOpBits::B32 : MicroOpBits::B64;
        newOps[4].microOp           = MicroOp::AndNot;
        ctx.emitRewrite(nextRef, MicroInstrOpcode::OpBinaryRegRegReg, std::span{newOps, 5}, true);
        ctx.emitErase(notRef);
        if (zextRef.isValid())
            ctx.emitErase(zextRef);
        if (useCopy)
            ctx.emitErase(copyRef);
        return true;
    }

    // The result of a multiply by a constant can be named where it is wanted,
    // the other way round:
    //
    //     imul rcx, 16843010 ; mov rax, rcx    ->    imul rax, rcx, 16843010
    //
    // The multiplied register must die at the copy, since it no longer holds
    // the product afterwards.
    bool tryFoldMultiplyIntoResultCopy(Context& ctx, const MicroInstrRef copyRef, const MicroInstr& copyInst)
    {
        IntegerCopy copy;
        if (!tryGetIntegerCopy(ctx, copyRef, copyInst, copy))
            return false;
        const MicroReg    dst      = copy.dst;
        const MicroReg    src      = copy.src;
        const MicroOpBits copyBits = copy.bits;
        // The product only reaches the copy: anything else still reading the
        // multiplied register would read the value it no longer gets.
        if (!ctx.isRegDeadAfterCurrent(src))
            return false;

        // The multiply that feeds the copy, with nothing in between that
        // touches either register.
        MicroInstrRef     mulRef  = ctx.previousRef(copyRef);
        const MicroInstr* mulInst = nullptr;
        for (uint32_t step = 0; step < K_MAX_COPY_FOLD_SCAN; ++step)
        {
            const MicroInstr* candidate = ctx.instruction(mulRef);
            if (!candidate || candidate->op == MicroInstrOpcode::Label)
                return false;

            if (candidate->op == MicroInstrOpcode::OpBinaryRegImm && candidate->numOperands >= 4)
            {
                const MicroInstrOperand* candidateOps = ctx.operandsFor(mulRef);
                if (candidateOps && candidateOps[0].reg == src)
                {
                    mulInst = candidate;
                    break;
                }
            }

            const MicroInstrFlags flags = MicroInstr::info(candidate->op).flags;
            if (flags.has(MicroInstrFlagsE::TerminatorInstruction) || flags.has(MicroInstrFlagsE::JumpInstruction) ||
                flags.has(MicroInstrFlagsE::IsCallInstruction))
                return false;

            const MicroInstrUseDef useDef = candidate->collectUseDef(*ctx.operands, ctx.encoder);
            for (const MicroReg reg : useDef.defs)
            {
                if (reg == dst || reg == src)
                    return false;
            }
            for (const MicroReg reg : useDef.uses)
            {
                if (reg == dst || reg == src)
                    return false;
            }

            mulRef = ctx.previousRef(mulRef);
        }

        if (!mulInst || ctx.isClaimed(mulRef))
            return false;
        const MicroInstrOperand* mulOps = ctx.operandsFor(mulRef);
        if (!mulOps || mulOps[2].microOp != MicroOp::MultiplySigned || mulOps[1].opBits != copyBits ||
            mulOps[3].hasWideImmediateValue())
            return false;

        // The three-operand form takes a signed dword immediate.
        const uint64_t value       = mulOps[3].valueU64;
        const auto     signedValue = copyBits == MicroOpBits::B32 ? static_cast<int64_t>(static_cast<int32_t>(value)) : static_cast<int64_t>(value);
        if (signedValue < INT32_MIN || signedValue > INT32_MAX)
            return false;

        if (!ctx.claimAll({mulRef, copyRef}))
            return false;

        MicroInstrOperand newOps[5] = {};
        newOps[0].reg               = dst;
        newOps[1].reg               = src;
        newOps[2].opBits            = copyBits;
        newOps[3].microOp           = MicroOp::MultiplySigned;
        newOps[4].valueU64          = value;
        ctx.emitRewrite(mulRef, MicroInstrOpcode::OpBinaryRegRegImm, std::span{newOps, 5}, true);
        ctx.emitErase(copyRef);
        return true;
    }

    // A three-operand float operation names its destination freely, so a
    // result computed into a temporary and then copied can be computed where
    // it is wanted:
    //
    //     vmaxss xmm3, xmm0, xmm1 ; movss xmm0, xmm3    ->    vmaxss xmm0, xmm0, xmm1
    //
    // The temporary must die at the copy. Both sources are read before the
    // destination is written, so the destination may be one of them.
    bool tryFoldFloatBinaryIntoResultCopy(Context& ctx, const MicroInstrRef copyRef, const MicroInstr& copyInst)
    {
        if (copyInst.numOperands < 3)
            return false;

        const MicroInstrOperand* copyOps = ctx.operandsFor(copyRef);
        if (!copyOps)
            return false;
        const MicroReg    dst      = copyOps[0].reg;
        const MicroReg    src      = copyOps[1].reg;
        const MicroOpBits copyBits = copyOps[2].opBits;
        if (!dst.isFloat() || !src.isFloat() || dst == src || !ctx.isRegDeadAfterCurrent(src))
            return false;

        // The operation that feeds the copy, with nothing in between that
        // touches either register.
        MicroInstrRef     opRef  = ctx.previousRef(copyRef);
        const MicroInstr* opInst = nullptr;
        for (uint32_t step = 0; step < K_MAX_COPY_FOLD_SCAN; ++step)
        {
            const MicroInstr* candidate = ctx.instruction(opRef);
            if (!candidate || candidate->op == MicroInstrOpcode::Label)
                return false;

            if ((candidate->op == MicroInstrOpcode::OpBinaryRegRegReg && candidate->numOperands >= 5) ||
                (candidate->op == MicroInstrOpcode::OpBinaryRegRegMem && candidate->numOperands >= 6) ||
                (candidate->op == MicroInstrOpcode::OpBinaryRegRegAmcMem && candidate->numOperands >= 8) ||
                (candidate->op == MicroInstrOpcode::OpBinaryRegReg && candidate->numOperands >= 4))
            {
                const MicroInstrOperand* candidateOps = ctx.operandsFor(opRef);
                if (candidateOps && candidateOps[0].reg == src)
                {
                    opInst = candidate;
                    break;
                }
            }

            const MicroInstrFlags flags = MicroInstr::info(candidate->op).flags;
            if (flags.has(MicroInstrFlagsE::TerminatorInstruction) || flags.has(MicroInstrFlagsE::JumpInstruction) ||
                flags.has(MicroInstrFlagsE::IsCallInstruction))
                return false;

            const MicroInstrUseDef useDef = candidate->collectUseDef(*ctx.operands, ctx.encoder);
            for (const MicroReg reg : useDef.defs)
            {
                if (reg == dst || reg == src)
                    return false;
            }
            for (const MicroReg reg : useDef.uses)
            {
                if (reg == dst || reg == src)
                    return false;
            }

            opRef = ctx.previousRef(opRef);
        }

        if (!opInst || ctx.isClaimed(opRef))
            return false;
        const MicroInstrOperand* opOps = ctx.operandsFor(opRef);
        if (!opOps)
            return false;

        // The two-operand form names its destination as its own left source:
        // `xmm1 *= xmm0` spelled out is `xmm1 = xmm1 * xmm0`. Widening it here
        // is what lets the copy go, since the temporary is the destination.
        const bool        indexed   = opInst->op == MicroInstrOpcode::OpBinaryRegRegAmcMem;
        const bool        memory    = indexed || opInst->op == MicroInstrOpcode::OpBinaryRegRegMem;
        const uint32_t    numOps    = indexed ? 8 : memory ? 6
                                                           : 5;
        MicroInstrOperand newOps[8] = {};
        if (opInst->op == MicroInstrOpcode::OpBinaryRegReg)
        {
            if ((opOps[2].opBits != copyBits && copyBits != MicroOpBits::B128) || !foldableIntoThreeOperand(opOps[3].microOp, opOps[2].opBits) ||
                !opOps[0].reg.isFloat() || !opOps[1].reg.isFloat())
                return false;
            if (!ctx.encoder || !ctx.encoder->supportsNonDestructiveFloatBinary())
                return false;
            newOps[1].reg    = opOps[0].reg;
            newOps[2].reg    = opOps[1].reg;
            newOps[3].opBits = opOps[2].opBits;
            newOps[4]        = opOps[3];
        }
        else
        {
            if ((opOps[indexed ? 4 : 3].opBits != copyBits && copyBits != MicroOpBits::B128) || !opOps[1].reg.isFloat() || (!memory && !opOps[2].reg.isFloat()))
                return false;
            std::ranges::copy(std::span{opOps, numOps}, newOps);
        }

        // A scalar VEX producer already carries the final destination's upper
        // lanes when that destination is its first input. Bitwise forms write
        // every lane and cannot use that identity.
        const MicroOp op                  = newOps[indexed ? 5 : 4].microOp;
        const bool    preservesUpperLanes = newOps[1].reg == dst && op != MicroOp::FloatAnd && op != MicroOp::FloatXor;
        if ((!preservesUpperLanes && !areFloatUpperLanesDeadAfter(ctx, copyRef, dst, copyBits)) || floatLanesReadAfter(ctx, copyRef, src) ||
            !ctx.claimAll({opRef, copyRef}))
            return false;

        newOps[0].reg = dst;
        ctx.emitRewrite(opRef, indexed ? MicroInstrOpcode::OpBinaryRegRegAmcMem : memory ? MicroInstrOpcode::OpBinaryRegRegMem
                                                                                         : MicroInstrOpcode::OpBinaryRegRegReg,
                        std::span{newOps, numOps}, /*allocNewBlock=*/true);
        ctx.emitErase(copyRef);
        return true;
    }

    // Keep a scalar root in the register that preserves it across a later
    // calculation. Unlike a destructive binary operation, sqrt can write that
    // register immediately. Redirect the old destination's remaining reads
    // until a full write replaces it, without adding another live value.
    bool tryFoldFloatSqrtResultCopy(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst)
    {
        if (!ctx.encoder || ctx.isClaimed(copyRef))
            return false;
        const auto* copy = copyInst.ops(*ctx.operands);
        if (!copy || !copy[0].reg.isFloat() || !copy[1].reg.isFloat() ||
            copy[0].reg == copy[1].reg || copy[2].opBits != MicroOpBits::B128)
            return false;

        const MicroReg dst     = copy[0].reg;
        const MicroReg src     = copy[1].reg;
        const auto     rootRef = ctx.previousRef(copyRef);
        const auto*    root    = ctx.instruction(rootRef);
        const auto*    rootOps = root ? root->ops(*ctx.operands) : nullptr;
        if (!rootOps || ctx.isClaimed(rootRef) || root->op != MicroInstrOpcode::OpBinaryRegReg ||
            rootOps[0].reg != src || rootOps[3].microOp != MicroOp::FloatSqrt ||
            (rootOps[2].opBits != MicroOpBits::B32 && rootOps[2].opBits != MicroOpBits::B64))
            return false;

        using MicroOptimizationLimits::PostRAPeepholeFloatThreeOperand::K_MAX_WINDOW;
        SmallVector<MicroInstrRef, K_MAX_WINDOW + 2> observed;
        SmallVector<Action, K_MAX_WINDOW>            rewrites;
        observed.push_back(rootRef);
        observed.push_back(copyRef);
        auto walker = MicroStorage::Iterator{ctx.storage, copyRef};
        for (++walker; walker.current.isValid() && observed.size() < K_MAX_WINDOW + 2; ++walker)
        {
            const auto  ref  = walker.current;
            const auto& inst = *walker;
            const auto& info = MicroInstr::info(inst.op);
            if (ctx.isClaimed(ref) || inst.op == MicroInstrOpcode::Label ||
                info.flags.has(MicroInstrFlagsE::IsCallInstruction) || info.flags.has(MicroInstrFlagsE::JumpInstruction) ||
                info.flags.has(MicroInstrFlagsE::TerminatorInstruction) || inst.numOperands > Action::K_MAX_OPS)
                return false;
            observed.push_back(ref);
            if (regTouch(ctx, inst, dst).def)
                return false;
            const auto  touch = regTouch(ctx, inst, src);
            const auto* ops   = inst.ops(*ctx.operands);
            const auto  modes = info.resolvedRegModes(ops);
            Action      rewritten;
            rewritten.ref    = ref;
            rewritten.newOp  = inst.op;
            rewritten.numOps = inst.numOperands;
            std::copy_n(ops, inst.numOperands, rewritten.ops);
            bool changed = false;
            for (uint32_t operand = 0; operand < modes.size(); ++operand)
            {
                if (modes[operand] == MicroInstrRegMode::None || ops[operand].reg != src)
                    continue;
                if (modes[operand] == MicroInstrRegMode::UseDef)
                    return false;
                if (modes[operand] == MicroInstrRegMode::Use)
                {
                    rewritten.ops[operand].reg = dst;
                    changed                    = true;
                }
            }
            if (touch.use && !changed)
                return false;
            MicroConformanceIssue issue;
            if (changed && ctx.encoder->queryConformanceIssue(issue, inst, rewritten.ops))
                return false;
            if (changed)
                rewrites.push_back(rewritten);
            if (!touch.def)
                continue;

            // Scalar register copies retain upper lanes. Only whole-register
            // definitions end the interval whose old reads must be redirected.
            if (ops[0].reg != src || modes[0] != MicroInstrRegMode::Def ||
                (inst.op != MicroInstrOpcode::OpBinaryRegRegReg && inst.op != MicroInstrOpcode::ClearReg &&
                 inst.op != MicroInstrOpcode::LoadRegMem &&
                 !(inst.op == MicroInstrOpcode::OpBinaryRegReg && ops[3].microOp == MicroOp::FloatSqrt)))
                return false;
            MicroInstrOperand result[4] = {rootOps[0], rootOps[1], rootOps[2], rootOps[3]};
            result[0].reg               = dst;
            if (ctx.encoder->queryConformanceIssue(issue, *root, result) || !ctx.claimAll(observed.span()))
                return false;
            ctx.emitRewrite(rootRef, root->op, result);
            ctx.emitErase(copyRef);
            for (const auto& rewrite : rewrites)
                ctx.emitRewrite(rewrite.ref, rewrite.newOp, std::span{rewrite.ops, rewrite.numOps});
            return true;
        }
        return false;
    }

    // Constant unsigned division can leave its magic multiply and logical
    // shift in a temporary immediately copied to the return register:
    //
    //     imul T, R        imul R, T
    //     shr  T, K   ->   shr  R, K
    //     mov  R, T
    //
    // The multiply is commutative, so the register holding the magic constant
    // can become the product and final result. A narrowing copy may disappear
    // only when the logical shift itself proves the upper dword is zero.
    bool tryFoldMultiplyShiftResultCopy(Context& ctx, const MicroInstrRef copyRef, const MicroInstr& copyInst)
    {
        if (ctx.isClaimed(copyRef) || !ctx.encoder)
            return false;
        const auto* copy = copyInst.ops(*ctx.operands);
        if (!copy || !copy[0].reg.isInt() || !copy[1].reg.isInt() || copy[0].reg == copy[1].reg ||
            ctx.isPrivateFrameBase(copy[0].reg) || ctx.isPrivateFrameBase(copy[1].reg) ||
            (copy[2].opBits != MicroOpBits::B32 && copy[2].opBits != MicroOpBits::B64) ||
            !ctx.isRegDeadAfterCurrent(copy[1].reg))
            return false;
        const MicroReg dst = copy[0].reg;
        const MicroReg src = copy[1].reg;

        const MicroInstrRef shiftRef = ctx.previousRef(copyRef);
        const MicroInstr*   shift    = ctx.instruction(shiftRef);
        const auto*         shiftOps = shift ? shift->ops(*ctx.operands) : nullptr;
        if (!shift || shift->op != MicroInstrOpcode::OpBinaryRegImm || !shiftOps ||
            shiftOps[0].reg != src || shiftOps[2].microOp != MicroOp::ShiftRight || shiftOps[3].hasWideImmediateValue() ||
            (shiftOps[1].opBits != MicroOpBits::B32 && shiftOps[1].opBits != MicroOpBits::B64))
            return false;
        if (copy[2].opBits != shiftOps[1].opBits &&
            !(copy[2].opBits == MicroOpBits::B32 && shiftOps[1].opBits == MicroOpBits::B64 && shiftOps[3].valueU64 >= 32))
            return false;

        const MicroInstrRef multiplyRef = ctx.previousRef(shiftRef);
        const MicroInstr*   multiply    = ctx.instruction(multiplyRef);
        const auto*         multiplyOps = multiply ? multiply->ops(*ctx.operands) : nullptr;
        if (!multiply || multiply->op != MicroInstrOpcode::OpBinaryRegReg || !multiplyOps ||
            multiplyOps[0].reg != src || multiplyOps[1].reg != dst ||
            multiplyOps[2].opBits != shiftOps[1].opBits || multiplyOps[3].microOp != MicroOp::MultiplySigned)
            return false;

        MicroInstrOperand rewrittenMultiply[4] = {multiplyOps[0], multiplyOps[1], multiplyOps[2], multiplyOps[3]};
        rewrittenMultiply[0].reg               = dst;
        rewrittenMultiply[1].reg               = src;
        MicroInstrOperand rewrittenShift[4]    = {shiftOps[0], shiftOps[1], shiftOps[2], shiftOps[3]};
        rewrittenShift[0].reg                  = dst;
        MicroConformanceIssue issue;
        if (ctx.encoder->queryConformanceIssue(issue, *multiply, rewrittenMultiply) ||
            ctx.encoder->queryConformanceIssue(issue, *shift, rewrittenShift) ||
            !ctx.claimAll({multiplyRef, shiftRef, copyRef}))
            return false;

        ctx.emitRewrite(multiplyRef, multiply->op, rewrittenMultiply);
        ctx.emitRewrite(shiftRef, shift->op, rewrittenShift);
        ctx.emitErase(copyRef);
        return true;
    }

    // The same fold for a packed shift by an immediate. A rotate needs its
    // source twice - once shifted left, once right - so the vectorizer copies
    // it before each destructive shift, and the register allocator was giving
    // one of those copies a stack home rather than a register: in a vectorized
    // ChaCha20 round loop that was four stores and four reloads per iteration,
    // on the dependency chain. VEX names the destination separately, so the
    // copy disappears and the pressure that caused the spill with it.
    bool tryFoldCopyIntoVecShiftImm(Context& ctx, const MicroInstrRef copyRef, const MicroInstr& copyInst)
    {
        if (!ctx.encoder || !ctx.encoder->supportsNonDestructiveFloatBinary())
            return false;
        if (copyInst.numOperands < 3)
            return false;

        const MicroInstrOperand* copyOps = ctx.operandsFor(copyRef);
        if (!copyOps || copyOps[2].opBits != MicroOpBits::B128)
            return false;

        const MicroReg dst = copyOps[0].reg;
        const MicroReg src = copyOps[1].reg;
        if (!dst.isFloat() || !src.isFloat() || dst == src)
            return false;

        auto scanIt = MicroStorage::Iterator{ctx.storage, copyRef};
        ++scanIt;
        MicroInstrRef     opRef  = scanIt.current;
        const MicroInstr* opInst = nullptr;
        for (uint32_t step = 0; step < K_MAX_COPY_FOLD_LOOKAHEAD && scanIt.current.isValid(); ++step, ++scanIt)
        {
            opRef                       = scanIt.current;
            const MicroInstr* candidate = &*scanIt;
            if (!candidate)
                return false;

            if (candidate->op == MicroInstrOpcode::OpBinaryRegImm && candidate->numOperands >= 4)
            {
                const MicroInstrOperand* candidateOps = ctx.operandsFor(opRef);
                if (candidateOps && candidateOps[0].reg == dst)
                {
                    opInst = candidate;
                    break;
                }
            }

            if (candidate->op == MicroInstrOpcode::Label)
                return false;

            const MicroInstrFlags flags = MicroInstr::info(candidate->op).flags;
            if (flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
                flags.has(MicroInstrFlagsE::JumpInstruction) ||
                flags.has(MicroInstrFlagsE::IsCallInstruction))
                return false;

            const MicroInstrUseDef useDef = candidate->collectUseDef(*ctx.operands, ctx.encoder);
            for (const MicroReg reg : useDef.defs)
            {
                if (reg == dst || reg == src)
                    return false;
            }
            for (const MicroReg reg : useDef.uses)
            {
                if (reg == dst)
                    return false;
            }
        }

        if (!opInst)
            return false;

        const MicroInstrOperand* shiftOps = ctx.operandsFor(opRef);
        if (!shiftOps || shiftOps[1].opBits != MicroOpBits::B128)
            return false;

        const MicroOp shiftOp = shiftOps[2].microOp;
        if (shiftOp != MicroOp::VecShiftLeft32 && shiftOp != MicroOp::VecShiftRight32)
            return false;

        const uint64_t shiftValue = shiftOps[3].valueU64;
        if (shiftValue > 31)
            return false;

        if (!ctx.claimAll({copyRef, opRef}))
            return false;

        MicroInstrOperand newOps[5] = {};
        newOps[0].reg               = dst;
        newOps[1].reg               = src;
        newOps[2].opBits            = MicroOpBits::B128;
        newOps[3].microOp           = shiftOp;
        newOps[4].valueU64          = shiftValue;

        ctx.emitRewrite(opRef, MicroInstrOpcode::OpBinaryRegRegImm, std::span{newOps, 5}, true);
        ctx.emitErase(copyRef);
        return true;
    }

    bool tryFoldCopyIntoFloatBinary(Context& ctx, const MicroInstrRef copyRef, const MicroInstr& copyInst)
    {
        if (!ctx.encoder || !ctx.encoder->supportsNonDestructiveFloatBinary())
            return false;
        if (copyInst.numOperands < 3)
            return false;

        const MicroInstrOperand* copyOps = ctx.operandsFor(copyRef);
        if (!copyOps)
            return false;

        const MicroReg dst  = copyOps[0].reg;
        const MicroReg src1 = copyOps[1].reg;
        if (!dst.isFloat() || !src1.isFloat())
            return false;

        // A scalar copy can feed the first operation of an expression without
        // becoming its destination: `tmp = arg0; result = tmp + arg1`. Forward
        // the original value when the copied value has no other use.
        if ((copyOps[2].opBits == MicroOpBits::B32 || copyOps[2].opBits == MicroOpBits::B64))
        {
            const MicroInstrRef      opRef  = ctx.nextRef(copyRef);
            const MicroInstr*        opInst = ctx.instruction(opRef);
            const MicroInstrOperand* opOps =
                opInst && opInst->op == MicroInstrOpcode::OpBinaryRegRegReg && opInst->numOperands >= 5 ? ctx.operandsFor(opRef) : nullptr;
            if (opOps && opOps[0].reg.isFloat() && opOps[0].reg != dst &&
                (opOps[1].reg == dst || opOps[2].reg == dst) &&
                opOps[3].opBits == copyOps[2].opBits && foldableIntoThreeOperand(opOps[4].microOp, opOps[3].opBits) &&
                areFloatUpperLanesDeadAfter(ctx, opRef, opOps[0].reg, opOps[3].opBits))
            {
                bool temporaryUnused = false;
                auto afterOperation  = MicroStorage::Iterator{ctx.storage, opRef};
                ++afterOperation;
                for (uint32_t step = 0; step < K_MAX_COPY_FOLD_SCAN && afterOperation.current.isValid();
                     ++step, ++afterOperation)
                {
                    const MicroInstr& candidate = *afterOperation;
                    if (candidate.op == MicroInstrOpcode::Ret)
                    {
                        temporaryUnused = true;
                        break;
                    }

                    const MicroInstrFlags flags = MicroInstr::info(candidate.op).flags;
                    if (candidate.op == MicroInstrOpcode::Label || flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
                        flags.has(MicroInstrFlagsE::JumpInstruction) || flags.has(MicroInstrFlagsE::IsCallInstruction))
                        break;

                    const MicroInstrUseDef useDef = candidate.collectUseDef(*ctx.operands, ctx.encoder);
                    if (std::ranges::find(useDef.uses, dst) != useDef.uses.end())
                        break;
                    if (std::ranges::find(useDef.defs, dst) != useDef.defs.end())
                    {
                        temporaryUnused = true;
                        break;
                    }
                }

                if (temporaryUnused && ctx.claimAll({copyRef, opRef}))
                {
                    MicroInstrOperand forwarded[5] = {opOps[0], opOps[1], opOps[2], opOps[3], opOps[4]};
                    if (forwarded[1].reg == dst)
                        forwarded[1].reg = src1;
                    if (forwarded[2].reg == dst)
                        forwarded[2].reg = src1;
                    ctx.emitRewrite(opRef, MicroInstrOpcode::OpBinaryRegRegReg, std::span{forwarded, 5}, true);
                    ctx.emitErase(copyRef);
                    return true;
                }
            }
        }

        // The operation is rarely the next instruction: the second operand
        // usually has to be loaded first. Scan ahead for it, but only across
        // instructions that leave both registers alone, and stop at anything
        // control flow can enter from elsewhere - reaching the operation
        // without having run the copy would find a destination that never
        // received src1.
        auto scanIt = MicroStorage::Iterator{ctx.storage, copyRef};
        ++scanIt;
        MicroInstrRef     opRef  = scanIt.current;
        const MicroInstr* opInst = nullptr;
        for (uint32_t step = 0; step < K_MAX_COPY_FOLD_LOOKAHEAD && scanIt.current.isValid(); ++step, ++scanIt)
        {
            opRef                       = scanIt.current;
            const MicroInstr* candidate = &*scanIt;
            if (!candidate)
                return false;

            if (candidate->op == MicroInstrOpcode::OpBinaryRegReg || candidate->op == MicroInstrOpcode::OpBinaryRegMem || candidate->op == MicroInstrOpcode::OpBinaryRegAmcMem)
            {
                const MicroInstrOperand* candidateOps = ctx.operandsFor(opRef);
                if (candidateOps && candidateOps[0].reg == dst)
                {
                    opInst = candidate;
                    break;
                }
            }

            if (candidate->op == MicroInstrOpcode::Label)
                return false;

            const MicroInstrFlags flags = MicroInstr::info(candidate->op).flags;
            if (flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
                flags.has(MicroInstrFlagsE::JumpInstruction) ||
                flags.has(MicroInstrFlagsE::IsCallInstruction))
                return false;

            // A write to either register breaks the chain, and so does a read of
            // the destination: after the fold it no longer holds src1 there.
            const MicroInstrUseDef useDef = candidate->collectUseDef(*ctx.operands, ctx.encoder);
            for (const MicroReg reg : useDef.defs)
            {
                if (reg == dst || reg == src1)
                    return false;
            }
            for (const MicroReg reg : useDef.uses)
            {
                if (reg == dst)
                    return false;
            }
        }

        if (!opInst || opInst->numOperands < 4)
            return false;

        const MicroInstrOperand* binOps = ctx.operandsFor(opRef);
        if (!binOps)
            return false;

        if (binOps[0].reg != dst)
            return false;

        const bool     indexed = opInst->op == MicroInstrOpcode::OpBinaryRegAmcMem;
        const bool     memory  = indexed || opInst->op == MicroInstrOpcode::OpBinaryRegMem;
        const MicroReg src2    = binOps[1].reg;
        // A register right operand cannot read the destination before the
        // removed copy has supplied it. Memory bases are integer registers.
        if (!memory && (!src2.isFloat() || src2 == dst))
            return false;
        if (indexed && binOps[4].opBits != MicroOpBits::B64)
            return false;

        const MicroOpBits opBits = binOps[indexed ? 3 : 2].opBits;
        const MicroOp     op     = binOps[indexed ? 7 : 3].microOp;
        if (opBits != copyOps[2].opBits && copyOps[2].opBits != MicroOpBits::B128)
            return false;
        if (!foldableIntoThreeOperand(op, opBits) ||
            !areFloatUpperLanesDeadAfter(ctx, opRef, dst, copyOps[2].opBits))
            return false;
        // Scalar bitwise operations read a full vector in their memory form;
        // packed operations keep their existing register representation here.
        if (memory && (opBits == MicroOpBits::B128 || op == MicroOp::FloatAnd || op == MicroOp::FloatXor))
            return false;
        // A copy rewrite claims the product for this sweep. Leave it available
        // when the following contraction can remove the product itself.
        if (memory && op == MicroOp::FloatMultiply && mayContractFollowingAccumulation(ctx, opRef))
            return false;

        if (!ctx.claimAll({copyRef, opRef}))
            return false;

        MicroInstrOperand newOps[8] = {};
        newOps[0].reg               = dst;
        newOps[1].reg               = src1;
        newOps[2].reg               = src2;
        newOps[3].opBits            = opBits;
        newOps[4].microOp           = op;
        auto     opcode             = MicroInstrOpcode::OpBinaryRegRegReg;
        uint32_t numOps             = 5;
        if (indexed)
        {
            newOps[3]         = binOps[2];
            newOps[4].opBits  = opBits;
            newOps[5].microOp = op;
            newOps[6]         = binOps[5];
            newOps[7]         = binOps[6];
            opcode            = MicroInstrOpcode::OpBinaryRegRegAmcMem;
            numOps            = 8;
        }
        else if (memory)
        {
            newOps[5] = binOps[4];
            opcode    = MicroInstrOpcode::OpBinaryRegRegMem;
            numOps    = 6;
        }

        ctx.emitRewrite(opRef, opcode, std::span{newOps, numOps}, true);
        ctx.emitErase(copyRef);
        return true;
    }
}

SWC_END_NAMESPACE();
