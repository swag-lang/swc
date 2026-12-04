#include "pch.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/Encoder/Encoder.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/Passes/Pass.PostRAPeephole.Internal.h"

// Replace byte and word register writes that merge into the register's
// previous value with writes of the whole register, where nothing reads the
// bits the merge would have kept.
//
// `mov r8b, bl` and `sete r8b` keep bits 8..63 of the destination, so they
// wait for its previous value. In a loop that value comes from the last
// iteration, and the merge chains every iteration to the one before.
// `movzx r8d, bl` writes the whole register and depends on its source only.
// A SETcc right before a branch on the same flags has a known byte on each
// edge; where one edge never reads it, `mov r8d, imm` does the same work
// without the merge and without waiting for the flags.
//
// Both rewrites change the destination's upper bits, so a backward analysis
// proves that no reader observes them: for each integer register, the
// highest bit any later reader may observe before a complete definition.
// Every opcode it does not model reads all 64 bits and kills nothing.

SWC_BEGIN_NAMESPACE();

namespace PostRaPeephole
{
    namespace
    {
        constexpr uint32_t K_NUM_TRACKED = 32;

        struct IntegerWidthDemand
        {
            // Bits observed in each integer register, counted from bit 0.
            std::array<uint8_t, K_NUM_TRACKED> bits;

            void reset() { bits.fill(64); }

            static bool tracked(const MicroReg reg) { return reg.isInt() && reg.index() < K_NUM_TRACKED; }

            uint8_t of(const MicroReg reg) const { return tracked(reg) ? bits[reg.index()] : 64; }

            void read(const MicroReg reg, const uint32_t width)
            {
                if (tracked(reg))
                    bits[reg.index()] = std::max(bits[reg.index()], static_cast<uint8_t>(std::min<uint32_t>(width, 64)));
            }

            void kill(const MicroReg reg)
            {
                if (tracked(reg))
                    bits[reg.index()] = 0;
            }
        };

        // The integer operations whose result bits below the operand width
        // depend only on the input bits below that width, with no implicit
        // register operand.
        bool isLowBitsOperation(const MicroOp op)
        {
            switch (op)
            {
                case MicroOp::Add:
                case MicroOp::Subtract:
                case MicroOp::And:
                case MicroOp::Or:
                case MicroOp::Xor:
                case MicroOp::Negate:
                case MicroOp::BitwiseNot:
                    return true;
                default:
                    return false;
            }
        }

        // One register operand of a modelled instruction: how many of its bits
        // the instruction reads.
        struct OperandRead
        {
            MicroReg reg;
            uint32_t width;
        };

        // What a modelled instruction does to the integer registers. The
        // destination is killed only when the instruction writes all of it.
        struct IntegerWidthEffect
        {
            MicroReg                  fullDef = MicroReg::invalid();
            SmallVector4<OperandRead> reads;
            bool                      modelled = false;
        };

        bool isFullWidth(const MicroOpBits bits)
        {
            return bits == MicroOpBits::B32 || bits == MicroOpBits::B64;
        }

        IntegerWidthEffect modelIntegerWidth(const MicroInstr& inst, const MicroInstrOperand* ops, const IntegerWidthDemand& after)
        {
            IntegerWidthEffect effect;
            // The encoder may add implicit operands to the use list. They are
            // not named here, so they read every bit.
            if (!ops)
                return effect;

            const auto define = [&](const MicroReg reg, const MicroOpBits bits) {
                if (isFullWidth(bits))
                    effect.fullDef = reg;
            };
            const auto read = [&](const MicroReg reg, const uint32_t width) {
                effect.reads.push_back({reg, width});
            };

            switch (inst.op)
            {
                case MicroInstrOpcode::LoadRegReg:
                    // A copy observes only the source bits its destination passes on.
                    define(ops[0].reg, ops[2].opBits);
                    read(ops[1].reg, std::min<uint32_t>(getNumBits(ops[2].opBits), after.of(ops[0].reg)));
                    break;
                case MicroInstrOpcode::LoadRegImm:
                    define(ops[0].reg, ops[1].opBits);
                    break;
                case MicroInstrOpcode::ClearReg:
                    define(ops[0].reg, ops[1].opBits);
                    break;
                case MicroInstrOpcode::LoadRegMem:
                    define(ops[0].reg, ops[2].opBits);
                    read(ops[1].reg, 64);
                    break;
                case MicroInstrOpcode::LoadAmcRegMem:
                    define(ops[0].reg, ops[3].opBits);
                    read(ops[1].reg, 64);
                    read(ops[2].reg, 64);
                    break;
                case MicroInstrOpcode::LoadZeroExtRegReg:
                case MicroInstrOpcode::LoadSignedExtRegReg:
                    define(ops[0].reg, ops[2].opBits);
                    read(ops[1].reg, getNumBits(ops[3].opBits));
                    break;
                case MicroInstrOpcode::LoadZeroExtRegMem:
                case MicroInstrOpcode::LoadSignedExtRegMem:
                    define(ops[0].reg, ops[2].opBits);
                    read(ops[1].reg, 64);
                    break;
                case MicroInstrOpcode::LoadZeroExtAmcRegMem:
                case MicroInstrOpcode::LoadSignedExtAmcRegMem:
                    define(ops[0].reg, ops[3].opBits);
                    read(ops[1].reg, 64);
                    read(ops[2].reg, 64);
                    break;
                case MicroInstrOpcode::LoadMemReg:
                    read(ops[0].reg, 64);
                    read(ops[1].reg, getNumBits(ops[2].opBits));
                    break;
                case MicroInstrOpcode::LoadMemImm:
                    read(ops[0].reg, 64);
                    break;
                case MicroInstrOpcode::LoadAmcMemReg:
                    read(ops[0].reg, 64);
                    read(ops[1].reg, 64);
                    read(ops[2].reg, getNumBits(ops[4].opBits));
                    break;
                case MicroInstrOpcode::LoadAmcMemImm:
                    read(ops[0].reg, 64);
                    read(ops[1].reg, 64);
                    break;
                case MicroInstrOpcode::CmpRegReg:
                    read(ops[0].reg, getNumBits(ops[2].opBits));
                    read(ops[1].reg, getNumBits(ops[2].opBits));
                    break;
                case MicroInstrOpcode::CmpRegImm:
                    read(ops[0].reg, getNumBits(ops[1].opBits));
                    break;
                case MicroInstrOpcode::CmpMemReg:
                    read(ops[0].reg, 64);
                    read(ops[1].reg, getNumBits(ops[2].opBits));
                    break;
                case MicroInstrOpcode::CmpMemImm:
                    read(ops[0].reg, 64);
                    break;
                case MicroInstrOpcode::SetCondReg:
                    // A byte write merged into the destination: the bits above
                    // it pass through with their later demand.
                    read(ops[0].reg, after.of(ops[0].reg));
                    break;
                case MicroInstrOpcode::OpUnaryReg:
                    if (!isLowBitsOperation(ops[2].microOp))
                        return effect;
                    define(ops[0].reg, ops[1].opBits);
                    read(ops[0].reg, getNumBits(ops[1].opBits));
                    break;
                case MicroInstrOpcode::OpBinaryRegImm:
                    if (!isLowBitsOperation(ops[2].microOp))
                        return effect;
                    define(ops[0].reg, ops[1].opBits);
                    read(ops[0].reg, getNumBits(ops[1].opBits));
                    break;
                case MicroInstrOpcode::OpBinaryRegReg:
                    if (!isLowBitsOperation(ops[3].microOp) || !ops[1].reg.isInt())
                        return effect;
                    define(ops[0].reg, ops[2].opBits);
                    read(ops[0].reg, getNumBits(ops[2].opBits));
                    read(ops[1].reg, getNumBits(ops[2].opBits));
                    break;
                case MicroInstrOpcode::OpBinaryRegMem:
                    if (!isLowBitsOperation(ops[3].microOp))
                        return effect;
                    define(ops[0].reg, ops[2].opBits);
                    read(ops[0].reg, getNumBits(ops[2].opBits));
                    read(ops[1].reg, 64);
                    break;
                default:
                    return effect;
            }

            // Only integer destinations take part; a float destination is
            // outside the tracked set and kills nothing here.
            if (!effect.fullDef.isInt())
                effect.fullDef = MicroReg::invalid();
            effect.modelled = true;
            return effect;
        }

        constexpr int32_t K_NO_ACTION       = -1;
        constexpr int32_t K_UNKNOWN_ACTIONS = -2;

        // The rewrites this sweep already queued, by instruction slot. The
        // analysis reads the program those rewrites leave behind.
        struct PendingActions
        {
            std::vector<int32_t> bySlot;

            static bool touchesControlFlow(const MicroInstrOpcode op)
            {
                const auto flags = MicroInstr::info(op).flags;
                return op == MicroInstrOpcode::Label ||
                       flags.has(MicroInstrFlagsE::JumpInstruction) ||
                       flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
                       flags.has(MicroInstrFlagsE::IsCallInstruction);
            }

            // False when a queued rewrite changes control flow, which the
            // instruction graph would no longer describe.
            bool build(const Context& ctx)
            {
                bySlot.assign(ctx.storage->slotCount(), K_NO_ACTION);
                for (size_t index = 0; index < ctx.actions.size(); ++index)
                {
                    const Action&     action = ctx.actions[index];
                    const MicroInstr* inst   = ctx.storage->ptr(action.ref);
                    if (!inst || touchesControlFlow(inst->op) || (!action.erase && touchesControlFlow(action.newOp)))
                        return false;
                    int32_t& slot = bySlot[action.ref.get()];
                    slot          = slot == K_NO_ACTION ? static_cast<int32_t>(index) : K_UNKNOWN_ACTIONS;
                }
                return true;
            }
        };

        // A queued rewrite, as the instruction it becomes. Every register its
        // modelled form names is listed in the effect, so no use list is needed.
        void transferPendingAction(IntegerWidthDemand& demand, const Context& ctx, const int32_t actionIndex)
        {
            if (actionIndex == K_UNKNOWN_ACTIONS)
            {
                demand.reset();
                return;
            }
            const Action& action = ctx.actions[static_cast<size_t>(actionIndex)];
            if (action.erase)
                return;
            MicroInstr rewritten;
            rewritten.op          = action.newOp;
            rewritten.numOperands = action.numOps;
            const auto effect     = modelIntegerWidth(rewritten, action.ops, demand);
            if (!effect.modelled)
            {
                demand.reset();
                return;
            }
            if (effect.fullDef.isValid())
                demand.kill(effect.fullDef);
            for (const OperandRead& operand : effect.reads)
                demand.read(operand.reg, operand.width);
        }

        void transferIntegerWidthDemand(IntegerWidthDemand& demand, const Context& ctx, const PendingActions& pending, const MicroInstrRef ref)
        {
            if (ctx.isClaimed(ref))
            {
                // A claimed instruction without a queued action keeps its form.
                const int32_t actionIndex = pending.bySlot[ref.get()];
                if (actionIndex != K_NO_ACTION)
                {
                    transferPendingAction(demand, ctx, actionIndex);
                    return;
                }
            }

            const MicroInstr& inst = *ctx.storage->ptr(ref);
            const auto&       info = MicroInstr::info(inst.op);
            if (inst.op == MicroInstrOpcode::Ret && ctx.passContext)
            {
                // Only the return value and the registers the caller keeps
                // survive a return. Each keeps every bit.
                demand.bits.fill(0);
                const auto& conv = CallConv::get(ctx.passContext->callConvKind);
                demand.read(conv.intReturn, 64);
                demand.read(conv.stackPointer, 64);
                demand.read(conv.framePointer, 64);
                for (const MicroReg reg : conv.intPersistentRegs)
                    demand.read(reg, 64);
                for (uint32_t index = 0; index < K_NUM_TRACKED; ++index)
                {
                    const MicroReg reg = MicroReg::intReg(index);
                    if (ctx.passContext->extraReturnRegsOnRet & MicroPassHelpers::MicroPhysLiveness::maskOf(reg))
                        demand.read(reg, 64);
                }
                return;
            }
            if (inst.op == MicroInstrOpcode::Trap)
            {
                demand.bits.fill(0);
                return;
            }
            if (info.flags.has(MicroInstrFlagsE::IsCallInstruction))
            {
                // A call replaces what it clobbers and reads its arguments whole.
                const auto useDef = inst.collectUseDef(*ctx.operands, ctx.encoder);
                for (const MicroReg defined : useDef.defs)
                    demand.kill(defined);
                for (const MicroReg used : useDef.uses)
                    demand.read(used, 64);
                return;
            }
            if (info.flags.has(MicroInstrFlagsE::TerminatorInstruction) && !info.flags.has(MicroInstrFlagsE::JumpInstruction))
            {
                demand.reset();
                return;
            }

            const auto* ops    = inst.ops(*ctx.operands);
            const auto  effect = modelIntegerWidth(inst, ops, demand);
            const auto  useDef = inst.collectUseDef(*ctx.operands, ctx.encoder);
            if (!effect.modelled)
            {
                // Unknown instructions read every bit and kill nothing.
                for (const MicroReg used : useDef.uses)
                    demand.read(used, 64);
                return;
            }

            if (effect.fullDef.isValid())
                demand.kill(effect.fullDef);
            for (const MicroReg used : useDef.uses)
            {
                // A use the model does not name reads every bit.
                uint32_t width = 64;
                bool     named = false;
                for (const OperandRead& operand : effect.reads)
                {
                    if (operand.reg != used)
                        continue;
                    width = named ? std::max(width, operand.width) : operand.width;
                    named = true;
                }
                demand.read(used, width);
            }
        }

        struct IntegerWidthAnalysis
        {
            struct Block
            {
                uint32_t           begin;
                uint32_t           end;
                IntegerWidthDemand input{};
            };

            const MicroControlFlowGraph*   cfg = nullptr;
            std::span<const MicroInstrRef> refs;
            std::vector<Block>             blocks;
            std::vector<uint32_t>          blockFor;
            std::vector<uint32_t>          pending;
            std::vector<bool>              queued;
            PendingActions                 pendingActions;

            IntegerWidthDemand outputDemand(const Block& block) const
            {
                IntegerWidthDemand demand{};
                const auto&        successors = cfg->successors(block.end - 1);
                if (successors.empty())
                    demand.reset();
                for (const uint32_t successor : successors)
                {
                    const auto& input = blocks[blockFor[successor]].input;
                    for (size_t reg = 0; reg < demand.bits.size(); ++reg)
                        demand.bits[reg] = std::max(demand.bits[reg], input.bits[reg]);
                }
                return demand;
            }

            bool build(const Context& ctx)
            {
                if (!ctx.builder || !pendingActions.build(ctx))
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
                        transferIntegerWidthDemand(demand, ctx, pendingActions, refs[--i]);
                    if (demand.bits == block.input.bits)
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
        };

        // Bits of `reg` read on entry to instruction `index`, which starts a block.
        bool demandOnEntry(uint8_t& out, const IntegerWidthAnalysis& analysis, const uint32_t index, const MicroReg reg)
        {
            const auto& block = analysis.blocks[analysis.blockFor[index]];
            if (block.begin != index)
                return false;
            out = block.input.of(reg);
            return true;
        }

        // Write the constant `load` at `index`, above the compare that feeds the
        // branch after it, so the compare and the jump stay adjacent and fuse.
        // The compare must not touch the constant's register.
        bool tryPlaceConstantAboveCompare(Context& ctx, const IntegerWidthAnalysis& analysis, const uint32_t index, const std::span<const MicroInstrOperand> load)
        {
            if (index == 0 || analysis.blockFor[index - 1] != analysis.blockFor[index])
                return false;
            const MicroInstrRef ref    = analysis.refs[index];
            const MicroInstrRef cmpRef = analysis.refs[index - 1];
            const MicroInstr*   cmp    = ctx.storage->ptr(cmpRef);
            const auto*         cmpOps = cmp->ops(*ctx.operands);
            if (ctx.isClaimed(cmpRef) || !cmpOps || !MicroInstr::isCompareOrTest(cmp->op))
                return false;
            // RIP-relative comparisons cannot fuse. Keep their displacement relocation
            // attached to the original instruction.
            if (MicroInstr::isRelocatableMemoryAccess(cmp->op) &&
                cmpOps[MicroInstr::info(cmp->op).memBaseOperandIndex].reg.isInstructionPointer())
                return false;
            const auto touch = MicroPassHelpers::regTouch(*cmp, *ctx.operands, load[0].reg, ctx.encoder);
            if (touch.use || touch.def || !ctx.claimAll({cmpRef, ref}))
                return false;
            ctx.emitRewrite(cmpRef, MicroInstrOpcode::LoadRegImm, load, true);
            ctx.emitRewrite(ref, cmp->op, std::span{cmpOps, cmp->numOperands}, true);
            return true;
        }

        // `setcc r` right before `jcc` on the same flags: each edge knows the
        // byte. When one edge never reads `r` and the other reads only that
        // byte, a constant move writes the whole register and leaves the
        // flags alone, so the result no longer waits for the flags or merges
        // into the register's previous value.
        bool tryMaterializeBranchedCondition(Context& ctx, const IntegerWidthAnalysis& analysis, const uint32_t setIndex)
        {
            const auto&    cfg       = *analysis.cfg;
            const uint32_t jumpIndex = setIndex + 1;
            if (jumpIndex >= analysis.refs.size())
                return false;
            const MicroInstrRef setRef  = analysis.refs[setIndex];
            const MicroInstrRef jumpRef = analysis.refs[jumpIndex];
            const MicroInstr*   set     = ctx.storage->ptr(setRef);
            const MicroInstr*   jump    = ctx.storage->ptr(jumpRef);
            if (ctx.isClaimed(setRef) || ctx.isClaimed(jumpRef) ||
                set->op != MicroInstrOpcode::SetCondReg || jump->op != MicroInstrOpcode::JumpCond)
                return false;
            const auto* setOps  = set->ops(*ctx.operands);
            const auto* jumpOps = jump->ops(*ctx.operands);
            if (!setOps || !jumpOps || !setOps[0].reg.isInt() || ctx.isPrivateFrameBase(setOps[0].reg))
                return false;

            // The byte SETcc leaves on the taken edge.
            uint64_t  takenValue = 0;
            MicroCond inverse;
            if (jumpOps[0].cpuCond == setOps[1].cpuCond)
                takenValue = 1;
            else if (!MicroPassHelpers::invertLayoutBranchCondition(inverse, setOps[1].cpuCond) || inverse != jumpOps[0].cpuCond)
                return false;

            const auto& successors = cfg.successors(jumpIndex);
            if (successors.size() != 2 || successors[0] == successors[1])
                return false;
            const uint32_t fallthrough = jumpIndex + 1;
            const uint32_t taken       = successors[0] == fallthrough ? successors[1] : successors[0];
            if (successors[0] != fallthrough && successors[1] != fallthrough)
                return false;

            const MicroReg reg = setOps[0].reg;
            uint8_t        takenDemand;
            uint8_t        fallthroughDemand;
            if (!demandOnEntry(takenDemand, analysis, taken, reg) || !demandOnEntry(fallthroughDemand, analysis, fallthrough, reg))
                return false;

            uint64_t value;
            if (!fallthroughDemand && takenDemand <= 8)
                value = takenValue;
            else if (!takenDemand && fallthroughDemand <= 8)
                value = takenValue ^ 1;
            else
                return false;

            MicroInstrOperand load[3] = {};
            load[0].reg               = reg;
            load[1].opBits            = MicroOpBits::B32;
            load[2].setImmediateValue(ApInt(value, 64));

            if (tryPlaceConstantAboveCompare(ctx, analysis, setIndex, load))
                return true;
            if (!ctx.claimAll({setRef}))
                return false;
            ctx.emitRewrite(setRef, MicroInstrOpcode::LoadRegImm, load, true);
            return true;
        }

        // A constant move between a compare and the jump it feeds splits a pair
        // that would fuse. The move leaves the flags alone, so it can go above
        // the compare when the compare does not touch its register.
        bool tryMoveConstantAboveCompare(Context& ctx, const IntegerWidthAnalysis& analysis, const uint32_t loadIndex)
        {
            const uint32_t jumpIndex = loadIndex + 1;
            if (jumpIndex >= analysis.refs.size() || analysis.blockFor[jumpIndex] != analysis.blockFor[loadIndex])
                return false;
            const MicroInstrRef loadRef = analysis.refs[loadIndex];
            const MicroInstr*   load    = ctx.storage->ptr(loadRef);
            const MicroInstr*   jump    = ctx.storage->ptr(analysis.refs[jumpIndex]);
            if (ctx.isClaimed(loadRef) || load->op != MicroInstrOpcode::LoadRegImm || jump->op != MicroInstrOpcode::JumpCond)
                return false;
            const auto* loadOps = load->ops(*ctx.operands);
            if (!loadOps || !loadOps[0].reg.isInt() || load->numOperands != 3)
                return false;
            MicroInstrOperand copy[3];
            std::copy_n(loadOps, 3, copy);
            return tryPlaceConstantAboveCompare(ctx, analysis, loadIndex, copy);
        }

        // A join that copies a byte with `movzx d, s8`, where `s` dies: when
        // every incoming edge builds that byte as the last write of `s` on its
        // block, with `setcc s`, a clear or a byte-sized constant, and nothing
        // after it on the block touches `s` or `d`, each edge builds the byte
        // in `d` instead and the copy goes. The other successors of those
        // blocks must observe neither register. `setcc d` keeps the old upper
        // bits of `d`, so only the low byte may be read after the join.
        bool isRenamableJoinedByte(const MicroInstr& inst, const MicroInstrOperand* ops, const MicroReg reg)
        {
            if (!ops || ops[0].reg != reg)
                return false;
            switch (inst.op)
            {
                case MicroInstrOpcode::SetCondReg:
                    return true;
                case MicroInstrOpcode::ClearReg:
                    return isFullWidth(ops[1].opBits);
                case MicroInstrOpcode::LoadRegImm:
                    return isFullWidth(ops[1].opBits) && ops[2].valueU64 <= 0xFF;
                default:
                    return false;
            }
        }

        bool tryRenameJoinedByte(Context& ctx, const IntegerWidthAnalysis& analysis, const uint32_t copyIndex, const IntegerWidthDemand& after)
        {
            const auto& cfg     = *analysis.cfg;
            const auto& block   = analysis.blocks[analysis.blockFor[copyIndex]];
            const auto  copyRef = analysis.refs[copyIndex];
            const auto* copy    = ctx.storage->ptr(copyRef);
            const auto* ops     = copy->ops(*ctx.operands);
            if (copyIndex == 0 || block.begin != copyIndex - 1 || ctx.isClaimed(copyRef) ||
                copy->op != MicroInstrOpcode::LoadZeroExtRegReg || !ops || ops[3].opBits != MicroOpBits::B8 || !isFullWidth(ops[2].opBits) ||
                ctx.storage->ptr(analysis.refs[block.begin])->op != MicroInstrOpcode::Label)
                return false;
            const MicroReg dst = ops[0].reg;
            const MicroReg src = ops[1].reg;
            if (!IntegerWidthDemand::tracked(dst) || !IntegerWidthDemand::tracked(src) || dst == src ||
                ctx.isPrivateFrameBase(dst) || ctx.isPrivateFrameBase(src) ||
                dst == ctx.stackPointer || dst == ctx.framePointer || src == ctx.stackPointer || src == ctx.framePointer)
                return false;
            if (after.of(src) != 0 || after.of(dst) > 8)
                return false;

            const auto& predecessors = cfg.predecessors(block.begin);
            if (predecessors.empty())
                return false;
            SmallVector<MicroInstrRef> claims;
            SmallVector<uint32_t>      defs;
            claims.push_back(copyRef);
            for (const uint32_t predecessor : predecessors)
            {
                const auto& from = analysis.blocks[analysis.blockFor[predecessor]];
                if (from.end != predecessor + 1)
                    return false;
                bool found = false;
                for (uint32_t i = from.end; i > from.begin && !found;)
                {
                    const MicroInstrRef ref  = analysis.refs[--i];
                    const MicroInstr*   inst = ctx.storage->ptr(ref);
                    if (ctx.isClaimed(ref))
                        return false;
                    const auto touchSrc = MicroPassHelpers::regTouch(*inst, *ctx.operands, src, ctx.encoder);
                    const auto touchDst = MicroPassHelpers::regTouch(*inst, *ctx.operands, dst, ctx.encoder);
                    if (!touchSrc.any() && !touchDst.any())
                        continue;
                    if (touchDst.any() || !isRenamableJoinedByte(*inst, inst->ops(*ctx.operands), src))
                        return false;
                    for (const uint32_t successor : cfg.successors(from.end - 1))
                    {
                        if (successor == block.begin)
                            continue;
                        uint8_t srcDemand;
                        uint8_t dstDemand;
                        if (!demandOnEntry(srcDemand, analysis, successor, src) || !demandOnEntry(dstDemand, analysis, successor, dst) ||
                            srcDemand || dstDemand)
                            return false;
                    }
                    if (std::ranges::find(defs, i) == defs.end())
                    {
                        defs.push_back(i);
                        claims.push_back(ref);
                    }
                    found = true;
                }
                if (!found)
                    return false;
            }

            if (!ctx.claimAll(std::span<const MicroInstrRef>{claims.data(), claims.size()}))
                return false;
            for (const uint32_t index : defs)
            {
                const MicroInstrRef ref  = analysis.refs[index];
                const MicroInstr*   inst = ctx.storage->ptr(ref);
                MicroInstrOperand   renamed[Action::K_MAX_OPS];
                std::copy_n(inst->ops(*ctx.operands), inst->numOperands, renamed);
                renamed[0].reg = dst;
                ctx.emitRewrite(ref, inst->op, std::span{renamed, inst->numOperands}, true);
            }
            ctx.emitErase(copyRef);
            return true;
        }

        bool isNarrowIntegerCopy(const MicroInstr& inst, const MicroInstrOperand* ops)
        {
            return inst.op == MicroInstrOpcode::LoadRegReg && ops &&
                   ops[0].reg.isInt() && ops[1].reg.isInt() && ops[0].reg != ops[1].reg &&
                   (ops[2].opBits == MicroOpBits::B8 || ops[2].opBits == MicroOpBits::B16);
        }
    }

    void rewriteUnobservedPartialWrites(Context& ctx)
    {
        if (!ctx.builder || !ctx.encoder)
            return;
        const auto& cfg = ctx.builder->controlFlowGraph();
        if (!cfg.supportsDeadCodeLiveness() || cfg.hasUnsupportedControlFlowForCfgLiveness())
            return;

        const auto refs      = cfg.instructionRefs();
        bool       candidate = false;
        for (uint32_t i = 0; i < refs.size() && !candidate; ++i)
        {
            const auto* inst = ctx.storage->ptr(refs[i]);
            if (ctx.isClaimed(refs[i]))
                continue;
            switch (inst->op)
            {
                case MicroInstrOpcode::SetCondReg:
                case MicroInstrOpcode::LoadZeroExtRegReg:
                    candidate = true;
                    break;
                case MicroInstrOpcode::LoadRegImm:
                    candidate = i + 1 < refs.size() && ctx.storage->ptr(refs[i + 1])->op == MicroInstrOpcode::JumpCond;
                    break;
                default:
                    candidate = isNarrowIntegerCopy(*inst, inst->ops(*ctx.operands));
                    break;
            }
        }
        if (!candidate)
            return;

        thread_local IntegerWidthAnalysis analysis;
        if (!analysis.build(ctx))
            return;

        // Renaming a joined byte removes a copy that kills its destination,
        // which the demand of this sweep does not see, so one rename runs
        // alone in its sweep.
        for (const auto& block : analysis.blocks)
        {
            auto demand = analysis.outputDemand(block);
            for (uint32_t i = block.end; i > block.begin;)
            {
                const auto ref = refs[--i];
                if (ctx.storage->ptr(ref)->op == MicroInstrOpcode::LoadZeroExtRegReg && tryRenameJoinedByte(ctx, analysis, i, demand))
                    return;
                transferIntegerWidthDemand(demand, ctx, analysis.pendingActions, ref);
            }
        }

        for (const auto& block : analysis.blocks)
        {
            auto demand = analysis.outputDemand(block);
            for (uint32_t i = block.end; i > block.begin;)
            {
                const auto  ref  = refs[--i];
                const auto* inst = ctx.storage->ptr(ref);
                const auto* ops  = inst->ops(*ctx.operands);
                if (inst->op == MicroInstrOpcode::SetCondReg)
                    tryMaterializeBranchedCondition(ctx, analysis, i);
                else if (inst->op == MicroInstrOpcode::LoadRegImm)
                    tryMoveConstantAboveCompare(ctx, analysis, i);
                if (!ctx.isClaimed(ref) && isNarrowIntegerCopy(*inst, ops) &&
                    demand.of(ops[0].reg) <= getNumBits(ops[2].opBits) &&
                    !ctx.isPrivateFrameBase(ops[0].reg))
                {
                    MicroInstrOperand extend[4] = {};
                    extend[0].reg               = ops[0].reg;
                    extend[1].reg               = ops[1].reg;
                    extend[2].opBits            = MicroOpBits::B32;
                    extend[3].opBits            = ops[2].opBits;

                    MicroInstr probe;
                    probe.op          = MicroInstrOpcode::LoadZeroExtRegReg;
                    probe.numOperands = 4;
                    MicroConformanceIssue issue;
                    if (!ctx.encoder->queryConformanceIssue(issue, probe, extend) && ctx.claimAll({ref}))
                        ctx.emitRewrite(ref, MicroInstrOpcode::LoadZeroExtRegReg, extend, true);
                }
                transferIntegerWidthDemand(demand, ctx, analysis.pendingActions, ref);
            }
        }
    }
}

SWC_END_NAMESPACE();
