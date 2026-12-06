#include "pch.h"
#include "Backend/Micro/Passes/Pass.InductionVariable.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroControlFlowGraph.h"
#include "Backend/Micro/MicroInstr.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroOptimizerStats.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroSsaState.h"
#include "Backend/Micro/MicroStorage.h"
#include "Support/Core/SmallVector.h"
#include "Support/Report/Assert.h"

// See the header for the contract. An induction is a register with one
// definition inside the loop, `add r, step` where the step is an immediate or
// a register the loop never writes. The shapes the lowering produces from one,
// and what each becomes:
//
//     mov  t, i                  ->  mov t, acc          with, in the preheader,
//     imul t, stride                 (erased)            mov acc, i / imul acc, stride
//                                                        and behind `add i, step`,
//     mov  t, i                  ->  mov t, acc          add acc, stride * step
//     imul t, C  |  shl t, k         (erased)
//
//     t = i * stride             ->  mov t, acc          (three-operand form)
//
//     mov  t, base               ->  mov t, p            with, in the preheader,
//     add  t, acc                    (erased)            mov p, base / add p, acc
//                                                        and behind `add acc, delta`,
//     t = base + acc             ->  mov t, p            add p, delta
//     t = &[base + acc + disp]   ->  mov t, p
//
// A product of the induction plus a constant, `(i + c) * stride`, read
// before the step, is a family of its own whose accumulator starts at
// `(i + c) * stride`. The induction may also be stepped by a copy of such a
// sum, `j = &[i + c] ... i = j`, the shape value numbering leaves when the
// body reads `i + c` itself; its step is then the copy.
//
// The second family carries a pointer: it applies when every use of the
// induction is such a sum, so the induction itself dies with them and the
// loop carries the pointer in its place; the accumulator of the first family
// then leaves no register behind. The values move together because they only
// ever change at one point.
//
// The late instance keeps only the sums whose scale needs legalization:
//
//     t = &[base + i * 24 + disp] ->  t = &[p + disp]     with, in the preheader,
//                                                         mov p, i / imul p, 24 / add p, base
//                                                         and behind the step of i,
//                                                         lea p, [p + 24 * step]
//
// The pointer equals `base + i * 24` wherever the loop reads it, since it
// changes right behind the only definition of `i`, so the sums keep their
// meaning before and after the step, and each entry into the loop starts it
// again from the value `i` has there. The counter keeps its other readers.
// The lea leaves the flags alone, so a counter whose step feeds a later
// flag reader (a step before an unconditional back edge) still qualifies.

SWC_BEGIN_NAMESPACE();

namespace
{
    using NaturalLoop = MicroPassHelpers::NaturalLoop;

    constexpr uint32_t K_INVALID = std::numeric_limits<uint32_t>::max();

    bool isMultiplyOp(const MicroOp op)
    {
        return op == MicroOp::MultiplySigned || op == MicroOp::MultiplyUnsigned;
    }

    bool isStepOp(const MicroOp op)
    {
        return op == MicroOp::Add || op == MicroOp::Subtract;
    }

    bool isCounterBits(const MicroOpBits bits)
    {
        return bits == MicroOpBits::B32 || bits == MicroOpBits::B64;
    }

    // A multiplier the x86 address arithmetic computes in a lea or a scale:
    // the powers of two up to eight, three, five and nine, and their products.
    bool isAddressMultiplier(const uint64_t value)
    {
        for (const uint64_t scale : {1ull, 2ull, 4ull, 8ull})
        {
            if (value == scale)
                return true;
            if (value % scale == 0 && (value / scale == 3 || value / scale == 5 || value / scale == 9))
                return true;
        }
        return false;
    }

    // A scale an x86 address encodes itself.
    bool isEncodedScale(const uint64_t value)
    {
        return value == 1 || value == 2 || value == 4 || value == 8;
    }

    bool fitsSigned32(const int64_t value)
    {
        return value >= std::numeric_limits<int32_t>::min() && value <= std::numeric_limits<int32_t>::max();
    }

    // Truncates a value to the induction's width, as the machine does.
    uint64_t wrapToBits(const uint64_t value, const MicroOpBits bits)
    {
        return bits == MicroOpBits::B32 ? (value & 0xFFFFFFFFull) : value;
    }

    // A register the loop steps once: `add reg, imm`, `add reg, invariant` or
    // `lea reg, [reg + imm]`.
    struct Induction
    {
        MicroReg      reg                = MicroReg::invalid();
        MicroInstrRef stepRef            = MicroInstrRef::invalid();
        MicroOpBits   bits               = MicroOpBits::Zero;
        MicroOp       stepOp             = MicroOp::Add;
        MicroReg      stepReg            = MicroReg::invalid(); // invalid when the step is an immediate
        uint64_t      stepImm            = 0;                   // the magnitude, positive
        bool          copyStep           = false;               // stepped by `i = j` where `j = &[i + c]`
        bool          flagsReadAfterStep = false;               // a later instruction reads the flags the step leaves
    };

    enum class Shape : uint8_t
    {
        CopyThenOp,   // `mov t, a` followed by the destructive op on t
        ThreeOperand, // `t = a op b`
        AddressOfSum, // `t = &[a + b * scale + disp]`
    };

    // One product or sum of an induction found in the body.
    struct Candidate
    {
        Shape         shape              = Shape::CopyThenOp;
        MicroInstrRef firstRef           = MicroInstrRef::invalid(); // the copy, or the whole instruction
        MicroInstrRef secondRef          = MicroInstrRef::invalid(); // the destructive op, CopyThenOp only
        MicroReg      dstReg             = MicroReg::invalid();
        uint32_t      inductionIx        = K_INVALID;
        bool          isSum              = false;
        MicroReg      otherReg           = MicroReg::invalid(); // the invariant stride or base; invalid for an immediate stride
        uint64_t      otherImm           = 0;                   // the immediate stride, or the sum's displacement
        uint64_t      scale              = 1;                   // what a sum multiplies the induction by
        uint64_t      offset             = 0;                   // a product's constant added to the induction
        MicroOp       mulOp              = MicroOp::MultiplySigned;
        MicroInstrRef copyOfInductionRef = MicroInstrRef::invalid(); // a sum's copy of the induction, erased with the sum
    };

    // The register that carries one (induction, other, displacement) family.
    struct Carrier
    {
        MicroReg reg         = MicroReg::invalid();
        uint32_t inductionIx = K_INVALID;
        bool     isSum       = false;
        MicroReg otherReg    = MicroReg::invalid();
        uint64_t otherImm    = 0;
        uint64_t scale       = 1;
        uint64_t offset      = 0;
    };

    // The late instance carries `base + i * scale` once for every displacement.
    bool sameFamily(const Carrier& carrier, const Candidate& candidate, const bool late)
    {
        return carrier.inductionIx == candidate.inductionIx && carrier.isSum == candidate.isSum &&
               carrier.otherReg == candidate.otherReg && (late || carrier.otherImm == candidate.otherImm) && carrier.scale == candidate.scale &&
               carrier.offset == candidate.offset;
    }

    // The instruction defining `reg` at `defRef`, found by walking back from
    // `fromRef` within one straight line: no label, jump or terminator lies
    // between, and neither does `avoidRef`.
    bool isStraightLineBefore(const MicroStorage& storage, const MicroInstrRef defRef, const MicroInstrRef fromRef, const MicroInstrRef avoidRef)
    {
        constexpr uint32_t K_MAX_DISTANCE = 64;
        MicroInstrRef      ref            = storage.findPreviousInstructionRef(fromRef);
        for (uint32_t distance = 0; ref.isValid() && distance < K_MAX_DISTANCE; ++distance)
        {
            if (ref == defRef)
                return true;
            if (ref == avoidRef)
                return false;
            const MicroInstr* inst = storage.ptr(ref);
            if (!inst || inst->op == MicroInstrOpcode::Label)
                return false;
            const MicroInstrFlags flags = MicroInstr::info(inst->op).flags;
            if (flags.has(MicroInstrFlagsE::JumpInstruction) || flags.has(MicroInstrFlagsE::TerminatorInstruction))
                return false;
            ref = storage.findPreviousInstructionRef(ref);
        }
        return false;
    }

    MicroInstrOperand regOperand(const MicroReg reg)
    {
        MicroInstrOperand op;
        op.reg = reg;
        return op;
    }

    MicroInstrOperand bitsOperand(const MicroOpBits bits)
    {
        MicroInstrOperand op;
        op.opBits = bits;
        return op;
    }

    MicroInstrOperand microOpOperand(const MicroOp microOp)
    {
        MicroInstrOperand op;
        op.microOp = microOp;
        return op;
    }

    MicroInstrOperand immOperand(const uint64_t value, const MicroOpBits bits)
    {
        MicroInstrOperand op;
        op.setImmediateValue(ApInt(value, getNumBits(bits)));
        return op;
    }

    void insertCopy(MicroStorage& storage, MicroOperandStorage& operands, const MicroInstrRef beforeRef, const MicroReg dst, const MicroReg src, const MicroOpBits bits)
    {
        const MicroInstrOperand ops[3] = {regOperand(dst), regOperand(src), bitsOperand(bits)};
        storage.insertDerivedBefore(operands, beforeRef, MicroInstrOpcode::LoadRegReg, ops);
    }

    void insertOpRegReg(MicroStorage& storage, MicroOperandStorage& operands, const MicroInstrRef beforeRef, const MicroReg dst, const MicroReg src, const MicroOp microOp, const MicroOpBits bits)
    {
        const MicroInstrOperand ops[4] = {regOperand(dst), regOperand(src), bitsOperand(bits), microOpOperand(microOp)};
        storage.insertDerivedBefore(operands, beforeRef, MicroInstrOpcode::OpBinaryRegReg, ops);
    }

    void insertOpRegImm(MicroStorage& storage, MicroOperandStorage& operands, const MicroInstrRef beforeRef, const MicroReg dst, const MicroOp microOp, const uint64_t imm, const MicroOpBits bits)
    {
        const MicroInstrOperand ops[4] = {regOperand(dst), bitsOperand(bits), microOpOperand(microOp), immOperand(imm, bits)};
        storage.insertDerivedBefore(operands, beforeRef, MicroInstrOpcode::OpBinaryRegImm, ops);
    }

    // `lea dst, [base + offset]`: an add that leaves the flags alone.
    void insertAddress(MicroStorage& storage, MicroOperandStorage& operands, const MicroInstrRef beforeRef, const MicroReg dst, const MicroReg base, const uint64_t offset)
    {
        MicroInstrOperand offsetOp;
        offsetOp.valueU64              = offset;
        const MicroInstrOperand ops[4] = {regOperand(dst), regOperand(base), bitsOperand(MicroOpBits::B64), offsetOp};
        storage.insertDerivedBefore(operands, beforeRef, MicroInstrOpcode::LoadAddrRegMem, ops);
    }

    // Steps a carrier the way its induction is stepped.
    void insertStep(MicroStorage& storage, MicroOperandStorage& operands, const MicroInstrRef beforeRef, const MicroReg dst, const Induction& induction)
    {
        if (induction.stepReg.isValid())
            insertOpRegReg(storage, operands, beforeRef, dst, induction.stepReg, induction.stepOp, induction.bits);
        else
            insertOpRegImm(storage, operands, beforeRef, dst, induction.stepOp, induction.stepImm, induction.bits);
    }

    // Turns an instruction into `mov dst, src`.
    void rewriteToCopy(MicroInstr& inst, MicroInstrOperand* ops, const MicroReg dst, const MicroReg src, const MicroOpBits bits)
    {
        inst.op          = MicroInstrOpcode::LoadRegReg;
        inst.numOperands = 3;
        ops[0].reg       = dst;
        ops[1].reg       = src;
        ops[2].opBits    = bits;
    }

    // The most integer registers the body holds at once, walking it in
    // layout order. A register the body reads before writing it is live
    // around the whole loop.
    uint32_t maxLiveIntRegisters(const std::vector<MicroInstrUseDef>& useDefs, const NaturalLoop& loop)
    {
        FlatKeyMap<uint32_t> slots;
        std::vector<uint8_t> exposed;
        const auto           slotOf = [&](const MicroReg reg) {
            uint32_t& slot = slots.getOrInsert(reg.packed);
            if (!slot)
            {
                exposed.push_back(0);
                slot = static_cast<uint32_t>(exposed.size());
            }
            return slot - 1;
        };

        // 1 for read before any write, 2 once written.
        for (uint32_t i = loop.bodyBegin; i < loop.bodyEnd; ++i)
        {
            if (!loop.inBody[i])
                continue;
            for (const MicroReg use : useDefs[i].uses)
            {
                if (use.isAnyInt() && !exposed[slotOf(use)])
                    exposed[slotOf(use)] = 1;
            }
            for (const MicroReg def : useDefs[i].defs)
            {
                if (def.isAnyInt() && !exposed[slotOf(def)])
                    exposed[slotOf(def)] = 2;
            }
        }

        std::vector<uint8_t> live(exposed.size(), 0);
        uint32_t             count = 0;
        for (size_t slot = 0; slot < exposed.size(); ++slot)
        {
            live[slot] = exposed[slot] == 1;
            count += live[slot];
        }
        uint32_t maxCount = count;
        for (uint32_t i = loop.bodyEnd; i > loop.bodyBegin; --i)
        {
            if (!loop.inBody[i - 1])
                continue;
            for (const MicroReg def : useDefs[i - 1].defs)
            {
                if (def.isAnyInt() && live[slotOf(def)])
                {
                    live[slotOf(def)] = 0;
                    --count;
                }
            }
            for (const MicroReg use : useDefs[i - 1].uses)
            {
                if (use.isAnyInt() && !live[slotOf(use)])
                {
                    live[slotOf(use)] = 1;
                    ++count;
                }
            }
            maxCount = std::max(maxCount, count);
        }
        return maxCount;
    }

    struct RegOccurrences
    {
        uint32_t      count    = 0;
        MicroInstrRef firstRef = MicroInstrRef::invalid();
    };

    struct LoopScan
    {
        // Keyed by the packed register; only looked up.
        FlatKeyMap<RegOccurrences> defs;
    };

    // One round over the natural loops, stopping after the first change.
    bool reduceRound(MicroPassContext& context, SmallVector<MicroInstrRef, 4>& processedHeaders, bool& hasOtherLoop, const bool late)
    {
        MicroStorage&        storage  = *context.instructions;
        MicroOperandStorage& operands = *context.operands;

        const MicroControlFlowGraph& cfg = context.builder->controlFlowGraph();
        if (!cfg.hasLoop() || cfg.hasUnsupportedControlFlowForCfgLiveness() || !cfg.supportsDeadCodeLiveness())
            return false;

        const uint32_t n = cfg.instructionCount();
        if (n == 0)
            return false;

        const uint32_t entry = MicroPassHelpers::findSingleCfgEntry(cfg);
        if (entry == MicroPassHelpers::MicroDomTree::K_INVALID_NODE)
            return false;

        const MicroPassHelpers::MicroDomTree    dom           = MicroPassHelpers::computeInstructionDominators(cfg, entry, context.ssaState);
        const MicroPassHelpers::NaturalLoopMap& loopsByHeader = MicroPassHelpers::naturalLoopsFor(context.ssaState, cfg, dom);
        if (loopsByHeader.empty())
            return false;

        const auto   instrRefs = cfg.instructionRefs();
        const size_t loopCount = loopsByHeader.size();
        // Candidate discovery precedes every mutation, and a changed loop
        // ends the round. Physical neighbors therefore keep their CFG indices.

        // Only loops with a clean preheader and dead incoming flags can use
        // the whole-function register effects collected below. The loops are
        // shared with the other passes of the sweep, so a rejected one is
        // skipped rather than erased.
        auto isRejected = [&](const NaturalLoop& loop) {
            const uint32_t      header    = loop.header;
            const MicroInstrRef headerRef = instrRefs[header];
            if (std::ranges::find(processedHeaders, headerRef) != processedHeaders.end())
                return true;

            uint32_t externalPredCount = 0;
            for (const uint32_t p : cfg.predecessors(header))
                if (p < n && !loop.inBody[p] && ++externalPredCount > 1)
                    return true;
            if (externalPredCount != 1)
                return true;

            const MicroInstrRef prevRef = storage.findPreviousInstructionRef(headerRef);
            if (!prevRef.isValid() || header == 0 || instrRefs[header - 1] != prevRef || loop.inBody[header - 1])
                return true;
            const MicroInstr* prevInst = storage.ptr(prevRef);
            if (!prevInst)
                return true;
            const MicroInstrFlags prevFlags = MicroInstr::info(prevInst->op).flags;
            if ((prevFlags.has(MicroInstrFlagsE::JumpInstruction) || prevFlags.has(MicroInstrFlagsE::TerminatorInstruction)) &&
                !prevFlags.has(MicroInstrFlagsE::ConditionalJump))
                return true;
            return !MicroPassHelpers::areCpuFlagsDeadAfter(storage, operands, prevRef, context.builder);
        };
        thread_local std::vector<const NaturalLoop*> loops;
        loops.clear();
        for (const NaturalLoop& loop : loopsByHeader | std::views::values)
        {
            if (!isRejected(loop))
                loops.push_back(&loop);
        }
        if (loops.empty())
            return false;

        // Every loop reads the same unmodified instruction stream. Collect its
        // register effects and whole-function uses once, without constructing SSA.
        // Each round overwrites the instruction effects before reading them.
        // Keep their storage and the use-count buckets on this worker.
        thread_local std::vector<MicroInstrUseDef> useDefs;
        // Keyed by the packed register; only looked up. A fresh table per round costs what the
        // round fills, where a kept one would be cleared at its largest size.
        FlatKeyMap<RegOccurrences> uses;
        useDefs.resize(n);
        for (uint32_t i = 0; i < n; ++i)
        {
            const MicroInstr* inst = storage.ptr(instrRefs[i]);
            if (!inst)
                return false;
            useDefs[i] = {};
            inst->collectUseDef(useDefs[i], operands, context.encoder);
            for (const MicroReg use : useDefs[i].uses)
            {
                RegOccurrences& info = uses.getOrInsert(use.packed);
                if (++info.count == 1)
                    info.firstRef = instrRefs[i];
            }
        }

        uint32_t                  nextVirtualIntRegIndex = 0;
        bool                      changed                = false;
        std::optional<FlatKeySet> frameDerived;

        for (const NaturalLoop* loopPtr : loops)
        {
            const NaturalLoop&  loop      = *loopPtr;
            const uint32_t      header    = loop.header;
            const auto&         inBody    = loop.inBody;
            const MicroInstrRef headerRef = instrRefs[header];

            LoopScan scan;
            for (uint32_t i = loop.bodyBegin; i < loop.bodyEnd; ++i)
            {
                if (!inBody[i])
                    continue;
                for (const MicroReg def : useDefs[i].defs)
                {
                    RegOccurrences& info = scan.defs.getOrInsert(def.packed);
                    if (++info.count == 1)
                        info.firstRef = instrRefs[i];
                }
            }

            // A register the loop never writes.
            auto isInvariantReg = [&](const MicroReg reg) {
                return reg.isVirtualInt() && !scan.defs.find(reg.packed);
            };

            // The inductions: one in-loop definition, an add or a subtract of an
            // immediate or of an invariant register at the induction's width,
            // whose flags nothing reads before they are redefined (a carrier's
            // step lands right behind it and writes them too), unless the
            // carriers step without writing them.
            thread_local std::vector<Induction> inductions;
            thread_local FlatKeyMap<uint32_t>   inductionIndexByReg;
            inductions.clear();
            inductionIndexByReg.clear();
            auto inductionIndexOf = [&](const MicroReg reg) -> uint32_t {
                if (!reg.isVirtualInt())
                    return K_INVALID;
                if (const uint32_t* index = inductionIndexByReg.find(reg.packed))
                    return *index;
                const RegOccurrences* countIt = scan.defs.find(reg.packed);
                if (!countIt || countIt->count != 1)
                    return K_INVALID;
                const MicroInstrRef stepRef  = countIt->firstRef;
                const MicroInstr*   stepInst = storage.ptr(stepRef);
                const auto*         stepOps  = stepInst ? stepInst->ops(operands) : nullptr;
                if (!stepOps || stepOps[0].reg != reg)
                    return K_INVALID;

                Induction induction;
                induction.reg     = reg;
                induction.stepRef = stepRef;
                if (stepInst->op == MicroInstrOpcode::OpBinaryRegImm)
                {
                    // ops: [0] dst, [1] opBits, [2] microOp, [3] imm
                    if (!isCounterBits(stepOps[1].opBits) || !isStepOp(stepOps[2].microOp) || stepOps[3].hasWideImmediateValue())
                        return K_INVALID;
                    const auto magnitude = static_cast<int64_t>(stepOps[3].valueU64);
                    if (magnitude <= 0 || !fitsSigned32(magnitude))
                        return K_INVALID;
                    induction.bits    = stepOps[1].opBits;
                    induction.stepOp  = stepOps[2].microOp;
                    induction.stepImm = stepOps[3].valueU64;
                }
                else if (stepInst->op == MicroInstrOpcode::OpBinaryRegReg)
                {
                    // ops: [0] dst, [1] src, [2] opBits, [3] microOp
                    if (!isCounterBits(stepOps[2].opBits) || !isStepOp(stepOps[3].microOp) || !isInvariantReg(stepOps[1].reg))
                        return K_INVALID;
                    induction.bits    = stepOps[2].opBits;
                    induction.stepOp  = stepOps[3].microOp;
                    induction.stepReg = stepOps[1].reg;
                }
                else if (stepInst->op == MicroInstrOpcode::LoadAddrRegMem && stepOps[1].reg == reg)
                {
                    // ops: [0] dst, [1] base, [2] opBits, [3] offset. The
                    // step `i = &[i + c]`, an add that leaves the flags.
                    const auto offset = static_cast<int64_t>(stepOps[3].valueU64);
                    if (stepOps[2].opBits != MicroOpBits::B64 || offset == 0 || !fitsSigned32(offset))
                        return K_INVALID;
                    induction.bits    = MicroOpBits::B64;
                    induction.stepOp  = offset > 0 ? MicroOp::Add : MicroOp::Subtract;
                    induction.stepImm = static_cast<uint64_t>(offset > 0 ? offset : -offset);
                }
                else if (stepInst->op == MicroInstrOpcode::LoadRegReg)
                {
                    // ops: [0] dst, [1] src, [2] opBits. The source is the
                    // induction plus a constant, computed once in the loop
                    // on the same straight line before the copy.
                    if (stepOps[2].opBits != MicroOpBits::B64)
                        return K_INVALID;
                    const RegOccurrences* sumIt = scan.defs.find(stepOps[1].reg.packed);
                    if (!stepOps[1].reg.isVirtualInt() || !sumIt || sumIt->count != 1)
                        return K_INVALID;
                    const MicroInstr*        sumInst = storage.ptr(sumIt->firstRef);
                    const MicroInstrOperand* sumOps  = sumInst ? sumInst->ops(operands) : nullptr;
                    // ops: [0] dst, [1] base, [2] opBits, [3] offset
                    if (!sumOps || sumInst->op != MicroInstrOpcode::LoadAddrRegMem || sumOps[1].reg != reg || sumOps[2].opBits != MicroOpBits::B64)
                        return K_INVALID;
                    const auto offset = static_cast<int64_t>(sumOps[3].valueU64);
                    if (offset == 0 || !fitsSigned32(offset) || !isStraightLineBefore(storage, sumIt->firstRef, stepRef, MicroInstrRef::invalid()))
                        return K_INVALID;
                    induction.bits     = MicroOpBits::B64;
                    induction.stepOp   = offset > 0 ? MicroOp::Add : MicroOp::Subtract;
                    induction.stepImm  = static_cast<uint64_t>(offset > 0 ? offset : -offset);
                    induction.copyStep = true;
                }
                else
                    return K_INVALID;

                // The late instance steps its pointers with a lea, which
                // leaves the flags alone; it then only keeps a step whose
                // flags are read.
                induction.flagsReadAfterStep = !MicroPassHelpers::areCpuFlagsRedefinedBeforeBoundary(storage, operands, stepRef);
                if (induction.flagsReadAfterStep && !late)
                    return K_INVALID;
                if (!storage.findNextInstructionRef(stepRef).isValid())
                    return K_INVALID;

                inductions.push_back(induction);
                const uint32_t index = static_cast<uint32_t>(inductions.size() - 1);
                inductionIndexByReg.emplace(reg.packed, index);
                return index;
            };

            // Splits a pair of registers into the induction and the invariant,
            // in either order.
            auto splitPair = [&](const MicroReg a, const MicroReg b, uint32_t& outInductionIx, MicroReg& outOther) {
                outInductionIx = inductionIndexOf(a);
                outOther       = b;
                if (outInductionIx == K_INVALID)
                {
                    outInductionIx = inductionIndexOf(b);
                    outOther       = a;
                }
                return outInductionIx != K_INVALID && isInvariantReg(outOther) && outOther != inductions[outInductionIx].reg;
            };

            // A register copied from an induction right before the instruction
            // at `ref`, and read nowhere else, stands for the induction: the
            // copy is the one the products above leave behind, and copy
            // elimination does not forward a loop-carried value. The sum then
            // takes the copy with it.
            auto throughAdjacentCopy = [&](const MicroInstrRef ref, const MicroReg reg, MicroInstrRef& outCopyRef) -> MicroReg {
                if (inductionIndexOf(reg) != K_INVALID)
                    return reg;
                const MicroInstrRef      prevCopyRef = storage.findPreviousInstructionRef(ref);
                const MicroInstr*        prevCopy    = prevCopyRef.isValid() ? storage.ptr(prevCopyRef) : nullptr;
                const MicroInstrOperand* copyOps     = prevCopy ? prevCopy->ops(operands) : nullptr;
                if (!copyOps || prevCopy->op != MicroInstrOpcode::LoadRegReg || copyOps[0].reg != reg || !isCounterBits(copyOps[2].opBits))
                    return reg;
                const RegOccurrences* defIt = scan.defs.find(reg.packed);
                const RegOccurrences* useIt = uses.find(reg.packed);
                if (!defIt || defIt->count != 1 || !useIt || useIt->count != 1)
                    return reg;
                const uint32_t inductionIx = inductionIndexOf(copyOps[1].reg);
                if (inductionIx == K_INVALID || inductions[inductionIx].bits != copyOps[2].opBits)
                    return reg;
                outCopyRef = prevCopyRef;
                return copyOps[1].reg;
            };

            // A register defined once in the loop as `&[i + c]`, where `i` is
            // an induction, on the straight line before `ref` with no step of
            // `i` between: there it holds the induction plus `c`.
            auto offsetInductionOf = [&](const MicroInstrRef ref, const MicroReg reg, uint64_t& outOffset) -> uint32_t {
                const RegOccurrences* defIt = reg.isVirtualInt() ? scan.defs.find(reg.packed) : nullptr;
                if (!defIt || defIt->count != 1)
                    return K_INVALID;
                const MicroInstr*        defInst = storage.ptr(defIt->firstRef);
                const MicroInstrOperand* defOps  = defInst ? defInst->ops(operands) : nullptr;
                // ops: [0] dst, [1] base, [2] opBits, [3] offset
                if (!defOps || defInst->op != MicroInstrOpcode::LoadAddrRegMem || defOps[2].opBits != MicroOpBits::B64)
                    return K_INVALID;
                const auto offset = static_cast<int64_t>(defOps[3].valueU64);
                if (offset == 0 || !fitsSigned32(offset))
                    return K_INVALID;
                const uint32_t inductionIx = inductionIndexOf(defOps[1].reg);
                if (inductionIx == K_INVALID || !isStraightLineBefore(storage, defIt->firstRef, ref, inductions[inductionIx].stepRef))
                    return K_INVALID;
                outOffset = defOps[3].valueU64;
                return inductionIx;
            };

            // Whether the one use of `reg` is a sum with an invariant that the
            // second family would carry: `mov u, base / add u, reg`, the
            // three-operand add, or a lea over both. A product that is already
            // a shift costs one cycle like the step that would replace it, so
            // it is carried only when the pointer built on it dies with it.
            auto feedsCarriedSum = [&](const MicroReg reg) {
                const RegOccurrences* useIt = uses.find(reg.packed);
                if (!useIt || useIt->count != 1)
                    return false;
                const MicroInstrRef      useRef  = useIt->firstRef;
                const MicroInstr*        useInst = storage.ptr(useRef);
                const MicroInstrOperand* useOps  = useInst ? useInst->ops(operands) : nullptr;
                if (!useOps)
                    return false;
                switch (useInst->op)
                {
                    case MicroInstrOpcode::OpBinaryRegReg:
                    {
                        // ops: [0] dst, [1] src, [2] opBits, [3] microOp. The
                        // destination was copied from the base just before.
                        if (useOps[3].microOp != MicroOp::Add || useOps[1].reg != reg)
                            return false;
                        const MicroInstrRef      copyRef  = storage.findPreviousInstructionRef(useRef);
                        const MicroInstr*        copyInst = copyRef.isValid() ? storage.ptr(copyRef) : nullptr;
                        const MicroInstrOperand* copyOps  = copyInst ? copyInst->ops(operands) : nullptr;
                        return copyOps && copyInst->op == MicroInstrOpcode::LoadRegReg && copyOps[0].reg == useOps[0].reg && isInvariantReg(copyOps[1].reg);
                    }
                    case MicroInstrOpcode::OpBinaryRegRegReg:
                        // ops: [0] dst, [1] src1, [2] src2, [3] opBits, [4] microOp
                        if (useOps[4].microOp != MicroOp::Add)
                            return false;
                        return (useOps[1].reg == reg && isInvariantReg(useOps[2].reg)) || (useOps[2].reg == reg && isInvariantReg(useOps[1].reg));
                    case MicroInstrOpcode::LoadAddrAmcRegMem:
                        // ops: [0] dst, [1] base, [2] index, [3] opBitsDst, [4] opBitsValue, [5] mul, [6] add
                        if (useOps[5].valueU64 != 1)
                            return false;
                        return (useOps[1].reg == reg && isInvariantReg(useOps[2].reg)) || (useOps[2].reg == reg && isInvariantReg(useOps[1].reg));
                    default:
                        return false;
                }
            };

            thread_local std::vector<Candidate> products;
            thread_local std::vector<Candidate> sums;
            products.clear();
            sums.clear();
            for (uint32_t i = loop.bodyBegin; i < loop.bodyEnd; ++i)
            {
                if (!inBody[i])
                    continue;
                const MicroInstrRef      ref  = instrRefs[i];
                const MicroInstr*        inst = storage.ptr(ref);
                const MicroInstrOperand* ops  = inst ? inst->ops(operands) : nullptr;
                if (!ops)
                    continue;

                Candidate candidate;
                candidate.firstRef = ref;
                candidate.dstReg   = ops[0].reg;
                MicroOpBits bits   = MicroOpBits::Zero;

                if (late && inst->op != MicroInstrOpcode::LoadAddrAmcRegMem)
                    continue;

                if (inst->op == MicroInstrOpcode::LoadRegReg)
                {
                    // `mov t, a` followed by the destructive op on t.
                    bits = ops[2].opBits;
                    if (!ops[0].reg.isVirtualInt() || !isCounterBits(bits))
                        continue;
                    const MicroInstrRef opRef   = storage.findNextInstructionRef(ref);
                    const uint32_t      opIndex = i + 1;
                    if (!opRef.isValid() || opIndex >= n || instrRefs[opIndex] != opRef || !inBody[opIndex])
                        continue;
                    const MicroInstr*        opInst = storage.ptr(opRef);
                    const MicroInstrOperand* opOps  = opInst ? opInst->ops(operands) : nullptr;
                    if (!opOps || opOps[0].reg != ops[0].reg)
                        continue;
                    candidate.shape     = Shape::CopyThenOp;
                    candidate.secondRef = opRef;

                    if (opInst->op == MicroInstrOpcode::OpBinaryRegReg)
                    {
                        // ops: [0] dst, [1] src, [2] opBits, [3] microOp
                        if (opOps[2].opBits != bits)
                            continue;
                        if (isMultiplyOp(opOps[3].microOp))
                        {
                            candidate.inductionIx = inductionIndexOf(ops[1].reg);
                            candidate.otherReg    = opOps[1].reg;
                            candidate.mulOp       = opOps[3].microOp;
                            if (candidate.inductionIx == K_INVALID)
                                candidate.inductionIx = offsetInductionOf(ref, ops[1].reg, candidate.offset);
                            if (candidate.inductionIx == K_INVALID || !isInvariantReg(candidate.otherReg) || candidate.otherReg == ops[1].reg)
                                continue;
                            if (inductions[candidate.inductionIx].stepReg.isValid())
                                continue; // a product needs an immediate step
                        }
                        else if (opOps[3].microOp == MicroOp::Add)
                        {
                            const MicroReg lhs = throughAdjacentCopy(ref, ops[1].reg, candidate.copyOfInductionRef);
                            const MicroReg rhs = throughAdjacentCopy(ref, opOps[1].reg, candidate.copyOfInductionRef);
                            if (!splitPair(lhs, rhs, candidate.inductionIx, candidate.otherReg))
                                continue;
                            candidate.isSum = true;
                        }
                        else
                            continue;
                    }
                    else if (opInst->op == MicroInstrOpcode::OpBinaryRegImm)
                    {
                        // ops: [0] dst, [1] opBits, [2] microOp, [3] imm
                        if (opOps[1].opBits != bits || opOps[3].hasWideImmediateValue())
                            continue;
                        candidate.inductionIx = inductionIndexOf(ops[1].reg);
                        if (candidate.inductionIx == K_INVALID || inductions[candidate.inductionIx].stepReg.isValid())
                            continue;
                        if (isMultiplyOp(opOps[2].microOp))
                        {
                            // A multiplier the address arithmetic absorbs (a
                            // scale, or a lea and a scale) costs about what
                            // the step would; it is carried only into a
                            // pointer, like a shift.
                            candidate.otherImm = wrapToBits(opOps[3].valueU64, bits);
                            candidate.mulOp    = opOps[2].microOp;
                            if (isAddressMultiplier(candidate.otherImm) && !feedsCarriedSum(ops[0].reg))
                                continue;
                        }
                        else if (opOps[2].microOp == MicroOp::ShiftLeft && opOps[3].valueU64 < getNumBits(bits))
                        {
                            if (!feedsCarriedSum(ops[0].reg))
                                continue;
                            candidate.otherImm = wrapToBits(1ull << opOps[3].valueU64, bits);
                            candidate.mulOp    = MicroOp::MultiplySigned;
                        }
                        else
                            continue;
                        if (candidate.otherImm == 0 || candidate.otherImm == 1)
                            continue;
                    }
                    else
                        continue;

                    // The destructive op goes, and its flags with it: nothing
                    // may read them on any path out of it. A sum in a branch of
                    // the body ends its straight line at the join, so the
                    // check follows the graph.
                    if (!MicroPassHelpers::areCpuFlagsDeadAfterInCfg(cfg, storage, operands, opIndex))
                        continue;
                }
                else if (inst->op == MicroInstrOpcode::OpBinaryRegRegReg)
                {
                    // ops: [0] dst, [1] src1, [2] src2, [3] opBits, [4] microOp
                    bits = ops[3].opBits;
                    if (!ops[0].reg.isVirtualInt() || !isCounterBits(bits))
                        continue;
                    candidate.shape = Shape::ThreeOperand;
                    if (isMultiplyOp(ops[4].microOp))
                    {
                        if (!splitPair(ops[1].reg, ops[2].reg, candidate.inductionIx, candidate.otherReg))
                            continue;
                        if (inductions[candidate.inductionIx].stepReg.isValid())
                            continue;
                        candidate.mulOp = ops[4].microOp;
                    }
                    else if (ops[4].microOp == MicroOp::Add)
                    {
                        const MicroReg lhs = throughAdjacentCopy(ref, ops[1].reg, candidate.copyOfInductionRef);
                        const MicroReg rhs = throughAdjacentCopy(ref, ops[2].reg, candidate.copyOfInductionRef);
                        if (!splitPair(lhs, rhs, candidate.inductionIx, candidate.otherReg))
                            continue;
                        candidate.isSum = true;
                    }
                    else
                        continue;
                }
                else if (inst->op == MicroInstrOpcode::LoadAddrAmcRegMem)
                {
                    // ops: [0] dst, [1] base, [2] index, [3] opBitsDst, [4] opBitsValue, [5] mul, [6] add
                    bits = ops[3].opBits;
                    if (!ops[0].reg.isVirtualInt() || !isCounterBits(bits) || ops[4].opBits != bits)
                        continue;
                    const MicroReg lhs = throughAdjacentCopy(ref, ops[1].reg, candidate.copyOfInductionRef);
                    const MicroReg rhs = throughAdjacentCopy(ref, ops[2].reg, candidate.copyOfInductionRef);
                    if (late)
                    {
                        // Only a scale legalization would split. A frame
                        // address stays indexed: the frame passes find the
                        // object a load reads through its constant offset
                        // from the frame base, which a carried pointer hides.
                        if (bits != MicroOpBits::B64 || isEncodedScale(ops[5].valueU64) || !isInvariantReg(lhs))
                            continue;
                        if (!frameDerived)
                            MicroPassHelpers::collectFrameDerivedRegs(frameDerived.emplace(), storage, operands, CallConv::get(context.callConvKind).stackPointer);
                        if (frameDerived->contains(lhs.packed))
                            continue;
                        candidate.inductionIx = inductionIndexOf(rhs);
                        candidate.otherReg    = lhs;
                        candidate.scale       = ops[5].valueU64;
                        if (candidate.inductionIx == K_INVALID || inductions[candidate.inductionIx].stepReg.isValid())
                            continue;
                    }
                    else if (ops[5].valueU64 == 1)
                    {
                        if (!splitPair(lhs, rhs, candidate.inductionIx, candidate.otherReg))
                            continue;
                    }
                    else
                    {
                        // A scale the address arithmetic computes (a scale, a
                        // lea and a scale) or a shift does costs about what
                        // the carried step would, and keeps the address
                        // rooted on one definition the vectorizer can follow.
                        // Any other one is a multiply on every trip, which
                        // the carried address replaces with an add.
                        if (isAddressMultiplier(ops[5].valueU64) || std::has_single_bit(ops[5].valueU64) || !isInvariantReg(lhs))
                            continue;
                        candidate.inductionIx = inductionIndexOf(rhs);
                        candidate.otherReg    = lhs;
                        candidate.scale       = ops[5].valueU64;
                        if (candidate.inductionIx == K_INVALID || inductions[candidate.inductionIx].stepReg.isValid())
                            continue;
                    }
                    candidate.shape    = Shape::AddressOfSum;
                    candidate.isSum    = true;
                    candidate.otherImm = ops[6].valueU64;
                }
                else
                    continue;

                const Induction& induction = inductions[candidate.inductionIx];
                if (bits != induction.bits || candidate.dstReg == induction.reg || candidate.dstReg == candidate.otherReg)
                    continue;

                // A product selects its family for this round, even when its
                // eventual carrier cannot be emitted. Keep analyzing later sums
                // in the same order, but no longer retain unused candidates.
                if (!candidate.isSum || products.empty())
                    (candidate.isSum ? sums : products).push_back(candidate);
            }

            // Products first; the sums over the accumulators they make are for
            // a later sweep, once copy elimination has put the accumulator
            // itself in the sum. Select the existing product buffer directly,
            // so both candidate buffers keep their capacity for later loops.
            thread_local std::vector<Candidate> chosenSums;
            chosenSums.clear();
            const std::vector<Candidate>* chosen = &products;
            if (late)
            {
                // Legalization computes each sum on its own: a scaled index
                // (a lea, or a multiply when no lea pair reaches the scale),
                // then the address unless a memory operand absorbs it. The
                // pointer replaces all of them with one add beside the
                // counter's. When the counter stays live for other readers,
                // a lea pair scale pays only with two sums or more, and the
                // pointer is one more register around the loop: it must fit
                // the integer registers beside what the body holds, and stay
                // off a body with a call, where it would take a callee-saved
                // register or a spill.
                thread_local FlatKeyMap<uint32_t>  sumsPerInduction;
                thread_local std::vector<Carrier>  families;
                thread_local std::vector<uint32_t> familySums;
                sumsPerInduction.clear();
                families.clear();
                familySums.clear();
                for (const Candidate& candidate : sums)
                    ++sumsPerInduction.getOrInsert(candidate.inductionIx);
                auto familyOf = [&](const Candidate& candidate) -> uint32_t {
                    for (uint32_t k = 0; k < families.size(); ++k)
                    {
                        if (sameFamily(families[k], candidate, true))
                            return k;
                    }
                    Carrier& family    = families.emplace_back();
                    family.inductionIx = candidate.inductionIx;
                    family.isSum       = candidate.isSum;
                    family.otherReg    = candidate.otherReg;
                    family.scale       = candidate.scale;
                    family.offset      = candidate.offset;
                    familySums.push_back(0);
                    return static_cast<uint32_t>(families.size() - 1);
                };
                for (const Candidate& candidate : sums)
                    ++familySums[familyOf(candidate)];
                auto counterDies = [&](const uint32_t inductionIx) {
                    const Induction& induction = inductions[inductionIx];
                    if (induction.copyStep || induction.flagsReadAfterStep)
                        return false;
                    const RegOccurrences* useIt = uses.find(induction.reg.packed);
                    return useIt && useIt->count == *sumsPerInduction.find(inductionIx) + 1;
                };
                size_t extraRegisters = 0;
                for (uint32_t k = 0; k < families.size(); ++k)
                {
                    if (counterDies(families[k].inductionIx))
                        continue;
                    if (familySums[k] < (isAddressMultiplier(families[k].scale) ? 2u : 1u))
                        familySums[k] = 0;
                    else
                        ++extraRegisters;
                }
                for (const Candidate& candidate : sums)
                {
                    if (familySums[familyOf(candidate)] != 0)
                        chosenSums.push_back(candidate);
                }
                if (chosenSums.empty())
                    continue;
                if (extraRegisters != 0)
                {
                    bool hasCall = false;
                    for (uint32_t i = loop.bodyBegin; i < loop.bodyEnd && !hasCall; ++i)
                    {
                        const MicroInstr* inst = inBody[i] ? storage.ptr(instrRefs[i]) : nullptr;
                        hasCall                = inst && MicroInstr::info(inst->op).flags.has(MicroInstrFlagsE::IsCallInstruction);
                    }
                    const size_t registers = CallConv::get(context.callConvKind).intRegs.size();
                    if (hasCall || maxLiveIntRegisters(useDefs, loop) + extraRegisters >= registers)
                        continue;
                }
                chosen = &chosenSums;
            }
            else if (products.empty())
            {
                // A sum is carried only when it takes every use of its
                // induction with it, so the induction dies and the carried
                // pointer costs no register.
                thread_local FlatKeyMap<uint32_t> sumsPerInduction;
                sumsPerInduction.clear();
                for (const Candidate& candidate : sums)
                    ++sumsPerInduction.getOrInsert(candidate.inductionIx);
                for (const Candidate& candidate : sums)
                {
                    // A copy-stepped induction stays read by the sum it is
                    // copied from, so carrying it would not let it die.
                    const Induction& induction = inductions[candidate.inductionIx];
                    if (induction.copyStep)
                        continue;
                    const RegOccurrences* useIt    = uses.find(induction.reg.packed);
                    const uint32_t        useCount = useIt ? useIt->count : 0;
                    // The step reads the induction once itself.
                    if (useCount == *sumsPerInduction.find(candidate.inductionIx) + 1)
                        chosenSums.push_back(candidate);
                }
                chosen = &chosenSums;
            }
            if (chosen->empty())
                continue;

            if (nextVirtualIntRegIndex == 0)
                nextVirtualIntRegIndex = MicroPassHelpers::computeNextVirtualIntRegIndex(context);

            thread_local std::vector<Carrier>       carriers;
            thread_local std::vector<MicroInstrRef> erased;
            thread_local FlatKeySet                 inductionsCarried;
            thread_local std::vector<uint32_t>      carriedInductionOrder;
            thread_local FlatKeyMap<uint32_t>       carriedReads;
            carriers.clear();
            erased.clear();
            inductionsCarried.clear();
            carriedInductionOrder.clear();
            carriedReads.clear();
            for (const Candidate& candidate : *chosen)
            {
                const Induction& induction = inductions[candidate.inductionIx];

                // The displacement stays on the sum, `&[p + disp]`.
                if (late && !fitsSigned32(static_cast<int64_t>(candidate.otherImm)))
                    continue;

                uint32_t carrierIx = K_INVALID;
                for (uint32_t k = 0; k < carriers.size(); ++k)
                {
                    if (sameFamily(carriers[k], candidate, late))
                    {
                        carrierIx = k;
                        break;
                    }
                }

                if (carrierIx == K_INVALID)
                {
                    Carrier carrier;
                    carrier.inductionIx = candidate.inductionIx;
                    carrier.isSum       = candidate.isSum;
                    carrier.otherReg    = candidate.otherReg;
                    carrier.otherImm    = late ? 0 : candidate.otherImm;
                    carrier.scale       = candidate.scale;
                    carrier.offset      = candidate.offset;

                    const MicroInstrRef afterStepRef = storage.findNextInstructionRef(induction.stepRef);
                    if (candidate.isSum && candidate.scale != 1)
                    {
                        // Preheader: p = induction * scale + base (+ disp).
                        // Behind the induction's step: p += scale * step.
                        const auto disp       = static_cast<int64_t>(carrier.otherImm);
                        const auto signedStep = induction.stepOp == MicroOp::Add ? static_cast<int64_t>(induction.stepImm) : -static_cast<int64_t>(induction.stepImm);
                        const auto delta      = static_cast<int64_t>(wrapToBits(candidate.scale * static_cast<uint64_t>(signedStep), induction.bits));
                        if (induction.bits == MicroOpBits::B64 && (!fitsSigned32(disp) || !fitsSigned32(delta) || !fitsSigned32(static_cast<int64_t>(candidate.scale))))
                            continue;
                        SWC_ASSERT(nextVirtualIntRegIndex < MicroReg::K_MAX_INDEX);
                        carrier.reg = MicroReg::virtualIntReg(nextVirtualIntRegIndex++);
                        insertCopy(storage, operands, headerRef, carrier.reg, induction.reg, induction.bits);
                        insertOpRegImm(storage, operands, headerRef, carrier.reg, MicroOp::MultiplySigned, wrapToBits(candidate.scale, induction.bits), induction.bits);
                        insertOpRegReg(storage, operands, headerRef, carrier.reg, candidate.otherReg, MicroOp::Add, induction.bits);
                        if (carrier.otherImm != 0)
                            insertOpRegImm(storage, operands, headerRef, carrier.reg, MicroOp::Add, wrapToBits(carrier.otherImm, induction.bits), induction.bits);
                        if (late)
                            insertAddress(storage, operands, afterStepRef, carrier.reg, carrier.reg, static_cast<uint64_t>(delta));
                        else
                            insertOpRegImm(storage, operands, afterStepRef, carrier.reg, MicroOp::Add, static_cast<uint64_t>(delta), induction.bits);
                    }
                    else if (candidate.isSum)
                    {
                        // Preheader: p = base + induction (+ disp). Behind the
                        // induction's step: the same step.
                        const auto disp = static_cast<int64_t>(candidate.otherImm);
                        if (induction.bits == MicroOpBits::B64 && !fitsSigned32(disp))
                            continue;
                        SWC_ASSERT(nextVirtualIntRegIndex < MicroReg::K_MAX_INDEX);
                        carrier.reg = MicroReg::virtualIntReg(nextVirtualIntRegIndex++);
                        insertCopy(storage, operands, headerRef, carrier.reg, candidate.otherReg, induction.bits);
                        insertOpRegReg(storage, operands, headerRef, carrier.reg, induction.reg, MicroOp::Add, induction.bits);
                        if (candidate.otherImm != 0)
                            insertOpRegImm(storage, operands, headerRef, carrier.reg, MicroOp::Add, wrapToBits(candidate.otherImm, induction.bits), induction.bits);
                        insertStep(storage, operands, afterStepRef, carrier.reg, induction);
                    }
                    else
                    {
                        // The step of the accumulator: stride * step. A unit
                        // step adds the stride itself; an immediate stride
                        // folds; any other pair is one more multiply in the
                        // preheader.
                        const auto signedStep = induction.stepOp == MicroOp::Add ? static_cast<int64_t>(induction.stepImm) : -static_cast<int64_t>(induction.stepImm);
                        MicroReg   deltaReg   = MicroReg::invalid();
                        uint64_t   deltaImm   = 0;
                        bool       deltaIsImm = false;
                        if (candidate.otherReg.isValid())
                        {
                            if (signedStep == 1 || signedStep == -1)
                                deltaReg = candidate.otherReg;
                            else
                            {
                                SWC_ASSERT(nextVirtualIntRegIndex < MicroReg::K_MAX_INDEX);
                                deltaReg = MicroReg::virtualIntReg(nextVirtualIntRegIndex++);
                                insertCopy(storage, operands, headerRef, deltaReg, candidate.otherReg, induction.bits);
                                insertOpRegImm(storage, operands, headerRef, deltaReg, MicroOp::MultiplySigned, wrapToBits(static_cast<uint64_t>(signedStep), induction.bits), induction.bits);
                            }
                        }
                        else
                        {
                            const auto delta = static_cast<int64_t>(wrapToBits(candidate.otherImm * static_cast<uint64_t>(signedStep), induction.bits));
                            if (induction.bits == MicroOpBits::B64 && !fitsSigned32(delta))
                                continue;
                            deltaIsImm = true;
                            deltaImm   = static_cast<uint64_t>(delta);
                        }

                        SWC_ASSERT(nextVirtualIntRegIndex < MicroReg::K_MAX_INDEX);
                        carrier.reg = MicroReg::virtualIntReg(nextVirtualIntRegIndex++);

                        // Preheader: acc = (induction + offset) * stride.
                        insertCopy(storage, operands, headerRef, carrier.reg, induction.reg, induction.bits);
                        if (candidate.offset != 0)
                            insertOpRegImm(storage, operands, headerRef, carrier.reg, MicroOp::Add, candidate.offset, induction.bits);
                        if (candidate.otherReg.isValid())
                            insertOpRegReg(storage, operands, headerRef, carrier.reg, candidate.otherReg, candidate.mulOp, induction.bits);
                        else
                            insertOpRegImm(storage, operands, headerRef, carrier.reg, candidate.mulOp, candidate.otherImm, induction.bits);

                        // Behind the induction's step: acc += stride * step.
                        if (deltaIsImm)
                            insertOpRegImm(storage, operands, afterStepRef, carrier.reg, MicroOp::Add, deltaImm, induction.bits);
                        else
                            insertOpRegReg(storage, operands, afterStepRef, carrier.reg, deltaReg, signedStep < 0 && deltaReg == candidate.otherReg ? MicroOp::Subtract : MicroOp::Add, induction.bits);
                    }

                    carriers.push_back(carrier);
                    carrierIx = static_cast<uint32_t>(carriers.size() - 1);
                }

                // The candidate becomes a copy of its carrier.
                MicroInstr*        firstInst = storage.ptr(candidate.firstRef);
                MicroInstrOperand* firstOps  = firstInst ? firstInst->ops(operands) : nullptr;
                if (!firstOps)
                    continue;
                if (late && candidate.otherImm != 0)
                {
                    // ops: [0] dst, [1] base, [2] opBits, [3] offset
                    firstInst->op          = MicroInstrOpcode::LoadAddrRegMem;
                    firstInst->numOperands = 4;
                    firstOps[0].reg        = candidate.dstReg;
                    firstOps[1].reg        = carriers[carrierIx].reg;
                    firstOps[2].opBits     = induction.bits;
                    firstOps[3].valueU64   = candidate.otherImm;
                }
                else
                    rewriteToCopy(*firstInst, firstOps, candidate.dstReg, carriers[carrierIx].reg, induction.bits);
                if (candidate.secondRef.isValid())
                    erased.push_back(candidate.secondRef);
                if (candidate.copyOfInductionRef.isValid())
                    erased.push_back(candidate.copyOfInductionRef);
                if (candidate.isSum)
                {
                    if (inductionsCarried.insert(candidate.inductionIx))
                        carriedInductionOrder.push_back(candidate.inductionIx);
                    ++carriedReads.getOrInsert(candidate.inductionIx);
                }
                changed = true;
            }

            // An induction whose every use now reads a carrier is dead, and
            // its step with it: nothing else reads the register the step
            // defines, and liveness alone never sees through the cycle. The
            // late instance also carries sums of a counter that stays read.
            for (const uint32_t inductionIx : carriedInductionOrder)
            {
                const Induction&      induction = inductions[inductionIx];
                const RegOccurrences* useIt     = uses.find(induction.reg.packed);
                // A copy step reads a separate affine value that can also feed the loop test.
                if (late && (induction.copyStep || induction.flagsReadAfterStep || !useIt || useIt->count != *carriedReads.find(inductionIx) + 1))
                    continue;
                erased.push_back(induction.stepRef);
            }

            for (const MicroInstrRef ref : erased)
                storage.erase(ref);

            // Another loop must read a fresh CFG. Leave this loop to the next
            // pass-manager sweep, after the other pre-RA transforms have run.
            if (changed)
            {
                processedHeaders.push_back(headerRef);
                // Carrier arithmetic does not add or remove control-flow edges.
                hasOtherLoop = processedHeaders.size() < loopCount;
                break;
            }
        }

        if (changed)
        {
            MicroPassHelpers::invalidateCfgAndSsa(context);
        }
        return changed;
    }
}

Result MicroInductionVariablePass::run(MicroPassContext& context)
{
    SWC_ASSERT(context.instructions != nullptr);
    SWC_ASSERT(context.operands != nullptr);
    if (!context.builder)
        return Result::Continue;
    if (!context.builder->hasLabelReferences())
        return Result::Continue;

    // Loop-free functions are the common case: the cached back-edge test lets
    // them skip the dominator work.
    if (!context.builder->controlFlowGraph().hasLoop())
        return Result::Continue;

    // One reduction invalidates the CFG, so rediscover the next eligible loop
    // here instead of rerunning every pre-RA pass once per changed loop. Reduce
    // each loop at most once per invocation: another pass can expose new shapes
    // in that loop, and products retain priority over sums until the next sweep.
    // Keep a local bound; the pass manager still checks convergence across sweeps.

    // Most functions have one natural loop; keep its header without allocating a hash table.
    SmallVector<MicroInstrRef, 4> processedHeaders;
    const auto                    K_MAX_LOCAL_ROUNDS = MicroOptimizationLimits::configured(context.optimizer().iterations.inductionVariableRounds, MicroOptimizationLimits::InductionVariable::K_MAX_LOCAL_ROUNDS);
    uint32_t                      rounds             = 0;
    bool                          stopped            = false;
    for (uint32_t round = 0; round < K_MAX_LOCAL_ROUNDS; ++round)
    {
        ++rounds;
        bool       hasOtherLoop = false;
        const bool changed      = reduceRound(context, processedHeaders, hasOtherLoop, late_);
        stopped                 = changed && hasOtherLoop;
        if (!changed)
            break;
        context.passChanged = true;
        if (!hasOtherLoop)
            break;
    }
    if (context.optimizerStats)
        context.optimizerStats->observeBudget("induction-variable-rounds", rounds, K_MAX_LOCAL_ROUNDS, stopped);
    return Result::Continue;
}

SWC_END_NAMESPACE();
