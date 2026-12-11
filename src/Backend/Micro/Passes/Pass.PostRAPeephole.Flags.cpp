#include "pch.h"
#include "Backend/Encoder/Encoder.h"
#include "Backend/Encoder/Immediate.X64.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroControlFlowGraph.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/Passes/Pass.PostRAPeephole.ForwardRegTouch.h"
#include "Backend/Micro/Passes/Pass.PostRAPeephole.Internal.h"

SWC_BEGIN_NAMESPACE();

namespace PostRaPeephole
{
    using MicroOptimizationLimits::PostRAPeepholeFlags::K_BOOLEAN_REBUILD_WINDOW;
    using MicroOptimizationLimits::PostRAPeepholeFlags::K_MAX_CARRY_PATTERN_WINDOW;
    using MicroOptimizationLimits::PostRAPeepholeFlags::K_PRIOR_SUM_WINDOW;

    // Integer comparisons produce whole zero or all-one lanes. Their byte
    // mask, and the odd bits of a word mask, are nonzero iff the vector is.
    bool tryFoldCanonicalMaskTest(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        const auto* test = inst.ops(*ctx.operands);
        if (!test || ctx.isClaimed(ref) || !test[0].reg.isInt() || test[1].opBits != MicroOpBits::B32 || test[2].hasWideImmediateValue())
            return false;
        const bool wordMask = inst.op == MicroInstrOpcode::TestRegImm && test[2].valueU64 == 0xAAAA;
        const bool fullMask = inst.op == MicroInstrOpcode::CmpRegImm && test[2].valueU64 == 0;
        const bool allEqual = inst.op == MicroInstrOpcode::CmpRegImm && test[2].valueU64 == 0xFFFF;
        if (!wordMask && !fullMask && !allEqual)
            return false;
        const MicroInstrRef readerRef = ctx.nextRef(ref);
        const MicroInstr*   reader    = ctx.instruction(readerRef);
        const auto*         readerOps = reader ? reader->ops(*ctx.operands) : nullptr;
        if (!reader || !readerOps || (reader->op != MicroInstrOpcode::JumpCond && reader->op != MicroInstrOpcode::SetCondReg))
            return false;
        const MicroCond condition = readerOps[reader->op == MicroInstrOpcode::JumpCond ? 0 : 1].cpuCond;
        if ((condition != MicroCond::Equal && condition != MicroCond::NotEqual && condition != MicroCond::Zero && condition != MicroCond::NotZero) ||
            !ctx.areCpuFlagsDeadAfter(readerRef) || !ctx.isRegDeadAfterCurrent(test[0].reg))
            return false;
        const MicroInstrRef moveRef = ctx.previousRef(ref);
        const MicroInstr*   move    = ctx.instruction(moveRef);
        const auto*         moveOps = move ? move->ops(*ctx.operands) : nullptr;
        if (!move || move->op != MicroInstrOpcode::VecUnaryRegReg || !moveOps || moveOps[0].reg != test[0].reg ||
            !moveOps[1].reg.isFloat() || moveOps[2].opBits != MicroOpBits::B128 || moveOps[3].microOp != MicroOp::VecMoveMaskB)
            return false;
        const MicroInstrRef compareRef = ctx.previousRef(moveRef);
        const MicroInstr*   compare    = ctx.instruction(compareRef);
        const auto*         compareOps = compare ? compare->ops(*ctx.operands) : nullptr;
        if (!compare || compare->op != MicroInstrOpcode::OpBinaryRegRegReg || !compareOps ||
            compareOps[0].reg != moveOps[1].reg || compareOps[3].opBits != MicroOpBits::B128)
            return false;
        const MicroOp op          = compareOps[4].microOp;
        const bool    wordCompare = op == MicroOp::VecCmpEq16 || op == MicroOp::VecCmpGtS16;
        const bool    canonical   = wordCompare || op == MicroOp::VecCmpEq8 || op == MicroOp::VecCmpEq32 || op == MicroOp::VecCmpEq64 ||
                               op == MicroOp::VecCmpGtS8 || op == MicroOp::VecCmpGtS32 || op == MicroOp::VecCmpGtS64;
        const bool equality = op == MicroOp::VecCmpEq8 || op == MicroOp::VecCmpEq16 || op == MicroOp::VecCmpEq32 || op == MicroOp::VecCmpEq64;
        if (allEqual)
        {
            // Every equality lane is all ones iff both input vectors match.
            // XOR and PTEST produce the same zero flag without materializing
            // the comparison mask, provided nobody observes that mask vector.
            if (!equality || !ctx.isRegDeadAfterCurrent(compareOps[0].reg) || !ctx.claimAll({compareRef, moveRef, ref}))
                return false;
            MicroInstrOperand xorOps[5];
            std::copy_n(compareOps, 5, xorOps);
            xorOps[4].microOp = MicroOp::VecXor;
            ctx.emitRewrite(compareRef, MicroInstrOpcode::OpBinaryRegRegReg, xorOps);
        }
        else if (!(wordMask ? wordCompare : canonical) || !ctx.claimAll({moveRef, ref}))
            return false;
        MicroInstrOperand vectorTest[2] = {};
        vectorTest[0].reg               = moveOps[1].reg;
        vectorTest[1].opBits            = MicroOpBits::B128;
        ctx.emitRewrite(moveRef, MicroInstrOpcode::VecTestReg, vectorTest);
        ctx.emitErase(ref);
        return true;
    }

    namespace
    {
        struct SumSignDifference
        {
            MicroInstrRef copyRef;
            MicroInstrRef xorRef;
            MicroReg      result;
            MicroReg      sum;
            MicroReg      input;
        };

        bool readSumSignDifference(SumSignDifference& out, const Context& ctx, MicroInstrRef xorRef, MicroOpBits bits)
        {
            const auto* instruction = ctx.instruction(xorRef);
            const auto* ops         = instruction ? instruction->ops(*ctx.operands) : nullptr;
            if (!instruction || instruction->op != MicroInstrOpcode::OpBinaryRegReg || !ops ||
                ops[3].microOp != MicroOp::Xor || ops[2].opBits != bits ||
                !ops[0].reg.isInt() || !ops[1].reg.isInt() || ops[0].reg == ops[1].reg)
                return false;

            const auto  copyRef = ctx.previousRef(xorRef);
            const auto* copy    = ctx.instruction(copyRef);
            const auto* copyOps = copy ? copy->ops(*ctx.operands) : nullptr;
            if (!copy || copy->op != MicroInstrOpcode::LoadRegReg || !copyOps ||
                copyOps[0].reg != ops[0].reg || getNumBits(copyOps[2].opBits) < getNumBits(bits))
                return false;
            out = {copyRef, xorRef, ops[0].reg, copyOps[1].reg, ops[1].reg};
            return true;
        }
    }

    // The sign bit of (sum ^ left) & (sum ^ right) is set exactly when a
    // wrapped addition overflows. Use ADD to produce the sum and its OF.
    bool tryFoldSignedAddOverflow(Context& ctx, const MicroInstrRef testRef, const MicroInstr& testInst)
    {
        const auto* test = testInst.ops(*ctx.operands);
        if (!test || (test[2].opBits != MicroOpBits::B32 && test[2].opBits != MicroOpBits::B64))
            return false;

        const auto  branchRef = ctx.nextRef(testRef);
        const auto* branch    = ctx.instruction(branchRef);
        const auto* jump      = branch ? branch->ops(*ctx.operands) : nullptr;
        if (!branch || branch->op != MicroInstrOpcode::JumpCond || !jump)
            return false;

        const MicroCond condition = jump[0].cpuCond;
        const bool      negative  = condition == MicroCond::Sign || condition == MicroCond::Less;
        if (!negative && condition != MicroCond::NotSign && condition != MicroCond::GreaterOrEqual)
            return false;

        SumSignDifference second, first;
        const MicroOpBits bits = test[2].opBits;
        if (!readSumSignDifference(second, ctx, ctx.previousRef(testRef), bits) ||
            !readSumSignDifference(first, ctx, ctx.previousRef(second.copyRef), bits) ||
            first.sum != second.sum || first.result == second.result ||
            first.result == first.sum || second.result == first.sum ||
            first.result == second.input || first.input == second.input ||
            ctx.isPrivateFrameBase(first.result) || ctx.isPrivateFrameBase(second.result))
            return false;

        const bool testsPair = (test[0].reg == first.result && test[1].reg == second.result) ||
                               (test[0].reg == second.result && test[1].reg == first.result);
        if (!testsPair)
            return false;

        const auto  sumRef = ctx.previousRef(first.copyRef);
        const auto* sum    = ctx.instruction(sumRef);
        const auto* add    = sum ? sum->ops(*ctx.operands) : nullptr;
        if (!sum || sum->op != MicroInstrOpcode::LoadAddrAmcRegMem || !add ||
            add[0].reg != first.sum || first.sum == first.input || first.sum == second.input ||
            ctx.isPrivateFrameBase(first.sum) || add[3].opBits != bits || add[4].opBits != MicroOpBits::B64 ||
            add[5].valueU64 != 1 || add[6].valueU64 != 0)
            return false;

        const bool usesInputs = (add[1].reg == first.input && add[2].reg == second.input) ||
                                (add[1].reg == second.input && add[2].reg == first.input);
        if (!usesInputs || !ctx.isRegDeadAfterCurrent(first.result) || !ctx.isRegDeadAfterCurrent(second.result) ||
            !ctx.areCpuFlagsDeadAfter(branchRef) ||
            !ctx.claimAll({sumRef, first.copyRef, first.xorRef, second.copyRef, second.xorRef, testRef, branchRef}))
            return false;

        const MicroInstrOperand input[3]  = {add[0], add[1], add[3]};
        MicroInstrOperand       sumOps[4] = {add[0], add[2], add[3], {}};
        sumOps[3].microOp                 = MicroOp::Add;
        MicroInstrOperand overflowJump[Action::K_MAX_OPS];
        std::copy_n(jump, branch->numOperands, overflowJump);
        overflowJump[0].cpuCond = negative ? MicroCond::Overflow : MicroCond::NotOverflow;
        ctx.emitRewrite(sumRef, MicroInstrOpcode::LoadRegReg, input);
        ctx.emitRewrite(first.copyRef, MicroInstrOpcode::OpBinaryRegReg, sumOps);
        ctx.emitRewrite(branchRef, branch->op, std::span{overflowJump, branch->numOperands});
        ctx.emitErase(first.xorRef);
        ctx.emitErase(second.copyRef);
        ctx.emitErase(second.xorRef);
        ctx.emitErase(testRef);
        return true;
    }

    // An unsigned modular sum is at least its original left operand exactly
    // when the addition did not carry. Keep the ADD flags across a fallback
    // constant load and let the conditional move consume CF directly:
    //
    //     mov S, A                 mov S, A
    //     add S, B                 add S, B
    //     cmp S, A        ->
    //     mov R, fallback          mov R, fallback
    //     cmovae R, S              cmovae R, S
    bool tryReuseAddFlagsForUnsignedWrap(Context& ctx, const MicroInstrRef cmpRef, const MicroInstr& cmpInst)
    {
        if (ctx.isClaimed(cmpRef))
            return false;
        const auto* cmp = cmpInst.ops(*ctx.operands);
        if (!cmp || (cmp[2].opBits != MicroOpBits::B8 && cmp[2].opBits != MicroOpBits::B16 && cmp[2].opBits != MicroOpBits::B32 && cmp[2].opBits != MicroOpBits::B64) ||
            !cmp[0].reg.isInt() || !cmp[1].reg.isInt() || cmp[0].reg == cmp[1].reg)
            return false;
        const MicroReg    sum      = cmp[0].reg;
        const MicroReg    original = cmp[1].reg;
        const MicroOpBits bits     = cmp[2].opBits;

        const MicroInstrRef addRef = ctx.previousRef(cmpRef);
        const MicroInstr*   add    = ctx.instruction(addRef);
        const auto*         addOps = add ? add->ops(*ctx.operands) : nullptr;
        if (!add || !addOps || addOps[0].reg != sum)
            return false;
        MicroOpBits addBits;
        MicroOp     addOp;
        switch (add->op)
        {
            case MicroInstrOpcode::OpBinaryRegReg:
            case MicroInstrOpcode::OpBinaryRegMem:
                addBits = addOps[2].opBits;
                addOp   = addOps[3].microOp;
                break;
            case MicroInstrOpcode::OpBinaryRegAmcMem:
                addBits = addOps[3].opBits;
                addOp   = addOps[7].microOp;
                break;
            default:
                return false;
        }
        if (addBits != bits || addOp != MicroOp::Add)
            return false;

        MicroInstrRef     copyRef = ctx.previousRef(addRef);
        const MicroInstr* copy    = ctx.instruction(copyRef);
        MicroInstrRef     middleLoadRef;
        if (copy && copy->op != MicroInstrOpcode::LoadRegReg)
        {
            const auto* middleOps = copy->ops(*ctx.operands);
            if (add->op != MicroInstrOpcode::OpBinaryRegReg || !middleOps ||
                (copy->op != MicroInstrOpcode::LoadRegMem && copy->op != MicroInstrOpcode::LoadAmcRegMem) ||
                middleOps[0].reg != addOps[1].reg)
                return false;
            const auto modes = MicroInstr::info(copy->op).resolvedRegModes(middleOps);
            for (size_t operand = 0; operand < modes.size(); ++operand)
            {
                if (modes[operand] != MicroInstrRegMode::None &&
                    (middleOps[operand].reg == sum || middleOps[operand].reg == original))
                    return false;
            }
            middleLoadRef = copyRef;
            copyRef       = ctx.previousRef(middleLoadRef);
            copy          = ctx.instruction(copyRef);
        }
        const auto* copied = copy ? copy->ops(*ctx.operands) : nullptr;
        if (!copy || copy->op != MicroInstrOpcode::LoadRegReg || !copied ||
            copied[0].reg != sum || copied[1].reg != original || getNumBits(copied[2].opBits) < getNumBits(bits))
            return false;
        const MicroInstrRef loadRef = ctx.previousRef(copyRef);
        const MicroInstr*   load    = ctx.instruction(loadRef);
        const auto*         loaded  = load ? load->ops(*ctx.operands) : nullptr;
        if (!load || load->op != MicroInstrOpcode::LoadAmcRegMem || !loaded || loaded[0].reg != original ||
            loaded[3].opBits != bits || load->numOperands > Action::K_MAX_OPS)
            return false;

        const MicroInstrRef fallbackRef = ctx.nextRef(cmpRef);
        const MicroInstr*   fallback    = ctx.instruction(fallbackRef);
        const auto*         fallbackOps = fallback ? fallback->ops(*ctx.operands) : nullptr;
        const MicroInstrRef selectRef   = ctx.nextRef(fallbackRef);
        const MicroInstr*   select      = ctx.instruction(selectRef);
        const auto*         selected    = select ? select->ops(*ctx.operands) : nullptr;
        const bool          narrow      = bits == MicroOpBits::B8 || bits == MicroOpBits::B16;
        if (!fallback || fallback->op != MicroInstrOpcode::LoadRegImm || !fallbackOps ||
            !select || select->op != MicroInstrOpcode::LoadCondRegReg || !selected ||
            selected[0].reg != fallbackOps[0].reg || selected[1].reg != sum ||
            selected[2].cpuCond != MicroCond::AboveOrEqual || selected[3].opBits != (narrow ? MicroOpBits::B32 : bits) ||
            !ctx.areCpuFlagsDeadAfter(selectRef))
            return false;

        MicroInstrRef extendRef;
        if (narrow)
        {
            extendRef                = ctx.nextRef(selectRef);
            const MicroInstr* extend = ctx.instruction(extendRef);
            const auto*       ext    = extend ? extend->ops(*ctx.operands) : nullptr;
            if (!extend || extend->op != MicroInstrOpcode::LoadZeroExtRegReg || !ext ||
                ext[0].reg != selected[0].reg || ext[1].reg != selected[0].reg ||
                ext[2].opBits != MicroOpBits::B64 || ext[3].opBits != bits)
                return false;
        }

        MicroInstrOperand rewrittenLoad[Action::K_MAX_OPS] = {};
        std::copy_n(loaded, load->numOperands, rewrittenLoad);
        rewrittenLoad[0].reg = sum;
        MicroInstr loadProbe = *load;
        if (narrow)
        {
            loadProbe.op            = MicroInstrOpcode::LoadZeroExtAmcRegMem;
            loadProbe.numOperands   = 7;
            rewrittenLoad[3].opBits = MicroOpBits::B32;
            rewrittenLoad[4].opBits = bits;
        }
        std::array<MicroInstrRef, 8> refs;
        size_t                       numRefs = 0;
        refs[numRefs++]                      = loadRef;
        refs[numRefs++]                      = copyRef;
        if (middleLoadRef.isValid())
            refs[numRefs++] = middleLoadRef;
        refs[numRefs++] = addRef;
        refs[numRefs++] = cmpRef;
        refs[numRefs++] = fallbackRef;
        refs[numRefs++] = selectRef;
        if (narrow)
            refs[numRefs++] = extendRef;
        MicroConformanceIssue issue;
        if ((ctx.encoder && ctx.encoder->queryConformanceIssue(issue, loadProbe, rewrittenLoad)) ||
            !ctx.claimAll(std::span{refs.data(), numRefs}))
            return false;
        if (narrow)
            ctx.emitRewrite(loadRef, loadProbe.op, std::span{rewrittenLoad, 7}, true);
        else
            ctx.emitRewrite(loadRef, loadProbe.op, std::span{rewrittenLoad, load->numOperands});
        ctx.emitErase(copyRef);
        ctx.emitErase(cmpRef);
        if (narrow)
            ctx.emitErase(extendRef);
        return true;
    }

    // Reuse a nearby identical register comparison across instructions that
    // preserve both its operands and the CPU flags. Conditional moves are the
    // common case: they consume the first comparison without changing it, so
    // a second comparison of the same values is redundant.
    bool tryEraseRepeatedCompare(Context& ctx, const MicroInstrRef cmpRef, const MicroInstr& cmpInst)
    {
        if (ctx.isClaimed(cmpRef))
            return false;
        const auto* cmp        = cmpInst.ops(*ctx.operands);
        const bool  memoryLeft = cmpInst.op == MicroInstrOpcode::CmpMemReg;
        if (!cmp || !cmp[0].reg.isAnyInt() || !cmp[1].reg.isAnyInt() ||
            (memoryLeft && cmp[0].reg.isInstructionPointer()))
            return false;

        using MicroOptimizationLimits::PostRAPeepholeFlags::K_REPEATED_COMPARE_WINDOW;
        std::array<MicroInstrRef, K_REPEATED_COMPARE_WINDOW + 1> window;
        window[0]            = cmpRef;
        MicroInstrRef cursor = ctx.previousRef(cmpRef);
        for (uint32_t step = 1; step <= K_REPEATED_COMPARE_WINDOW && cursor.isValid(); ++step, cursor = ctx.previousRef(cursor))
        {
            const MicroInstr* previous = ctx.instruction(cursor);
            if (!previous || ctx.isClaimed(cursor))
                return false;
            window[step]                 = cursor;
            const auto* previousOperands = previous->ops(*ctx.operands);
            if (previous->op == cmpInst.op && previousOperands &&
                previousOperands[0].reg == cmp[0].reg && previousOperands[1].reg == cmp[1].reg &&
                previousOperands[2].opBits == cmp[2].opBits &&
                (!memoryLeft || previousOperands[3].valueU64 == cmp[3].valueU64))
            {
                if (!ctx.claimAll(std::span{window.data(), step + 1}))
                    return false;
                ctx.emitErase(cmpRef);
                return true;
            }

            const MicroInstrDef& info = MicroInstr::info(previous->op);
            if (previous->op == MicroInstrOpcode::Label || info.flags.has(MicroInstrFlagsE::IsCallInstruction) ||
                info.flags.has(MicroInstrFlagsE::JumpInstruction) || info.flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
                MicroPassHelpers::instructionActuallyDefinesCpuFlags(*previous, previousOperands))
                return false;

            if (memoryLeft && (info.flags.has(MicroInstrFlagsE::WritesMemory) ||
                               previous->op == MicroInstrOpcode::LoadVolatileRegMem ||
                               previous->op == MicroInstrOpcode::Push || previous->op == MicroInstrOpcode::Pop))
                return false;
            if (regTouch(ctx, *previous, cmp[0].reg).def ||
                regTouch(ctx, *previous, cmp[1].reg).def)
                return false;
        }
        return false;
    }

    // Every incoming path may already carry this exact integer comparison's
    // flags, even when a label separates it from the branches that read them.
    // Bound the backward path expansion: cycles or a large join retain the CMP.
    bool tryEraseCompareAtJoin(Context& ctx, const MicroInstrRef ref, const MicroInstr& inst)
    {
        if (!ctx.builder || ctx.isClaimed(ref))
            return false;
        const MicroInstr* previous = ctx.instruction(ctx.previousRef(ref));
        const auto*       compared = inst.ops(*ctx.operands);
        if (!previous || previous->op != MicroInstrOpcode::Label || !compared || !compared[0].reg.isInt())
            return false;
        const bool registerPair = inst.op == MicroInstrOpcode::CmpRegReg || inst.op == MicroInstrOpcode::TestRegReg;
        if (registerPair && !compared[1].reg.isInt())
            return false;
        for (uint32_t operand = 0; operand < inst.numOperands; ++operand)
            if (compared[operand].hasWideImmediateValue())
                return false;

        const auto& cfg = ctx.builder->controlFlowGraph();
        if (!cfg.supportsDeadCodeLiveness() || cfg.hasUnsupportedControlFlowForCfgLiveness() || !cfg.addressTakenLabelIndices().empty())
            return false;
        const auto     refs    = cfg.instructionRefs();
        const uint32_t current = cfg.indexOf(ref);
        if (current == MicroControlFlowGraph::K_NO_INDEX || cfg.predecessors(current).empty())
            return false;
        SmallVector<uint32_t, 8> pending;
        for (const uint32_t predecessor : cfg.predecessors(current))
            pending.push_back(predecessor);
        SmallVector<MicroInstrRef, 16> proof;
        proof.push_back(ref);
        using MicroOptimizationLimits::PostRAPeepholeFlags::K_COMPARE_JOIN_PATH_WINDOW;
        uint32_t steps = 0;
        while (!pending.empty())
        {
            if (++steps > K_COMPARE_JOIN_PATH_WINDOW)
                return false;
            const uint32_t index = pending.back();
            pending.pop_back();
            if (index >= refs.size() || index == current || ctx.isClaimed(refs[index]))
                return false;
            const MicroInstr* source = ctx.instruction(refs[index]);
            const auto*       ops    = source ? source->ops(*ctx.operands) : nullptr;
            if (!source)
                return false;
            proof.push_back(refs[index]);
            bool identical = source->op == inst.op && source->numOperands == inst.numOperands && ops;
            if (identical)
                for (uint32_t operand = 0; operand < inst.numOperands; ++operand)
                    identical &= !ops[operand].hasWideImmediateValue() && ops[operand].valueU64 == compared[operand].valueU64;
            if (identical)
                continue;
            const auto& info = MicroInstr::info(source->op);
            if (info.flags.has(MicroInstrFlagsE::IsCallInstruction) || MicroPassHelpers::instructionActuallyDefinesCpuFlags(*source, ops) ||
                regTouch(ctx, *source, compared[0].reg).def || (registerPair && regTouch(ctx, *source, compared[1].reg).def))
                return false;
            // The first instruction is also entered from the caller, whose
            // flags no edge of the graph describes.
            const auto predecessors = cfg.predecessors(index);
            if (index == 0 || predecessors.empty() || predecessors.size() > K_COMPARE_JOIN_PATH_WINDOW - steps ||
                pending.size() > K_COMPARE_JOIN_PATH_WINDOW - steps - predecessors.size())
                return false;
            for (const uint32_t predecessor : predecessors)
                pending.push_back(predecessor);
        }
        if (!ctx.claimAll(proof.span()))
            return false;
        ctx.emitErase(ref);
        return true;
    }

    // A SETcc of a known zero or one after a compare with zero is itself a
    // constant. The wide load already clears the upper bytes that SETcc leaves
    // untouched, so the compare and byte write can both disappear.
    bool tryFoldConstantBooleanSet(Context& ctx, const MicroInstrRef loadRef, const MicroInstr& loadInst)
    {
        if (ctx.isClaimed(loadRef))
            return false;
        const auto* load = loadInst.ops(*ctx.operands);
        if (!load || !load[0].reg.isInt() ||
            (load[1].opBits != MicroOpBits::B32 && load[1].opBits != MicroOpBits::B64) ||
            load[2].hasWideImmediateValue() || load[2].valueU64 > 1)
            return false;

        auto scanIt = MicroStorage::Iterator{ctx.storage, loadRef};
        ++scanIt;
        const MicroInstrRef cmpRef = scanIt.current;
        const MicroInstr*   cmp    = cmpRef.isValid() ? &*scanIt : nullptr;
        const auto*         cmpOps = cmp ? cmp->ops(*ctx.operands) : nullptr;
        if (!cmp || cmp->op != MicroInstrOpcode::CmpRegImm || !cmpOps ||
            cmpOps[0].reg != load[0].reg || cmpOps[2].hasWideImmediateValue() || cmpOps[2].valueU64 != 0 ||
            (cmpOps[1].opBits != MicroOpBits::B8 && cmpOps[1].opBits != MicroOpBits::B32 && cmpOps[1].opBits != MicroOpBits::B64))
            return false;

        ++scanIt;
        const MicroInstrRef setRef = scanIt.current;
        const MicroInstr*   set    = setRef.isValid() ? &*scanIt : nullptr;
        const auto*         setOps = set ? set->ops(*ctx.operands) : nullptr;
        if (!set || set->op != MicroInstrOpcode::SetCondReg || !setOps || setOps[0].reg != load[0].reg ||
            !ctx.areCpuFlagsDeadAfter(setRef))
            return false;

        uint64_t result;
        switch (setOps[1].cpuCond)
        {
            case MicroCond::Equal:
            case MicroCond::Zero:
                result = load[2].valueU64 == 0;
                break;
            case MicroCond::NotEqual:
            case MicroCond::NotZero:
                result = load[2].valueU64 != 0;
                break;
            default:
                return false;
        }
        if (!ctx.claimAll({loadRef, cmpRef, setRef}))
            return false;
        if (result != load[2].valueU64)
        {
            MicroInstrOperand replacement[3] = {load[0], load[1], load[2]};
            replacement[2].setImmediateValue(ApInt(result, getNumBits(load[1].opBits)));
            ctx.emitRewrite(loadRef, MicroInstrOpcode::LoadRegImm, replacement);
        }
        ctx.emitErase(cmpRef);
        ctx.emitErase(setRef);
        return true;
    }

    // An unsigned three-way compare subtracts the `a < b` byte from the
    // `a > b` byte. `a < b` is the carry the comparison left, so the
    // subtraction can read it from the flags, as LLVM lowers `ucmp`:
    //
    //     cmp rcx, rdx ; setb al ; seta cl ; sub cl, al    ->    cmp rcx, rdx ; seta cl ; sbb cl, 0
    //
    // sbb subtracts the carry exactly as sub subtracts the byte holding it,
    // flags included, so nothing downstream sees a difference.
    bool tryFoldBorrowDifference(Context& ctx, const MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref))
            return false;
        const MicroInstrOperand* ops = inst.ops(*ctx.operands);
        if (!ops || ops[3].microOp != MicroOp::Subtract || ops[2].opBits != MicroOpBits::B8 || !ops[0].reg.isInt() ||
            !ops[1].reg.isInt() || ops[0].reg == ops[1].reg)
            return false;
        const MicroReg minuend = ops[0].reg;
        const MicroReg carry   = ops[1].reg;
        if (!ctx.isRegDeadAfterCurrent(carry))
            return false;

        // The setb that produced the subtracted byte, with no flag write and
        // no other access to its register in between.
        MicroInstrRef setRef = MicroInstrRef::invalid();
        MicroInstrRef cursor = ctx.previousRef(ref);
        for (uint32_t step = 0; step < K_MAX_CARRY_PATTERN_WINDOW && cursor.isValid(); ++step)
        {
            const MicroInstr* current = ctx.instruction(cursor);
            if (!current || current->op == MicroInstrOpcode::Label)
                return false;
            const MicroInstrOperand* currentOps = current->ops(*ctx.operands);
            if (current->op == MicroInstrOpcode::SetCondReg && currentOps && currentOps[0].reg == carry)
            {
                if (currentOps[1].cpuCond != MicroCond::Below)
                    return false;
                setRef = cursor;
                break;
            }

            const MicroInstrFlags flags = MicroInstr::info(current->op).flags;
            if (flags.has(MicroInstrFlagsE::JumpInstruction) || flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
                flags.has(MicroInstrFlagsE::IsCallInstruction) || MicroPassHelpers::instructionActuallyDefinesCpuFlags(*current, currentOps))
                return false;
            if (regTouch(ctx, *current, carry).any())
                return false;
            cursor = ctx.previousRef(cursor);
        }
        if (!setRef.isValid() || !ctx.claimAll({setRef, ref}))
            return false;

        MicroInstrOperand borrow[3] = {};
        borrow[0].reg               = minuend;
        borrow[1].opBits            = MicroOpBits::B8;
        borrow[2].valueU64          = 0;
        ctx.emitErase(setRef);
        ctx.emitRewrite(ref, MicroInstrOpcode::SubtractBorrowRegImm, borrow, true);
        return true;
    }

    // A comparison repeated right after the branch that read it is redundant:
    // a conditional jump leaves the flags it tested untouched, and nothing
    // runs between it and the instruction it falls through to.
    //
    //     cmp [rcx + rax], r9b ; je .L ; cmp [rcx + rax], r9b ; setae
    //   ->
    //     cmp [rcx + rax], r9b ; je .L ; setae
    //
    // A byte-by-byte comparison ends that way: the loop leaves on the first
    // difference and the exit block asks which side was larger, which is the
    // flags the loop's own compare left.
    bool tryEraseCompareAfterBranch(Context& ctx, const MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !MicroInstr::isCompareOrTest(inst.op))
            return false;

        const MicroInstrRef jumpRef = ctx.previousRef(ref);
        const MicroInstr*   jump    = ctx.instruction(jumpRef);
        if (!jump || jump->op != MicroInstrOpcode::JumpCond)
            return false;
        const MicroInstrOperand* jumpOps = jump->ops(*ctx.operands);
        if (!jumpOps || jumpOps[0].cpuCond == MicroCond::Unconditional)
            return false;

        const MicroInstrRef earlierRef = ctx.previousRef(jumpRef);
        const MicroInstr*   earlier    = ctx.instruction(earlierRef);
        if (!earlier || earlier->op != inst.op || earlier->numOperands != inst.numOperands)
            return false;

        const MicroInstrOperand* repeated = inst.ops(*ctx.operands);
        const MicroInstrOperand* original = earlier->ops(*ctx.operands);
        if (!repeated || !original)
            return false;
        bool identical = true;
        for (uint8_t index = 0; index < inst.numOperands; ++index)
        {
            if (repeated[index].valueU64 != original[index].valueU64 ||
                repeated[index].hasWideImmediateValue() || original[index].hasWideImmediateValue())
            {
                identical = false;
                break;
            }
        }

        if (!identical)
        {
            // A copy immediately before the first comparison gives the
            // fallthrough comparison the same low bits; the branch keeps flags.
            if (inst.op != MicroInstrOpcode::CmpRegImm ||
                repeated[1].opBits != original[1].opBits ||
                repeated[2].hasWideImmediateValue() || original[2].hasWideImmediateValue() ||
                repeated[2].valueU64 != original[2].valueU64)
                return false;

            const MicroInstrRef copyRef = ctx.previousRef(earlierRef);
            const MicroInstr*   copy    = ctx.instruction(copyRef);
            const auto*         copied  = copy ? copy->ops(*ctx.operands) : nullptr;
            if (!copy || copy->op != MicroInstrOpcode::LoadRegReg || !copied ||
                copied[0].reg != repeated[0].reg || copied[1].reg != original[0].reg ||
                getNumBits(copied[2].opBits) < getNumBits(original[1].opBits) ||
                !ctx.claimAll({copyRef, earlierRef, jumpRef, ref}))
                return false;
        }
        else if (!ctx.claimAll({earlierRef, jumpRef, ref}))
            return false;
        ctx.emitErase(ref);
        return true;
    }

    // The overflow-safe unsigned average idiom can use a widened add once
    // both dword inputs are known to have clear upper halves:
    //
    //     M = A; M &= B                  A += B, b64
    //     A ^= B; A >>= 1, b32    ->    A >>= 1, b64
    //     A += M
    bool tryFoldUnsignedAverage(Context& ctx, MicroInstrRef addRef, const MicroInstr& addInst)
    {
        if (ctx.isClaimed(addRef))
            return false;
        const auto* add = addInst.ops(*ctx.operands);
        if (!add || add[2].opBits != MicroOpBits::B32 || add[3].microOp != MicroOp::Add ||
            !add[0].reg.isInt() || !add[1].reg.isInt() || add[0].reg == add[1].reg ||
            ctx.isPrivateFrameBase(add[0].reg) || ctx.isPrivateFrameBase(add[1].reg) ||
            !ctx.isRegDeadAfterCurrent(add[1].reg) ||
            !ctx.areCpuFlagsDeadAfter(addRef))
            return false;

        const MicroReg      result   = add[0].reg;
        const MicroReg      mask     = add[1].reg;
        const MicroInstrRef shiftRef = ctx.previousRef(addRef);
        const MicroInstr*   shift    = ctx.instruction(shiftRef);
        const auto*         shifted  = shift ? shift->ops(*ctx.operands) : nullptr;
        if (!shift || shift->op != MicroInstrOpcode::OpBinaryRegImm || !shifted || shifted[0].reg != result ||
            shifted[1].opBits != MicroOpBits::B32 || shifted[2].microOp != MicroOp::ShiftRight ||
            shifted[3].hasWideImmediateValue() || shifted[3].valueU64 != 1)
            return false;

        const MicroInstrRef xorRef  = ctx.previousRef(shiftRef);
        const MicroInstr*   xorInst = ctx.instruction(xorRef);
        const auto*         xorOps  = xorInst ? xorInst->ops(*ctx.operands) : nullptr;
        if (!xorInst || xorInst->op != MicroInstrOpcode::OpBinaryRegReg || !xorOps || xorOps[0].reg != result ||
            !xorOps[1].reg.isInt() || xorOps[1].reg == result || xorOps[1].reg == mask ||
            xorOps[2].opBits != MicroOpBits::B32 || xorOps[3].microOp != MicroOp::Xor)
            return false;
        const MicroReg other = xorOps[1].reg;

        const MicroInstrRef andRef   = ctx.previousRef(xorRef);
        const MicroInstr*   andInst  = ctx.instruction(andRef);
        const auto*         andOps   = andInst ? andInst->ops(*ctx.operands) : nullptr;
        const MicroInstrRef copyRef  = ctx.previousRef(andRef);
        const MicroInstr*   copyInst = ctx.instruction(copyRef);
        const auto*         copyOps  = copyInst ? copyInst->ops(*ctx.operands) : nullptr;
        if (!andInst || andInst->op != MicroInstrOpcode::OpBinaryRegReg || !andOps ||
            andOps[0].reg != mask || andOps[1].reg != other || andOps[2].opBits != MicroOpBits::B32 || andOps[3].microOp != MicroOp::And ||
            !copyInst || copyInst->op != MicroInstrOpcode::LoadRegReg || !copyOps ||
            copyOps[0].reg != mask || copyOps[1].reg != result || copyOps[2].opBits != MicroOpBits::B32 ||
            !ctx.isUpperHalfZeroBefore(copyRef, result) || !ctx.isUpperHalfZeroBefore(copyRef, other))
            return false;

        MicroInstrOperand widenedAdd[4]   = {add[0], xorOps[1], add[2], add[3]};
        widenedAdd[2].opBits              = MicroOpBits::B64;
        MicroInstrOperand widenedShift[4] = {shifted[0], shifted[1], shifted[2], shifted[3]};
        widenedShift[1].opBits            = MicroOpBits::B64;
        MicroConformanceIssue issue;
        if ((ctx.encoder && (ctx.encoder->queryConformanceIssue(issue, addInst, widenedAdd) ||
                             ctx.encoder->queryConformanceIssue(issue, *shift, widenedShift))) ||
            !ctx.claimAll({copyRef, andRef, xorRef, shiftRef, addRef}))
            return false;
        ctx.emitErase(copyRef);
        ctx.emitRewrite(andRef, MicroInstrOpcode::OpBinaryRegReg, widenedAdd);
        ctx.emitErase(xorRef);
        ctx.emitRewrite(shiftRef, shift->op, widenedShift);
        ctx.emitErase(addRef);
        return true;
    }

    // A byte/word overflow-safe average can add in a dword once both indexed
    // loads zero-extend. The widened sum cannot overflow, and its low result
    // is the same value as the original bitwise identity. The ceiling form
    // similarly becomes `(A + B + 1) >> 1`.
    bool tryFoldNarrowUnsignedAverage(Context& ctx, const MicroInstrRef extendRef, const MicroInstr& extendInst)
    {
        if (ctx.isClaimed(extendRef) || !ctx.encoder || extendInst.op != MicroInstrOpcode::LoadZeroExtRegReg)
            return false;
        const auto* extend = extendInst.ops(*ctx.operands);
        if (!extend || extend[2].opBits != MicroOpBits::B64 ||
            (extend[3].opBits != MicroOpBits::B8 && extend[3].opBits != MicroOpBits::B16) ||
            !extend[0].reg.isInt() || !extend[1].reg.isInt() || extend[0].reg == extend[1].reg)
            return false;
        const MicroOpBits bits   = extend[3].opBits;
        const MicroReg    result = extend[0].reg;
        const MicroReg    merged = extend[1].reg;

        const MicroInstrRef combineRef = ctx.previousRef(extendRef);
        const MicroInstr*   combine    = ctx.instruction(combineRef);
        const auto*         combined   = combine ? combine->ops(*ctx.operands) : nullptr;
        const MicroInstrRef shiftRef   = ctx.previousRef(combineRef);
        const MicroInstr*   shift      = ctx.instruction(shiftRef);
        const auto*         shifted    = shift ? shift->ops(*ctx.operands) : nullptr;
        const MicroInstrRef xorRef     = ctx.previousRef(shiftRef);
        const MicroInstr*   xorInst    = ctx.instruction(xorRef);
        const auto*         xorOps     = xorInst ? xorInst->ops(*ctx.operands) : nullptr;
        const MicroInstrRef mergeRef   = ctx.previousRef(xorRef);
        const MicroInstr*   merge      = ctx.instruction(mergeRef);
        const auto*         mergeOps   = merge ? merge->ops(*ctx.operands) : nullptr;
        const MicroInstrRef copyRef    = ctx.previousRef(mergeRef);
        const MicroInstr*   copy       = ctx.instruction(copyRef);
        const auto*         copyOps    = copy ? copy->ops(*ctx.operands) : nullptr;
        if (!combine || combine->op != MicroInstrOpcode::OpBinaryRegReg || !combined ||
            combined[0].reg != merged || combined[1].reg != result || combined[2].opBits != bits ||
            (combined[3].microOp != MicroOp::Add && combined[3].microOp != MicroOp::Subtract) ||
            !shift || shift->op != MicroInstrOpcode::OpBinaryRegImm || !shifted || shifted[0].reg != result ||
            shifted[1].opBits != bits || shifted[2].microOp != MicroOp::ShiftRight || shifted[3].hasWideImmediateValue() || shifted[3].valueU64 != 1 ||
            !xorInst || xorInst->op != MicroInstrOpcode::OpBinaryRegReg || !xorOps || xorOps[0].reg != result ||
            xorOps[2].opBits != bits || xorOps[3].microOp != MicroOp::Xor ||
            !merge || merge->op != MicroInstrOpcode::OpBinaryRegReg || !mergeOps || mergeOps[0].reg != merged ||
            mergeOps[1].reg != xorOps[1].reg || mergeOps[2].opBits != bits ||
            !copy || copy->op != MicroInstrOpcode::LoadRegReg || !copyOps || copyOps[0].reg != merged ||
            copyOps[1].reg != result || copyOps[2].opBits != MicroOpBits::B64 ||
            !ctx.areCpuFlagsDeadAfter(combineRef))
            return false;
        const bool floor = mergeOps[3].microOp == MicroOp::And && combined[3].microOp == MicroOp::Add;
        const bool ceil  = mergeOps[3].microOp == MicroOp::Or && combined[3].microOp == MicroOp::Subtract;
        if ((!floor && !ceil) || !xorOps[1].reg.isInt() || xorOps[1].reg == result || xorOps[1].reg == merged)
            return false;
        const MicroReg other = xorOps[1].reg;

        WidenableAmcLoadPair loads;
        if (!loads.match(ctx, copyRef, result, other, bits))
            return false;

        MicroInstrOperand widenedAdd[4]   = {mergeOps[0], mergeOps[1], mergeOps[2], mergeOps[3]};
        widenedAdd[0].reg                 = result;
        widenedAdd[2].opBits              = MicroOpBits::B32;
        widenedAdd[3].microOp             = MicroOp::Add;
        MicroInstrOperand widenedShift[4] = {shifted[0], shifted[1], shifted[2], shifted[3]};
        widenedShift[1].opBits            = MicroOpBits::B32;
        MicroInstrOperand increment[3]    = {};
        increment[0].reg                  = result;
        increment[1].opBits               = MicroOpBits::B32;
        increment[2].microOp              = MicroOp::Add;

        MicroInstr loadProbe;
        loadProbe.op          = MicroInstrOpcode::LoadZeroExtAmcRegMem;
        loadProbe.numOperands = 7;
        MicroInstr incrementProbe;
        incrementProbe.op          = MicroInstrOpcode::OpUnaryReg;
        incrementProbe.numOperands = 3;
        MicroConformanceIssue issue;
        if (ctx.encoder->queryConformanceIssue(issue, loadProbe, loads.resultOps) ||
            ctx.encoder->queryConformanceIssue(issue, loadProbe, loads.otherOps) ||
            ctx.encoder->queryConformanceIssue(issue, *merge, widenedAdd) ||
            ctx.encoder->queryConformanceIssue(issue, *shift, widenedShift) ||
            (ceil && ctx.encoder->queryConformanceIssue(issue, incrementProbe, increment)) ||
            !ctx.claimAll({loads.resultRef, loads.otherRef, copyRef, mergeRef, xorRef, shiftRef, combineRef, extendRef}))
            return false;

        ctx.emitRewrite(loads.resultRef, loadProbe.op, loads.resultOps, true);
        ctx.emitRewrite(loads.otherRef, loadProbe.op, loads.otherOps, true);
        ctx.emitErase(copyRef);
        ctx.emitRewrite(mergeRef, merge->op, widenedAdd);
        if (ceil)
            ctx.emitRewrite(xorRef, incrementProbe.op, increment);
        else
            ctx.emitErase(xorRef);
        ctx.emitRewrite(shiftRef, shift->op, widenedShift);
        ctx.emitErase(combineRef);
        ctx.emitErase(extendRef);
        return true;
    }

    namespace
    {
        bool canMoveComparisonForSelect(const MicroInstr& inst, const MicroInstrOperand* ops)
        {
            if (!MicroInstr::isCompareOrTest(inst.op) || !ops)
                return false;
            // A RIP-relative memory comparison can own a relocation tied to
            // its instruction reference. Keep such comparisons in place.
            return (inst.op != MicroInstrOpcode::CmpMemReg && inst.op != MicroInstrOpcode::CmpMemImm &&
                    inst.op != MicroInstrOpcode::TestMemReg && inst.op != MicroInstrOpcode::TestMemImm) ||
                   !ops[0].reg.isInstructionPointer();
        }
    }

    // Turn `flag != 0 ? ~value : value` into a zero/nonzero mask. NEG exposes
    // nonzero as carry, SBB materializes the mask, and XOR applies it.
    bool tryFoldConditionalBitwiseNot(Context& ctx, const MicroInstrRef compareRef, const MicroInstr& compareInst)
    {
        if (ctx.isClaimed(compareRef) || !ctx.encoder || !ctx.encoder->supportsCarryArithmetic() ||
            compareInst.op != MicroInstrOpcode::CmpRegImm)
            return false;
        const auto* compared = compareInst.ops(*ctx.operands);
        if (!compared || !compared[0].reg.isInt() || ctx.isPrivateFrameBase(compared[0].reg) ||
            (compared[1].opBits != MicroOpBits::B32 && compared[1].opBits != MicroOpBits::B64) ||
            compared[2].hasWideImmediateValue() || compared[2].valueU64 != 0)
            return false;
        const MicroReg    flag = compared[0].reg;
        const MicroOpBits bits = compared[1].opBits;

        const MicroInstrRef copyRef = ctx.nextRef(compareRef);
        const MicroInstr*   copy    = ctx.instruction(copyRef);
        const auto*         copied  = copy ? copy->ops(*ctx.operands) : nullptr;
        if (!copy || copy->op != MicroInstrOpcode::LoadRegReg || !copied ||
            !copied[0].reg.isInt() || !copied[1].reg.isInt() || copied[0].reg == copied[1].reg ||
            copied[0].reg == flag || copied[1].reg == flag || ctx.isPrivateFrameBase(copied[0].reg) ||
            (copied[2].opBits != bits && !(copied[2].opBits == MicroOpBits::B64 && bits == MicroOpBits::B32)))
            return false;
        const MicroReg result = copied[0].reg;
        const MicroReg value  = copied[1].reg;

        const MicroInstrRef notRef    = ctx.nextRef(copyRef);
        const MicroInstr*   bitNot    = ctx.instruction(notRef);
        const auto*         negated   = bitNot ? bitNot->ops(*ctx.operands) : nullptr;
        const MicroInstrRef selectRef = ctx.nextRef(notRef);
        const MicroInstr*   select    = ctx.instruction(selectRef);
        const auto*         selected  = select ? select->ops(*ctx.operands) : nullptr;
        if (!bitNot || bitNot->op != MicroInstrOpcode::OpUnaryReg || !negated ||
            negated[0].reg != result || negated[1].opBits != bits || negated[2].microOp != MicroOp::BitwiseNot ||
            !select || select->op != MicroInstrOpcode::LoadCondRegReg || !selected ||
            selected[0].reg != result || selected[1].reg != value || selected[2].cpuCond != MicroCond::Equal ||
            selected[3].opBits != bits || !ctx.isRegDeadAfter(flag, ctx.instructionIndex + 3) ||
            !ctx.areCpuFlagsDeadAfter(selectRef))
            return false;

        MicroInstrOperand clear[2] = {};
        clear[0].reg               = result;
        clear[1].opBits            = bits;
        MicroInstr clearProbe;
        clearProbe.op               = MicroInstrOpcode::ClearReg;
        clearProbe.numOperands      = 2;
        MicroInstrOperand negate[3] = {};
        negate[0].reg               = flag;
        negate[1].opBits            = bits;
        negate[2].microOp           = MicroOp::Negate;
        MicroInstr negateProbe;
        negateProbe.op                = MicroInstrOpcode::OpUnaryReg;
        negateProbe.numOperands       = 3;
        MicroInstrOperand subtract[3] = {};
        subtract[0].reg               = result;
        subtract[1].reg               = result;
        subtract[2].opBits            = bits;
        MicroInstr subtractProbe;
        subtractProbe.op           = MicroInstrOpcode::SubtractBorrowRegReg;
        subtractProbe.numOperands  = 3;
        MicroInstrOperand apply[4] = {};
        apply[0].reg               = result;
        apply[1].reg               = value;
        apply[2].opBits            = bits;
        apply[3].microOp           = MicroOp::Xor;
        MicroInstr applyProbe;
        applyProbe.op          = MicroInstrOpcode::OpBinaryRegReg;
        applyProbe.numOperands = 4;
        MicroConformanceIssue issue;
        if (ctx.encoder->queryConformanceIssue(issue, clearProbe, clear) ||
            ctx.encoder->queryConformanceIssue(issue, negateProbe, negate) ||
            ctx.encoder->queryConformanceIssue(issue, subtractProbe, subtract) ||
            ctx.encoder->queryConformanceIssue(issue, applyProbe, apply) ||
            !ctx.claimAll({compareRef, copyRef, notRef, selectRef}))
            return false;

        ctx.emitRewrite(compareRef, clearProbe.op, clear);
        ctx.emitRewrite(copyRef, negateProbe.op, negate);
        ctx.emitRewrite(notRef, subtractProbe.op, subtract);
        ctx.emitRewrite(selectRef, applyProbe.op, apply);
        return true;
    }

    // Select between `a + b` and `a - b` by selecting the sign of `b`, then
    // adding `a` once. The masked flag and `a` must both die with the select
    // because the shorter sequence keeps their original values until then.
    bool tryFoldConditionalAddSubtract(Context& ctx, const MicroInstrRef maskRef, const MicroInstr& maskInst)
    {
        if (ctx.isClaimed(maskRef) || !ctx.encoder || maskInst.op != MicroInstrOpcode::OpBinaryRegImm)
            return false;
        const auto* mask = maskInst.ops(*ctx.operands);
        if (!mask || !mask[0].reg.isInt() || ctx.isPrivateFrameBase(mask[0].reg) ||
            (mask[1].opBits != MicroOpBits::B32 && mask[1].opBits != MicroOpBits::B64) ||
            mask[2].microOp != MicroOp::And || mask[3].hasWideImmediateValue() || mask[3].valueU64 != 1)
            return false;
        const MicroReg    flag = mask[0].reg;
        const MicroOpBits bits = mask[1].opBits;

        const MicroInstrRef sumRef = ctx.nextRef(maskRef);
        const MicroInstr*   sum    = ctx.instruction(sumRef);
        const auto*         summed = sum ? sum->ops(*ctx.operands) : nullptr;
        if (!sum || sum->op != MicroInstrOpcode::LoadAddrAmcRegMem || !summed ||
            !summed[0].reg.isInt() || !summed[1].reg.isInt() || !summed[2].reg.isInt() ||
            summed[3].opBits != bits || summed[4].opBits != MicroOpBits::B64 ||
            summed[5].hasWideImmediateValue() || summed[5].valueU64 != 1 ||
            summed[6].hasWideImmediateValue() || summed[6].valueU64 != 0)
            return false;
        const MicroReg result = summed[0].reg;

        const MicroInstrRef differenceRef = ctx.nextRef(sumRef);
        const MicroInstr*   difference    = ctx.instruction(differenceRef);
        const auto*         sub           = difference ? difference->ops(*ctx.operands) : nullptr;
        if (!difference || difference->op != MicroInstrOpcode::OpBinaryRegReg || !sub ||
            !sub[0].reg.isInt() || !sub[1].reg.isInt() || sub[2].opBits != bits || sub[3].microOp != MicroOp::Subtract ||
            !((summed[1].reg == sub[0].reg && summed[2].reg == sub[1].reg) ||
              (summed[1].reg == sub[1].reg && summed[2].reg == sub[0].reg)))
            return false;
        const MicroReg left  = sub[0].reg;
        const MicroReg right = sub[1].reg;
        if (result == left || result == right || result == flag || left == flag || right == flag ||
            ctx.isPrivateFrameBase(result) || ctx.isPrivateFrameBase(left) || ctx.isPrivateFrameBase(right))
            return false;

        const MicroInstrRef compareRef = ctx.nextRef(differenceRef);
        const MicroInstr*   compare    = ctx.instruction(compareRef);
        const auto*         compared   = compare ? compare->ops(*ctx.operands) : nullptr;
        const MicroInstrRef selectRef  = ctx.nextRef(compareRef);
        const MicroInstr*   select     = ctx.instruction(selectRef);
        const auto*         selected   = select ? select->ops(*ctx.operands) : nullptr;
        if (!compare || compare->op != MicroInstrOpcode::CmpRegImm || !compared ||
            compared[0].reg != flag || compared[1].opBits != bits ||
            compared[2].hasWideImmediateValue() || compared[2].valueU64 != 0 ||
            !select || select->op != MicroInstrOpcode::LoadCondRegReg || !selected ||
            selected[0].reg != result || selected[1].reg != left ||
            selected[2].cpuCond != MicroCond::Equal || selected[3].opBits != bits ||
            !ctx.isRegDeadAfter(left, ctx.instructionIndex + 4) ||
            !ctx.isRegDeadAfter(flag, ctx.instructionIndex + 4) ||
            !ctx.areCpuFlagsDeadAfter(selectRef))
            return false;

        MicroInstrOperand copy[3] = {};
        copy[0].reg               = result;
        copy[1].reg               = right;
        copy[2].opBits            = bits;
        MicroInstr copyProbe;
        copyProbe.op                = MicroInstrOpcode::LoadRegReg;
        copyProbe.numOperands       = 3;
        MicroInstrOperand negate[3] = {};
        negate[0].reg               = result;
        negate[1].opBits            = bits;
        negate[2].microOp           = MicroOp::Negate;
        MicroInstr negateProbe;
        negateProbe.op            = MicroInstrOpcode::OpUnaryReg;
        negateProbe.numOperands   = 3;
        MicroInstrOperand test[3] = {};
        test[0].reg               = flag;
        test[1].opBits            = MicroOpBits::B8;
        test[2].valueU64          = 1;
        MicroInstr testProbe;
        testProbe.op                = MicroInstrOpcode::TestRegImm;
        testProbe.numOperands       = 3;
        MicroInstrOperand choose[4] = {};
        choose[0].reg               = result;
        choose[1].reg               = right;
        choose[2].cpuCond           = MicroCond::NotEqual;
        choose[3].opBits            = bits;
        MicroInstr chooseProbe;
        chooseProbe.op           = MicroInstrOpcode::LoadCondRegReg;
        chooseProbe.numOperands  = 4;
        MicroInstrOperand add[4] = {};
        add[0].reg               = result;
        add[1].reg               = left;
        add[2].opBits            = bits;
        add[3].microOp           = MicroOp::Add;
        MicroInstr addProbe;
        addProbe.op          = MicroInstrOpcode::OpBinaryRegReg;
        addProbe.numOperands = 4;
        MicroConformanceIssue issue;
        if (ctx.encoder->queryConformanceIssue(issue, copyProbe, copy) ||
            ctx.encoder->queryConformanceIssue(issue, negateProbe, negate) ||
            ctx.encoder->queryConformanceIssue(issue, testProbe, test) ||
            ctx.encoder->queryConformanceIssue(issue, chooseProbe, choose) ||
            ctx.encoder->queryConformanceIssue(issue, addProbe, add) ||
            !ctx.claimAll({maskRef, sumRef, differenceRef, compareRef, selectRef}))
            return false;

        ctx.emitRewrite(maskRef, copyProbe.op, copy);
        ctx.emitRewrite(sumRef, negateProbe.op, negate);
        ctx.emitRewrite(differenceRef, testProbe.op, test);
        ctx.emitRewrite(compareRef, chooseProbe.op, choose);
        ctx.emitRewrite(selectRef, addProbe.op, add);
        return true;
    }

    namespace
    {
        // Conditions whose truth depends only on ZF/SF/PF, which the reused
        // arithmetic flags reproduce identically. Carry/overflow-sensitive
        // orderings (Above/Below/Greater/Less/Overflow) are NOT reusable: a
        // `cmp r, 0` clears CF/OF whereas the producing add/sub may set them.
        bool isFlagReuseSafeCond(MicroCond cond)
        {
            switch (cond)
            {
                case MicroCond::Equal:
                case MicroCond::NotEqual:
                case MicroCond::Zero:
                case MicroCond::NotZero:
                case MicroCond::Sign:
                case MicroCond::NotSign:
                case MicroCond::Parity:
                case MicroCond::NotParity:
                case MicroCond::EvenParity:
                case MicroCond::NotEvenParity:
                    return true;
                default:
                    return false;
            }
        }

        // After `cmp r, 0` the carry and overflow flags are clear, so an
        // order against zero reads one flag the instruction that produced `r`
        // also sets from its result: a signed order the sign flag, an unsigned
        // one the zero flag (`r > 0` is `r != 0`, `r <= 0` is `r == 0`). A
        // widened dword result shares the qword's ZF but not its SF.
        bool orderConditionAgainstZero(MicroCond cond, bool widened, MicroCond& out)
        {
            switch (cond)
            {
                case MicroCond::Less:
                    out = MicroCond::Sign;
                    return !widened;
                case MicroCond::GreaterOrEqual:
                    out = MicroCond::NotSign;
                    return !widened;
                case MicroCond::Above:
                    out = MicroCond::NotEqual;
                    return true;
                case MicroCond::BelowOrEqual:
                case MicroCond::NotAbove:
                    out = MicroCond::Equal;
                    return true;
                default:
                    return false;
            }
        }

        bool flagConsumerCond(const MicroInstr& inst, const MicroInstrOperand* ops, MicroCond& out)
        {
            if (!ops)
                return false;

            switch (inst.op)
            {
                case MicroInstrOpcode::JumpCond:
                case MicroInstrOpcode::JumpCondImm:
                    out = ops[0].cpuCond;
                    return true;
                case MicroInstrOpcode::SetCondReg:
                    out = ops[1].cpuCond;
                    return true;
                case MicroInstrOpcode::LoadCondRegReg:
                    out = ops[2].cpuCond;
                    return true;
                default:
                    return false;
            }
        }

        // If `inst` produces its register result together with reusable
        // ZF/SF/PF flags, report the destination register and the width those
        // flags were computed at.
        bool flagSettingResultDef(const MicroInstr& inst, const MicroInstrOperand* ops, MicroReg& outReg, MicroOpBits& outBits)
        {
            if (!ops)
                return false;

            switch (inst.op)
            {
                case MicroInstrOpcode::OpBinaryRegImm:
                    // [dst, opBits, microOp, imm]
                    if (!MicroPassHelpers::isFlagReuseSafeMicroOp(ops[2].microOp))
                        return false;
                    outReg  = ops[0].reg;
                    outBits = ops[1].opBits;
                    return true;

                case MicroInstrOpcode::OpBinaryRegReg:
                    // [dst, rhs, opBits, microOp]
                    if (!MicroPassHelpers::isFlagReuseSafeMicroOp(ops[3].microOp))
                        return false;
                    outReg  = ops[0].reg;
                    outBits = ops[2].opBits;
                    return true;

                case MicroInstrOpcode::OpBinaryRegMem:
                    // [dst, base, opBits, microOp, offset]: `xor rsi, [rdi]` sets the flags
                    // from rsi as `xor rsi, rdx` does.
                    if (!MicroPassHelpers::isFlagReuseSafeMicroOp(ops[3].microOp))
                        return false;
                    outReg  = ops[0].reg;
                    outBits = ops[2].opBits;
                    return true;

                case MicroInstrOpcode::OpBinaryRegAmcMem:
                    // [dst, base, index, opBits, addrBits, scale, offset, microOp]
                    if (!MicroPassHelpers::isFlagReuseSafeMicroOp(ops[7].microOp))
                        return false;
                    outReg  = ops[0].reg;
                    outBits = ops[3].opBits;
                    return true;

                case MicroInstrOpcode::OpUnaryReg:
                    // [dst, opBits, microOp]: inc, dec and neg set ZF/SF/PF
                    // from their result; not and bswap leave the flags alone.
                    if (ops[2].microOp != MicroOp::Add && ops[2].microOp != MicroOp::Subtract && ops[2].microOp != MicroOp::Negate)
                        return false;
                    outReg  = ops[0].reg;
                    outBits = ops[1].opBits;
                    return true;

                default:
                    return false;
            }
        }

        // Nearest preceding instruction that actually does something. Only
        // no-effect fillers (nop, redundant self-copy) are skipped; those
        // touch neither registers nor CPU flags, so skipping them preserves
        // the "nothing happened between producer and compare" invariant.
        const MicroInstr* previousMeaningfulInstr(const Context& ctx, MicroInstrRef fromRef, MicroInstrRef& outRef)
        {
            for (MicroInstrRef cur = ctx.previousRef(fromRef); cur.isValid(); cur = ctx.previousRef(cur))
            {
                const MicroInstr* inst = ctx.instruction(cur);
                if (!inst)
                    return nullptr;
                if (isTriviallyErasableNoEffect(*inst, inst->ops(*ctx.operands)))
                    continue;
                outRef = cur;
                return inst;
            }
            return nullptr;
        }
    }

    namespace
    {
        // Erases a compare with zero right after the instruction that already set ZF/SF/PF
        // from the same value, when every reader of the flags can use those.
        bool eraseCompareReusingFlags(Context& ctx, MicroInstrRef cmpRef, MicroInstrRef prevRef, bool widened)
        {
            // Validate every consumer that observes our flags before they are
            // overwritten. Anything that uses an unsafe condition, or any flags
            // user we don't recognize, aborts the rewrite.
            SmallVector<MicroInstrRef, 4> orderReaders;
            auto                          scanIt = MicroStorage::Iterator{ctx.storage, cmpRef};
            ++scanIt;
            for (; scanIt.current.isValid(); ++scanIt)
            {
                const MicroInstrRef scanRef  = scanIt.current;
                const MicroInstr*   scanInst = &*scanIt;
                if (!scanInst)
                    return false;

                const MicroInstrOperand* scanOps = scanInst->ops(*ctx.operands);
                if (isTriviallyErasableNoEffect(*scanInst, scanOps))
                    continue;

                if (MicroPassHelpers::instructionActuallyUsesCpuFlags(*scanInst, scanOps))
                {
                    MicroCond cond;
                    MicroCond flagCond;
                    if (!flagConsumerCond(*scanInst, scanOps, cond))
                        return false;
                    if (widened && (cond == MicroCond::Sign || cond == MicroCond::NotSign))
                        return false;
                    if (orderConditionAgainstZero(cond, widened, flagCond))
                        orderReaders.push_back(scanRef);
                    else if (!isFlagReuseSafeCond(cond))
                        return false;
                }

                const MicroInstrDef& info = MicroInstr::info(scanInst->op);
                if (info.flags.has(MicroInstrFlagsE::JumpInstruction))
                {
                    if (!ctx.builder || !MicroPassHelpers::areCpuFlagsDeadAfterInCfg(*ctx.builder, scanRef))
                        return false;
                    break;
                }
                if (MicroPassHelpers::instructionOverwritesCpuFlags(*scanInst, scanOps) ||
                    info.flags.has(MicroInstrFlagsE::IsCallInstruction) ||
                    info.flags.has(MicroInstrFlagsE::TerminatorInstruction))
                    break;
            }

            // The producer is claimed with the compare: a rule of the same sweep
            // that rewrites it into a flag-free form (`mov r, a; add r, b` into a
            // `lea`, relying on this very compare to redefine the flags) would
            // leave the consumers reading nothing.
            if (!ctx.claimAll({cmpRef, prevRef}))
                return false;
            for (const MicroInstrRef readerRef : orderReaders)
            {
                if (!ctx.claimAll({readerRef}))
                    return false;
            }

            for (const MicroInstrRef readerRef : orderReaders)
            {
                const MicroInstr*        reader    = ctx.instruction(readerRef);
                const MicroInstrOperand* readerOps = reader->ops(*ctx.operands);
                uint8_t                  condIndex = 0;
                MicroInstrOperand        rewritten[Action::K_MAX_OPS];
                MicroPassHelpers::conditionOperandIndex(reader->op, condIndex);
                std::ranges::copy(std::span{readerOps, reader->numOperands}, rewritten);
                orderConditionAgainstZero(readerOps[condIndex].cpuCond, widened, rewritten[condIndex].cpuCond);
                ctx.emitRewrite(readerRef, reader->op, std::span{rewritten, reader->numOperands});
            }
            ctx.emitErase(cmpRef);
            return true;
        }
    }

    // Drop a `cmp reg, 0` when the immediately preceding ALU instruction
    // already produced `reg` and left ZF/SF/PF describing it. The branch /
    // setcc consumers read the arithmetic flags directly:
    //
    //     sub  reg, x          sub  reg, x
    //     cmp  reg, 0    ->     (erased)
    //     je   .L              je   .L      ; tests ZF set by sub
    //
    // Only fires when every flag consumer uses a ZF/SF/PF-only condition, or
    // an order against zero, which reads the sign or zero flag once the
    // compare's clear carry and overflow flags are gone, as LLVM's
    // optimizeCompareInstr turns `dec ; cmp 0 ; jge` into `dec ; jns` and
    // `dec ; cmp 0 ; ja` into `dec ; jne`.
    namespace
    {
        bool reuseFlagsForZeroTest(Context& ctx, MicroInstrRef cmpRef, MicroReg cmpReg, MicroOpBits cmpBits);
    }

    bool tryReuseFlagsForCompare(Context& ctx, MicroInstrRef cmpRef, const MicroInstr& cmpInst)
    {
        if (ctx.isClaimed(cmpRef))
            return false;

        const MicroInstrOperand* cmpOps = cmpInst.ops(*ctx.operands);
        if (!cmpOps)
            return false;
        if (cmpOps[2].hasWideImmediateValue() || cmpOps[2].valueU64 != 0)
            return false;
        return reuseFlagsForZeroTest(ctx, cmpRef, cmpOps[0].reg, cmpOps[1].opBits);
    }

    // `test r, r` sets the flags `cmp r, 0` does: ZF, SF and PF from r, CF and OF clear.
    bool tryReuseFlagsForSelfTest(Context& ctx, MicroInstrRef testRef, const MicroInstr& testInst)
    {
        if (ctx.isClaimed(testRef))
            return false;
        const MicroInstrOperand* testOps = testInst.ops(*ctx.operands);
        if (!testOps || testOps[0].reg != testOps[1].reg)
            return false;
        return reuseFlagsForZeroTest(ctx, testRef, testOps[0].reg, testOps[2].opBits);
    }

    namespace
    {
        bool reuseFlagsForZeroTest(Context& ctx, MicroInstrRef cmpRef, MicroReg cmpReg, MicroOpBits cmpBits)
        {
            if (!cmpReg.isAnyInt())
                return false;

            MicroInstrRef     prevRef = MicroInstrRef::invalid();
            const MicroInstr* prev    = previousMeaningfulInstr(ctx, cmpRef, prevRef);
            if (!prev)
                return false;

            MicroReg    prodReg;
            MicroOpBits prodBits;
            if (!flagSettingResultDef(*prev, prev->ops(*ctx.operands), prodReg, prodBits))
                return false;
            // A dword result is its own zero extension: a qword compare of it
            // with zero sets the same ZF and PF, though not the same SF.
            const bool widened = prodBits == MicroOpBits::B32 && cmpBits == MicroOpBits::B64 && prodReg.isInt();
            if (prodReg != cmpReg || (prodBits != cmpBits && !widened))
                return false;

            return eraseCompareReusingFlags(ctx, cmpRef, prevRef, widened);
        }
    }

    // A boolean byte made by `setcc` and tested again needs no test while the flags
    // of the compare that made it are still there. One condition read three times,
    // as a branchless range update does, left a `test` per reader:
    //
    //     cmp  a, b                    cmp  a, b
    //     setae B                      setae B
    //     mov  T, a                    mov  T, a
    //     sub  T, b                    sub  T, b          ; flags of `cmp a, b` again
    //     test B, B                    cmovb T, a
    //     cmove T, a              ->
    //
    // Each reader tests B for zero, so it takes the condition of the `setcc`
    // itself, inverted for `e`. The flags are those of the compare when nothing
    // between redefines them, or when the only redefinition is a copy of `a`
    // minus `b`, whose subtraction sets the flags `cmp a, b` sets.
    bool tryReuseFlagsForBooleanTest(Context& ctx, MicroInstrRef testRef, const MicroInstr& testInst)
    {
        using MicroOptimizationLimits::PostRAPeepholeFlags::K_BOOLEAN_TEST_WINDOW;

        if (ctx.isClaimed(testRef) || !ctx.builder)
            return false;
        const MicroInstrOperand* testOps = testInst.ops(*ctx.operands);
        if (!testOps)
            return false;

        MicroReg boolReg;
        if (testInst.op == MicroInstrOpcode::CmpRegImm)
        {
            if (testOps[1].opBits != MicroOpBits::B8 || testOps[2].hasWideImmediateValue() || testOps[2].valueU64 != 0)
                return false;
            boolReg = testOps[0].reg;
        }
        else
        {
            if (testOps[0].reg != testOps[1].reg || testOps[2].opBits != MicroOpBits::B8)
                return false;
            boolReg = testOps[0].reg;
        }
        if (!boolReg.isInt() || !boolReg.isAnyInt())
            return false;

        // The setcc that made the byte, with what ran after it.
        SmallVector<MicroInstrRef, 8> between;
        MicroInstrRef                 setRef = MicroInstrRef::invalid();
        MicroInstrRef                 cursor = ctx.previousRef(testRef);
        for (uint32_t step = 0; step < K_BOOLEAN_TEST_WINDOW && cursor.isValid(); ++step, cursor = ctx.previousRef(cursor))
        {
            const MicroInstr* previous = ctx.instruction(cursor);
            if (!previous || ctx.isClaimed(cursor))
                return false;
            const MicroInstrOperand* previousOps = previous->ops(*ctx.operands);
            if (isTriviallyErasableNoEffect(*previous, previousOps))
                continue;
            if (previous->op == MicroInstrOpcode::SetCondReg && previousOps && previousOps[0].reg == boolReg)
            {
                setRef = cursor;
                break;
            }
            const MicroInstrDef& info = MicroInstr::info(previous->op);
            if (previous->op == MicroInstrOpcode::Label || info.flags.has(MicroInstrFlagsE::IsCallInstruction) ||
                info.flags.has(MicroInstrFlagsE::JumpInstruction) || info.flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
                regTouch(ctx, *previous, boolReg).def)
                return false;
            between.push_back(cursor);
        }
        if (!setRef.isValid())
            return false;
        const MicroCond setCond = ctx.instruction(setRef)->ops(*ctx.operands)[1].cpuCond;

        // `between` runs backwards. Flags-neutral code keeps the compare's flags.
        // A redefinition is accepted as `T = a; T -= b` after `cmp a, b`.
        SmallVector<MicroInstrRef, 4> claims;
        claims.push_back(setRef);
        bool needsRestore = false;
        for (const MicroInstrRef betweenRef : between)
        {
            const MicroInstr* inst = ctx.instruction(betweenRef);
            if (MicroPassHelpers::instructionActuallyDefinesCpuFlags(*inst, inst->ops(*ctx.operands)))
                needsRestore = true;
        }
        if (needsRestore)
        {
            MicroInstrRef     cmpRef = MicroInstrRef::invalid();
            const MicroInstr* cmp    = previousMeaningfulInstr(ctx, setRef, cmpRef);
            if (!cmp || cmp->op != MicroInstrOpcode::CmpRegReg || ctx.isClaimed(cmpRef))
                return false;
            const MicroInstrOperand* cmpOps = cmp->ops(*ctx.operands);
            const MicroReg           left   = cmpOps[0].reg;
            const MicroReg           right  = cmpOps[1].reg;
            const MicroOpBits        bits   = cmpOps[2].opBits;
            if (!left.isInt() || !right.isInt() || left == boolReg || right == boolReg)
                return false;

            bool restored = false;
            for (size_t i = between.size(); i-- > 0;)
            {
                const MicroInstr*        inst = ctx.instruction(between[i]);
                const MicroInstrOperand* ops  = inst->ops(*ctx.operands);
                if (regTouch(ctx, *inst, left).def || regTouch(ctx, *inst, right).def)
                {
                    // Only the copy's destination may differ from both operands.
                    return false;
                }
                if (!MicroPassHelpers::instructionActuallyDefinesCpuFlags(*inst, ops))
                {
                    // A copy of the left operand opens the pair; anything else that
                    // writes `left` or `right` was refused above.
                    continue;
                }
                // The flags definition must be `T -= right` right after `T = left`.
                if (inst->op != MicroInstrOpcode::OpBinaryRegReg || ops[3].microOp != MicroOp::Subtract || ops[1].reg != right ||
                    ops[2].opBits != bits || i + 1 >= between.size() || ops[0].reg == boolReg || ops[0].reg == left || ops[0].reg == right)
                    return false;
                const MicroInstr*        copy    = ctx.instruction(between[i + 1]);
                const MicroInstrOperand* copyOps = copy->ops(*ctx.operands);
                if (copy->op != MicroInstrOpcode::LoadRegReg || copyOps[0].reg != ops[0].reg || copyOps[1].reg != left ||
                    getNumBits(copyOps[2].opBits) < getNumBits(bits))
                    return false;
                claims.push_back(between[i]);
                claims.push_back(between[i + 1]);
                restored = true;
            }
            if (!restored)
                return false;
            claims.push_back(cmpRef);
        }
        for (const MicroInstrRef betweenRef : between)
        {
            if (ctx.isClaimed(betweenRef))
                return false;
        }

        // The readers of the test, up to the next definition of the flags.
        SmallVector<MicroInstrRef, 4> readers;
        auto                          scanIt = MicroStorage::Iterator{ctx.storage, testRef};
        ++scanIt;
        for (; scanIt.current.isValid(); ++scanIt)
        {
            const MicroInstrRef scanRef  = scanIt.current;
            const MicroInstr*   scanInst = &*scanIt;
            if (!scanInst || ctx.isClaimed(scanRef))
                return false;
            const MicroInstrOperand* scanOps = scanInst->ops(*ctx.operands);
            if (isTriviallyErasableNoEffect(*scanInst, scanOps))
                continue;

            if (MicroPassHelpers::instructionActuallyUsesCpuFlags(*scanInst, scanOps))
            {
                MicroCond cond;
                if (!flagConsumerCond(*scanInst, scanOps, cond) || (cond != MicroCond::Equal && cond != MicroCond::NotEqual &&
                                                                    cond != MicroCond::Zero && cond != MicroCond::NotZero))
                    return false;
                readers.push_back(scanRef);
            }

            const MicroInstrDef& info = MicroInstr::info(scanInst->op);
            if (info.flags.has(MicroInstrFlagsE::JumpInstruction))
            {
                if (!MicroPassHelpers::areCpuFlagsDeadAfterInCfg(*ctx.builder, scanRef))
                    return false;
                break;
            }
            if (scanInst->op == MicroInstrOpcode::Label || info.flags.has(MicroInstrFlagsE::IsCallInstruction) ||
                info.flags.has(MicroInstrFlagsE::TerminatorInstruction))
            {
                if (!MicroPassHelpers::areCpuFlagsDeadAfterInCfg(*ctx.builder, scanRef))
                    return false;
                break;
            }
            if (MicroPassHelpers::instructionOverwritesCpuFlags(*scanInst, scanOps))
                break;
        }
        if (readers.empty())
            return false;

        MicroCond inverted = MicroCond::Unconditional;
        if (!MicroPassHelpers::invertCondition(inverted, setCond))
            return false;

        claims.push_back(testRef);
        for (const MicroInstrRef readerRef : readers)
            claims.push_back(readerRef);
        if (!ctx.claimAll(std::span{claims.data(), claims.size()}))
            return false;

        for (const MicroInstrRef readerRef : readers)
        {
            const MicroInstr*        reader    = ctx.instruction(readerRef);
            const MicroInstrOperand* readerOps = reader->ops(*ctx.operands);
            uint8_t                  condIndex = 0;
            MicroPassHelpers::conditionOperandIndex(reader->op, condIndex);
            MicroInstrOperand rewritten[Action::K_MAX_OPS];
            std::ranges::copy(std::span{readerOps, reader->numOperands}, rewritten);
            const MicroCond readCond     = readerOps[condIndex].cpuCond;
            rewritten[condIndex].cpuCond = readCond == MicroCond::NotEqual || readCond == MicroCond::NotZero ? setCond : inverted;
            ctx.emitRewrite(readerRef, reader->op, std::span{rewritten, reader->numOperands});
        }
        ctx.emitErase(testRef);
        return true;
    }

    // The same with the result in memory: a read-modify-write of a slot sets ZF/SF/PF
    // from the value it stores, so comparing that slot with zero right after it reads
    // memory to learn nothing new.
    //
    //     sub  [b + o], 1      sub  [b + o], 1
    //     cmp  [b + o], 0  ->   (erased)
    //     jne  .L              jne  .L
    bool tryReuseMemoryFlagsForCompare(Context& ctx, MicroInstrRef cmpRef, const MicroInstr& cmpInst)
    {
        if (ctx.isClaimed(cmpRef))
            return false;
        // [base, opBits, offset, imm]
        const MicroInstrOperand* cmpOps = cmpInst.ops(*ctx.operands);
        if (!cmpOps || cmpOps[3].hasWideImmediateValue() || cmpOps[3].valueU64 != 0 || !cmpOps[0].reg.isAnyInt())
            return false;

        MicroInstrRef            prevRef = MicroInstrRef::invalid();
        const MicroInstr*        prev    = previousMeaningfulInstr(ctx, cmpRef, prevRef);
        const MicroInstrOperand* prevOps = prev ? prev->ops(*ctx.operands) : nullptr;
        if (!prevOps || prevOps[0].reg != cmpOps[0].reg)
            return false;
        if (prev->op == MicroInstrOpcode::OpBinaryMemImm)
        {
            // [base, opBits, microOp, offset, imm]
            if (prevOps[1].opBits != cmpOps[1].opBits || !MicroPassHelpers::isFlagReuseSafeMicroOp(prevOps[2].microOp) || prevOps[3].valueU64 != cmpOps[2].valueU64)
                return false;
        }
        else if (prev->op == MicroInstrOpcode::OpBinaryMemReg)
        {
            // [base, reg, opBits, microOp, offset]
            if (prevOps[2].opBits != cmpOps[1].opBits || !MicroPassHelpers::isFlagReuseSafeMicroOp(prevOps[3].microOp) || prevOps[4].valueU64 != cmpOps[2].valueU64)
                return false;
        }
        else
        {
            return false;
        }
        return eraseCompareReusingFlags(ctx, cmpRef, prevRef, false);
    }

    // (a == 0) * (b == 0) is (a | b) == 0. At this late stage the first
    // source may be destroyed only when physical liveness proves that it is
    // dead after the original product.
    bool tryFoldZeroBooleanProduct(Context& ctx, MicroInstrRef multiplyRef, const MicroInstr& multiplyInst)
    {
        if (ctx.isClaimed(multiplyRef) || multiplyInst.op != MicroInstrOpcode::OpBinaryRegReg)
            return false;
        const auto* product = multiplyInst.ops(*ctx.operands);
        if (!product || product[3].microOp != MicroOp::MultiplySigned)
            return false;

        const MicroInstrRef extSecondRef = ctx.previousRef(multiplyRef);
        const MicroInstr*   extSecond    = ctx.instruction(extSecondRef);
        const MicroInstrRef extFirstRef  = ctx.previousRef(extSecondRef);
        const MicroInstr*   extFirst     = ctx.instruction(extFirstRef);
        const MicroInstrRef setSecondRef = ctx.previousRef(extFirstRef);
        const MicroInstr*   setSecond    = ctx.instruction(setSecondRef);
        const MicroInstrRef cmpSecondRef = ctx.previousRef(setSecondRef);
        const MicroInstr*   cmpSecond    = ctx.instruction(cmpSecondRef);
        const MicroInstrRef setFirstRef  = ctx.previousRef(cmpSecondRef);
        const MicroInstr*   setFirst     = ctx.instruction(setFirstRef);
        const MicroInstrRef cmpFirstRef  = ctx.previousRef(setFirstRef);
        const MicroInstr*   cmpFirst     = ctx.instruction(cmpFirstRef);
        if (!cmpFirst || !setFirst || !cmpSecond || !setSecond || !extFirst || !extSecond ||
            cmpFirst->op != MicroInstrOpcode::CmpRegImm || setFirst->op != MicroInstrOpcode::SetCondReg ||
            cmpSecond->op != MicroInstrOpcode::CmpRegImm ||
            setSecond->op != MicroInstrOpcode::SetCondReg ||
            extFirst->op != MicroInstrOpcode::LoadZeroExtRegReg || extSecond->op != MicroInstrOpcode::LoadZeroExtRegReg)
            return false;

        const auto* firstCmp  = cmpFirst->ops(*ctx.operands);
        const auto* firstSet  = setFirst->ops(*ctx.operands);
        const auto* secondCmp = cmpSecond->ops(*ctx.operands);
        const auto* secondSet = setSecond->ops(*ctx.operands);
        const auto* firstExt  = extFirst->ops(*ctx.operands);
        const auto* secondExt = extSecond->ops(*ctx.operands);
        if (!firstCmp || !firstSet || !secondCmp || !secondSet || !firstExt || !secondExt ||
            !firstCmp[0].reg.isInt() || !secondCmp[0].reg.isInt() || secondCmp[0].reg == firstCmp[0].reg ||
            firstCmp[2].hasWideImmediateValue() || firstCmp[2].valueU64 != 0 ||
            (firstCmp[1].opBits != MicroOpBits::B32 && firstCmp[1].opBits != MicroOpBits::B64) ||
            secondCmp[2].hasWideImmediateValue() || secondCmp[2].valueU64 != 0 || secondCmp[1].opBits != firstCmp[1].opBits ||
            firstSet[0].reg != firstExt[0].reg || firstExt[0].reg != firstExt[1].reg ||
            secondSet[0].reg != secondExt[0].reg || secondExt[0].reg != secondExt[1].reg ||
            (firstSet[1].cpuCond != MicroCond::Equal && firstSet[1].cpuCond != MicroCond::Zero) ||
            (secondSet[1].cpuCond != MicroCond::Equal && secondSet[1].cpuCond != MicroCond::Zero) ||
            firstExt[3].opBits != MicroOpBits::B8 || secondExt[3].opBits != MicroOpBits::B8 ||
            firstExt[2].opBits != secondExt[2].opBits ||
            (firstExt[2].opBits != MicroOpBits::B32 && firstExt[2].opBits != MicroOpBits::B64) ||
            product[0].reg != firstExt[0].reg || product[1].reg != secondExt[0].reg ||
            product[2].opBits != firstExt[2].opBits ||
            firstExt[0].reg == firstCmp[0].reg || firstExt[0].reg == secondCmp[0].reg ||
            !ctx.isRegDeadAfterCurrent(firstCmp[0].reg) ||
            !ctx.areCpuFlagsDeadAfter(multiplyRef) ||
            !ctx.claimAll({cmpFirstRef, setFirstRef, cmpSecondRef, setSecondRef, extFirstRef, extSecondRef, multiplyRef}))
            return false;

        MicroInstrOperand clear[2]  = {};
        clear[0].reg                = firstExt[0].reg;
        clear[1].opBits             = MicroOpBits::B32;
        MicroInstrOperand either[4] = {};
        either[0].reg               = firstCmp[0].reg;
        either[1].reg               = secondCmp[0].reg;
        either[2].opBits            = firstCmp[1].opBits;
        either[3].microOp           = MicroOp::Or;
        MicroInstrOperand set[2]    = {};
        set[0].reg                  = firstExt[0].reg;
        set[1].cpuCond              = MicroCond::Equal;
        ctx.emitRewrite(cmpFirstRef, MicroInstrOpcode::ClearReg, clear);
        ctx.emitRewrite(setFirstRef, MicroInstrOpcode::OpBinaryRegReg, either, true);
        ctx.emitRewrite(cmpSecondRef, MicroInstrOpcode::SetCondReg, set);
        ctx.emitErase(setSecondRef);
        ctx.emitErase(extFirstRef);
        ctx.emitErase(extSecondRef);
        ctx.emitErase(multiplyRef);
        return true;
    }

    namespace
    {
        struct CarryBoolean
        {
            MicroInstrRef clearRef;
            MicroInstrRef compareRef;
            MicroInstrRef setRef;
            MicroReg      reg;
            bool          inverse = false;
        };

        // A cleared register followed by SETB or SETAE contains CF or its inverse.
        // Keep the flag producer explicit so another queued rewrite cannot move it.
        bool findCarryBoolean(const Context& ctx, MicroInstrRef ref, CarryBoolean& out)
        {
            if (!ctx.encoder || !ctx.encoder->supportsCarryArithmetic())
                return false;
            out.setRef            = ctx.previousRef(ref);
            const MicroInstr* set = ctx.instruction(out.setRef);
            if (!set || set->op != MicroInstrOpcode::SetCondReg)
                return false;
            const auto* setOps = set->ops(*ctx.operands);
            if (!setOps || !setOps[0].reg.isInt() || (setOps[1].cpuCond != MicroCond::Below && setOps[1].cpuCond != MicroCond::AboveOrEqual))
                return false;
            out.reg     = setOps[0].reg;
            out.inverse = setOps[1].cpuCond == MicroCond::AboveOrEqual;
            if (ctx.isPrivateFrameBase(out.reg))
                return false;
            out.compareRef            = ctx.previousRef(out.setRef);
            const MicroInstr* compare = ctx.instruction(out.compareRef);
            if (!compare || (compare->op != MicroInstrOpcode::CmpRegReg && compare->op != MicroInstrOpcode::CmpRegImm))
                return false;
            const auto* compareOps = compare->ops(*ctx.operands);
            if (!compareOps || !compareOps[0].reg.isInt() ||
                (compare->op == MicroInstrOpcode::CmpRegReg && !compareOps[1].reg.isInt()))
                return false;
            out.clearRef            = ctx.previousRef(out.compareRef);
            const MicroInstr* clear = ctx.instruction(out.clearRef);
            if (!clear || clear->op != MicroInstrOpcode::ClearReg)
                return false;
            const auto* clearOps = clear->ops(*ctx.operands);
            return clearOps && clearOps[0].reg == out.reg &&
                   (clearOps[1].opBits == MicroOpBits::B32 || clearOps[1].opBits == MicroOpBits::B64);
        }

        bool findZeroBoolean(const Context& ctx, MicroInstrRef ref, CarryBoolean& out)
        {
            if (!ctx.encoder || !ctx.encoder->supportsCarryArithmetic())
                return false;
            out.setRef            = ctx.previousRef(ref);
            const MicroInstr* set = ctx.instruction(out.setRef);
            if (!set || set->op != MicroInstrOpcode::SetCondReg)
                return false;
            const auto* setOps = set->ops(*ctx.operands);
            if (!setOps || !setOps[0].reg.isInt() ||
                (setOps[1].cpuCond != MicroCond::Equal && setOps[1].cpuCond != MicroCond::Zero))
                return false;
            out.reg     = setOps[0].reg;
            out.inverse = false;
            if (ctx.isPrivateFrameBase(out.reg))
                return false;

            out.compareRef            = ctx.previousRef(out.setRef);
            const MicroInstr* compare = ctx.instruction(out.compareRef);
            if (!compare || compare->op != MicroInstrOpcode::CmpRegImm)
                return false;
            const auto* compareOps = compare->ops(*ctx.operands);
            if (!compareOps || !compareOps[0].reg.isInt() || compareOps[0].reg == out.reg ||
                compareOps[2].hasWideImmediateValue() || compareOps[2].valueU64 != 0)
                return false;

            out.clearRef            = ctx.previousRef(out.compareRef);
            const MicroInstr* clear = ctx.instruction(out.clearRef);
            if (!clear || clear->op != MicroInstrOpcode::ClearReg)
                return false;
            const auto* clearOps = clear->ops(*ctx.operands);
            return clearOps && clearOps[0].reg == out.reg &&
                   (clearOps[1].opBits == MicroOpBits::B32 || clearOps[1].opBits == MicroOpBits::B64);
        }

        bool claimCarryBoolean(Context& ctx, MicroInstrRef ref, const CarryBoolean& value)
        {
            return ctx.areCpuFlagsDeadAfter(ref) &&
                   ctx.claimAll({value.clearRef, value.compareRef, value.setRef, ref});
        }
    }

    // SBB computes the same all-zero/all-one mask while consuming CF directly.
    // Its use/def destination keeps the preceding clear to break the dependency.
    bool tryFoldCarryMask(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        const auto* ops = inst.ops(*ctx.operands);
        if (!ops || ops[2].microOp != MicroOp::Negate ||
            (ops[1].opBits != MicroOpBits::B32 && ops[1].opBits != MicroOpBits::B64))
            return false;
        CarryBoolean value;
        if (!findCarryBoolean(ctx, ref, value) || value.inverse || value.reg != ops[0].reg || !claimCarryBoolean(ctx, ref, value))
            return false;
        const MicroInstrOperand subtract[3] = {ops[0], ops[0], ops[1]};
        ctx.emitRewrite(value.setRef, MicroInstrOpcode::SubtractBorrowRegReg, subtract, true);
        ctx.emitErase(ref);
        return true;
    }

    // Zero/nonzero masks can consume CF directly. For nonzero, NEG establishes
    // CF while destroying a source only when that physical value is dead.
    bool tryFoldZeroComparisonMask(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.encoder || !ctx.encoder->supportsCarryArithmetic())
            return false;
        const auto* ops = inst.ops(*ctx.operands);
        if (!ops ||
            ops[2].microOp != MicroOp::Negate || !ops[0].reg.isInt() || ctx.isPrivateFrameBase(ops[0].reg) ||
            (ops[1].opBits != MicroOpBits::B32 && ops[1].opBits != MicroOpBits::B64))
            return false;
        const MicroInstrRef setRef = ctx.previousRef(ref);
        const MicroInstr*   set    = ctx.instruction(setRef);
        if (!set || set->op != MicroInstrOpcode::SetCondReg)
            return false;
        const auto* setOps = set->ops(*ctx.operands);
        if (!setOps || setOps[0].reg != ops[0].reg ||
            (setOps[1].cpuCond != MicroCond::Equal && setOps[1].cpuCond != MicroCond::NotEqual))
            return false;
        const MicroInstrRef compareRef = ctx.previousRef(setRef);
        const MicroInstr*   compare    = ctx.instruction(compareRef);
        if (!compare || compare->op != MicroInstrOpcode::CmpRegImm)
            return false;
        const auto* cmp = compare->ops(*ctx.operands);
        if (!cmp || !cmp[0].reg.isInt() || cmp[0].reg == ops[0].reg || ctx.isPrivateFrameBase(cmp[0].reg) ||
            cmp[2].hasWideImmediateValue() || cmp[2].valueU64 != 0)
            return false;
        const bool nonzero = setOps[1].cpuCond == MicroCond::NotEqual;
        if (nonzero && !ctx.isRegDeadAfterCurrent(cmp[0].reg))
            return false;
        const MicroInstrRef clearRef = ctx.previousRef(compareRef);
        const MicroInstr*   clear    = ctx.instruction(clearRef);
        if (!clear || clear->op != MicroInstrOpcode::ClearReg)
            return false;
        const auto* cleared = clear->ops(*ctx.operands);
        if (!cleared || cleared[0].reg != ops[0].reg ||
            (cleared[1].opBits != MicroOpBits::B32 && cleared[1].opBits != MicroOpBits::B64) ||
            !ctx.areCpuFlagsDeadAfter(ref) ||
            !ctx.claimAll({clearRef, compareRef, setRef, ref}))
            return false;
        MicroInstrOperand producer[3];
        producer[0] = cmp[0];
        producer[1] = cmp[1];
        if (nonzero)
        {
            producer[2].microOp = MicroOp::Negate;
            ctx.emitRewrite(compareRef, MicroInstrOpcode::OpUnaryReg, producer);
        }
        else
        {
            producer[2].valueU64 = 1;
            ctx.emitRewrite(compareRef, MicroInstrOpcode::CmpRegImm, producer);
        }
        const MicroInstrOperand subtract[3] = {ops[0], ops[0], ops[1]};
        ctx.emitRewrite(setRef, MicroInstrOpcode::SubtractBorrowRegReg, subtract, true);
        ctx.emitErase(ref);
        return true;
    }

    bool tryFoldCarryArithmetic(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        const auto* ops = inst.ops(*ctx.operands);
        if (!ops || (ops[3].microOp != MicroOp::Add && ops[3].microOp != MicroOp::Subtract) || !ops[0].reg.isInt() || !ops[1].reg.isInt() ||
            ops[0].reg == ops[1].reg || ctx.isPrivateFrameBase(ops[0].reg) ||
            (ops[2].opBits != MicroOpBits::B32 && ops[2].opBits != MicroOpBits::B64))
            return false;
        const bool   subtract = ops[3].microOp == MicroOp::Subtract;
        CarryBoolean value;
        if (!findCarryBoolean(ctx, ref, value) || (value.reg != ops[0].reg && value.reg != ops[1].reg))
            return false;
        if (subtract && value.reg != ops[1].reg)
            return false;
        if (value.reg != ops[0].reg && !ctx.isRegDeadAfterCurrent(value.reg))
            return false;
        if (!claimCarryBoolean(ctx, ref, value))
            return false;
        if (value.reg == ops[0].reg)
        {
            const MicroInstrOperand copy[3] = {ops[0], ops[1], ops[2]};
            ctx.emitRewrite(value.setRef, MicroInstrOpcode::LoadRegReg, copy, true);
        }
        else
            ctx.emitErase(value.setRef);
        MicroInstrOperand add[3] = {};
        add[0].reg               = ops[0].reg;
        add[1].opBits            = ops[2].opBits;
        add[2].valueU64          = value.inverse ? getBitsMask(ops[2].opBits) : 0;
        const auto opcode        = subtract != value.inverse ? MicroInstrOpcode::SubtractBorrowRegImm : MicroInstrOpcode::AddCarryRegImm;
        ctx.emitRewrite(ref, opcode, add);
        // The copy or existing addend supplies every result bit now. Retain
        // the old clear only if the comparison itself reads that zero value.
        const MicroInstr* compare = ctx.instruction(value.compareRef);
        if (!regTouch(ctx, *compare, value.reg).use)
            ctx.emitErase(value.clearRef);
        return true;
    }

    // An unsigned comparison widened and added to a register is the carry of
    // that comparison, with the operands swapped for `a > b` and `a <= b`:
    //
    //     cmp a, b ; seta r8 ; movzx r32, r8 ; add x, r32    ->    cmp b, a ; adc x, 0
    //     xor r32, r32 ; cmp a, b ; seta r8 ; add x, r32     ->    cmp b, a ; adc x, 0
    //
    // Below and above-or-equal keep their operand order; the inverse
    // conditions add or subtract through sbb or adc of all ones.
    bool tryFoldWidenedCarryArithmetic(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.encoder || !ctx.encoder->supportsCarryArithmetic())
            return false;
        const auto* ops = inst.ops(*ctx.operands);
        if (!ops || (ops[3].microOp != MicroOp::Add && ops[3].microOp != MicroOp::Subtract) || !ops[0].reg.isInt() || !ops[1].reg.isInt() ||
            ops[0].reg == ops[1].reg || ctx.isPrivateFrameBase(ops[0].reg) ||
            (ops[2].opBits != MicroOpBits::B32 && ops[2].opBits != MicroOpBits::B64) ||
            !ctx.isRegDeadAfterCurrent(ops[1].reg))
            return false;

        // The byte is widened either after the setcc or by a clear before the comparison.
        MicroInstrRef       widenRef = ctx.previousRef(ref);
        const MicroInstr*   widen    = ctx.instruction(widenRef);
        const bool          extended = widen && widen->op == MicroInstrOpcode::LoadZeroExtRegReg;
        const MicroInstrRef setRef   = extended ? ctx.previousRef(widenRef) : widenRef;
        const MicroInstr*   set      = ctx.instruction(setRef);
        const MicroInstrRef cmpRef   = ctx.previousRef(setRef);
        const MicroInstr*   compare  = ctx.instruction(cmpRef);
        if (!extended)
        {
            widenRef = ctx.previousRef(cmpRef);
            widen    = ctx.instruction(widenRef);
        }
        if (!widen || !set || !compare || set->op != MicroInstrOpcode::SetCondReg ||
            (compare->op != MicroInstrOpcode::CmpRegReg && compare->op != MicroInstrOpcode::CmpRegImm))
            return false;
        const auto* widenOps = widen->ops(*ctx.operands);
        const auto* setOps   = set->ops(*ctx.operands);
        const auto* cmpOps   = compare->ops(*ctx.operands);
        if (!widenOps || !setOps || !cmpOps || setOps[0].reg != ops[1].reg)
            return false;
        if (extended && (widenOps[0].reg != ops[1].reg || widenOps[1].reg != ops[1].reg || widenOps[3].opBits != MicroOpBits::B8))
            return false;
        if (!extended && (widen->op != MicroInstrOpcode::ClearReg || widenOps[0].reg != ops[1].reg ||
                          (widenOps[1].opBits != MicroOpBits::B32 && widenOps[1].opBits != MicroOpBits::B64) ||
                          cmpOps[0].reg == ops[1].reg || (compare->op == MicroInstrOpcode::CmpRegReg && cmpOps[1].reg == ops[1].reg)))
            return false;

        const MicroCond cond    = setOps[1].cpuCond;
        bool            inverse = false;
        bool            swap    = false;
        if (cond == MicroCond::Below)
            inverse = false;
        else if (cond == MicroCond::AboveOrEqual)
            inverse = true;
        else if (cond == MicroCond::Above)
            swap = true;
        else if (cond == MicroCond::BelowOrEqual)
            swap = inverse = true;
        else
            return false;

        // The comparison must not read the accumulator: adc reads it after the flags are set.
        if (!cmpOps[0].reg.isInt() || cmpOps[0].reg == ops[0].reg ||
            (compare->op == MicroInstrOpcode::CmpRegReg && (!cmpOps[1].reg.isInt() || cmpOps[1].reg == ops[0].reg)) ||
            (swap && compare->op != MicroInstrOpcode::CmpRegReg))
            return false;
        if (!ctx.areCpuFlagsDeadAfter(ref) || !ctx.claimAll({widenRef, cmpRef, setRef, ref}))
            return false;

        if (swap)
        {
            const MicroInstrOperand swapped[3] = {cmpOps[1], cmpOps[0], cmpOps[2]};
            ctx.emitRewrite(cmpRef, MicroInstrOpcode::CmpRegReg, swapped, true);
        }

        const bool        subtract = ops[3].microOp == MicroOp::Subtract;
        MicroInstrOperand carry[3] = {};
        carry[0].reg               = ops[0].reg;
        carry[1].opBits            = ops[2].opBits;
        carry[2].valueU64          = inverse ? getBitsMask(ops[2].opBits) : 0;
        ctx.emitRewrite(ref, subtract != inverse ? MicroInstrOpcode::SubtractBorrowRegImm : MicroInstrOpcode::AddCarryRegImm, carry);
        ctx.emitErase(setRef);
        ctx.emitErase(widenRef);
        return true;
    }

    // A register selected against itself plus or minus one on an unsigned
    // comparison steps by the carry of that comparison, with the operands
    // swapped for `a > b` and `a <= b`:
    //
    //     cmp a, b ; lea T, [X - 1] ; cmova X, T    ->    cmp b, a ; sbb X, 0
    //
    // The inverse conditions step by the opposite carry through adc or sbb
    // of all ones. T dies at the select, so its load goes with it.
    bool tryFoldCarrySelectOfStep(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.encoder || !ctx.encoder->supportsCarryArithmetic())
            return false;
        const auto* select = inst.ops(*ctx.operands);
        if (!select || !select[0].reg.isInt() || !select[1].reg.isInt() || select[0].reg == select[1].reg ||
            ctx.isPrivateFrameBase(select[0].reg) || (select[3].opBits != MicroOpBits::B32 && select[3].opBits != MicroOpBits::B64) ||
            !ctx.isRegDeadAfterCurrent(select[1].reg))
            return false;
        const MicroReg    result = select[0].reg;
        const MicroReg    step   = select[1].reg;
        const MicroOpBits bits   = select[3].opBits;

        bool inverse = false;
        bool swap    = false;
        switch (select[2].cpuCond)
        {
            case MicroCond::Below:
                break;
            case MicroCond::AboveOrEqual:
                inverse = true;
                break;
            case MicroCond::Above:
                swap = true;
                break;
            case MicroCond::BelowOrEqual:
                swap    = true;
                inverse = true;
                break;
            default:
                return false;
        }

        // The step and the comparison are the two instructions before the select, in either order.
        const MicroInstrRef firstRef  = ctx.previousRef(ref);
        const MicroInstr*   first     = ctx.instruction(firstRef);
        const MicroInstrRef secondRef = ctx.previousRef(firstRef);
        const MicroInstr*   second    = ctx.instruction(secondRef);
        if (!first || !second)
            return false;
        const bool          stepFirst = first->op == MicroInstrOpcode::LoadAddrRegMem;
        const MicroInstrRef leaRef    = stepFirst ? firstRef : secondRef;
        const MicroInstrRef cmpRef    = stepFirst ? secondRef : firstRef;
        const MicroInstr*   lea       = stepFirst ? first : second;
        const MicroInstr*   compare   = stepFirst ? second : first;
        if (lea->op != MicroInstrOpcode::LoadAddrRegMem || (compare->op != MicroInstrOpcode::CmpRegReg && compare->op != MicroInstrOpcode::CmpRegImm) ||
            (swap && compare->op != MicroInstrOpcode::CmpRegReg))
            return false;
        const auto* leaOps = lea->ops(*ctx.operands);
        const auto* cmpOps = compare->ops(*ctx.operands);
        if (!leaOps || !cmpOps || leaOps[0].reg != step || leaOps[1].reg != result || leaOps[2].opBits != bits)
            return false;
        const uint64_t delta = leaOps[3].valueU64 & getBitsMask(bits);
        if (delta != 1 && delta != getBitsMask(bits))
            return false;
        // A comparison after the step must not read it: the step goes.
        if (!stepFirst && (cmpOps[0].reg == step || (compare->op == MicroInstrOpcode::CmpRegReg && cmpOps[1].reg == step)))
            return false;
        if (!ctx.areCpuFlagsDeadAfter(ref) || !ctx.claimAll({cmpRef, leaRef, ref}))
            return false;

        if (swap)
        {
            const MicroInstrOperand swapped[3] = {cmpOps[1], cmpOps[0], cmpOps[2]};
            ctx.emitRewrite(cmpRef, MicroInstrOpcode::CmpRegReg, swapped, true);
        }
        const bool        subtract = delta != 1;
        MicroInstrOperand carry[3] = {};
        carry[0].reg               = result;
        carry[1].opBits            = bits;
        carry[2].valueU64          = inverse ? getBitsMask(bits) : 0;
        ctx.emitRewrite(ref, subtract != inverse ? MicroInstrOpcode::SubtractBorrowRegImm : MicroInstrOpcode::AddCarryRegImm, carry);
        ctx.emitErase(leaRef);
        return true;
    }

    // Sum two unsigned comparisons without widening both byte booleans. The
    // second SETB is the carry flag itself, so ADC can consume it directly.
    bool tryFoldCarryComparisonSum(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.encoder || !ctx.encoder->supportsCarryArithmetic())
            return false;
        const auto* add = inst.ops(*ctx.operands);
        if (!add || add[3].microOp != MicroOp::Add || !add[0].reg.isInt() || !add[1].reg.isInt() ||
            add[0].reg == add[1].reg || ctx.isPrivateFrameBase(add[0].reg) ||
            (add[2].opBits != MicroOpBits::B32 && add[2].opBits != MicroOpBits::B64) ||
            !ctx.isRegDeadAfterCurrent(add[1].reg))
            return false;

        const MicroInstrRef extSecondRef = ctx.previousRef(ref);
        const MicroInstr*   extSecond    = ctx.instruction(extSecondRef);
        const MicroInstrRef extFirstRef  = ctx.previousRef(extSecondRef);
        const MicroInstr*   extFirst     = ctx.instruction(extFirstRef);
        const MicroInstrRef setSecondRef = ctx.previousRef(extFirstRef);
        const MicroInstr*   setSecond    = ctx.instruction(setSecondRef);
        const MicroInstrRef cmpSecondRef = ctx.previousRef(setSecondRef);
        const MicroInstr*   cmpSecond    = ctx.instruction(cmpSecondRef);
        const MicroInstrRef setFirstRef  = ctx.previousRef(cmpSecondRef);
        const MicroInstr*   setFirst     = ctx.instruction(setFirstRef);
        const MicroInstrRef cmpFirstRef  = ctx.previousRef(setFirstRef);
        const MicroInstr*   cmpFirst     = ctx.instruction(cmpFirstRef);
        if (!extFirst || !extSecond || !setFirst || !setSecond || !cmpFirst || !cmpSecond ||
            extFirst->op != MicroInstrOpcode::LoadZeroExtRegReg || extSecond->op != MicroInstrOpcode::LoadZeroExtRegReg ||
            setFirst->op != MicroInstrOpcode::SetCondReg || setSecond->op != MicroInstrOpcode::SetCondReg ||
            cmpFirst->op != MicroInstrOpcode::CmpRegReg || cmpSecond->op != MicroInstrOpcode::CmpRegReg)
            return false;

        const auto* firstExt  = extFirst->ops(*ctx.operands);
        const auto* secondExt = extSecond->ops(*ctx.operands);
        const auto* firstSet  = setFirst->ops(*ctx.operands);
        const auto* secondSet = setSecond->ops(*ctx.operands);
        const auto* firstCmp  = cmpFirst->ops(*ctx.operands);
        const auto* secondCmp = cmpSecond->ops(*ctx.operands);
        if (!firstExt || !secondExt || !firstSet || !secondSet || !firstCmp || !secondCmp ||
            firstExt[0].reg != add[0].reg || firstExt[1].reg != add[0].reg ||
            secondExt[0].reg != add[1].reg || secondExt[1].reg != add[1].reg ||
            firstExt[2].opBits != add[2].opBits || secondExt[2].opBits != add[2].opBits ||
            firstExt[3].opBits != MicroOpBits::B8 || secondExt[3].opBits != MicroOpBits::B8 ||
            firstSet[0].reg != add[0].reg || secondSet[0].reg != add[1].reg ||
            firstSet[1].cpuCond != MicroCond::Below || secondSet[1].cpuCond != MicroCond::Below ||
            firstCmp[2].opBits != add[2].opBits || secondCmp[2].opBits != add[2].opBits ||
            !firstCmp[0].reg.isInt() || !firstCmp[1].reg.isInt() ||
            !secondCmp[0].reg.isInt() || !secondCmp[1].reg.isInt() ||
            firstCmp[0].reg == add[0].reg || firstCmp[1].reg == add[0].reg ||
            secondCmp[0].reg == add[0].reg || secondCmp[1].reg == add[0].reg ||
            !ctx.claimAll({cmpFirstRef, setFirstRef, cmpSecondRef, setSecondRef, extFirstRef, extSecondRef, ref}))
            return false;

        MicroInstrOperand clear[2]    = {};
        clear[0].reg                  = add[0].reg;
        clear[1].opBits               = MicroOpBits::B32;
        MicroInstrOperand addCarry[3] = {};
        addCarry[0].reg               = add[0].reg;
        addCarry[1].opBits            = add[2].opBits;
        addCarry[2].valueU64          = 0;
        ctx.emitRewrite(cmpFirstRef, MicroInstrOpcode::ClearReg, clear);
        ctx.emitRewrite(setFirstRef, cmpFirst->op, std::span{firstCmp, cmpFirst->numOperands}, true);
        ctx.emitRewrite(cmpSecondRef, setFirst->op, std::span{firstSet, setFirst->numOperands});
        ctx.emitRewrite(setSecondRef, cmpSecond->op, std::span{secondCmp, cmpSecond->numOperands}, true);
        ctx.emitRewrite(extFirstRef, MicroInstrOpcode::AddCarryRegImm, addCarry);
        ctx.emitErase(extSecondRef);
        ctx.emitErase(ref);
        return true;
    }

    // Two zero/nonzero comparisons can share one full-width boolean destination.
    // Comparing unsigned x with one exposes x == 0 as carry; SBB by -1 exposes
    // its inverse. Reusing the existing instruction slots also moves the clear
    // before the first SETcc, so neither byte result needs a MOVZX.
    bool tryFoldZeroTestBooleanSum(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.encoder || !ctx.encoder->supportsCarryArithmetic())
            return false;
        const auto* add = inst.ops(*ctx.operands);
        if (!add || add[3].microOp != MicroOp::Add || !add[0].reg.isInt() || !add[1].reg.isInt() ||
            add[0].reg == add[1].reg || ctx.isPrivateFrameBase(add[0].reg) ||
            (add[2].opBits != MicroOpBits::B32 && add[2].opBits != MicroOpBits::B64) ||
            !ctx.isRegDeadAfterCurrent(add[1].reg))
            return false;

        const MicroInstrRef extSecondRef = ctx.previousRef(ref);
        const MicroInstr*   extSecond    = ctx.instruction(extSecondRef);
        const MicroInstrRef extFirstRef  = ctx.previousRef(extSecondRef);
        const MicroInstr*   extFirst     = ctx.instruction(extFirstRef);
        if (!extFirst || !extSecond || extFirst->op != MicroInstrOpcode::LoadZeroExtRegReg ||
            extSecond->op != MicroInstrOpcode::LoadZeroExtRegReg)
            return false;
        const auto* firstExt  = extFirst->ops(*ctx.operands);
        const auto* secondExt = extSecond->ops(*ctx.operands);
        if (!firstExt || !secondExt ||
            firstExt[0].reg != add[0].reg || firstExt[1].reg != add[0].reg ||
            secondExt[0].reg != add[1].reg || secondExt[1].reg != add[1].reg ||
            firstExt[2].opBits != add[2].opBits || secondExt[2].opBits != add[2].opBits ||
            firstExt[3].opBits != MicroOpBits::B8 || secondExt[3].opBits != MicroOpBits::B8)
            return false;

        const MicroInstrRef setSecondRef = ctx.previousRef(extFirstRef);
        const MicroInstr*   setSecond    = ctx.instruction(setSecondRef);
        const MicroInstrRef cmpSecondRef = ctx.previousRef(setSecondRef);
        const MicroInstr*   cmpSecond    = ctx.instruction(cmpSecondRef);
        const MicroInstrRef setFirstRef  = ctx.previousRef(cmpSecondRef);
        const MicroInstr*   setFirst     = ctx.instruction(setFirstRef);
        const MicroInstrRef cmpFirstRef  = ctx.previousRef(setFirstRef);
        const MicroInstr*   cmpFirst     = ctx.instruction(cmpFirstRef);
        if (!setFirst || !setSecond || !cmpFirst || !cmpSecond ||
            setFirst->op != MicroInstrOpcode::SetCondReg || setSecond->op != MicroInstrOpcode::SetCondReg ||
            cmpFirst->op != MicroInstrOpcode::CmpRegImm || cmpSecond->op != MicroInstrOpcode::CmpRegImm)
            return false;
        const auto* firstSet      = setFirst->ops(*ctx.operands);
        const auto* secondSet     = setSecond->ops(*ctx.operands);
        const auto* firstCmp      = cmpFirst->ops(*ctx.operands);
        const auto* secondCmp     = cmpSecond->ops(*ctx.operands);
        const bool  firstZero     = firstSet && (firstSet[1].cpuCond == MicroCond::Equal || firstSet[1].cpuCond == MicroCond::Zero);
        const bool  firstNonzero  = firstSet && (firstSet[1].cpuCond == MicroCond::NotEqual || firstSet[1].cpuCond == MicroCond::NotZero);
        const bool  secondZero    = secondSet && (secondSet[1].cpuCond == MicroCond::Equal || secondSet[1].cpuCond == MicroCond::Zero);
        const bool  secondNonzero = secondSet && (secondSet[1].cpuCond == MicroCond::NotEqual || secondSet[1].cpuCond == MicroCond::NotZero);
        if (!firstSet || !secondSet || !firstCmp || !secondCmp ||
            firstSet[0].reg != add[0].reg || secondSet[0].reg != add[1].reg ||
            (!firstZero && !firstNonzero) || (!secondZero && !secondNonzero) ||
            !firstCmp[0].reg.isInt() || !secondCmp[0].reg.isInt() ||
            firstCmp[0].reg == add[0].reg || secondCmp[0].reg == add[0].reg ||
            firstCmp[2].hasWideImmediateValue() || secondCmp[2].hasWideImmediateValue() ||
            firstCmp[2].valueU64 != 0 || secondCmp[2].valueU64 != 0 ||
            (secondNonzero && !ctx.areCpuFlagsDeadAfter(ref)) ||
            !ctx.claimAll({cmpFirstRef, setFirstRef, cmpSecondRef, setSecondRef, extFirstRef, extSecondRef, ref}))
            return false;

        MicroInstrOperand clear[2]         = {};
        clear[0].reg                       = add[0].reg;
        clear[1].opBits                    = MicroOpBits::B32;
        MicroInstrOperand compareFirst[3]  = {firstCmp[0], firstCmp[1], firstCmp[2]};
        MicroInstrOperand set[2]           = {firstSet[0], firstSet[1]};
        MicroInstrOperand compareSecond[3] = {secondCmp[0], secondCmp[1], secondCmp[2]};
        compareSecond[2].valueU64          = 1;
        MicroInstrOperand addCarry[3]      = {};
        addCarry[0].reg                    = add[0].reg;
        addCarry[1].opBits                 = add[2].opBits;
        addCarry[2].valueU64               = secondNonzero ? getBitsMask(add[2].opBits) : 0;
        ctx.emitRewrite(cmpFirstRef, MicroInstrOpcode::ClearReg, clear);
        ctx.emitRewrite(setFirstRef, MicroInstrOpcode::CmpRegImm, compareFirst, true);
        ctx.emitRewrite(cmpSecondRef, MicroInstrOpcode::SetCondReg, set);
        ctx.emitRewrite(setSecondRef, MicroInstrOpcode::CmpRegImm, compareSecond, true);
        ctx.emitRewrite(extFirstRef, secondNonzero ? MicroInstrOpcode::SubtractBorrowRegImm : MicroInstrOpcode::AddCarryRegImm, addCarry);
        ctx.emitErase(extSecondRef);
        ctx.emitErase(ref);
        return true;
    }

    namespace
    {
        // Whether no later reader observes `reg` as it is after `ref`: it is
        // dead there, or its next access on the straight line is a SETcc into
        // it and the one after that widens that byte in place. The SETcc keeps
        // the old upper bits, so liveness counts it as a reader, but the
        // widening discards them before anything sees them.
        bool isRegUnobservedAfter(Context& ctx, const MicroInstrRef ref, const MicroReg reg)
        {
            if (ctx.isRegDeadAfterCurrent(reg))
                return true;

            bool          rebuilt = false;
            MicroInstrRef cursor  = ctx.nextRef(ref);
            for (uint32_t step = 0; step < K_BOOLEAN_REBUILD_WINDOW && cursor.isValid(); ++step, cursor = ctx.nextRef(cursor))
            {
                const MicroInstr* current = ctx.instruction(cursor);
                if (!current || current->op == MicroInstrOpcode::Label)
                    return false;
                const MicroInstrFlags flags = MicroInstr::info(current->op).flags;
                if (flags.has(MicroInstrFlagsE::JumpInstruction) || flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
                    flags.has(MicroInstrFlagsE::IsCallInstruction))
                    return false;
                if (!regTouch(ctx, *current, reg).any())
                    continue;

                const MicroInstrOperand* ops = current->ops(*ctx.operands);
                if (!ops || ops[0].reg != reg)
                    return false;
                if (!rebuilt)
                {
                    if (current->op != MicroInstrOpcode::SetCondReg)
                        return false;
                    rebuilt = true;
                    continue;
                }
                return current->op == MicroInstrOpcode::LoadZeroExtRegReg && ops[1].reg == reg && ops[3].opBits == MicroOpBits::B8;
            }
            return false;
        }
    }

    // Compute a bitwise operation before widening two byte values. The final
    // flags differ for arbitrary values because B8 and B32/B64 have different
    // sign bits, so only fold when those flags are dead. The second byte's
    // register ends up holding the narrow result, so nothing may observe it.
    bool tryNarrowBitwiseZeroExtensions(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref))
            return false;
        const auto* binary = inst.ops(*ctx.operands);
        if (!binary || (binary[3].microOp != MicroOp::And && binary[3].microOp != MicroOp::Or && binary[3].microOp != MicroOp::Xor) ||
            (binary[2].opBits != MicroOpBits::B32 && binary[2].opBits != MicroOpBits::B64))
            return false;

        const MicroInstrRef extSecondRef = ctx.previousRef(ref);
        const MicroInstr*   extSecond    = ctx.instruction(extSecondRef);
        const MicroInstrRef extFirstRef  = ctx.previousRef(extSecondRef);
        const MicroInstr*   extFirst     = ctx.instruction(extFirstRef);
        if (!extFirst || !extSecond || extFirst->op != MicroInstrOpcode::LoadZeroExtRegReg ||
            extSecond->op != MicroInstrOpcode::LoadZeroExtRegReg)
            return false;
        const auto* first  = extFirst->ops(*ctx.operands);
        const auto* second = extSecond->ops(*ctx.operands);
        if (!first || !second || first[0].reg != binary[0].reg || second[0].reg != binary[1].reg ||
            first[0].reg != first[1].reg || second[0].reg != second[1].reg || first[0].reg == second[0].reg ||
            first[2].opBits != binary[2].opBits || second[2].opBits != binary[2].opBits ||
            first[3].opBits != MicroOpBits::B8 || second[3].opBits != MicroOpBits::B8 ||
            !isRegUnobservedAfter(ctx, ref, second[0].reg) ||
            !ctx.areCpuFlagsDeadAfter(ref) ||
            !ctx.claimAll({extFirstRef, extSecondRef, ref}))
            return false;

        MicroInstrOperand narrow[4] = {};
        narrow[0].reg               = second[0].reg;
        narrow[1].reg               = first[0].reg;
        narrow[2].opBits            = MicroOpBits::B8;
        narrow[3].microOp           = binary[3].microOp;
        MicroInstrOperand extend[4] = {};
        extend[0].reg               = first[0].reg;
        extend[1].reg               = second[0].reg;
        extend[2].opBits            = binary[2].opBits;
        extend[3].opBits            = MicroOpBits::B8;
        ctx.emitRewrite(extFirstRef, MicroInstrOpcode::OpBinaryRegReg, narrow);
        ctx.emitRewrite(extSecondRef, MicroInstrOpcode::LoadZeroExtRegReg, extend);
        ctx.emitErase(ref);
        return true;
    }

    bool tryFoldCarryOffset(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        const auto* ops = inst.ops(*ctx.operands);
        if (!ops)
            return false;
        MicroOpBits bits;
        if (inst.op == MicroInstrOpcode::LoadAddrRegMem)
        {
            if (ops[0].reg != ops[1].reg)
                return false;
            bits = ops[2].opBits;
        }
        else
        {
            if (ops[2].microOp != MicroOp::Add || ops[3].hasWideImmediateValue())
                return false;
            bits = ops[1].opBits;
        }
        if (bits != MicroOpBits::B32 && bits != MicroOpBits::B64)
            return false;
        const uint64_t offset       = ops[3].valueU64;
        const uint64_t signedOffset = static_cast<uint64_t>(static_cast<int64_t>(static_cast<int32_t>(offset)));
        if ((signedOffset & getBitsMask(bits)) != (offset & getBitsMask(bits)))
            return false;
        CarryBoolean value;
        if (!findCarryBoolean(ctx, ref, value))
        {
            if (!findZeroBoolean(ctx, ref, value) || value.reg != ops[0].reg || !claimCarryBoolean(ctx, ref, value))
                return false;
            const MicroInstr* compare       = ctx.instruction(value.compareRef);
            const auto*       cmpOps        = compare->ops(*ctx.operands);
            MicroInstrOperand compareOne[3] = {cmpOps[0], cmpOps[1], cmpOps[2]};
            compareOne[2].valueU64          = 1;
            MicroInstrOperand add[3]        = {};
            add[0].reg                      = ops[0].reg;
            add[1].opBits                   = bits;
            add[2].valueU64                 = signedOffset & getBitsMask(bits);
            ctx.emitRewrite(value.compareRef, compare->op, compareOne, true);
            ctx.emitRewrite(value.setRef, MicroInstrOpcode::AddCarryRegImm, add);
            ctx.emitErase(ref);
            return true;
        }
        if (value.reg != ops[0].reg)
            return false;
        // The cleared boolean plus CF is ADC by the offset; plus the inverse
        // of CF it is offset + 1 - CF, which SBB by the negated successor
        // leaves in the cleared register.
        uint64_t immediate = signedOffset;
        if (value.inverse)
        {
            const int64_t successor = static_cast<int64_t>(signedOffset) + 1;
            if (successor > INT32_MAX)
                return false;
            immediate = static_cast<uint64_t>(-successor);
        }
        if (!claimCarryBoolean(ctx, ref, value))
            return false;
        MicroInstrOperand add[3] = {};
        add[0].reg               = ops[0].reg;
        add[1].opBits            = bits;
        add[2].valueU64          = immediate & getBitsMask(bits);
        ctx.emitRewrite(ref, value.inverse ? MicroInstrOpcode::SubtractBorrowRegImm : MicroInstrOpcode::AddCarryRegImm, add);
        ctx.emitErase(value.setRef);
        return true;
    }

    // Two constants one apart, selected on the carry, are the carry added to
    // or subtracted from one of them, as LLVM's x86 lowering turns
    // `c < 0xF0 ? 3 : 4` into `mov eax, 4; sbb eax, 0`:
    //
    //     mov R, K                           mov R, K
    //     mov T, K - 1              ->       sbb R, 0
    //     cmovb R, T
    //
    // Moves leave the flags alone, so the carry the select reads is the one
    // SBB or ADC reads. The load of T goes once T dies at the select.
    bool tryFoldCarrySelectOfConstants(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.encoder || !ctx.encoder->supportsCarryArithmetic())
            return false;
        const auto* select = inst.ops(*ctx.operands);
        if (!select || !select[0].reg.isInt() || !select[1].reg.isInt() || select[0].reg == select[1].reg ||
            ctx.isPrivateFrameBase(select[0].reg) || (select[3].opBits != MicroOpBits::B32 && select[3].opBits != MicroOpBits::B64))
            return false;
        const MicroCond cond = select[2].cpuCond;
        if (cond != MicroCond::Below && cond != MicroCond::AboveOrEqual)
            return false;
        const MicroReg    result = select[0].reg;
        const MicroReg    other  = select[1].reg;
        const MicroOpBits bits   = select[3].opBits;
        const uint64_t    mask   = getBitsMask(bits);

        // The constant loads of both registers; nothing between a load and
        // the select mentions its register.
        MicroInstrRef resultLoad = MicroInstrRef::invalid();
        MicroInstrRef otherLoad  = MicroInstrRef::invalid();
        MicroInstrRef cursor     = ctx.previousRef(ref);
        for (uint32_t step = 0; step < K_MAX_CARRY_PATTERN_WINDOW && cursor.isValid() && (!resultLoad.isValid() || !otherLoad.isValid()); ++step)
        {
            const MicroInstr* current = ctx.instruction(cursor);
            if (!current || current->op == MicroInstrOpcode::Label)
                return false;
            const MicroInstrFlags flags = MicroInstr::info(current->op).flags;
            if (flags.has(MicroInstrFlagsE::JumpInstruction) || flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
                flags.has(MicroInstrFlagsE::IsCallInstruction))
                return false;
            const auto* currentOps = current->ops(*ctx.operands);

            const bool isLoad = current->op == MicroInstrOpcode::LoadRegImm && currentOps && !currentOps[2].hasWideImmediateValue() &&
                                (currentOps[1].opBits == MicroOpBits::B32 || currentOps[1].opBits == MicroOpBits::B64);
            if (isLoad && !resultLoad.isValid() && currentOps[0].reg == result)
            {
                resultLoad = cursor;
            }
            else if (isLoad && !otherLoad.isValid() && currentOps[0].reg == other)
            {
                otherLoad = cursor;
            }
            else
            {
                for (const MicroReg reg : {result, other})
                {
                    const bool pending = reg == result ? !resultLoad.isValid() : !otherLoad.isValid();
                    if (pending && regTouch(ctx, *current, reg).any())
                        return false;
                }
            }
            cursor = ctx.previousRef(cursor);
        }
        if (!resultLoad.isValid() || !otherLoad.isValid())
            return false;

        const auto*    resultOps = ctx.instruction(resultLoad)->ops(*ctx.operands);
        const auto*    otherOps  = ctx.instruction(otherLoad)->ops(*ctx.operands);
        const uint64_t kept      = resultOps[2].valueU64 & getBitsMask(resultOps[1].opBits) & mask;
        const uint64_t selected  = otherOps[2].valueU64 & getBitsMask(otherOps[1].opBits) & mask;

        // The value the register holds without carry, and whether the carry
        // subtracts from it or adds to it.
        const bool     carryKeeps = cond == MicroCond::AboveOrEqual;
        const uint64_t base       = carryKeeps ? selected : kept;
        const uint64_t onCarry    = carryKeeps ? kept : selected;
        bool           borrow     = false;
        if (onCarry == ((base - 1) & mask))
            borrow = true;
        else if (onCarry != ((base + 1) & mask))
            return false;

        if (!ctx.isRegDeadAfterCurrent(other) || !ctx.areCpuFlagsDeadAfter(ref) ||
            !ctx.claimAll({ref, resultLoad, otherLoad}))
            return false;

        if (carryKeeps)
        {
            MicroInstrOperand baseLoad[3] = {otherOps[0], otherOps[1], otherOps[2]};
            baseLoad[0].reg               = result;
            ctx.emitRewrite(resultLoad, MicroInstrOpcode::LoadRegImm, baseLoad);
        }
        ctx.emitErase(otherLoad);
        MicroInstrOperand carry[3] = {};
        carry[0].reg               = result;
        carry[1].opBits            = bits;
        carry[2].valueU64          = 0;
        ctx.emitRewrite(ref, borrow ? MicroInstrOpcode::SubtractBorrowRegImm : MicroInstrOpcode::AddCarryRegImm, carry);
        return true;
    }

    // A SETcc result is zero or one. After a preceding clear, shifting it by
    // at most 31 bits fits in a dword, whose write still defines the same
    // zero-extended 64-bit result.
    bool tryNarrowShiftedBoolean(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref))
            return false;
        const auto* shift = inst.ops(*ctx.operands);
        if (!shift || !shift[0].reg.isInt() || ctx.isPrivateFrameBase(shift[0].reg) ||
            shift[1].opBits != MicroOpBits::B64 || shift[2].microOp != MicroOp::ShiftLeft ||
            shift[3].hasWideImmediateValue() || shift[3].valueU64 == 0 || shift[3].valueU64 > 31 ||
            !ctx.areCpuFlagsDeadAfter(ref))
            return false;

        const MicroInstrRef setRef   = ctx.previousRef(ref);
        const MicroInstr*   set      = ctx.instruction(setRef);
        const MicroInstrRef cmpRef   = ctx.previousRef(setRef);
        const MicroInstr*   cmp      = ctx.instruction(cmpRef);
        const MicroInstrRef clearRef = ctx.previousRef(cmpRef);
        const MicroInstr*   clear    = ctx.instruction(clearRef);
        if (!set || !cmp || !clear || set->op != MicroInstrOpcode::SetCondReg ||
            clear->op != MicroInstrOpcode::ClearReg || !MicroPassHelpers::instructionActuallyDefinesCpuFlags(*cmp, cmp->ops(*ctx.operands)))
            return false;
        const auto* setOps   = set->ops(*ctx.operands);
        const auto* clearOps = clear->ops(*ctx.operands);
        if (!setOps || !clearOps || setOps[0].reg != shift[0].reg || clearOps[0].reg != shift[0].reg ||
            (clearOps[1].opBits != MicroOpBits::B32 && clearOps[1].opBits != MicroOpBits::B64) ||
            !ctx.claimAll({clearRef, cmpRef, setRef, ref}))
            return false;

        MicroInstrOperand narrow[4] = {shift[0], shift[1], shift[2], shift[3]};
        narrow[1].opBits            = MicroOpBits::B32;
        ctx.emitRewrite(ref, inst.op, narrow);
        return true;
    }

    // A unit address displacement on its own register is the compact INC/DEC
    // form. The newly written flags must be unobserved.
    bool tryShortenAddressUnitOffset(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        const auto* ops = inst.ops(*ctx.operands);
        if (!ops || !ops[0].reg.isInt() || ops[0].reg != ops[1].reg ||
            (ops[2].opBits != MicroOpBits::B32 && ops[2].opBits != MicroOpBits::B64) ||
            (ops[3].valueU64 != 1 && ops[3].valueU64 != UINT64_MAX) || ctx.isPrivateFrameBase(ops[0].reg) ||
            !ctx.areCpuFlagsDeadAfter(ref) || !ctx.claimAll({ref}))
            return false;

        MicroInstrOperand unary[3];
        unary[0].reg     = ops[0].reg;
        unary[1].opBits  = ops[2].opBits;
        unary[2].microOp = ops[3].valueU64 == 1 ? MicroOp::Add : MicroOp::Subtract;
        ctx.emitRewrite(ref, MicroInstrOpcode::OpUnaryReg, unary);
        return true;
    }

    // With one input already in the result register, ADD is one byte shorter
    // than an unscaled LEA. The newly written flags must be unobserved.
    bool tryShortenAddressAdd(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        const auto* ops = inst.ops(*ctx.operands);
        if (!ops || !ops[0].reg.isInt() || !ops[1].reg.isInt() || !ops[2].reg.isInt() ||
            (ops[3].opBits != MicroOpBits::B32 && ops[3].opBits != MicroOpBits::B64) ||
            ops[4].opBits != MicroOpBits::B64 || ops[5].valueU64 != 1 || ops[6].valueU64 != 0 ||
            ctx.isPrivateFrameBase(ops[0].reg))
            return false;
        const MicroReg other = ops[0].reg == ops[1].reg ? ops[2].reg : ops[1].reg;
        if ((ops[0].reg != ops[1].reg && ops[0].reg != ops[2].reg) ||
            !ctx.areCpuFlagsDeadAfter(ref) || !ctx.claimAll({ref}))
            return false;
        MicroInstrOperand add[4] = {};
        add[0].reg               = ops[0].reg;
        add[1].reg               = other;
        add[2].opBits            = ops[3].opBits;
        add[3].microOp           = MicroOp::Add;
        ctx.emitRewrite(ref, MicroInstrOpcode::OpBinaryRegReg, add);
        return true;
    }

    // Fold a constant added to the result of an earlier add or lea into that
    // instruction's displacement, as GCC and LLVM do for `a + b + K`:
    //
    //     add R, S                           lea R, [R + S + K]
    //     ...               ->               ...
    //     add R, K
    //
    // The earlier instruction becomes a lea that computes the final value, and
    // the later add goes. Nothing in between may read or write R, and the flags
    // both adds wrote must be unobserved, since the lea writes none. A 32-bit
    // lea truncates its 64-bit sum, so every 32-bit constant fits there; a
    // 64-bit result needs the combined displacement to fit in 32 signed bits.
    bool tryFoldOffsetIntoPriorSum(Context& ctx, const MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.encoder)
            return false;
        const auto* ops = inst.ops(*ctx.operands);
        if (!ops)
            return false;

        MicroReg    result;
        MicroOpBits bits;
        int64_t     offset = 0;
        switch (inst.op)
        {
            case MicroInstrOpcode::OpBinaryRegImm:
                if ((ops[2].microOp != MicroOp::Add && ops[2].microOp != MicroOp::Subtract) || ops[3].hasWideImmediateValue())
                    return false;
                result = ops[0].reg;
                bits   = ops[1].opBits;
                offset = static_cast<int64_t>(ops[3].valueU64);
                if (ops[2].microOp == MicroOp::Subtract)
                    offset = static_cast<int64_t>(0 - ops[3].valueU64);
                break;
            case MicroInstrOpcode::OpUnaryReg:
                if (ops[2].microOp != MicroOp::Add && ops[2].microOp != MicroOp::Subtract)
                    return false;
                result = ops[0].reg;
                bits   = ops[1].opBits;
                offset = ops[2].microOp == MicroOp::Add ? 1 : -1;
                break;
            case MicroInstrOpcode::LoadAddrRegMem:
                if (ops[0].reg != ops[1].reg)
                    return false;
                result = ops[0].reg;
                bits   = ops[2].opBits;
                offset = static_cast<int64_t>(ops[3].valueU64);
                break;
            default:
                return false;
        }
        if (!result.isInt() || (bits != MicroOpBits::B32 && bits != MicroOpBits::B64) || ctx.isPrivateFrameBase(result))
            return false;

        // The instruction that last wrote R, with nothing in between reading it.
        MicroInstrRef defRef = MicroInstrRef::invalid();
        MicroInstrRef cursor = ctx.previousRef(ref);
        for (uint32_t step = 0; step < K_PRIOR_SUM_WINDOW && cursor.isValid(); ++step)
        {
            const MicroInstr* current = ctx.instruction(cursor);
            if (!current || current->op == MicroInstrOpcode::Label)
                return false;
            const MicroInstrFlags flags = MicroInstr::info(current->op).flags;
            if (flags.has(MicroInstrFlagsE::JumpInstruction) || flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
                flags.has(MicroInstrFlagsE::IsCallInstruction))
                return false;
            const auto touch = regTouch(ctx, *current, result);
            if (touch.def)
            {
                defRef = cursor;
                break;
            }
            if (touch.use)
                return false;
            cursor = ctx.previousRef(cursor);
        }
        if (!defRef.isValid() || ctx.isClaimed(defRef))
            return false;

        const MicroInstr* def    = ctx.instruction(defRef);
        const auto*       defOps = def ? def->ops(*ctx.operands) : nullptr;
        if (!defOps)
            return false;

        MicroInstrOperand folded[8] = {};
        folded[0].reg               = result;
        folded[3].opBits            = bits;
        folded[4].opBits            = MicroOpBits::B64;
        int64_t displacement        = 0;
        bool    writesFlags         = false;
        switch (def->op)
        {
            case MicroInstrOpcode::OpBinaryRegReg:
                if (defOps[0].reg != result || defOps[3].microOp != MicroOp::Add || defOps[2].opBits != bits || !defOps[1].reg.isInt())
                    return false;
                folded[1].reg      = result;
                folded[2].reg      = defOps[1].reg;
                folded[5].valueU64 = 1;
                writesFlags        = true;
                break;
            case MicroInstrOpcode::LoadAddrAmcRegMem:
                if (defOps[0].reg != result || defOps[3].opBits != bits || defOps[4].opBits != MicroOpBits::B64 ||
                    defOps[6].hasWideImmediateValue() || !defOps[2].reg.isInt() ||
                    (!defOps[1].reg.isInt() && !defOps[1].reg.isNoBase()))
                    return false;
                folded[1].reg      = defOps[1].reg;
                folded[2].reg      = defOps[2].reg;
                folded[5].valueU64 = defOps[5].valueU64;
                displacement       = static_cast<int64_t>(defOps[6].valueU64);
                break;
            default:
                return false;
        }

        int64_t combined = static_cast<int64_t>(static_cast<uint64_t>(displacement) + static_cast<uint64_t>(offset));
        if (bits == MicroOpBits::B32)
            combined = static_cast<int32_t>(static_cast<uint32_t>(combined));
        else if (combined != static_cast<int64_t>(static_cast<int32_t>(combined)))
            return false;
        folded[6].valueU64 = static_cast<uint64_t>(combined);

        if ((writesFlags && !ctx.areCpuFlagsDeadAfter(defRef)) ||
            (inst.op != MicroInstrOpcode::LoadAddrRegMem && !ctx.areCpuFlagsDeadAfter(ref)))
            return false;

        MicroInstr probe;
        probe.op          = MicroInstrOpcode::LoadAddrAmcRegMem;
        probe.numOperands = 8;
        MicroConformanceIssue issue;
        if (ctx.encoder->queryConformanceIssue(issue, probe, folded) || !ctx.claimAll({defRef, ref}))
            return false;
        ctx.emitRewrite(defRef, probe.op, folded, def->op != MicroInstrOpcode::LoadAddrAmcRegMem);
        ctx.emitErase(ref);
        return true;
    }

    // A selection between x and -x can use the flags from NEG itself.
    // At INT_MIN both choices are identical, so NEG overflow does not change
    // either absolute-value result, including its wrapped negative form.
    bool tryReuseNegationForSignSelect(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref))
            return false;
        const auto* select = inst.ops(*ctx.operands);
        if (!select || !select[0].reg.isInt() || !select[1].reg.isInt() ||
            select[0].reg == select[1].reg || ctx.isPrivateFrameBase(select[0].reg) ||
            (select[3].opBits != MicroOpBits::B32 && select[3].opBits != MicroOpBits::B64))
            return false;
        const MicroCond condition = select[2].cpuCond;
        if (condition != MicroCond::GreaterOrEqual && condition != MicroCond::Greater &&
            condition != MicroCond::Less && condition != MicroCond::LessOrEqual)
            return false;
        const MicroInstrRef compareRef = ctx.previousRef(ref);
        const MicroInstr*   compare    = ctx.instruction(compareRef);
        if (!compare || compare->op != MicroInstrOpcode::CmpRegImm)
            return false;
        const auto* cmp = compare->ops(*ctx.operands);
        if (!cmp || cmp[0].reg != select[1].reg || cmp[1].opBits != select[3].opBits ||
            cmp[2].hasWideImmediateValue() || cmp[2].valueU64 != 0)
            return false;
        const MicroInstrRef negateRef = ctx.previousRef(compareRef);
        const MicroInstr*   negate    = ctx.instruction(negateRef);
        if (!negate || negate->op != MicroInstrOpcode::OpUnaryReg)
            return false;
        const auto* neg = negate->ops(*ctx.operands);
        if (!neg || neg[0].reg != select[0].reg || neg[1].opBits != select[3].opBits || neg[2].microOp != MicroOp::Negate)
            return false;
        const MicroInstrRef copyRef = ctx.previousRef(negateRef);
        const MicroInstr*   copy    = ctx.instruction(copyRef);
        if (!copy || copy->op != MicroInstrOpcode::LoadRegReg)
            return false;
        const auto* copied = copy->ops(*ctx.operands);
        if (!copied || copied[0].reg != select[0].reg || copied[1].reg != select[1].reg || copied[2].opBits != select[3].opBits ||
            !ctx.areCpuFlagsDeadAfter(ref) ||
            !ctx.claimAll({copyRef, negateRef, compareRef, ref}))
            return false;
        MicroInstrOperand rewritten[4] = {select[0], select[1], select[2], select[3]};
        rewritten[2].cpuCond           = condition == MicroCond::GreaterOrEqual || condition == MicroCond::Greater ? MicroCond::Sign : MicroCond::Greater;
        ctx.emitRewrite(ref, inst.op, rewritten);
        ctx.emitErase(compareRef);
        return true;
    }

    // Add a base directly to a scaled index held in a dead temporary.
    // The effective address uses the same wrapping width as the addition.
    bool tryFoldScaledOffsetAddressAdd(Context& ctx, const MicroInstrRef addressRef, const MicroInstr& addressInst)
    {
        if (ctx.isClaimed(addressRef) || !ctx.encoder)
            return false;
        const auto* address = addressInst.ops(*ctx.operands);
        if (!address || !address[0].reg.isInt() || !address[2].reg.isInt() ||
            (address[3].opBits != MicroOpBits::B32 && address[3].opBits != MicroOpBits::B64) ||
            address[4].opBits != MicroOpBits::B64 || address[6].hasWideImmediateValue())
            return false;

        const MicroReg index = address[2].reg;
        uint64_t       scale = address[5].valueU64;
        if (!address[1].reg.isNoBase())
        {
            if (address[1].reg != index || scale != 1 || address[6].valueU64 != 0)
                return false;
            scale = 2;
        }

        const MicroInstrRef addRef = ctx.nextRef(addressRef);
        const MicroInstr*   add    = ctx.instruction(addRef);
        const auto*         addOps = add ? add->ops(*ctx.operands) : nullptr;
        if (!add || add->op != MicroInstrOpcode::OpBinaryRegReg || !addOps ||
            addOps[3].microOp != MicroOp::Add || addOps[1].reg != address[0].reg ||
            addOps[0].reg == address[0].reg || !addOps[0].reg.isInt() ||
            addOps[2].opBits != address[3].opBits ||
            ctx.isPrivateFrameBase(address[0].reg) || ctx.isPrivateFrameBase(index) ||
            ctx.isPrivateFrameBase(addOps[0].reg) ||
            !ctx.isRegDeadAfter(address[0].reg, ctx.instructionIndex + 1) ||
            !ctx.areCpuFlagsDeadAfter(addRef))
            return false;

        // The base copy can disappear when the index does not use its result.
        const MicroReg      result   = addOps[0].reg;
        const MicroInstrRef copyRef  = ctx.previousRef(addressRef);
        const MicroInstr*   copy     = ctx.instruction(copyRef);
        const auto*         copyOps  = copy && copy->op == MicroInstrOpcode::LoadRegReg ? copy->ops(*ctx.operands) : nullptr;
        const bool          foldCopy = copyOps && copyOps[0].reg == result && copyOps[1].reg.isInt() &&
                              copyOps[1].reg != result && !ctx.isPrivateFrameBase(copyOps[1].reg) &&
                              copyOps[2].opBits == address[3].opBits && index != result && !ctx.isClaimed(copyRef);

        MicroInstrOperand folded[8] = {};
        folded[0].reg               = result;
        folded[1].reg               = foldCopy ? copyOps[1].reg : result;
        folded[2].reg               = index;
        folded[3].opBits            = address[3].opBits;
        folded[4].opBits            = MicroOpBits::B64;
        folded[5].valueU64          = scale;
        folded[6].valueU64          = address[6].valueU64;
        MicroInstr probe;
        probe.op          = MicroInstrOpcode::LoadAddrAmcRegMem;
        probe.numOperands = 8;
        MicroConformanceIssue issue;
        if (ctx.encoder->queryConformanceIssue(issue, probe, folded) ||
            !ctx.claimAll({addressRef, addRef, foldCopy ? copyRef : addressRef}))
            return false;
        ctx.emitRewrite(addressRef, probe.op, folded, true);
        ctx.emitErase(addRef);
        if (foldCopy)
            ctx.emitErase(copyRef);
        return true;
    }

    struct IndexedAccess
    {
        MicroInstrRef     ref;
        MicroInstrOpcode  op;
        MicroReg          result;
        uint8_t           operandCount = 7;
        MicroInstrOperand operands[8]  = {};
    };

    static bool indexedAccess(IndexedAccess& out, const Context& ctx, const MicroInstr& inst, const MicroReg address, const MicroReg base, const MicroReg index, const uint64_t scale, const uint64_t disp)
    {
        const auto* ops = inst.ops(*ctx.operands);
        if (!ops || inst.numOperands < 4)
            return false;

        auto&      folded = out.operands;
        const bool store  = inst.op == MicroInstrOpcode::StoreVecMemReg ||
                           (inst.op == MicroInstrOpcode::LoadMemReg && ops[1].reg.isFloat());
        uint64_t offset = 0;
        if (store)
        {
            if (ops[0].reg != address || !ops[1].reg.isFloat())
                return false;
            out.op           = MicroInstrOpcode::LoadAmcMemReg;
            folded[0].reg    = base;
            folded[1].reg    = index;
            folded[2]        = ops[1];
            folded[3].opBits = MicroOpBits::B64;
            folded[4]        = ops[2];
            offset           = ops[3].valueU64;
        }
        else
        {
            MicroOpBits sourceBits = MicroOpBits::B64;
            switch (inst.op)
            {
                case MicroInstrOpcode::LoadRegMem:
                case MicroInstrOpcode::LoadVecRegMem:
                    // A byte or word moved into the address register keeps the
                    // high bits supplied by LEA. A dword replaces the whole register.
                    if (ops[0].reg == address && getNumBits(ops[2].opBits) < 32)
                        return false;
                    out.op = MicroInstrOpcode::LoadAmcRegMem;
                    offset = ops[3].valueU64;
                    break;

                case MicroInstrOpcode::OpBinaryRegMem:
                    if (address != base || address == index || ops[0].reg == address || ops[2].opBits != MicroOpBits::B32 || ops[3].microOp != MicroOp::Subtract)
                        return false;
                    out.op           = MicroInstrOpcode::OpBinaryRegAmcMem;
                    out.operandCount = 8;
                    folded[7]        = ops[3];
                    offset           = ops[4].valueU64;
                    break;

                case MicroInstrOpcode::VecUnaryRegMem:
                    out.op           = MicroInstrOpcode::VecUnaryAmcRegMem;
                    out.operandCount = 8;
                    folded[7]        = ops[4];
                    offset           = ops[3].valueU64;
                    break;

                case MicroInstrOpcode::LoadZeroExtRegMem:
                case MicroInstrOpcode::LoadSignedExtRegMem:
                {
                    const bool sign = inst.op == MicroInstrOpcode::LoadSignedExtRegMem;
                    if (ops[2].opBits != MicroOpBits::B32 && ops[2].opBits != MicroOpBits::B64)
                        return false;
                    const bool narrowSource = ops[3].opBits == MicroOpBits::B8 || ops[3].opBits == MicroOpBits::B16;
                    const bool signedDouble = sign && ops[3].opBits == MicroOpBits::B32 && ops[2].opBits == MicroOpBits::B64;
                    if (!narrowSource && !signedDouble)
                        return false;
                    out.op     = sign ? MicroInstrOpcode::LoadSignedExtAmcRegMem : MicroInstrOpcode::LoadZeroExtAmcRegMem;
                    sourceBits = ops[3].opBits;
                    offset     = ops[4].valueU64;
                    break;
                }

                default:
                    return false;
            }

            out.result        = ops[0].reg;
            const bool vector = inst.op == MicroInstrOpcode::LoadVecRegMem || inst.op == MicroInstrOpcode::VecUnaryRegMem;
            if (ops[1].reg != address || (vector ? !out.result.isFloat() : !out.result.isInt() || ctx.isPrivateFrameBase(out.result)))
                return false;
            folded[0]        = ops[0];
            folded[1].reg    = base;
            folded[2].reg    = index;
            folded[3]        = ops[2];
            folded[4].opBits = sourceBits;
        }

        const uint64_t displacement = disp + offset;
        if (!X64Immediate::canEncodeSigned32(displacement))
            return false;
        folded[5].valueU64 = scale;
        folded[6].valueU64 = displacement;

        MicroInstr probe;
        probe.op          = out.op;
        probe.numOperands = out.operandCount;
        MicroConformanceIssue issue;
        return !ctx.encoder->queryConformanceIssue(issue, probe, folded);
    }

    // Eliminate a common LEA when each live read of its value addresses an
    // access with the same untouched base and index. Keep shared nonzero
    // displacements to avoid duplicating their encoding.
    static bool foldAddressIntoMemory(Context& ctx, const MicroInstrRef addressRef, const MicroReg address, const MicroReg base, const MicroReg index, const uint64_t scale, const uint64_t disp, const bool multiple)
    {
        if (scale != 1 && scale != 2 && scale != 4 && scale != 8)
            return false;

        constexpr uint32_t                      maxAccesses   = 3;
        const bool                              allowMultiple = multiple && address != base && address != index && disp == 0;
        const bool                              allowGap      = address == base && address != index && disp == 0;
        const uint32_t                          scanLength    = allowMultiple ? K_MAX_LIVENESS_WINDOW : allowGap ? 2
                                                                                                                 : 1;
        SmallVector<IndexedAccess, maxAccesses> accesses;
        SmallVector<MicroInstrRef, 16>          proof{addressRef};
        MicroInstrRef                           ref = ctx.nextRef(addressRef);
        for (uint32_t step = 1; ref.isValid() && step <= scanLength; ++step, ref = ctx.nextRef(ref))
        {
            const MicroInstr* inst = ctx.instruction(ref);
            if (!inst || ctx.isClaimed(ref))
                return false;
            proof.push_back(ref);

            IndexedAccess access{.ref = ref};
            if (indexedAccess(access, ctx, *inst, address, base, index, scale, disp))
            {
                const MicroReg result = access.result;
                accesses.push_back(access);
                const bool newShape    = (allowGap && step > 1) || access.op == MicroInstrOpcode::OpBinaryRegAmcMem;
                const bool deadAddress = result == address ||
                                         (newShape ? ctx.isFullyDeadAfter(ref, address, MicroOptimizationLimits::PostRAPeepholeFlags::K_MAX_INDEX_ADDRESS_KILL_VISITS) : ctx.isRegDeadAfter(address, ctx.instructionIndex + step));
                if (deadAddress)
                {
                    if (newShape && (!ctx.builder || std::ranges::any_of(ctx.builder->codeRelocations(), [&](const MicroRelocation& reloc) {
                            return std::ranges::contains(proof, reloc.instructionRef);
                        })))
                        return false;
                    if (!ctx.claimAll(proof.span()))
                        return false;
                    for (const IndexedAccess& folded : accesses)
                        ctx.emitRewrite(folded.ref, folded.op, std::span{folded.operands, folded.operandCount}, true);
                    ctx.emitErase(addressRef);
                    return true;
                }
                if (!allowMultiple || accesses.size() == maxAccesses || result == base || result == index)
                    return false;
                continue;
            }

            const auto& info = MicroInstr::info(inst->op);
            if (allowGap && step == 1)
            {
                // The folded access stays at its original location. Only a
                // register copy or a direct dword stack read may separate it
                // from the address. The use-def check below keeps its inputs.
                const auto* ops = inst->ops(*ctx.operands);
                if (inst->op != MicroInstrOpcode::LoadRegReg &&
                    !(inst->op == MicroInstrOpcode::LoadRegMem && ops && ops[1].reg == ctx.stackPointer && ops[2].opBits == MicroOpBits::B32))
                    return false;
            }
            else if (inst->op == MicroInstrOpcode::Label || info.flags.has(MicroInstrFlagsE::JumpInstruction) ||
                     info.flags.has(MicroInstrFlagsE::TerminatorInstruction) || info.flags.has(MicroInstrFlagsE::IsCallInstruction) ||
                     (accesses.empty() && (MicroPassHelpers::instructionReadsMemory(*inst) || info.flags.has(MicroInstrFlagsE::WritesMemory))))
                return false;
            const auto useDef = inst->collectUseDef(*ctx.operands, ctx.encoder);
            if (std::ranges::contains(useDef.uses, address) || std::ranges::contains(useDef.defs, address) ||
                std::ranges::contains(useDef.defs, base) || std::ranges::contains(useDef.defs, index))
                return false;
        }
        return false;
    }

    // An indexed address can become the operand of each of its loads:
    //
    //     lea   T, [B + I*s + d]
    //     movzx R, byte [T + k]   ->   movzx R, byte [B + I*s + d + k]
    bool tryFoldIndexedAddressIntoLoads(Context& ctx, const MicroInstrRef addressRef, const MicroInstr& addressInst)
    {
        if (ctx.isClaimed(addressRef) || !ctx.encoder)
            return false;
        const auto* address = addressInst.ops(*ctx.operands);
        if (!address || !address[0].reg.isInt() || !address[1].reg.isInt() || !address[2].reg.isInt() ||
            address[3].opBits != MicroOpBits::B64 || address[4].opBits != MicroOpBits::B64 ||
            ctx.isPrivateFrameBase(address[0].reg) || ctx.isPrivateFrameBase(address[1].reg) ||
            ctx.isPrivateFrameBase(address[2].reg))
            return false;
        return foldAddressIntoMemory(ctx, addressRef, address[0].reg, address[1].reg, address[2].reg, address[5].valueU64, address[6].valueU64, true);
    }

    // A pointer advanced in place by a register and then dereferenced once is
    // an indexed operand of the load, typically a table address plus a
    // position:
    //
    //     add   T, I   (64-bit)
    //     movzx R, byte [T + k]   ->   movzx R, byte [T + I + k]
    //
    // The load writes no flags, so the flags the add wrote must be unobserved.
    bool tryFoldPointerAddIntoNextLoad(Context& ctx, const MicroInstrRef addRef, const MicroInstr& addInst)
    {
        if (ctx.isClaimed(addRef) || !ctx.encoder)
            return false;
        const auto* add = addInst.ops(*ctx.operands);
        if (!add || add[3].microOp != MicroOp::Add || add[2].opBits != MicroOpBits::B64 || !add[0].reg.isInt() ||
            !add[1].reg.isInt() || add[0].reg == add[1].reg || ctx.isPrivateFrameBase(add[0].reg) ||
            (ctx.isPrivateFrameBase(add[1].reg) && add[1].reg != ctx.stackPointer) ||
            !ctx.areCpuFlagsDeadAfter(addRef))
            return false;
        MicroReg base  = add[0].reg;
        MicroReg index = add[1].reg;
        if (index == ctx.stackPointer)
        {
            // RSP cannot occupy the SIB index field. Keep it as the base and
            // use the original pointer as the index instead.
            base  = index;
            index = add[0].reg;
        }
        return foldAddressIntoMemory(ctx, addRef, add[0].reg, base, index, 1, 0, false);
    }

    // A field address advanced by a register is one indexed address:
    //
    //     lea X, [B + d]
    //     (one instruction that leaves X and B alone)
    //     add X, R   (64-bit)      ->   lea X, [B + R + d]
    //
    // The address then reads B and R where the add stood. LEA writes no flags,
    // so the flags the add wrote must be unobserved.
    bool tryFoldAddIntoFieldAddress(Context& ctx, const MicroInstrRef addRef, const MicroInstr& addInst)
    {
        if (ctx.isClaimed(addRef) || !ctx.encoder)
            return false;
        const auto* add = addInst.ops(*ctx.operands);
        if (!add || add[3].microOp != MicroOp::Add || add[2].opBits != MicroOpBits::B64 || !add[0].reg.isInt() ||
            !add[1].reg.isInt() || add[0].reg == add[1].reg || ctx.isPrivateFrameBase(add[0].reg))
            return false;
        const MicroReg address = add[0].reg;

        MicroInstrRef     leaRef  = ctx.previousRef(addRef);
        const MicroInstr* lea     = ctx.instruction(leaRef);
        MicroInstrRef     between = MicroInstrRef::invalid();
        if (lea && lea->op != MicroInstrOpcode::LoadAddrRegMem)
        {
            between = leaRef;
            leaRef  = ctx.previousRef(between);
            lea     = ctx.instruction(leaRef);
        }
        const auto* leaOps = lea && lea->op == MicroInstrOpcode::LoadAddrRegMem ? lea->ops(*ctx.operands) : nullptr;
        if (!leaOps || leaOps[0].reg != address || !leaOps[1].reg.isInt() || leaOps[2].opBits != MicroOpBits::B64 ||
            ctx.isClaimed(leaRef) || leaOps[1].reg.isInstructionPointer())
            return false;
        const MicroReg base = leaOps[1].reg;
        const uint64_t disp = leaOps[3].valueU64;
        if (static_cast<int64_t>(disp) != static_cast<int64_t>(static_cast<int32_t>(disp)))
            return false;

        if (between.isValid())
        {
            const MicroInstr* middle = ctx.instruction(between);
            if (!middle || ctx.isClaimed(between))
                return false;
            const auto& info = MicroInstr::info(middle->op);
            if (middle->op == MicroInstrOpcode::Label || info.flags.has(MicroInstrFlagsE::JumpInstruction) ||
                info.flags.has(MicroInstrFlagsE::TerminatorInstruction) || info.flags.has(MicroInstrFlagsE::IsCallInstruction))
                return false;
            const MicroInstrUseDef useDef = middle->collectUseDef(*ctx.operands, ctx.encoder);
            if (std::ranges::find(useDef.uses, address) != useDef.uses.end() ||
                std::ranges::find(useDef.defs, address) != useDef.defs.end() ||
                std::ranges::find(useDef.defs, base) != useDef.defs.end())
                return false;
        }

        if (!ctx.areCpuFlagsDeadAfter(addRef))
            return false;

        MicroInstrOperand indexed[8] = {};
        indexed[0].reg               = address;
        indexed[1].reg               = base;
        indexed[2].reg               = add[1].reg;
        indexed[3].opBits            = MicroOpBits::B64;
        indexed[4].opBits            = MicroOpBits::B64;
        indexed[5].valueU64          = 1;
        indexed[6].valueU64          = disp;
        MicroInstr probe;
        probe.op          = MicroInstrOpcode::LoadAddrAmcRegMem;
        probe.numOperands = 8;
        MicroConformanceIssue issue;
        if (ctx.encoder->queryConformanceIssue(issue, probe, indexed) || !ctx.claimAll({leaRef, addRef}))
            return false;
        ctx.emitRewrite(addRef, probe.op, indexed, true);
        ctx.emitErase(leaRef);
        return true;
    }

    // A masked value doubled in place and then added to a pointer is one
    // scaled address:
    //
    //     and x, m                  and x, m
    //     add x, x           ->     lea x, [y + x*2]
    //     add x, y   (64-bit)
    //
    // The 32-bit doubling cannot wrap because the mask leaves the value below
    // 2^31, and the 32-bit writes leave its upper half clear, so the 64-bit
    // address computes the same sum. LEA writes no flags, so the flags the
    // final add wrote must be unobserved.
    bool tryFoldMaskedDoubleIntoAddress(Context& ctx, const MicroInstrRef doubleRef, const MicroInstr& doubleInst)
    {
        if (ctx.isClaimed(doubleRef) || !ctx.encoder)
            return false;
        const auto* doubled = doubleInst.ops(*ctx.operands);
        if (!doubled || doubled[0].reg != doubled[1].reg || !doubled[0].reg.isInt() || doubled[2].opBits != MicroOpBits::B32 ||
            doubled[3].microOp != MicroOp::Add || ctx.isPrivateFrameBase(doubled[0].reg))
            return false;
        const MicroReg value = doubled[0].reg;

        const MicroInstrRef maskRef = ctx.previousRef(doubleRef);
        const MicroInstr*   mask    = ctx.instruction(maskRef);
        const auto*         maskOps = mask ? mask->ops(*ctx.operands) : nullptr;
        if (!mask || mask->op != MicroInstrOpcode::OpBinaryRegImm || !maskOps || maskOps[0].reg != value ||
            maskOps[1].opBits != MicroOpBits::B32 || maskOps[2].microOp != MicroOp::And ||
            maskOps[3].hasWideImmediateValue() || maskOps[3].valueU64 > 0x7FFFFFFF)
            return false;

        const MicroInstrRef addRef = ctx.nextRef(doubleRef);
        const MicroInstr*   add    = ctx.instruction(addRef);
        const auto*         addOps = add ? add->ops(*ctx.operands) : nullptr;
        if (!add || add->op != MicroInstrOpcode::OpBinaryRegReg || !addOps || ctx.isClaimed(addRef) ||
            addOps[0].reg != value || addOps[1].reg == value || !addOps[1].reg.isInt() ||
            addOps[2].opBits != MicroOpBits::B64 || addOps[3].microOp != MicroOp::Add ||
            ctx.isPrivateFrameBase(addOps[1].reg) ||
            !ctx.areCpuFlagsDeadAfter(addRef))
            return false;

        MicroInstrOperand scaled[8] = {};
        scaled[0].reg               = value;
        scaled[1].reg               = addOps[1].reg;
        scaled[2].reg               = value;
        scaled[3].opBits            = MicroOpBits::B64;
        scaled[4].opBits            = MicroOpBits::B64;
        scaled[5].valueU64          = 2;
        MicroInstr probe;
        probe.op          = MicroInstrOpcode::LoadAddrAmcRegMem;
        probe.numOperands = 8;
        MicroConformanceIssue issue;
        if (ctx.encoder->queryConformanceIssue(issue, probe, scaled) || !ctx.claimAll({doubleRef, addRef}))
            return false;
        ctx.emitRewrite(addRef, probe.op, scaled, true);
        ctx.emitErase(doubleRef);
        return true;
    }

    // A small product immediately added to another value is shorter when the
    // product is formed in the final destination by scaled addressing:
    //
    //     imul T, T, 5             lea R, [T + 4*T]
    //     lea  R, [A + T]   ->     add R, A
    //
    // ADD changes flags while the original final LEA preserves the multiply
    // flags, so the rewrite is valid only when no later instruction reads them.
    bool tryFoldScaledAdd(Context& ctx, const MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.encoder)
            return false;
        const auto* address = inst.ops(*ctx.operands);
        if (!address || !address[0].reg.isInt() || !address[1].reg.isInt() || !address[2].reg.isInt() ||
            (address[3].opBits != MicroOpBits::B32 && address[3].opBits != MicroOpBits::B64) ||
            address[4].opBits != MicroOpBits::B64 || address[5].valueU64 != 1 || address[6].valueU64 != 0)
            return false;

        const MicroInstrRef multiplyRef = ctx.previousRef(ref);
        const MicroInstr*   multiply    = ctx.instruction(multiplyRef);
        const auto*         product     = multiply ? multiply->ops(*ctx.operands) : nullptr;
        if (!multiply || multiply->op != MicroInstrOpcode::OpBinaryRegImm || !product ||
            (product[0].reg != address[1].reg && product[0].reg != address[2].reg) ||
            product[1].opBits != address[3].opBits || product[2].microOp != MicroOp::MultiplySigned ||
            product[3].hasWideImmediateValue())
            return false;
        const uint64_t factor = product[3].valueU64;
        if (factor != 3 && factor != 5 && factor != 9)
            return false;

        const MicroReg result = address[0].reg;
        const MicroReg scaled = product[0].reg;
        const MicroReg other  = address[1].reg == scaled ? address[2].reg : address[1].reg;
        if (result == scaled || result == other || other == scaled ||
            ctx.isPrivateFrameBase(result) || ctx.isPrivateFrameBase(scaled) || ctx.isPrivateFrameBase(other) ||
            !ctx.isRegDeadAfterCurrent(scaled) ||
            !ctx.areCpuFlagsDeadAfter(ref))
            return false;

        MicroInstrOperand scaledAddress[8] = {};
        scaledAddress[0].reg               = result;
        scaledAddress[1].reg               = scaled;
        scaledAddress[2].reg               = scaled;
        scaledAddress[3].opBits            = address[3].opBits;
        scaledAddress[4].opBits            = MicroOpBits::B64;
        scaledAddress[5].valueU64          = factor - 1;
        MicroInstr scaledProbe;
        scaledProbe.op          = MicroInstrOpcode::LoadAddrAmcRegMem;
        scaledProbe.numOperands = 8;

        MicroInstrOperand add[4] = {};
        add[0].reg               = result;
        add[1].reg               = other;
        add[2].opBits            = address[3].opBits;
        add[3].microOp           = MicroOp::Add;
        MicroInstr addProbe;
        addProbe.op          = MicroInstrOpcode::OpBinaryRegReg;
        addProbe.numOperands = 4;
        MicroConformanceIssue issue;
        if (ctx.encoder->queryConformanceIssue(issue, scaledProbe, scaledAddress) ||
            ctx.encoder->queryConformanceIssue(issue, addProbe, add) ||
            !ctx.claimAll({multiplyRef, ref}))
            return false;

        ctx.emitRewrite(multiplyRef, scaledProbe.op, scaledAddress, true);
        ctx.emitRewrite(ref, addProbe.op, add, true);
        return true;
    }

    // An OR of two materialized comparison results, used only to select the
    // same value, is two conditional moves driven directly by the comparisons:
    //
    //     cmp A, B                    mov R, kept
    //     setcc1 T1                  cmp A, B
    //     cmp C, D           ->       cmovcc1 R, other
    //     setcc2 T2                  cmp C, D
    //     or T1, T2                  cmovcc2 R, other
    //     mov R, kept
    //     cmovne R, other
    //
    // This is the post-allocation form of an outside-range value selection.
    // Keep the match adjacent and require dead temporaries/flags because the
    // rewrite removes the canonical boolean value produced by OR.
    bool tryFoldBooleanOrSelect(Context& ctx, const MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref) || !ctx.encoder)
            return false;
        const auto* select = inst.ops(*ctx.operands);
        if (!select || select[2].cpuCond != MicroCond::NotEqual ||
            !select[0].reg.isInt() || !select[1].reg.isInt() || select[0].reg == select[1].reg ||
            (select[3].opBits != MicroOpBits::B32 && select[3].opBits != MicroOpBits::B64))
            return false;
        const MicroReg result = select[0].reg;
        const MicroReg other  = select[1].reg;

        const MicroInstrRef initialRef = ctx.previousRef(ref);
        const MicroInstr*   initial    = ctx.instruction(initialRef);
        const auto*         initialOps = initial ? initial->ops(*ctx.operands) : nullptr;
        if (!initial || !initialOps || initial->numOperands > Action::K_MAX_OPS)
            return false;
        switch (initial->op)
        {
            case MicroInstrOpcode::LoadRegImm:
            case MicroInstrOpcode::LoadRegMem:
            case MicroInstrOpcode::LoadRegReg:
            case MicroInstrOpcode::LoadSignedExtRegMem:
            case MicroInstrOpcode::LoadZeroExtRegMem:
                break;
            default:
                return false;
        }
        if (initialOps[0].reg != result ||
            MicroPassHelpers::instructionActuallyUsesCpuFlags(*initial, initialOps) || MicroPassHelpers::instructionActuallyDefinesCpuFlags(*initial, initialOps))
            return false;

        const MicroInstrRef orRef  = ctx.previousRef(initialRef);
        const MicroInstr*   orInst = ctx.instruction(orRef);
        const auto*         orOps  = orInst ? orInst->ops(*ctx.operands) : nullptr;
        if (!orInst || orInst->op != MicroInstrOpcode::OpBinaryRegReg || !orOps ||
            orOps[2].opBits != MicroOpBits::B8 || orOps[3].microOp != MicroOp::Or)
            return false;
        const MicroReg firstBool  = orOps[0].reg;
        const MicroReg secondBool = orOps[1].reg;
        if (!firstBool.isInt() || !secondBool.isInt() || firstBool == secondBool ||
            firstBool == other || secondBool == other)
            return false;

        const MicroInstrRef secondSetRef = ctx.previousRef(orRef);
        const MicroInstr*   secondSet    = ctx.instruction(secondSetRef);
        const auto*         secondSetOps = secondSet ? secondSet->ops(*ctx.operands) : nullptr;
        const MicroInstrRef secondCmpRef = ctx.previousRef(secondSetRef);
        const MicroInstr*   secondCmp    = ctx.instruction(secondCmpRef);
        const auto*         secondCmpOps = secondCmp ? secondCmp->ops(*ctx.operands) : nullptr;
        const MicroInstrRef firstSetRef  = ctx.previousRef(secondCmpRef);
        const MicroInstr*   firstSet     = ctx.instruction(firstSetRef);
        const auto*         firstSetOps  = firstSet ? firstSet->ops(*ctx.operands) : nullptr;
        const MicroInstrRef firstCmpRef  = ctx.previousRef(firstSetRef);
        const MicroInstr*   firstCmp     = ctx.instruction(firstCmpRef);
        const auto*         firstCmpOps  = firstCmp ? firstCmp->ops(*ctx.operands) : nullptr;
        if (!firstSet || firstSet->op != MicroInstrOpcode::SetCondReg || !firstSetOps || firstSetOps[0].reg != firstBool ||
            !secondSet || secondSet->op != MicroInstrOpcode::SetCondReg || !secondSetOps || secondSetOps[0].reg != secondBool ||
            !firstCmp || firstCmp->op != MicroInstrOpcode::CmpRegReg || !firstCmpOps ||
            !secondCmp || secondCmp->op != MicroInstrOpcode::CmpRegReg || !secondCmpOps ||
            firstCmp->numOperands > Action::K_MAX_OPS || secondCmp->numOperands > Action::K_MAX_OPS)
            return false;

        if (regTouch(ctx, *firstCmp, result).use ||
            regTouch(ctx, *secondCmp, result).use ||
            regTouch(ctx, *secondCmp, firstBool).use ||
            regTouch(ctx, *initial, firstBool).use ||
            regTouch(ctx, *initial, secondBool).use)
            return false;
        if ((firstBool != result && !ctx.isRegDeadAfterCurrent(firstBool)) ||
            (secondBool != result && !ctx.isRegDeadAfterCurrent(secondBool)) ||
            !ctx.areCpuFlagsDeadAfter(ref))
            return false;

        MicroInstrOperand     firstSelectOps[4]  = {select[0], select[1], firstSetOps[1], select[3]};
        MicroInstrOperand     secondSelectOps[4] = {select[0], select[1], secondSetOps[1], select[3]};
        MicroInstr            selectProbe        = inst;
        MicroConformanceIssue issue;
        if (ctx.encoder->queryConformanceIssue(issue, selectProbe, firstSelectOps) ||
            ctx.encoder->queryConformanceIssue(issue, selectProbe, secondSelectOps) ||
            !ctx.claimAll({firstCmpRef, firstSetRef, secondCmpRef, secondSetRef, orRef, initialRef, ref}))
            return false;

        ctx.emitRewrite(firstCmpRef, initial->op, std::span{initialOps, initial->numOperands}, true);
        ctx.emitRewrite(firstSetRef, firstCmp->op, std::span{firstCmpOps, firstCmp->numOperands}, true);
        ctx.emitRewrite(secondCmpRef, inst.op, firstSelectOps, true);
        ctx.emitRewrite(secondSetRef, secondCmp->op, std::span{secondCmpOps, secondCmp->numOperands}, true);
        ctx.emitRewrite(orRef, inst.op, secondSelectOps, true);
        ctx.emitErase(initialRef);
        ctx.emitErase(ref);
        return true;
    }

    // A zero-extended byte/word shifted entirely within the low dword needs
    // no 64-bit shift. Keep flags out of the rewrite: SF/OF may differ.
    bool tryNarrowZeroExtendedShift(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref))
            return false;
        const auto* ops = inst.ops(*ctx.operands);
        if (!ops || !ops[0].reg.isInt() || ops[1].opBits != MicroOpBits::B64 ||
            ops[2].microOp != MicroOp::ShiftLeft || ops[3].hasWideImmediateValue() || ops[3].valueU64 >= 32)
            return false;
        const MicroInstrRef extRef = ctx.previousRef(ref);
        const MicroInstr*   ext    = ctx.instruction(extRef);
        if (!ext || ext->op != MicroInstrOpcode::LoadZeroExtRegReg)
            return false;
        const auto* extOps = ext->ops(*ctx.operands);
        if (!extOps || extOps[0].reg != ops[0].reg ||
            (extOps[2].opBits != MicroOpBits::B32 && extOps[2].opBits != MicroOpBits::B64) ||
            (extOps[3].opBits != MicroOpBits::B8 && extOps[3].opBits != MicroOpBits::B16) ||
            getNumBits(extOps[3].opBits) + ops[3].valueU64 > 32 ||
            !ctx.areCpuFlagsDeadAfter(ref) ||
            !ctx.claimAll({extRef, ref}))
            return false;
        MicroInstrOperand rewritten[4] = {ops[0], ops[1], ops[2], ops[3]};
        rewritten[1].opBits            = MicroOpBits::B32;
        ctx.emitRewrite(ref, inst.op, rewritten);
        return true;
    }

    // Move a zero initialization before the comparison whose flags feed the
    // following conditional move. This exposes XOR zeroing without changing
    // the selected value or letting XOR replace the comparison flags.
    bool tryClearZeroBeforeSelect(Context& ctx, const MicroInstrRef zeroRef, const MicroInstr& zeroInst)
    {
        if (ctx.isClaimed(zeroRef))
            return false;
        const auto* zero = zeroInst.ops(*ctx.operands);
        if (!zero || !zero[0].reg.isInt() || zero[2].hasWideImmediateValue() || zero[2].valueU64 != 0 ||
            (zero[1].opBits != MicroOpBits::B32 && zero[1].opBits != MicroOpBits::B64))
            return false;

        const MicroInstrRef cmpRef = ctx.previousRef(zeroRef);
        const MicroInstr*   cmp    = ctx.instruction(cmpRef);
        if (!cmp || !canMoveComparisonForSelect(*cmp, cmp->ops(*ctx.operands)))
            return false;
        if (regTouch(ctx, *cmp, zero[0].reg).any())
            return false;

        const MicroInstrRef selectRef = ctx.nextRef(zeroRef);
        const MicroInstr*   select    = ctx.instruction(selectRef);
        const auto*         selected  = select ? select->ops(*ctx.operands) : nullptr;
        if (!select || select->op != MicroInstrOpcode::LoadCondRegReg || !selected ||
            selected[0].reg != zero[0].reg || selected[3].opBits != zero[1].opBits)
            return false;

        MicroInstrOperand clear[2] = {};
        clear[0].reg               = zero[0].reg;
        clear[1].opBits            = zero[1].opBits;
        MicroInstr clearProbe;
        clearProbe.op          = MicroInstrOpcode::ClearReg;
        clearProbe.numOperands = 2;
        MicroConformanceIssue issue;
        if (ctx.encoder->queryConformanceIssue(issue, clearProbe, clear) ||
            !ctx.claimAll({cmpRef, zeroRef, selectRef}))
            return false;

        ctx.emitRewrite(cmpRef, clearProbe.op, clear);
        ctx.emitRewrite(zeroRef, cmp->op, std::span{cmp->ops(*ctx.operands), cmp->numOperands}, true);
        return true;
    }

    // Initialize a value-or-zero selection with XOR before its compare.
    // Postpone the old zero load until after CMOV so both registers retain
    // their original final values, even when it overwrites the input.
    bool tryInvertZeroSelect(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref))
            return false;
        const auto* copy = inst.ops(*ctx.operands);
        if (!copy || !copy[0].reg.isInt() || !copy[1].reg.isInt() || copy[0].reg == copy[1].reg ||
            ctx.isPrivateFrameBase(copy[0].reg) || (copy[2].opBits != MicroOpBits::B32 && copy[2].opBits != MicroOpBits::B64))
            return false;
        MicroInstrRef     cmpRef       = ctx.nextRef(ref);
        const MicroInstr* cmp          = ctx.instruction(cmpRef);
        bool              compareFirst = false;
        if (!cmp || !canMoveComparisonForSelect(*cmp, cmp->ops(*ctx.operands)))
        {
            cmpRef       = ctx.previousRef(ref);
            cmp          = ctx.instruction(cmpRef);
            compareFirst = true;
        }
        if (!cmp || !canMoveComparisonForSelect(*cmp, cmp->ops(*ctx.operands)))
            return false;
        if (regTouch(ctx, *cmp, copy[0].reg).use)
            return false;
        const MicroInstrRef zeroRef = ctx.nextRef(compareFirst ? ref : cmpRef);
        const MicroInstr*   zero    = ctx.instruction(zeroRef);
        if (!zero || zero->op != MicroInstrOpcode::LoadRegImm)
            return false;
        const auto* zeroOps = zero->ops(*ctx.operands);
        if (!zeroOps || !zeroOps[0].reg.isInt() || zeroOps[0].reg == copy[0].reg || zeroOps[2].hasWideImmediateValue() ||
            zeroOps[2].valueU64 != 0 || (zeroOps[1].opBits != MicroOpBits::B32 && zeroOps[1].opBits != MicroOpBits::B64))
            return false;
        const MicroInstrRef selectRef = ctx.nextRef(zeroRef);
        const MicroInstr*   select    = ctx.instruction(selectRef);
        if (!select || select->op != MicroInstrOpcode::LoadCondRegReg)
            return false;
        const auto* selectOps = select->ops(*ctx.operands);
        MicroCond   inverted;
        if (!selectOps || selectOps[0].reg != copy[0].reg || selectOps[1].reg != zeroOps[0].reg ||
            selectOps[3].opBits != copy[2].opBits || !MicroPassHelpers::invertCondition(inverted, selectOps[2].cpuCond) ||
            !ctx.claimAll({ref, cmpRef, zeroRef, selectRef}))
            return false;
        MicroInstrOperand clear[2] = {};
        clear[0].reg               = copy[0].reg;
        clear[1].opBits            = MicroOpBits::B32;
        MicroInstrOperand move[4]  = {selectOps[0], copy[1], selectOps[2], selectOps[3]};
        move[2].cpuCond            = inverted;
        if (compareFirst)
        {
            ctx.emitRewrite(cmpRef, MicroInstrOpcode::ClearReg, clear);
            ctx.emitRewrite(ref, cmp->op, std::span{cmp->ops(*ctx.operands), cmp->numOperands}, true);
        }
        else
            ctx.emitRewrite(ref, MicroInstrOpcode::ClearReg, clear);
        ctx.emitRewrite(zeroRef, select->op, move, true);
        ctx.emitRewrite(selectRef, zero->op, std::span{zeroOps, zero->numOperands});
        return true;
    }

    // A selected value copied back over its zero register can select directly
    // into that register. Keep the reverse copy until DCE proves it unnecessary.
    bool tryInvertResultZeroSelect(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst)
    {
        if (ctx.isClaimed(copyRef))
            return false;
        const auto* copy = copyInst.ops(*ctx.operands);
        if (!copy || !copy[0].reg.isInt() || !copy[1].reg.isInt() || copy[0].reg == copy[1].reg ||
            ctx.isPrivateFrameBase(copy[0].reg) || ctx.isPrivateFrameBase(copy[1].reg) ||
            (copy[2].opBits != MicroOpBits::B32 && copy[2].opBits != MicroOpBits::B64))
            return false;
        const MicroInstrRef selectRef = ctx.previousRef(copyRef);
        const MicroInstr*   select    = ctx.instruction(selectRef);
        if (!select || select->op != MicroInstrOpcode::LoadCondRegReg)
            return false;
        const auto* selectOps = select->ops(*ctx.operands);
        MicroCond   inverted;
        if (!selectOps || selectOps[0].reg != copy[1].reg || selectOps[1].reg != copy[0].reg ||
            selectOps[3].opBits != copy[2].opBits || !MicroPassHelpers::invertCondition(inverted, selectOps[2].cpuCond))
            return false;
        const MicroInstrRef zeroRef = ctx.previousRef(selectRef);
        const MicroInstr*   zero    = ctx.instruction(zeroRef);
        if (!zero || zero->op != MicroInstrOpcode::LoadRegImm)
            return false;
        const auto* zeroOps = zero->ops(*ctx.operands);
        if (!zeroOps || zeroOps[0].reg != copy[0].reg || zeroOps[2].hasWideImmediateValue() || zeroOps[2].valueU64 != 0 ||
            (zeroOps[1].opBits != MicroOpBits::B32 && zeroOps[1].opBits != MicroOpBits::B64))
            return false;
        const MicroInstrRef cmpRef = ctx.previousRef(zeroRef);
        const MicroInstr*   cmp    = ctx.instruction(cmpRef);
        if (!cmp || !canMoveComparisonForSelect(*cmp, cmp->ops(*ctx.operands)))
            return false;
        if (regTouch(ctx, *cmp, copy[0].reg).use)
            return false;
        if (!ctx.claimAll({cmpRef, zeroRef, selectRef, copyRef}))
            return false;
        MicroInstrOperand clear[2]         = {};
        clear[0].reg                       = copy[0].reg;
        clear[1].opBits                    = MicroOpBits::B32;
        MicroInstrOperand selected[4]      = {copy[0], copy[1], selectOps[2], copy[2]};
        selected[2].cpuCond                = inverted;
        const MicroInstrOperand reverse[3] = {copy[1], copy[0], copy[2]};
        ctx.emitRewrite(cmpRef, MicroInstrOpcode::ClearReg, clear);
        ctx.emitRewrite(zeroRef, cmp->op, std::span{cmp->ops(*ctx.operands), cmp->numOperands}, true);
        ctx.emitRewrite(selectRef, select->op, selected);
        ctx.emitRewrite(copyRef, copyInst.op, reverse);
        return true;
    }

    // When only SUB's flags reach a widened boolean, replace its copied
    // result with CMP and clear the boolean destination before that compare.
    bool tryFoldSubtractBoolean(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref))
            return false;
        const auto* result = inst.ops(*ctx.operands);
        if (!result || !result[0].reg.isInt() || result[0].reg != result[1].reg || result[3].opBits != MicroOpBits::B8 ||
            (result[2].opBits != MicroOpBits::B32 && result[2].opBits != MicroOpBits::B64) || ctx.isPrivateFrameBase(result[0].reg))
            return false;
        const MicroInstrRef setRef = ctx.previousRef(ref);
        const MicroInstr*   set    = ctx.instruction(setRef);
        if (!set || set->op != MicroInstrOpcode::SetCondReg)
            return false;
        const auto* setOps = set->ops(*ctx.operands);
        if (!setOps || setOps[0].reg != result[0].reg)
            return false;
        const MicroInstrRef subRef = ctx.previousRef(setRef);
        const MicroInstr*   sub    = ctx.instruction(subRef);
        if (!sub || sub->op != MicroInstrOpcode::OpBinaryRegReg)
            return false;
        const auto* subOps = sub->ops(*ctx.operands);
        if (!subOps || subOps[0].reg != result[0].reg || !subOps[1].reg.isInt() || subOps[3].microOp != MicroOp::Subtract ||
            (subOps[2].opBits != MicroOpBits::B32 && subOps[2].opBits != MicroOpBits::B64))
            return false;
        const MicroInstrRef copyRef = ctx.previousRef(subRef);
        const MicroInstr*   copy    = ctx.instruction(copyRef);
        if (!copy || copy->op != MicroInstrOpcode::LoadRegReg)
            return false;
        const auto* copyOps = copy->ops(*ctx.operands);
        if (!copyOps || copyOps[0].reg != result[0].reg || !copyOps[1].reg.isInt() || copyOps[1].reg == result[0].reg ||
            copyOps[2].opBits != subOps[2].opBits || !ctx.claimAll({copyRef, subRef, setRef, ref}))
            return false;
        MicroInstrOperand clear[2]   = {};
        clear[0].reg                 = result[0].reg;
        clear[1].opBits              = MicroOpBits::B32;
        MicroInstrOperand compare[3] = {copyOps[1], subOps[1], subOps[2]};
        if (compare[1].reg == result[0].reg)
            compare[1].reg = copyOps[1].reg;
        ctx.emitRewrite(copyRef, MicroInstrOpcode::ClearReg, clear);
        ctx.emitRewrite(subRef, MicroInstrOpcode::CmpRegReg, compare);
        ctx.emitErase(ref);
        return true;
    }

    // A SETcc is already a canonical boolean. Retesting it for zero can
    // select the original condition directly, or its inverse.
    bool tryFoldBooleanRetest(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        const auto* finalSet = inst.ops(*ctx.operands);
        if (!finalSet || !finalSet[0].reg.isInt() || ctx.isClaimed(ref))
            return false;
        const bool invert = finalSet[1].cpuCond == MicroCond::Equal || finalSet[1].cpuCond == MicroCond::Zero;
        if (!invert && finalSet[1].cpuCond != MicroCond::NotEqual && finalSet[1].cpuCond != MicroCond::NotZero)
            return false;

        const MicroInstrRef cmpRef = ctx.previousRef(ref);
        const MicroInstr*   cmp    = ctx.instruction(cmpRef);
        const auto*         cmpOps = cmp ? cmp->ops(*ctx.operands) : nullptr;
        if (!cmp || cmp->op != MicroInstrOpcode::CmpRegImm || !cmpOps || cmpOps[0].reg != finalSet[0].reg ||
            cmpOps[1].opBits != MicroOpBits::B8 || cmpOps[2].hasWideImmediateValue() || cmpOps[2].valueU64 != 0)
            return false;
        const MicroInstrRef firstRef = ctx.previousRef(cmpRef);
        const MicroInstr*   first    = ctx.instruction(firstRef);
        const auto*         firstOps = first ? first->ops(*ctx.operands) : nullptr;
        if (!first || first->op != MicroInstrOpcode::SetCondReg || !firstOps || firstOps[0].reg != finalSet[0].reg)
            return false;
        MicroCond condition = firstOps[1].cpuCond;
        if (invert && !MicroPassHelpers::invertCondition(condition, condition))
            return false;
        if (!ctx.areCpuFlagsDeadAfter(ref) || !ctx.claimAll({firstRef, cmpRef, ref}))
            return false;
        MicroInstrOperand replacement[2] = {firstOps[0], firstOps[1]};
        replacement[1].cpuCond           = condition;
        ctx.emitRewrite(firstRef, MicroInstrOpcode::SetCondReg, replacement);
        ctx.emitErase(cmpRef);
        ctx.emitErase(ref);
        return true;
    }

    // SETcc produces 0 or 1, so an 8-bit AND/OR/XOR of two SETcc values is
    // already a canonical boolean. A following SETNE only reproduces it.
    bool tryEraseBooleanRecanonicalization(Context& ctx, const MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref))
            return false;
        const auto* widened = inst.ops(*ctx.operands);
        if (!widened || widened[0].reg != widened[1].reg || widened[3].opBits != MicroOpBits::B8 ||
            (widened[2].opBits != MicroOpBits::B32 && widened[2].opBits != MicroOpBits::B64))
            return false;

        const MicroInstrRef canonicalRef = ctx.previousRef(ref);
        const MicroInstr*   canonical    = ctx.instruction(canonicalRef);
        const auto*         canonicalOps = canonical ? canonical->ops(*ctx.operands) : nullptr;
        if (!canonical || canonical->op != MicroInstrOpcode::SetCondReg || !canonicalOps ||
            canonicalOps[0].reg != widened[0].reg ||
            (canonicalOps[1].cpuCond != MicroCond::NotEqual && canonicalOps[1].cpuCond != MicroCond::NotZero))
            return false;

        const MicroInstrRef binaryRef = ctx.previousRef(canonicalRef);
        const MicroInstr*   binary    = ctx.instruction(binaryRef);
        const auto*         binaryOps = binary ? binary->ops(*ctx.operands) : nullptr;
        if (!binary || binary->op != MicroInstrOpcode::OpBinaryRegReg || !binaryOps ||
            binaryOps[0].reg != widened[0].reg || !binaryOps[1].reg.isInt() || binaryOps[2].opBits != MicroOpBits::B8 ||
            (binaryOps[3].microOp != MicroOp::And && binaryOps[3].microOp != MicroOp::Or && binaryOps[3].microOp != MicroOp::Xor))
            return false;

        const MicroInstrRef secondSetRef = ctx.previousRef(binaryRef);
        const MicroInstr*   secondSet    = ctx.instruction(secondSetRef);
        const auto*         secondOps    = secondSet ? secondSet->ops(*ctx.operands) : nullptr;
        if (!secondSet || secondSet->op != MicroInstrOpcode::SetCondReg || !secondOps ||
            secondOps[0].reg != binaryOps[1].reg)
            return false;
        const MicroInstrRef secondCompareRef = ctx.previousRef(secondSetRef);
        const MicroInstr*   secondCompare    = ctx.instruction(secondCompareRef);
        if (!secondCompare ||
            (secondCompare->op != MicroInstrOpcode::CmpRegReg && secondCompare->op != MicroInstrOpcode::CmpRegImm &&
             secondCompare->op != MicroInstrOpcode::TestRegReg && secondCompare->op != MicroInstrOpcode::TestRegImm))
            return false;
        const MicroInstrRef firstSetRef = ctx.previousRef(secondCompareRef);
        const MicroInstr*   firstSet    = ctx.instruction(firstSetRef);
        const auto*         firstOps    = firstSet ? firstSet->ops(*ctx.operands) : nullptr;
        if (!firstSet || firstSet->op != MicroInstrOpcode::SetCondReg || !firstOps ||
            firstOps[0].reg != binaryOps[0].reg || !ctx.claimAll({canonicalRef, ref}))
            return false;

        ctx.emitErase(canonicalRef);
        return true;
    }

    // Fold zero-extend; compare; SETcc; zero-extend into a narrow compare
    // with a pre-cleared boolean destination. Unsigned/equality conditions
    // survive narrowing when the immediate fits the source width.
    bool tryFoldZeroExtendedBooleanCompare(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref))
            return false;
        const auto* result = inst.ops(*ctx.operands);
        if (!result || !result[0].reg.isInt() || result[0].reg != result[1].reg || result[3].opBits != MicroOpBits::B8 ||
            (result[2].opBits != MicroOpBits::B32 && result[2].opBits != MicroOpBits::B64) || ctx.isPrivateFrameBase(result[0].reg))
            return false;
        const MicroInstrRef setRef = ctx.previousRef(ref);
        const MicroInstr*   set    = ctx.instruction(setRef);
        if (!set || set->op != MicroInstrOpcode::SetCondReg)
            return false;
        const auto* setOps = set->ops(*ctx.operands);
        if (!setOps || setOps[0].reg != result[0].reg)
            return false;
        switch (setOps[1].cpuCond)
        {
            case MicroCond::Equal:
            case MicroCond::NotEqual:
            case MicroCond::Zero:
            case MicroCond::NotZero:
            case MicroCond::Above:
            case MicroCond::AboveOrEqual:
            case MicroCond::Below:
            case MicroCond::BelowOrEqual:
            case MicroCond::NotAbove:
                break;
            default:
                return false;
        }
        const MicroInstrRef cmpRef = ctx.previousRef(setRef);
        const MicroInstr*   cmp    = ctx.instruction(cmpRef);
        if (!cmp || cmp->op != MicroInstrOpcode::CmpRegImm)
            return false;
        const auto* cmpOps = cmp->ops(*ctx.operands);
        if (!cmpOps || cmpOps[0].reg != result[0].reg || cmpOps[2].hasWideImmediateValue())
            return false;
        const MicroInstrRef sourceRef = ctx.previousRef(cmpRef);
        const MicroInstr*   source    = ctx.instruction(sourceRef);
        if (!source || source->op != MicroInstrOpcode::LoadZeroExtRegReg)
            return false;
        const auto* sourceOps = source->ops(*ctx.operands);
        if (!sourceOps || sourceOps[0].reg != result[0].reg || !sourceOps[1].reg.isInt() || sourceOps[1].reg == result[0].reg ||
            (sourceOps[2].opBits != MicroOpBits::B32 && sourceOps[2].opBits != MicroOpBits::B64) ||
            (sourceOps[3].opBits != MicroOpBits::B8 && sourceOps[3].opBits != MicroOpBits::B16) ||
            getNumBits(cmpOps[1].opBits) < getNumBits(sourceOps[3].opBits) ||
            cmpOps[2].valueU64 > getBitsMask(sourceOps[3].opBits) ||
            !ctx.areCpuFlagsDeadAfter(ref) ||
            !ctx.claimAll({sourceRef, cmpRef, setRef, ref}))
            return false;
        MicroInstrOperand clear[2]  = {};
        clear[0].reg                = result[0].reg;
        clear[1].opBits             = MicroOpBits::B32;
        MicroInstrOperand narrow[3] = {cmpOps[0], cmpOps[1], cmpOps[2]};
        narrow[0].reg               = sourceOps[1].reg;
        narrow[1].opBits            = sourceOps[3].opBits;
        ctx.emitRewrite(sourceRef, MicroInstrOpcode::ClearReg, clear);
        ctx.emitRewrite(cmpRef, cmp->op, narrow);
        ctx.emitErase(ref);
        return true;
    }

    // The legacy high-byte registers can replace a shift plus byte extraction.
    // Ask the encoder before forming one: a REX prefix makes them unavailable.
    bool tryExtractHighByte(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        const auto* ext = inst.ops(*ctx.operands);
        if (!ext || !ctx.encoder || ext[3].opBits != MicroOpBits::B8 ||
            (ext[2].opBits != MicroOpBits::B32 && ext[2].opBits != MicroOpBits::B64) ||
            ctx.isPrivateFrameBase(ext[0].reg) || ctx.isPrivateFrameBase(ext[1].reg) ||
            !ctx.encoder->supportsHighByteExtract(ext[0].reg, ext[1].reg))
            return false;
        const MicroInstrRef shiftRef = ctx.previousRef(ref);
        const MicroInstr*   shift    = ctx.instruction(shiftRef);
        if (!shift || shift->op != MicroInstrOpcode::OpBinaryRegImm)
            return false;
        const auto* ops = shift->ops(*ctx.operands);
        if (!ops || ops[0].reg != ext[1].reg ||
            (ops[1].opBits != MicroOpBits::B32 && ops[1].opBits != MicroOpBits::B64) ||
            (ops[2].microOp != MicroOp::ShiftRight && ops[2].microOp != MicroOp::ShiftArithmeticRight) || ops[3].hasWideImmediateValue() || ops[3].valueU64 != 8 ||
            (ext[0].reg != ext[1].reg && !ctx.isRegDeadAfterCurrent(ext[1].reg)) ||
            !ctx.areCpuFlagsDeadAfter(ref) ||
            !ctx.claimAll({shiftRef, ref}))
            return false;
        const MicroInstrOperand extract[3] = {ext[0], ext[1], ext[2]};
        ctx.emitRewrite(ref, MicroInstrOpcode::LoadHighByteRegReg, extract);
        ctx.emitErase(shiftRef);
        return true;
    }

    // If only a low byte/word of a logical right shift survives, perform the
    // shift in 32 bits when all bits contributing to that slice are below bit 32.
    bool tryNarrowTruncatedRightShift(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        const auto* ext = inst.ops(*ctx.operands);
        if (!ext || !ext[0].reg.isInt() || !ext[1].reg.isInt() ||
            (ext[2].opBits != MicroOpBits::B32 && ext[2].opBits != MicroOpBits::B64) ||
            (ext[3].opBits != MicroOpBits::B8 && ext[3].opBits != MicroOpBits::B16))
            return false;
        const MicroInstrRef shiftRef = ctx.previousRef(ref);
        const MicroInstr*   shift    = ctx.instruction(shiftRef);
        if (!shift || shift->op != MicroInstrOpcode::OpBinaryRegImm)
            return false;
        const auto* ops = shift->ops(*ctx.operands);
        if (!ops || ops[0].reg != ext[1].reg || ops[1].opBits != MicroOpBits::B64 ||
            ops[2].microOp != MicroOp::ShiftRight || ops[3].hasWideImmediateValue() ||
            ops[3].valueU64 == 0 || ops[3].valueU64 >= 32 || ops[3].valueU64 + getNumBits(ext[3].opBits) > 32 ||
            ctx.isPrivateFrameBase(ops[0].reg) ||
            (ext[0].reg != ext[1].reg && !ctx.isRegDeadAfterCurrent(ext[1].reg)) ||
            !ctx.areCpuFlagsDeadAfter(ref) ||
            !ctx.claimAll({shiftRef, ref}))
            return false;
        MicroInstrOperand narrowed[4] = {ops[0], ops[1], ops[2], ops[3]};
        narrowed[1].opBits            = MicroOpBits::B32;
        ctx.emitRewrite(shiftRef, shift->op, narrowed);
        return true;
    }

    // A signed comparison against zero exposes the sign bit directly. Keep
    // the original full-width source and define every result bit with a shift.
    bool tryExtractSignBoolean(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        const auto* ext = inst.ops(*ctx.operands);
        if (!ext || !ext[0].reg.isInt() || ext[0].reg != ext[1].reg ||
            ext[3].opBits != MicroOpBits::B8 ||
            (ext[2].opBits != MicroOpBits::B32 && ext[2].opBits != MicroOpBits::B64) ||
            ctx.isPrivateFrameBase(ext[0].reg))
            return false;
        const MicroInstrRef setRef = ctx.previousRef(ref);
        const MicroInstr*   set    = ctx.instruction(setRef);
        if (!set || set->op != MicroInstrOpcode::SetCondReg)
            return false;
        const auto* setOps = set->ops(*ctx.operands);
        if (!setOps || setOps[0].reg != ext[0].reg)
            return false;
        const MicroCond condition = setOps[1].cpuCond;
        if (condition != MicroCond::Less && condition != MicroCond::Sign)
            return false;
        const MicroInstrRef cmpRef = ctx.previousRef(setRef);
        const MicroInstr*   cmp    = ctx.instruction(cmpRef);
        if (!cmp || cmp->op != MicroInstrOpcode::CmpRegImm)
            return false;
        const auto* cmpOps = cmp->ops(*ctx.operands);
        if (!cmpOps || !cmpOps[0].reg.isInt() || cmpOps[2].hasWideImmediateValue() || cmpOps[2].valueU64 != 0 ||
            (cmpOps[1].opBits != MicroOpBits::B32 && cmpOps[1].opBits != MicroOpBits::B64) ||
            !ctx.areCpuFlagsDeadAfter(ref) ||
            !ctx.claimAll({cmpRef, setRef, ref}))
            return false;
        MicroInstrOperand copy[3] = {};
        copy[0].reg               = ext[0].reg;
        copy[1].reg               = cmpOps[0].reg;
        copy[2].opBits            = cmpOps[1].opBits;
        ctx.emitRewrite(cmpRef, MicroInstrOpcode::LoadRegReg, copy);
        MicroInstrOperand shift[4] = {};
        shift[0].reg               = ext[0].reg;
        shift[1].opBits            = cmpOps[1].opBits;
        shift[2].microOp           = MicroOp::ShiftRight;
        shift[3].valueU64          = getNumBits(cmpOps[1].opBits) - 1;
        ctx.emitRewrite(setRef, MicroInstrOpcode::OpBinaryRegImm, shift, true);
        ctx.emitErase(ref);
        return true;
    }

    // Zero the full result before its flag producer instead of extending
    // SETcc's byte afterward. The producer must not read that result register.
    bool tryClearBeforeSetCondition(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref))
            return false;
        const auto* ext = inst.ops(*ctx.operands);
        if (!ext || !ext[0].reg.isInt() || ext[0].reg != ext[1].reg ||
            ext[3].opBits != MicroOpBits::B8 ||
            (ext[2].opBits != MicroOpBits::B32 && ext[2].opBits != MicroOpBits::B64) ||
            ctx.isPrivateFrameBase(ext[0].reg))
            return false;
        const MicroInstrRef setRef = ctx.previousRef(ref);
        const MicroInstr*   set    = ctx.instruction(setRef);
        if (!set || set->op != MicroInstrOpcode::SetCondReg)
            return false;
        const auto* setOps = set->ops(*ctx.operands);
        if (!setOps || setOps[0].reg != ext[0].reg)
            return false;
        const MicroInstrRef cmpRef = ctx.previousRef(setRef);
        const MicroInstr*   cmp    = ctx.instruction(cmpRef);
        if (!cmp)
            return false;
        const auto* cmpOps = cmp->ops(*ctx.operands);
        if (!cmpOps || !cmpOps[0].reg.isInt())
            return false;

        // Register allocation can coalesce the compare source with the SETcc
        // result and leave a copy immediately before an indexed comparison:
        //
        //     copy result, source
        //     cmp  [base + index*scale], result
        //     setcc result
        //     movzx result, result.byte
        //
        // Restore the original compare source so the copy's slot can clear the
        // result before CMP. This is the same three-instruction boolean idiom as
        // the generic case below, despite the post-RA coalescing.
        if (cmp->op == MicroInstrOpcode::CmpAmcReg && cmpOps[2].reg == ext[0].reg &&
            cmpOps[0].reg != ext[0].reg && cmpOps[1].reg != ext[0].reg)
        {
            const MicroInstrRef copyRef = ctx.previousRef(cmpRef);
            const MicroInstr*   copy    = ctx.instruction(copyRef);
            const auto*         copyOps = copy && copy->op == MicroInstrOpcode::LoadRegReg ? copy->ops(*ctx.operands) : nullptr;
            if (copyOps && copyOps[0].reg == ext[0].reg && copyOps[1].reg.isInt() && copyOps[1].reg != ext[0].reg &&
                copyOps[2].opBits == cmpOps[4].opBits && !ctx.isPrivateFrameBase(copyOps[1].reg) &&
                ctx.claimAll({copyRef, cmpRef, setRef, ref}))
            {
                MicroInstrOperand clear[2]   = {};
                clear[0].reg                 = ext[0].reg;
                clear[1].opBits              = MicroOpBits::B32;
                MicroInstrOperand compare[7] = {cmpOps[0], cmpOps[1], cmpOps[2], cmpOps[3], cmpOps[4], cmpOps[5], cmpOps[6]};
                compare[2].reg               = copyOps[1].reg;
                ctx.emitRewrite(copyRef, MicroInstrOpcode::ClearReg, clear);
                ctx.emitRewrite(cmpRef, cmp->op, compare, true);
                ctx.emitErase(ref);
                return true;
            }
        }

        if (MicroInstr::isCompareOrTest(cmp->op))
        {
            if (!canMoveComparisonForSelect(*cmp, cmpOps))
                return false;
        }
        else
        {
            // These integer ALU producers overwrite the incoming flags and
            // read their destination, so the use check also protects its result.
            MicroReg    resultReg;
            MicroOpBits resultBits;
            if (!flagSettingResultDef(*cmp, cmpOps, resultReg, resultBits))
                return false;
        }
        if (regTouch(ctx, *cmp, ext[0].reg).use)
            return false;
        if (!ctx.claimAll({cmpRef, setRef, ref}))
            return false;
        MicroInstrOperand clear[2] = {};
        clear[0].reg               = ext[0].reg;
        clear[1].opBits            = MicroOpBits::B32;
        ctx.emitRewrite(cmpRef, MicroInstrOpcode::ClearReg, clear);
        ctx.emitRewrite(setRef, cmp->op, std::span{cmpOps, cmp->numOperands}, true);
        ctx.emitRewrite(ref, set->op, std::span{setOps, set->numOperands});
        return true;
    }

    bool tryUseTestForDeadMask(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (ctx.isClaimed(ref))
            return false;
        const auto* ops = inst.ops(*ctx.operands);
        if (!ops || !ops[0].reg.isInt() ||
            ctx.isPrivateFrameBase(ops[0].reg) || !ctx.isRegDeadAfterCurrent(ops[0].reg))
            return false;

        if (inst.op == MicroInstrOpcode::OpBinaryRegReg)
        {
            if (ops[3].microOp != MicroOp::And || !ops[1].reg.isInt() ||
                ops[1].reg == ops[0].reg || ctx.isPrivateFrameBase(ops[1].reg) ||
                (ops[2].opBits != MicroOpBits::B8 && ops[2].opBits != MicroOpBits::B16 &&
                 ops[2].opBits != MicroOpBits::B32 && ops[2].opBits != MicroOpBits::B64))
                return false;
            MicroInstrOperand test[3] = {ops[0], ops[1], ops[2]};
            MicroInstr        probe   = inst;
            probe.op                  = MicroInstrOpcode::TestRegReg;
            probe.numOperands         = 3;
            MicroConformanceIssue issue;
            if ((ctx.encoder && ctx.encoder->queryConformanceIssue(issue, probe, test)) || !ctx.claimAll({ref}))
                return false;
            ctx.emitRewrite(ref, probe.op, test);
            return true;
        }

        if (ops[2].microOp != MicroOp::And ||
            (ops[1].opBits != MicroOpBits::B8 && ops[1].opBits != MicroOpBits::B16 &&
             ops[1].opBits != MicroOpBits::B32 && ops[1].opBits != MicroOpBits::B64) ||
            ops[3].hasWideImmediateValue())
            return false;

        // AND and TEST set the same flags, and no result value survives the mask.
        // A small mask with bit 7 clear can still use the shorter byte TEST.
        MicroInstrOperand test[3] = {};
        test[0]                   = ops[0];
        test[1].opBits            = (ops[1].opBits == MicroOpBits::B32 || ops[1].opBits == MicroOpBits::B64) && ops[3].valueU64 <= 0x7F ? MicroOpBits::B8 : ops[1].opBits;
        test[2]                   = ops[3];
        MicroInstr probe          = inst;
        probe.op                  = MicroInstrOpcode::TestRegImm;
        probe.numOperands         = 3;
        MicroConformanceIssue issue;
        if ((ctx.encoder && ctx.encoder->queryConformanceIssue(issue, probe, test)) || !ctx.claimAll({ref}))
            return false;
        ctx.emitRewrite(ref, probe.op, test);
        return true;
    }

    bool tryEraseDeadCompare(Context& ctx, MicroInstrRef ref, const MicroInstr& inst)
    {
        if (!MicroInstr::isCompareOrTest(inst.op))
            return false;

        auto scanIt = MicroStorage::Iterator{ctx.storage, ref};
        ++scanIt;
        for (; scanIt.current.isValid(); ++scanIt)
        {
            const MicroInstrRef scanRef  = scanIt.current;
            const MicroInstr*   scanInst = &*scanIt;
            if (!scanInst)
                return false;

            const MicroInstrOperand* scanOps = scanInst->ops(*ctx.operands);
            if (isTriviallyErasableNoEffect(*scanInst, scanOps))
                continue;

            if (MicroPassHelpers::instructionActuallyUsesCpuFlags(*scanInst, scanOps))
            {
                if (isRedundantFallthroughJumpToNextLabel(ctx, scanRef, *scanInst, scanOps))
                    continue;

                return false;
            }

            const MicroInstrDef& info = MicroInstr::info(scanInst->op);
            if (info.flags.has(MicroInstrFlagsE::JumpInstruction) && (!ctx.builder || !MicroPassHelpers::areCpuFlagsDeadAfterInCfg(*ctx.builder, scanRef)))
                return false;
            if (MicroPassHelpers::instructionOverwritesCpuFlags(*scanInst, scanOps) ||
                info.flags.has(MicroInstrFlagsE::IsCallInstruction) ||
                info.flags.has(MicroInstrFlagsE::TerminatorInstruction) ||
                info.flags.has(MicroInstrFlagsE::JumpInstruction))
            {
                if (!ctx.claimAll({ref}))
                    return false;

                ctx.emitErase(ref);
                return true;
            }
        }

        if (!ctx.claimAll({ref}))
            return false;

        ctx.emitErase(ref);
        return true;
    }
}

SWC_END_NAMESPACE();
