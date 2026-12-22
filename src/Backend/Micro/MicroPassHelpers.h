#pragma once
#include "Backend/Micro/MicroInstr.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroStorage.h"
#include "Support/Core/PointerSet.h"
#include "Support/Core/RefTypes.h"
#include "Support/Math/Fold.h"

SWC_BEGIN_NAMESPACE();

struct MicroPassContext;
struct MicroFrameObject;
class MicroControlFlowGraph;
class MicroBuilder;
class MicroSsaState;

namespace MicroPassHelpers
{
    using MicroOptimizationLimits::Helpers::K_MAX_ROOT_CHAIN;

    void invalidateCfgAndSsa(MicroPassContext& context);

    // A call, a jump or any other terminator.
    inline bool transfersControl(const MicroInstr& inst)
    {
        const MicroInstrFlags flags = MicroInstr::info(inst.op).flags;
        return flags.has(MicroInstrFlagsE::TerminatorInstruction) || flags.has(MicroInstrFlagsE::JumpInstruction) || flags.has(MicroInstrFlagsE::IsCallInstruction);
    }

    // Control can enter at the instruction or leave through it, so a scan of consecutive
    // instructions stops there.
    inline bool endsStraightLine(const MicroInstr& inst)
    {
        return inst.op == MicroInstrOpcode::Label || transfersControl(inst);
    }

    // On x64 these ALU operations set ZF/SF/PF from their result, as `cmp result, 0` does.
    // Multiply leaves those flags undefined and shifts depend on the count.
    inline bool isFlagReuseSafeMicroOp(const MicroOp op)
    {
        switch (op)
        {
            case MicroOp::Add:
            case MicroOp::Subtract:
            case MicroOp::And:
            case MicroOp::Or:
            case MicroOp::Xor:
                return true;
            default:
                return false;
        }
    }

    // Matches a 64-bit add or subtract of an immediate to the stack pointer and reads its amount.
    inline bool matchStackAdjust(uint64_t& outAmount, const MicroInstr& inst, const MicroInstrOperand* ops, MicroReg stackPointer, MicroOp op)
    {
        if (inst.op != MicroInstrOpcode::OpBinaryRegImm || !ops || ops[0].reg != stackPointer || ops[1].opBits != MicroOpBits::B64 ||
            ops[2].microOp != op || ops[3].hasWideImmediateValue())
            return false;

        outAmount = ops[3].valueU64;
        return true;
    }

    struct RegTouch
    {
        bool use = false;
        bool def = false;

        bool any() const { return use || def; }
    };

    template<bool IncludeAlsoDef>
    inline RegTouch regTouchImpl(const MicroInstr& inst, const MicroOperandStorage& operands, MicroReg reg, const Encoder* encoder, MicroReg alsoDef)
    {
        const MicroInstrDef& info = MicroInstr::info(inst.op);
        if (info.flags.has(MicroInstrFlagsE::IsCallInstruction) ||
            (encoder && info.flags.has(MicroInstrFlagsE::EncoderRegUseDef)))
        {
            const MicroInstrUseDef useDef = inst.collectUseDef(operands, encoder);
            return {microRegSpanContains(useDef.uses.span(), reg),
                    microRegSpanContains(useDef.defs.span(), reg) ||
                        (IncludeAlsoDef && alsoDef.isValid() && microRegSpanContains(useDef.defs.span(), alsoDef))};
        }

        RegTouch touch;
        if (const MicroInstrOperand* ops = inst.ops(operands))
        {
            const auto modes = info.resolvedRegModes(ops);
            for (size_t i = 0; i < modes.size(); ++i)
            {
                if (modes[i] == MicroInstrRegMode::None)
                    continue;
                if (ops[i].reg == reg)
                {
                    touch.use |= modes[i] == MicroInstrRegMode::Use || modes[i] == MicroInstrRegMode::UseDef;
                    touch.def |= modes[i] == MicroInstrRegMode::Def || modes[i] == MicroInstrRegMode::UseDef;
                }
                if constexpr (IncludeAlsoDef)
                {
                    if (alsoDef.isValid() && ops[i].reg == alsoDef)
                        touch.def |= modes[i] == MicroInstrRegMode::Def || modes[i] == MicroInstrRegMode::UseDef;
                }
            }
        }
        return touch;
    }

    inline RegTouch regTouch(const MicroInstr& inst, const MicroOperandStorage& operands, MicroReg reg, const Encoder* encoder)
    {
        return regTouchImpl<false>(inst, operands, reg, encoder, MicroReg::invalid());
    }

    inline RegTouch regTouch(const MicroInstr& inst, const MicroOperandStorage& operands, MicroReg reg, const Encoder* encoder, MicroReg alsoDef)
    {
        return regTouchImpl<true>(inst, operands, reg, encoder, alsoDef);
    }

    // Integer result width, before the architectural zero extension of a
    // 32-bit definition. Later size operands describe inputs or addresses.
    inline uint32_t integerResultBits(const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        if (inst.op == MicroInstrOpcode::SetCondReg)
            return 8;
        const auto mask = MicroInstr::info(inst.op).opBitsMask;
        return mask ? getNumBits(ops[std::countr_zero(mask)].opBits) : 64;
    }

    struct RegDefinitionSummary
    {
        uint32_t count    = 0;
        uint32_t lastSlot = 0;
    };

    struct FramePrivacy
    {
        FlatKeySet                 frameDerived; // registers by packed form
        std::vector<MicroInstrRef> escapes;
        bool                       framePrivate = true;

        bool isFrame(MicroReg reg, MicroReg stackPointer) const
        {
            return reg == stackPointer || frameDerived.contains(reg.packed);
        }
    };

    // A frame stays private when every derived address is only propagated or
    // used as a memory base. Passing or storing an address exposes the frame.
    // 'definitions' is keyed by the packed register.
    FramePrivacy analyzeFramePrivacy(const MicroPassContext& context, std::span<const MicroInstrRef> refs, std::span<const MicroInstrUseDef> useDefs, const FlatKeyMap<RegDefinitionSummary>& definitions, bool collectEscapes = false);
    FramePrivacy analyzeFramePrivacy(const MicroPassContext& context, std::span<const MicroInstrRef> refs, std::span<const MicroInstrUseDef* const> useDefs, const FlatKeyMap<RegDefinitionSummary>& definitions, bool collectEscapes = false);

    // SP displacement from a captured frame base at each reachable instruction.
    // Conflicting paths and unmodelled SP definitions leave the offset unknown.
    FlatKeyMap<uint64_t> collectStackPointerOffsets(const MicroPassContext& context, MicroInstrRef frameBaseRef, uint64_t frameBaseOffset);

    // The integer comparison conditions accepted by branch layout rewrites.
    inline bool invertLayoutBranchCondition(MicroCond& outInverted, MicroCond cond)
    {
        switch (cond)
        {
            case MicroCond::Equal: outInverted = MicroCond::NotEqual; return true;
            case MicroCond::NotEqual: outInverted = MicroCond::Equal; return true;
            case MicroCond::Zero: outInverted = MicroCond::NotZero; return true;
            case MicroCond::NotZero: outInverted = MicroCond::Zero; return true;
            case MicroCond::Below: outInverted = MicroCond::AboveOrEqual; return true;
            case MicroCond::AboveOrEqual: outInverted = MicroCond::Below; return true;
            case MicroCond::BelowOrEqual: outInverted = MicroCond::Above; return true;
            case MicroCond::Above: outInverted = MicroCond::BelowOrEqual; return true;
            case MicroCond::Less: outInverted = MicroCond::GreaterOrEqual; return true;
            case MicroCond::GreaterOrEqual: outInverted = MicroCond::Less; return true;
            case MicroCond::LessOrEqual: outInverted = MicroCond::Greater; return true;
            case MicroCond::Greater: outInverted = MicroCond::LessOrEqual; return true;
            default: return false;
        }
    }

    // Condition code after swapping the operands of an integer compare.
    // Conditions without a direct swapped form return false.
    inline bool swapCompareCondition(MicroCond& out, MicroCond in)
    {
        switch (in)
        {
            case MicroCond::Equal: out = MicroCond::Equal; return true;
            case MicroCond::NotEqual: out = MicroCond::NotEqual; return true;
            case MicroCond::Zero: out = MicroCond::Zero; return true;
            case MicroCond::NotZero: out = MicroCond::NotZero; return true;
            case MicroCond::Above: out = MicroCond::Below; return true;
            case MicroCond::AboveOrEqual: out = MicroCond::BelowOrEqual; return true;
            case MicroCond::Below: out = MicroCond::Above; return true;
            case MicroCond::BelowOrEqual: out = MicroCond::AboveOrEqual; return true;
            case MicroCond::Greater: out = MicroCond::Less; return true;
            case MicroCond::GreaterOrEqual: out = MicroCond::LessOrEqual; return true;
            case MicroCond::Less: out = MicroCond::Greater; return true;
            case MicroCond::LessOrEqual: out = MicroCond::GreaterOrEqual; return true;
            default: return false;
        }
    }

    // Unsigned orders and equality: the conditions whose verdict is unchanged when a compare of
    // zero-extended values is narrowed to the source width. Signed orders are not, because
    // 0x80..0xFF flip sign at the narrow width.
    inline bool isUnsignedOrEqualityCondition(MicroCond cond)
    {
        switch (cond)
        {
            case MicroCond::Equal:
            case MicroCond::NotEqual:
            case MicroCond::Zero:
            case MicroCond::NotZero:
            case MicroCond::Below:
            case MicroCond::BelowOrEqual:
            case MicroCond::NotAbove:
            case MicroCond::Above:
            case MicroCond::AboveOrEqual:
                return true;
            default:
                return false;
        }
    }

    inline bool isVariableScalarShiftOp(MicroOp op)
    {
        return isScalarShiftOp(op);
    }

    // The width at which a binary register op reads its source register. The width
    // operand names the destination; an integer-to-float conversion reads an integer
    // source of its own width: 64 bits for cvtsi2ss from a qword, 32 bits for
    // cvtsi2sd from a dword.
    inline MicroOpBits binarySourceReadBits(MicroOp op, MicroOpBits opBits)
    {
        switch (op)
        {
            case MicroOp::ConvertInt64ToFloat32:
            case MicroOp::ConvertUIntToFloat64:
                return MicroOpBits::B64;
            case MicroOp::ConvertInt32ToFloat64:
                return MicroOpBits::B32;
            default:
                return opBits;
        }
    }

    inline uint64_t extendImmediateBits(uint64_t value, MicroOpBits srcBits, MicroOpBits dstBits, bool isSigned)
    {
        const uint64_t srcMask = getBitsMask(srcBits);
        uint64_t       masked  = value & srcMask;
        if (isSigned)
        {
            const uint32_t srcBitsNum = getNumBits(srcBits);
            const uint64_t signBit    = 1ULL << (srcBitsNum - 1);
            if (masked & signBit)
                masked |= ~srcMask;
        }
        return masked & getBitsMask(dstBits);
    }

    inline bool instructionReadsMemory(const MicroInstr& inst)
    {
        const MicroInstrDef& info = MicroInstr::info(inst.op);
        if (info.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands) &&
            !info.flags.has(MicroInstrFlagsE::WritesMemory) &&
            inst.op != MicroInstrOpcode::LoadAddrRegMem)
            return true;

        return inst.op == MicroInstrOpcode::LoadAmcRegMem ||
               inst.op == MicroInstrOpcode::LoadSignedExtAmcRegMem ||
               inst.op == MicroInstrOpcode::LoadZeroExtAmcRegMem ||
               inst.op == MicroInstrOpcode::OpBinaryRegAmcMem ||
               inst.op == MicroInstrOpcode::OpBinaryRegRegAmcMem ||
               inst.op == MicroInstrOpcode::CmpAmcReg ||
               inst.op == MicroInstrOpcode::CmpRegAmc ||
               inst.op == MicroInstrOpcode::CmpAmcImm ||
               inst.op == MicroInstrOpcode::VecUnaryAmcRegMem ||
               inst.op == MicroInstrOpcode::VecInsertHigh64Amc;
    }

    // An atomic operation: the volatile load of 'Swag.atomicLoad', the volatile store of 'Swag.atomicStore',
    // the exchange of 'Swag.atomicExchange', and the compare-exchange behind the other atomic intrinsics. Each is an ordering point another
    // thread synchronizes with, so no ordinary access may move across it, be forwarded across it,
    // or be merged with an access on its other side - not even one the pass otherwise proves
    // unchanged, such as a private global this function never writes.
    inline bool isAtomicOrdering(const MicroInstr& inst, const MicroInstrOperand* ops)
    {
        if (inst.op == MicroInstrOpcode::LoadVolatileRegMem || inst.op == MicroInstrOpcode::StoreVolatileMemReg ||
            inst.op == MicroInstrOpcode::CompareExchangeRegMemReg)
            return true;
        // OpBinaryMemReg: [memReg, reg, opBits, microOp, memOffset]. Without its operands, assume
        // the exchange.
        return inst.op == MicroInstrOpcode::OpBinaryMemReg && (!ops || ops[3].microOp == MicroOp::Exchange);
    }

    // Immediate-dominator tree over the per-instruction CFG
    // (Cooper-Harvey-Kennedy). Shared by the passes that reason about
    // dominance on the linear instruction stream (LICM, value numbering).
    struct MicroDomTree
    {
        static constexpr uint32_t K_INVALID_NODE = std::numeric_limits<uint32_t>::max();

        // DFS intervals in the dominator tree. A subtree is a contiguous range;
        // querying ancestry needs no walk through the immediate dominators.
        std::vector<uint32_t> subtreeBegin;
        std::vector<uint32_t> subtreeEnd;

        bool reachable(uint32_t node) const { return node < subtreeBegin.size() && subtreeBegin[node] != K_INVALID_NODE; }

        bool dominates(uint32_t a, uint32_t b) const
        {
            if (!reachable(a) || !reachable(b))
                return false;
            return subtreeBegin[a] <= subtreeBegin[b] && subtreeBegin[b] < subtreeEnd[a];
        }
    };

    // In a forward-only graph, node indices are already a topological rank.
    inline uint32_t intersectForwardIdom(uint32_t lhs, uint32_t rhs, const std::vector<uint32_t>& idom)
    {
        while (lhs != rhs)
        {
            while (lhs > rhs)
                lhs = idom[lhs];
            while (rhs > lhs)
                rhs = idom[rhs];
        }

        return lhs;
    }

    // An SSA snapshot of the same graph already has the entry-rooted dominance
    // intervals, whether or not its values are current. Use it when available;
    // standalone and nonzero-entry callers keep the same graph analysis without
    // constructing SSA for this query.
    MicroDomTree computeInstructionDominators(const MicroControlFlowGraph& cfg, uint32_t entry, const MicroSsaState* ssa = nullptr);

    // Exact flag-level complement. Sign has no complement in MicroCond.
    bool invertCondition(MicroCond& outCondition, MicroCond condition);

    // The operand holding the condition code, for the opcodes that read the CPU flags through one.
    // Inline: the combine passes ask this of every instruction they scan.
    inline bool conditionOperandIndex(MicroInstrOpcode op, uint8_t& outIdx)
    {
        switch (op)
        {
            case MicroInstrOpcode::JumpCond:
            case MicroInstrOpcode::JumpCondImm:
                outIdx = 0;
                return true;
            case MicroInstrOpcode::SetCondReg:
                outIdx = 1;
                return true;
            case MicroInstrOpcode::LoadCondRegReg:
                outIdx = 2;
                return true;
            default:
                return false;
        }
    }

    // The operands of a jump taken on a condition, null for any other instruction: an unconditional
    // jump shares the opcode. Inline: the branch passes ask this of every instruction they scan.
    template<typename INSTR, typename OPERANDS>
    auto* conditionalJumpOperands(INSTR& inst, OPERANDS& operands)
    {
        auto* const ops = inst.op == MicroInstrOpcode::JumpCond ? inst.ops(operands) : nullptr;
        return ops && ops[0].cpuCond != MicroCond::Unconditional ? ops : nullptr;
    }

    // A natural loop on the per-instruction CFG: the header a back edge lands on, the tails those
    // back edges leave from, and the membership map of everything that reaches a tail without
    // leaving the header behind.
    struct NaturalLoop
    {
        uint32_t              header = MicroDomTree::K_INVALID_NODE;
        SmallVector<uint32_t> tails;
        std::vector<uint8_t>  inBody;
        uint32_t              bodySize = 0;
        // The body lies within [bodyBegin, bodyEnd): a scan of 'inBody' in instruction order
        // can start and stop there and meet the same members.
        uint32_t bodyBegin = 0;
        uint32_t bodyEnd   = 0;

        void collectBody(const MicroControlFlowGraph& cfg);
    };

    // Every natural loop of the CFG, keyed by header and with its body already collected. Empty
    // when no back edge closes a loop.
    using NaturalLoopMap = std::unordered_map<uint32_t, NaturalLoop>;
    NaturalLoopMap findNaturalLoops(const MicroControlFlowGraph& cfg, const MicroDomTree& dom);

    // The same loops for the passes of one sweep. They are a function of the graph alone, so the
    // shared SSA state keeps them under the graph identity it found them for, and a later pass
    // asking about an unchanged graph reads them instead of finding them again. 'dom' must be
    // the dominator tree of that graph. Without a shared state the loops are found afresh and
    // live until the next call on this worker.
    const NaturalLoopMap& naturalLoopsFor(MicroSsaState* sharedSsa, const MicroControlFlowGraph& cfg, const MicroDomTree& dom);

    // Dominators and natural loops together, for a pass that looks at the loops of a function once.
    struct LoopNest
    {
        MicroDomTree   dom;
        NaturalLoopMap loops;
    };

    // False when the function has no loop, more than one entry, or control flow that keeps
    // liveness from being known.
    bool findLoopNest(LoopNest& out, const MicroControlFlowGraph& cfg);

    // True when the only edge into the loop from outside comes from the instruction above its header.
    bool entersOnlyFromAbove(const MicroControlFlowGraph& cfg, const NaturalLoop& loop);

    // The instruction above the header, when it falls into the loop and the loop has a single edge
    // in from outside: code inserted between the two runs once, on entry. Invalid otherwise.
    // `instrRefs` are the instructions of the graph, in order.
    MicroInstrRef findLoopPreheader(const MicroStorage& storage, const MicroControlFlowGraph& cfg, const NaturalLoop& loop, std::span<const MicroInstrRef> instrRefs);

    // The unique entry instruction of the per-instruction CFG, or
    // K_INVALID_NODE when there is no entry or more than one.
    uint32_t findSingleCfgEntry(const MicroControlFlowGraph& cfg);

    // Follow all successors until a definition kills the value. Unknown control
    // flow answers live. Legalization may ignore encoder-added reads when a
    // back edge reaches the instruction whose fixed operands it will reload.
    bool isRegisterLiveAfterInstruction(const MicroPassContext& context, MicroInstrRef instRef, MicroReg reg, bool ignoreImplicitBackedgeUses = false);

    // Exact physical-register liveness over the per-instruction CFG, for the
    // passes that run after register allocation. A backward fixed point seeded
    // at the exits with the ABI live-out set (return registers, callee-saved
    // registers, stack and frame pointers).
    //
    // Post-RA passes that guessed liveness with a bounded linear scan forward
    // from an instruction had to answer "live" whenever the scan met a jump,
    // which is every value defined at the bottom of a loop body — exactly where
    // the interesting ones are. This answers the question instead of declining
    // it.
    enum class MicroPhysLivenessMode : uint8_t
    {
        WithUseDefs,
        LiveOutOnly,
        DeadDefs,
        DeadDefsBeforePrologue,
    };

    struct MicroPhysLiveness
    {
        // One bit per physical register: 0-31 integer, 32-63 float. Post-RA
        // there is nothing else to track, and a bitmask keeps the fixed point
        // to a machine word per instruction — a set of MicroReg values scanned
        // linearly instead cost 4-10% of a whole `core` rebuild.
        static constexpr uint32_t K_FLOAT_BIT_BASE = 32;
        static constexpr uint32_t K_INVALID_BIT    = 64;

        static uint32_t bitOf(const MicroReg reg)
        {
            if (reg.isInt() && reg.index() < K_FLOAT_BIT_BASE)
                return reg.index();
            if (reg.isFloat() && reg.index() < K_FLOAT_BIT_BASE)
                return K_FLOAT_BIT_BASE + reg.index();
            return K_INVALID_BIT;
        }

        static uint64_t maskOf(const MicroReg reg)
        {
            const uint32_t bit = bitOf(reg);
            return bit < K_INVALID_BIT ? 1ull << bit : 0;
        }

        // Consumers query physical registers or combine their sets. Retaining
        // generic use/def vectors duplicates these masks and allocates for calls.
        // Special and out-of-range registers are outside these physical sets;
        // isLiveOut continues to treat their liveness conservatively.
        struct UseDef
        {
            uint64_t uses   = 0;
            uint64_t defs   = 0;
            bool     isCall = false;

            bool usesReg(MicroReg reg) const { return (uses & maskOf(reg)) != 0; }
            bool definesReg(MicroReg reg) const { return (defs & maskOf(reg)) != 0; }
        };
        static_assert(sizeof(UseDef) == 24);

        std::vector<UseDef>   useDefs;
        std::vector<uint64_t> liveIn;
        std::vector<uint64_t> liveOut;
        // Set only in DeadDefs mode, after the liveness fixed point.
        std::vector<uint8_t> deadDefs;
        bool                 valid = false;

        bool isLiveOut(uint32_t index, MicroReg reg) const
        {
            if (!valid || index >= liveOut.size())
                return true; // unknown: answer conservatively
            const uint32_t bit = bitOf(reg);
            if (bit >= K_INVALID_BIT)
                return true; // a register the mask cannot name: assume live
            return (liveOut[index] & (1ull << bit)) != 0;
        }
    };

    // Fills 'out' from the context's CFG. Leaves it invalid (and every query
    // conservative) when the CFG does not support liveness. Callers select
    // only the per-instruction data they actually consume.
    void computePhysicalLiveness(MicroPhysLiveness& out, const MicroPassContext& context, MicroPhysLivenessMode mode = MicroPhysLivenessMode::WithUseDefs);

    // Whether the instruction leaves the top half of its destination register clear.
    //
    // A 32-bit write does on x86-64, which is what makes a 32-bit copy forwardable: the copy
    // itself clears that half, so reading the source instead of the destination is only the same
    // value when the source has it clear too. Everything not listed here answers no, including
    // the sign-extending forms and the eight-bit ones that preserve what was already there.
    bool definesZeroHighBits(const MicroInstr& inst, const MicroInstrOperand* ops);

    bool violatesEncoderConformance(const MicroPassContext& context, const MicroInstr& inst, const MicroInstrOperand* ops);
    bool instructionActuallyUsesCpuFlags(const MicroInstr& inst, const MicroInstrOperand* ops);
    // The opcode table flags every arithmetic form as a flag writer; the
    // micro-op decides: an exchange, a lea, a `not`, a byte swap, and every
    // float, conversion and packed operation leave the flags alone.
    bool instructionCpuFlagsDependOnOperands(const MicroInstr& inst);
    bool instructionActuallyDefinesCpuFlags(const MicroInstr& inst, const MicroInstrOperand* ops);
    // The same test, reading the operands only for the opcodes whose answer depends on them.
    inline bool instructionActuallyDefinesCpuFlags(const MicroInstr& inst, const MicroOperandStorage& operands)
    {
        return MicroInstr::info(inst.op).flags.has(MicroInstrFlagsE::DefinesCpuFlags) &&
               instructionActuallyDefinesCpuFlags(inst, instructionCpuFlagsDependOnOperands(inst) ? inst.ops(operands) : nullptr);
    }
    // Coarse flags guard. Distinguish the flag-writing ANDN and three-operand IMUL
    // from otherwise flag-neutral non-destructive operations; keep existing barriers for other opcode families.
    inline bool instructionMayDefineCpuFlags(const MicroInstr& inst, const MicroOperandStorage& operands)
    {
        const bool mayDefine      = MicroInstr::info(inst.op).flags.has(MicroInstrFlagsE::DefinesCpuFlags);
        const bool nonDestructive = inst.op == MicroInstrOpcode::OpBinaryRegRegReg || inst.op == MicroInstrOpcode::OpBinaryRegRegImm;
        return mayDefine && (!nonDestructive || instructionActuallyDefinesCpuFlags(inst, inst.ops(operands)));
    }
    // A flag writer may preserve incoming flags: rotates and zero-count shifts
    // must not terminate a liveness proof. Keep any-write checks for invalidation.
    bool instructionOverwritesCpuFlags(const MicroInstr& inst, const MicroInstrOperand* ops);
    // Relocations of direct calls whose target promises no caller-visible writes.
    // Callers still verify the instruction is a direct call before using the set.
    FlatKeySet collectReadOnlyCallRefs(const MicroBuilder& builder);
    // Direct internal calls whose complete ABI argument transport uses registers.
    FlatKeySet collectRegisterOnlyCallRefs(MicroBuilder& builder);
    // Relocations of the calls that report a fault: the panic functions of the runtime.
    // The name alone decides. Every reader only moves or drops code a report makes cold,
    // so taking another function of that name for one changes nothing a program observes.
    FlatKeySet collectReportCallRefs(const MicroBuilder& builder);
    // A straight-line proof, ending at a flag overwrite, call, or return.
    // Jumps preserve flags and require the CFG variant to prove their successors.
    bool areCpuFlagsDeadAfter(const MicroStorage& storage, const MicroOperandStorage& operands, MicroInstrRef afterRef, MicroBuilder* builder = nullptr);

    // Cache storage and invalidation stay with each pass context.
    template<typename Context>
    inline bool cachedCpuFlagsDeadAfter(const Context& context, const MicroInstrRef& ref)
    {
        if (ref.isValid() && ref == context.lastFlagsDeadRef)
            return context.lastFlagsDead;
        context.lastFlagsDeadRef = ref;
        context.lastFlagsDead    = areCpuFlagsDeadAfter(*context.storage, *context.operands, ref, context.builder);
        return context.lastFlagsDead;
    }

    // True when the CPU flags are redefined after 'instRef' before any label,
    // jump, call, or terminator. Unlike areCpuFlagsDeadAfter, this also stops
    // at labels and requires an actual overwrite rather than an ABI boundary.
    bool areCpuFlagsRedefinedBeforeBoundary(const MicroStorage& storage, const MicroOperandStorage& operands, MicroInstrRef instRef);

    // True when no path out of the instruction at 'index' reads the CPU flags
    // before redefining them: the straight line, and past a jump or a label
    // every successor in the graph. The exact form of the boundary criterion,
    // for a transform that removes a flag definition inside a branch. A call
    // ends a path like a definition does.
    bool areCpuFlagsDeadAfterInCfg(const MicroControlFlowGraph& cfg, const MicroStorage& storage, const MicroOperandStorage& operands, uint32_t index);
    bool areCpuFlagsDeadAfterInCfg(MicroBuilder& builder, MicroInstrRef afterRef);

    // Every reader of the flags `ref` sets tests an unsigned order or equality,
    // up to the next flag write in the same block.
    bool areCpuFlagsReadOnlyUnsigned(MicroStorage& storage, const MicroOperandStorage& operands, MicroInstrRef ref, MicroBuilder* builder);

    // Flow-insensitive closure of frame-derived addresses through copies,
    // address computations and additions. Consumers use the same conservative
    // set when coordinating memory forwarding with scalar stack promotion.
    // The one flow fact it keeps: an incoming argument read at entry is not
    // an address in this frame, whatever its register carries later.
    // The set holds registers by packed form.
    void collectFrameDerivedRegs(FlatKeySet& out, const MicroStorage& storage, const MicroOperandStorage& operands, MicroReg stackPointer);

    // The frame extents [lo, hi) of the function's stack locals, as offsets from the frame base
    // the code generator names (MicroPassContext::debugStackBaseVirtualReg). Frame objects are
    // disjoint, and an address formed from one object reaches that object alone, so these are
    // what bounds an escaped frame address. Empty when the lowered function is unknown, or its
    // locals hang from another register.
    void collectFrameVariableExtents(std::vector<std::pair<uint64_t, uint64_t>>& out, const MicroPassContext& context, MicroReg frameBase);

    // The function's frame objects in offset order: every stack local and addressable parameter
    // home with its size and alignment, as offsets from the frame base the code generator names.
    // Kept on the context so a pass that lays the frame out again can publish the new layout.
    std::span<const MicroFrameObject> frameObjects(const MicroPassContext& context);

    // The register the code generator names for its locals: a stable `mov reg, sp` or
    // `lea reg, [sp + D]` definition, 'preferred' when it qualifies, else the sp-derived
    // register most used as a memory base. 'outSpOffset' is that D.
    MicroReg detectFrameBase(MicroStorage& storage, MicroOperandStorage& operands, MicroReg stackPointer, MicroReg preferred, MicroInstrRef& outDefRef, uint64_t& outSpOffset);

    // First virtual register index not used by any operand, starting above the
    // builder's hint. Passes that synthesize registers allocate upward from here.
    uint32_t computeNextVirtualIntRegIndex(const MicroPassContext& context);
    uint32_t computeNextVirtualFloatRegIndex(const MicroPassContext& context);
    // One operand walk when a pass needs fresh registers from both files.
    void computeNextVirtualRegIndices(const MicroPassContext& context, uint32_t& outIntIndex, uint32_t& outFloatIndex);

    // Replace all uses of 'fromReg' with 'toReg' in instructions after 'afterInstRef',
    // within the same local flow region (stops at redefinition of either register, calls,
    // labels, branches). Returns the number of uses replaced.
    uint32_t replaceRegInLocalUses(MicroStorage& storage, MicroOperandStorage& operands, MicroInstrRef afterInstRef, MicroReg fromReg, MicroReg toReg);

    // The addressing-piece layout of the AMC opcode family. These instructions address
    // memory as base + index * scale + offset, and the table in 'MicroInstr.Def.inc' cannot
    // describe them the way it describes the base+offset forms: there is no single offset
    // operand, so they carry no 'HasMemBaseOffsetOperands' flag and every consumer has to
    // ask for the layout by opcode.
    struct AmcLayout
    {
        uint8_t baseIdx  = 1;
        uint8_t indexIdx = 2;
        uint8_t mulIdx   = 5;
        uint8_t addIdx   = 6;
    };

    bool amcLayoutFor(AmcLayout& out, MicroInstrOpcode op);

    // Whether the instruction uses 'reg' for anything but a plain [reg + displacement] access:
    // it forms an address, indexes from it, or copies it.
    bool formsAddressFrom(const MicroInstr& inst, const MicroInstrOperand* ops, MicroReg reg);

    // The operand holding the base register an instruction reads or writes THROUGH, in
    // either addressing shape. False when the instruction touches no memory, and false for
    // the address computations ('lea'), which form an address without dereferencing it.
    bool dereferenceBaseOperandIndex(uint8_t& outIndex, MicroInstrOpcode op, const MicroInstrDef& def);

    // The registers the code generator marked as the address of an immutable value-handle
    // parameter, kept only when the function still honors the mark: one definition from the
    // incoming argument, and no use but as the base of a read - or, for a value handle, as an
    // argument handed on to a callee. A register that is copied elsewhere, offset, stored, or
    // written through may name storage someone else changes.
    // The set holds registers by packed form.
    void collectImmutableStorageBases(FlatKeySet& out, const MicroPassContext& context);

    // Fold a binary integer operation on two immediate values.
    // Maps MicroOp to Math::FoldBinaryOp and delegates to Math::foldBinaryInt.
    // Returns Math::FoldStatus::Unsupported if the MicroOp has no fold mapping.
    Math::FoldStatus foldBinaryImmediate(uint64_t& outValue, uint64_t lhs, uint64_t rhs, MicroOp op, MicroOpBits opBits);
    bool             tryReassociateBinaryImmediate(MicroOp firstOp, uint64_t firstImm, MicroOp secondOp, uint64_t secondImm, MicroOpBits opBits, MicroOp& outOp, uint64_t& outImm);
}

SWC_END_NAMESPACE();
