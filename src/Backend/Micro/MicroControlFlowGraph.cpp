#include "pch.h"
#include "Backend/Micro/MicroControlFlowGraph.h"
#include "Backend/Micro/MicroInstrInfo.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    constexpr uint32_t K_INVALID_INSTRUCTION_INDEX = std::numeric_limits<uint32_t>::max();

    bool exitsFunction(MicroInstrOpcode op)
    {
        return op == MicroInstrOpcode::Ret || op == MicroInstrOpcode::Trap || op == MicroInstrOpcode::TailCall || op == MicroInstrOpcode::TailCallIndirect;
    }
}

uint32_t MicroControlFlowGraph::indexOf(const MicroInstrRef ref) const
{
    if (ref.isInvalid() || instructionRefs_.empty())
        return K_NO_INDEX;

    if (indexBySlot_.empty())
    {
        indexBySlot_.assign(maxSlot_ + 1, K_NO_INDEX);
        for (uint32_t index = 0; index < instructionRefs_.size(); ++index)
            indexBySlot_[instructionRefs_[index].get()] = index;
    }

    const uint32_t slot = ref.get();
    return slot < indexBySlot_.size() ? indexBySlot_[slot] : K_NO_INDEX;
}

uint32_t MicroControlFlowGraph::indexOfLabel(const uint64_t labelRef) const
{
    if (labelRef >= labelToInstructionIndex_.size())
        return K_NO_INDEX;
    return labelToInstructionIndex_[labelRef];
}

uint32_t MicroControlFlowGraph::singleEntry() const
{
    if (singleEntryReady_)
        return singleEntry_;

    singleEntryReady_ = true;
    singleEntry_      = K_NO_INDEX;
    const uint32_t n  = instructionCount();
    for (uint32_t i = 0; i < n; ++i)
    {
        if (predecessorOffsets_[i] != predecessorOffsets_[i + 1])
            continue;
        if (singleEntry_ != K_NO_INDEX)
        {
            singleEntry_ = K_NO_INDEX;
            break;
        }
        singleEntry_ = i;
    }

    return singleEntry_;
}

std::vector<uint8_t> MicroControlFlowGraph::reachableFrom(const std::span<const MicroInstrRef> roots) const
{
    const uint8_t        initial = hasUnsupportedControlFlowForCfgLiveness_ || !supportsDeadCodeLiveness_ || !addressTakenLabelIndices_.empty();
    std::vector<uint8_t> reachable(instructionCount(), initial);
    if (initial)
        return reachable;

    std::vector<uint32_t> pending;
    for (const MicroInstrRef root : roots)
    {
        const uint32_t index = indexOf(root);
        if (index == K_NO_INDEX)
        {
            std::ranges::fill(reachable, 1);
            return reachable;
        }
        if (!reachable[index])
        {
            reachable[index] = 1;
            pending.push_back(index);
        }
    }
    while (!pending.empty())
    {
        const uint32_t index = pending.back();
        pending.pop_back();
        for (const uint32_t next : successors(index))
        {
            if (reachable[next])
                continue;
            reachable[next] = 1;
            pending.push_back(next);
        }
    }
    return reachable;
}

void MicroControlFlowGraph::addEdge(const uint32_t source, const uint32_t target)
{
    SWC_ASSERT(source < instructionCount() && target < instructionCount());
    SWC_ASSERT(edgeCount_ < successorEdges_.size());
    successorEdges_[edgeCount_++] = target;
    // A cycle requires an edge pointing backward in instruction order.
    if (target <= source)
        hasLoop_ = true;
}

// Every instruction in [begin, end) falls through to the next one and goes nowhere else.
void MicroControlFlowGraph::addFallthroughs(const uint32_t begin, const uint32_t end)
{
    SWC_ASSERT(begin >= end || edgeCount_ + (end - begin) <= successorEdges_.size());
    for (uint32_t index = begin; index < end; ++index)
    {
        successorOffsets_[index]      = edgeCount_;
        successorEdges_[edgeCount_++] = index + 1;
    }
}

void MicroControlFlowGraph::buildPredecessors(const uint32_t instructionCount)
{
    successorOffsets_[instructionCount] = edgeCount_;

    // Count the edges into each instruction one entry past its own offset. Placing the edges
    // then advances that entry from the first edge of the instruction to the first of the next.
    std::fill_n(predecessorOffsets_.begin(), instructionCount + 2, 0);
    for (uint32_t edge = 0; edge < edgeCount_; ++edge)
        ++predecessorOffsets_[successorEdges_[edge] + 2];
    for (uint32_t index = 2; index <= instructionCount; ++index)
        predecessorOffsets_[index] += predecessorOffsets_[index - 1];

    // Sources are visited in instruction order, so each predecessor list stays sorted for
    // suffix queries such as back-edges.
    uint32_t edge = 0;
    for (uint32_t source = 0; source < instructionCount; ++source)
    {
        for (const uint32_t end = successorOffsets_[source + 1]; edge < end; ++edge)
            predecessorEdges_[predecessorOffsets_[successorEdges_[edge] + 1]++] = source;
    }
}

void MicroControlFlowGraph::build(const MicroStorage& storage, const MicroOperandStorage& operands)
{
    struct ControlFlowSite
    {
        const MicroInstr* instruction;
        uint32_t          index;
    };

    ++buildId_;

    const uint32_t instructionCount = storage.count();
    offsetCount_                    = instructionCount + 1;
    edgeCount_                      = 0;
    instructionRefs_.clear();
    indexBySlot_.clear();
    singleEntryReady_ = false;
    maxSlot_          = 0;
    labelToInstructionIndex_.clear();
    addressTakenLabelIndices_.clear();
    hasUnsupportedControlFlowForCfgLiveness_ = false;
    supportsDeadCodeLiveness_                = true;
    hasLoop_                                 = false;
    instructionRefs_.reserve(instructionCount);
    SmallVector<ControlFlowSite, 16> controlFlowSites;
    SmallVector<uint32_t, 2>         jumpTableLabels;
    // An instruction leads to the next one at most, except a jump.
    uint32_t maxEdges = instructionCount;

    for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
    {
        const uint32_t instructionIndex = static_cast<uint32_t>(instructionRefs_.size());
        instructionRefs_.push_back(it.current);
        maxSlot_ = std::max(maxSlot_, it.current.get());

        const MicroInstr&    inst         = *it;
        const MicroInstrDef& info         = MicroInstr::info(inst.op);
        const bool           isJump       = info.flags.has(MicroInstrFlagsE::JumpInstruction);
        const bool           isTerminator = info.flags.has(MicroInstrFlagsE::TerminatorInstruction);
        if (isJump || inst.op == MicroInstrOpcode::LoadLabelAddress || inst.op == MicroInstrOpcode::JumpTableData ||
            (isTerminator && instructionIndex + 1 < instructionCount))
        {
            controlFlowSites.push_back({&inst, instructionIndex});
            maxEdges += inst.numOperands + 1;
        }
        if ((inst.op == MicroInstrOpcode::JumpReg && inst.numOperands < 2) || inst.op == MicroInstrOpcode::JumpCondImm)
            hasUnsupportedControlFlowForCfgLiveness_ = true;
        if (isTerminator && !exitsFunction(inst.op) && !isJump)
            supportsDeadCodeLiveness_ = false;

        if (inst.op == MicroInstrOpcode::Label)
        {
            const MicroInstrOperand* labelOps = inst.ops(operands);
            if (!labelOps || labelOps[0].valueU64 > std::numeric_limits<uint32_t>::max())
            {
                supportsDeadCodeLiveness_ = false;
            }
            else
            {
                const uint32_t labelIndex = static_cast<uint32_t>(labelOps[0].valueU64);
                // Functions without labels never need this table.
                if (labelToInstructionIndex_.capacity() == 0)
                    labelToInstructionIndex_.reserve(instructionCount / 4 + 1);
                if (labelIndex >= labelToInstructionIndex_.size())
                    labelToInstructionIndex_.resize(labelIndex + 1, K_INVALID_INSTRUCTION_INDEX);
                labelToInstructionIndex_[labelIndex] = instructionIndex;
            }
        }
    }

    if (successorOffsets_.size() < offsetCount_)
        successorOffsets_.resize(offsetCount_);
    if (predecessorOffsets_.size() < offsetCount_ + 1)
        predecessorOffsets_.resize(offsetCount_ + 1);
    if (successorEdges_.size() < maxEdges)
        successorEdges_.resize(maxEdges);
    if (predecessorEdges_.size() < maxEdges)
        predecessorEdges_.resize(maxEdges);

    // Resolve edges in source order. Between control-flow sites, every
    // instruction falls through without rereading IR.
    uint32_t              nextLinearEdge = 0;
    std::vector<uint32_t> lastTableSource;
    for (const ControlFlowSite& site : controlFlowSites)
    {
        const uint32_t instructionIndex = site.index;
        addFallthroughs(nextLinearEdge, instructionIndex);
        nextLinearEdge                      = instructionIndex + 1;
        const uint32_t firstEdge            = edgeCount_;
        successorOffsets_[instructionIndex] = firstEdge;

        const MicroInstr* inst = site.instruction;
        if (inst->op == MicroInstrOpcode::LoadLabelAddress && inst->numOperands >= 2)
        {
            const MicroInstrOperand* labelOps = inst->ops(operands);
            if (labelOps && labelOps[1].valueU64 < labelToInstructionIndex_.size())
            {
                const uint32_t labelIndex = labelToInstructionIndex_[labelOps[1].valueU64];
                if (labelIndex != K_INVALID_INSTRUCTION_INDEX)
                    addressTakenLabelIndices_.push_back(labelIndex);
            }
        }

        const bool hasFallthrough = instructionIndex + 1 < instructionCount;
        if (inst->op == MicroInstrOpcode::JumpCond || inst->op == MicroInstrOpcode::JumpCondImm)
        {
            const MicroInstrOperand* jumpOps = inst->ops(operands);
            if (!jumpOps || jumpOps[2].valueU64 >= labelToInstructionIndex_.size() ||
                labelToInstructionIndex_[jumpOps[2].valueU64] == K_INVALID_INSTRUCTION_INDEX)
            {
                supportsDeadCodeLiveness_ = false;
            }
            else
            {
                addEdge(instructionIndex, labelToInstructionIndex_[jumpOps[2].valueU64]);
            }

            if (!MicroInstrInfo::isUnconditionalJumpInstruction(*inst, jumpOps) && hasFallthrough)
            {
                const uint32_t fallthrough = static_cast<uint32_t>(instructionIndex + 1);
                if (edgeCount_ == firstEdge || successorEdges_[edgeCount_ - 1] != fallthrough)
                    addEdge(instructionIndex, fallthrough);
            }

            continue;
        }

        // A jump table is data: control never runs through it, so it ends every path that reaches it.
        if (inst->op == MicroInstrOpcode::JumpTableData)
            continue;

        if (inst->op == MicroInstrOpcode::JumpReg)
        {
            const MicroInstrOperand* jumpOps = inst->ops(operands);
            if (!jumpOps || inst->numOperands < 2)
                continue;

            // The table the jump reads sits right behind it. Its label is reached from the jump, which
            // gives the graph one entry, and its address names data rather than a way into the code.
            if (instructionIndex + 2 < instructionCount && instructionRefs_[instructionIndex + 1].isValid())
            {
                const MicroInstr* tableLabel = storage.ptr(instructionRefs_[instructionIndex + 1]);
                const MicroInstr* tableData  = storage.ptr(instructionRefs_[instructionIndex + 2]);
                if (tableLabel && tableLabel->op == MicroInstrOpcode::Label && tableData && tableData->op == MicroInstrOpcode::JumpTableData)
                {
                    addEdge(instructionIndex, instructionIndex + 1);
                    jumpTableLabels.push_back(instructionIndex + 1);
                }
            }

            for (uint8_t operandIndex = 1; operandIndex < inst->numOperands; ++operandIndex)
            {
                const uint64_t targetLabelIndex = jumpOps[operandIndex].valueU64;
                if (targetLabelIndex >= labelToInstructionIndex_.size() || labelToInstructionIndex_[targetLabelIndex] == K_INVALID_INSTRUCTION_INDEX)
                {
                    supportsDeadCodeLiveness_ = false;
                    continue;
                }

                // Several cases can share a target, which stays one edge.
                const uint32_t targetInstructionIndex = labelToInstructionIndex_[targetLabelIndex];
                if (lastTableSource.empty())
                    lastTableSource.assign(instructionCount, K_INVALID_INSTRUCTION_INDEX);
                if (lastTableSource[targetInstructionIndex] != instructionIndex)
                {
                    lastTableSource[targetInstructionIndex] = instructionIndex;
                    addEdge(instructionIndex, targetInstructionIndex);
                }
            }

            continue;
        }

        if (exitsFunction(inst->op))
            continue;

        if (MicroInstrInfo::isTerminatorInstruction(*inst))
        {
            supportsDeadCodeLiveness_ = false;
            continue;
        }

        if (hasFallthrough)
            addEdge(instructionIndex, instructionIndex + 1);
    }

    // The last instruction has nothing to fall into.
    if (nextLinearEdge < instructionCount)
    {
        addFallthroughs(nextLinearEdge, instructionCount - 1);
        successorOffsets_[instructionCount - 1] = edgeCount_;
    }
    buildPredecessors(instructionCount);

    for (const uint32_t tableLabel : jumpTableLabels)
    {
        const auto it = std::ranges::find(addressTakenLabelIndices_, tableLabel);
        if (it != addressTakenLabelIndices_.end())
            addressTakenLabelIndices_.erase(it);
    }
}

SWC_END_NAMESPACE();
