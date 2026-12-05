#include "pch.h"
#include "Backend/Micro/Passes/Pass.StackAdjustNormalize.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroStorage.h"
#include "Support/Core/PointerSet.h"
#include "Support/Report/Assert.h"

// Stack adjustment normalization.
//
// During lowering each scope produces its own `sub rsp, N` / `add rsp, N`
// pair around stack-passed arguments and locals. The result is a sequence of
// nested adjustments whose maximum depth equals the function's true frame
// size. This pass replaces all of them with a single sub at entry and a
// matching add before each Ret, so the stack pointer holds the function-wide
// frame for the entire body.
//
// Pipeline:
//
//   analyzeFunctionStackAdjustments  : symbolically execute SP, recording
//                                      the depth at every instruction, the
//                                      list of inline sub/add SP sites, and
//                                      maximum depth reached, and the depth
//                                      at every call. A call below the frame
//                                      depth prevents normalization when its
//                                      stack arguments would move; one whose
//                                      reservation is only shadow space and
//                                      alignment padding may sit lower, by a
//                                      multiple of the stack alignment.
//
//   validateOffsetRebase             : dry-run rewrite; checks that no
//                                      [sp + off] reference would overflow
//                                      and that stack-pointer copies use
//                                      the full pointer width.
//
//   applyOffsetRebase                : rebase every [sp + off] / amc-form
//                                      offset to the new SP origin and
//                                      replace `mov reg, sp` copies with
//                                      a single rebased address definition.
//
//   final fix-up                     : drop the original sub/add SP sites
//                                      and emit one sub at function entry
//                                      plus one add before each Ret.
//
// The 2-phase validate-then-mutate split is intentional: the analysis is
// cheap, the mutation is destructive, and bailing out cleanly when the
// rebase isn't safe lets the function keep its original adjustments.

SWC_BEGIN_NAMESPACE();

namespace
{
    struct StackAdjustInfo
    {
        MicroOp  op     = MicroOp::Add;
        uint64_t amount = 0;
    };

    using InstructionDepth = MicroStackAdjustNormalizePass::InstructionDepth;
    using AnalyzeResult    = MicroStackAdjustNormalizePass::AnalyzeResult;

    bool tryParseStackAdjust(const MicroInstr& inst, const MicroInstrOperand* ops, MicroReg stackPointer, StackAdjustInfo& outInfo)
    {
        outInfo = {};
        if (!ops || inst.op != MicroInstrOpcode::OpBinaryRegImm)
            return false;
        if (ops[0].reg != stackPointer || ops[1].opBits != MicroOpBits::B64)
            return false;
        if (ops[2].microOp != MicroOp::Subtract && ops[2].microOp != MicroOp::Add)
            return false;

        if (ops[3].hasWideImmediateValue() && !ops[3].wideImmediateValue().fit64())
            return false;

        const uint64_t amount = ops[3].valueU64;
        if (!amount)
            return false;

        outInfo.op     = ops[2].microOp;
        outInfo.amount = amount;
        return true;
    }

    bool tryGetJumpTargetLabelId(const MicroInstr& inst, const MicroInstrOperand* ops, uint32_t& outLabelId)
    {
        outLabelId = 0;
        if (!ops)
            return false;
        if (inst.op != MicroInstrOpcode::JumpCond && inst.op != MicroInstrOpcode::JumpCondImm)
            return false;
        if (ops[2].valueU64 > std::numeric_limits<uint32_t>::max())
            return false;

        outLabelId = static_cast<uint32_t>(ops[2].valueU64);
        return true;
    }

    // Records the SP depth observed at the source side of a forward jump.
    // If the same label is reached from multiple sites at different depths
    // we leave the first observation untouched: such control flow already
    // disqualifies the function from normalization (validateOffsetRebase
    // will see the inconsistency through the per-instruction depths).
    void mergeLabelDepth(FlatKeyMap<uint64_t>& labelDepthById, uint32_t labelId, uint64_t depth)
    {
        labelDepthById.emplace(labelId, depth);
    }

    bool tryAddOffset(uint64_t& value, uint64_t delta, bool apply)
    {
        if (!delta)
            return true;
        if (value > std::numeric_limits<uint64_t>::max() - delta)
            return false;
        if (apply)
            value += delta;
        return true;
    }

    bool rebaseInstructionStackOffsets(const MicroInstr& inst, MicroInstrOperand* ops, MicroReg stackPointer, uint64_t delta, bool apply)
    {
        if (!ops || !delta)
            return true;

        const MicroInstrDef& info = MicroInstr::info(inst.op);
        if (info.flags.has(MicroInstrFlagsE::HasMemBaseOffsetOperands))
        {
            if (info.memBaseOperandIndex < inst.numOperands && info.memOffsetOperandIndex < inst.numOperands && ops[info.memBaseOperandIndex].reg == stackPointer)
            {
                if (!tryAddOffset(ops[info.memOffsetOperandIndex].valueU64, delta, apply))
                    return false;
            }
        }

        uint8_t amcBaseIndex = 0;
        switch (inst.op)
        {
            case MicroInstrOpcode::LoadAmcRegMem:
            case MicroInstrOpcode::LoadAddrAmcRegMem:
            case MicroInstrOpcode::VecUnaryAmcRegMem:
            case MicroInstrOpcode::VecInsertHigh64Amc:
                amcBaseIndex = 1;
                break;

            case MicroInstrOpcode::LoadAmcMemReg:
            case MicroInstrOpcode::LoadAmcMemImm:
                amcBaseIndex = 0;
                break;

            default:
                return true;
        }

        if (ops[amcBaseIndex].reg != stackPointer)
            return true;
        return tryAddOffset(ops[6].valueU64, delta, apply);
    }

    bool parseStackPointerCopyForRebase(const MicroInstr& inst, const MicroInstrOperand* ops, MicroReg stackPointer, MicroReg& outDstReg)
    {
        outDstReg = MicroReg::invalid();

        if (!ops || inst.op != MicroInstrOpcode::LoadRegReg)
            return true;
        if (ops[1].reg != stackPointer)
            return true;
        if (ops[0].reg == stackPointer)
            return true;
        if (ops[2].opBits != MicroOpBits::B64)
            return false;

        outDstReg = ops[0].reg;
        return true;
    }

    // Plain calls find their outgoing area at the stack pointer of the call. The
    // aligned form copies that area inside the encoded instruction, and a tail
    // call leaves through the caller's own frame, so neither may move.
    bool canMoveCallFrame(MicroInstrOpcode op)
    {
        return op == MicroInstrOpcode::CallLocal || op == MicroInstrOpcode::CallExtern || op == MicroInstrOpcode::CallIndirect;
    }

    // Whether an instruction between a call's reservation and the call keeps that
    // reservation free of arguments. Stack arguments and register home slots are
    // written through the stack pointer, or a copy of it, after the subtract; a
    // label or a jump would let another path reach the call.
    bool keepsPaddingOnlyFrame(const MicroPassContext& context, const MicroInstr& inst, MicroReg stackPointer)
    {
        if (inst.op == MicroInstrOpcode::Label || inst.op == MicroInstrOpcode::Push || inst.op == MicroInstrOpcode::Pop)
            return false;
        if (MicroInstr::info(inst.op).flags.has(MicroInstrFlagsE::TerminatorInstruction))
            return false;

        const MicroInstrUseDef useDef = inst.collectUseDef(*context.operands, context.encoder);
        return !std::ranges::contains(useDef.uses, stackPointer) && !std::ranges::contains(useDef.defs, stackPointer);
    }

    bool analyzeFunctionStackAdjustments(const MicroPassContext& context, const CallConv& conv, AnalyzeResult& outResult)
    {
        SWC_ASSERT(context.instructions);
        SWC_ASSERT(context.operands);

        outResult.instructionDepths.clear();
        outResult.stackAdjustRefs.clear();
        outResult.callDepths.clear();
        outResult.frameSize = 0;
        outResult.instructionDepths.reserve(context.instructions->count());

        FlatKeyMap<uint64_t> labelDepthById;

        uint64_t depth = 0;
        // True from a stack subtract until something could place data in the area it reserved.
        bool paddingOnlyFrame = false;
        for (auto it = context.instructions->view().begin(), endIt = context.instructions->view().end(); it != endIt; ++it)
        {
            const MicroInstrOpcode   op       = it->op;
            const bool               needsOps = op == MicroInstrOpcode::Label || op == MicroInstrOpcode::OpBinaryRegImm || op == MicroInstrOpcode::JumpCond || op == MicroInstrOpcode::JumpCondImm;
            const MicroInstrOperand* ops      = needsOps ? it->ops(*context.operands) : nullptr;

            if (it->op == MicroInstrOpcode::Label && ops && ops[0].valueU64 <= std::numeric_limits<uint32_t>::max())
            {
                const uint32_t labelId = static_cast<uint32_t>(ops[0].valueU64);
                if (const uint64_t* labelDepth = labelDepthById.find(labelId))
                    depth = *labelDepth;
            }

            outResult.instructionDepths.push_back({it.current, depth});
            outResult.frameSize = std::max(outResult.frameSize, depth);

            StackAdjustInfo adjustInfo;
            const bool      isStackAdjust = tryParseStackAdjust(*it, ops, conv.stackPointer, adjustInfo);
            if (MicroInstr::info(it->op).flags.has(MicroInstrFlagsE::IsCallInstruction))
            {
                outResult.callDepths.push_back({.depth = depth, .paddingOnlyFrame = paddingOnlyFrame && canMoveCallFrame(it->op)});
                paddingOnlyFrame = false;
            }
            else if (!isStackAdjust && paddingOnlyFrame)
            {
                paddingOnlyFrame = keepsPaddingOnlyFrame(context, *it, conv.stackPointer);
            }

            if (isStackAdjust)
            {
                paddingOnlyFrame = adjustInfo.op == MicroOp::Subtract;

                if (outResult.stackAdjustRefs.empty())
                    outResult.stackAdjustRefs.reserve(context.instructions->count() / 4 + 1);
                outResult.stackAdjustRefs.push_back(it.current);
                if (adjustInfo.op == MicroOp::Subtract)
                {
                    if (depth > std::numeric_limits<uint64_t>::max() - adjustInfo.amount)
                        return false;

                    depth += adjustInfo.amount;
                    outResult.frameSize = std::max(outResult.frameSize, depth);
                }
                else
                {
                    if (depth < adjustInfo.amount)
                        return false;

                    depth -= adjustInfo.amount;
                }
            }

            uint32_t jumpLabelId = 0;
            if (tryGetJumpTargetLabelId(*it, ops, jumpLabelId))
                mergeLabelDepth(labelDepthById, jumpLabelId, depth);
        }

        return true;
    }

    bool validateOffsetRebase(const MicroPassContext& context, const AnalyzeResult& analysisResult, const CallConv& conv)
    {
        SWC_ASSERT(context.instructions);
        SWC_ASSERT(context.operands);

        for (size_t index = 0; index < analysisResult.instructionDepths.size(); ++index)
        {
            const InstructionDepth& entry = analysisResult.instructionDepths[index];
            if (analysisResult.frameSize < entry.depth)
                return false;

            const uint64_t delta = analysisResult.frameSize - entry.depth;
            if (!delta)
                continue;

            const MicroInstr&  inst = *context.instructions->ptr(entry.instRef);
            MicroInstrOperand* ops  = inst.ops(*context.operands);
            if (!rebaseInstructionStackOffsets(inst, ops, conv.stackPointer, delta, false))
                return false;

            MicroReg copiedStackReg = MicroReg::invalid();
            if (!parseStackPointerCopyForRebase(inst, ops, conv.stackPointer, copiedStackReg))
                return false;
        }

        return true;
    }

    void applyOffsetRebase(MicroPassContext& context, const AnalyzeResult& analysisResult, const CallConv& conv)
    {
        SWC_ASSERT(context.instructions);
        SWC_ASSERT(context.operands);

        // Use the original depths throughout the rewrite.
        for (size_t index = 0; index < analysisResult.instructionDepths.size(); ++index)
        {
            const InstructionDepth& entry = analysisResult.instructionDepths[index];
            if (analysisResult.frameSize < entry.depth)
                continue;

            const uint64_t delta = analysisResult.frameSize - entry.depth;
            if (!delta)
                continue;

            const MicroInstr&  inst = *context.instructions->ptr(entry.instRef);
            MicroInstrOperand* ops  = inst.ops(*context.operands);
            SWC_ASSERT(rebaseInstructionStackOffsets(inst, ops, conv.stackPointer, delta, true));

            MicroReg   copiedStackReg = MicroReg::invalid();
            const bool parseOk        = parseStackPointerCopyForRebase(inst, ops, conv.stackPointer, copiedStackReg);
            SWC_ASSERT(parseOk);
            if (!parseOk)
                continue;
            if (!copiedStackReg.isValid())
                continue;

            // The call frames now sit below the locals: frame compaction needs the base
            // displacement even after the base definition is gone.
            if (copiedStackReg == context.debugStackBaseVirtualReg)
                context.localStackBaseSpOffset = delta;

            // Keep the frame base a single definition. A compensating add would
            // invalidate the sanitizer's local extents and clobber live flags.
            MicroInstrOperand addressOps[4];
            addressOps[0].reg      = copiedStackReg;
            addressOps[1].reg      = conv.stackPointer;
            addressOps[2].opBits   = MicroOpBits::B64;
            addressOps[3].valueU64 = delta;
            MicroInstr* rewritten  = context.instructions->ptr(entry.instRef);
            rewritten->op          = MicroInstrOpcode::LoadAddrRegMem;
            rewritten->opsRef      = context.operands->append(addressOps);
            rewritten->numOperands = 4;
        }
    }
}

Result MicroStackAdjustNormalizePass::run(MicroPassContext& context)
{
    SWC_ASSERT(context.instructions);
    SWC_ASSERT(context.operands);

    const CallConv& conv = CallConv::get(context.callConvKind);

    AnalyzeResult& analysisResult = analysisResult_;
    if (!analyzeFunctionStackAdjustments(context, conv, analysisResult))
        return Result::Continue;
    if (analysisResult.stackAdjustRefs.empty())
        return Result::Continue;
    if (!analysisResult.frameSize)
        return Result::Continue;
    // Outgoing call frames are interpreted relative to the call-time stack pointer.
    // If we hoist a smaller call frame to a larger function-wide frame, stack-passed
    // arguments would move to the wrong ABI slots. A call that reserved only shadow
    // space and alignment padding reads nothing there, so it may run lower as long
    // as its stack pointer keeps the alignment it had. The area it then exposes to
    // the callee lies below its original stack pointer, where nothing is live.
    const uint64_t stackAlignment = conv.stackAlignment ? conv.stackAlignment : 16;
    for (const CallDepth& call : analysisResult.callDepths)
    {
        if (call.depth == analysisResult.frameSize)
            continue;
        if (!call.paddingOnlyFrame || (analysisResult.frameSize - call.depth) % stackAlignment)
            return Result::Continue;
    }

    if (!validateOffsetRebase(context, analysisResult, conv))
        return Result::Continue;

    applyOffsetRebase(context, analysisResult, conv);

    for (const MicroInstrRef adjustRef : analysisResult.stackAdjustRefs)
        context.instructions->erase(adjustRef);

    const auto beginIt = context.instructions->view().begin();
    const auto endIt   = context.instructions->view().end();
    if (beginIt == endIt)
        return Result::Continue;

    MicroInstrOperand stackAdjustOps[4];
    stackAdjustOps[0].reg      = conv.stackPointer;
    stackAdjustOps[1].opBits   = MicroOpBits::B64;
    stackAdjustOps[2].microOp  = MicroOp::Subtract;
    stackAdjustOps[3].valueU64 = analysisResult.frameSize;
    context.instructions->insertSyntheticBefore(*context.operands, beginIt.current, MicroInstrOpcode::OpBinaryRegImm, stackAdjustOps);

    stackAdjustOps[2].microOp = MicroOp::Add;
    // Iterators hold references, so inserting before the current Ret leaves
    // its successor unchanged, even when instruction storage reallocates.
    for (auto it = beginIt; it != endIt; ++it)
    {
        if (it->op != MicroInstrOpcode::Ret)
            continue;
        context.instructions->insertSyntheticBefore(*context.operands, it.current, MicroInstrOpcode::OpBinaryRegImm, stackAdjustOps);
    }

    context.passChanged = true;
    return Result::Continue;
}

SWC_END_NAMESPACE();
