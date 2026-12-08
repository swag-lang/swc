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
        if (!predecessors_[i].empty())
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
    SWC_ASSERT(source < successors_.size());
    SWC_ASSERT(target < predecessors_.size());
    successors_[source].push_back(target);
    // build calls addEdge in ascending source-instruction order, so each
    // predecessor list stays sorted for suffix queries such as back-edges.
    predecessors_[target].push_back(source);
    // A cycle requires an edge pointing backward in instruction order.
    if (target <= source)
        hasLoop_ = true;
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
    // Drop surplus edge lists before clearing the lists still used by this graph.
    // Resizing down destroys those lists, so walking them first only repeats work.
    successors_.resize(instructionCount);
    predecessors_.resize(instructionCount);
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

    for (auto it = storage.view().begin(), endIt = storage.view().end(); it != endIt; ++it)
    {
        const uint32_t instructionIndex = static_cast<uint32_t>(instructionRefs_.size());
        successors_[instructionIndex].clear();
        predecessors_[instructionIndex].clear();
        instructionRefs_.push_back(it.current);
        maxSlot_ = std::max(maxSlot_, it.current.get());

        // Emit the linear prefix now. Even a later back-edge has a greater
        // source index, so it belongs after these predecessors.
        if (controlFlowSites.empty() && instructionIndex)
            addEdge(instructionIndex - 1, instructionIndex);

        const MicroInstr&    inst         = *it;
        const MicroInstrDef& info         = MicroInstr::info(inst.op);
        const bool           isJump       = info.flags.has(MicroInstrFlagsE::JumpInstruction);
        const bool           isTerminator = info.flags.has(MicroInstrFlagsE::TerminatorInstruction);
        if (isJump || inst.op == MicroInstrOpcode::LoadLabelAddress || inst.op == MicroInstrOpcode::JumpTableData ||
            (isTerminator && instructionIndex + 1 < instructionCount))
            controlFlowSites.push_back({&inst, instructionIndex});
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

    if (controlFlowSites.empty())
        return;

    // Resolve edges in source order, so incoming edges remain sorted. Between
    // control-flow sites, every instruction falls through without rereading IR.
    uint32_t nextLinearEdge = controlFlowSites.front().index;
    for (const ControlFlowSite& site : controlFlowSites)
    {
        const uint32_t instructionIndex = site.index;
        for (; nextLinearEdge < instructionIndex; ++nextLinearEdge)
            addEdge(nextLinearEdge, nextLinearEdge + 1);
        nextLinearEdge = instructionIndex + 1;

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

        auto&      successors     = successors_[instructionIndex];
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
                if (successors.empty() || successors.back() != fallthrough)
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

                const uint32_t targetInstructionIndex = labelToInstructionIndex_[targetLabelIndex];
                // Sources are visited in order, so an edge already added by this
                // instruction is the target's last predecessor.
                const auto& targetPredecessors = predecessors_[targetInstructionIndex];
                if (targetPredecessors.empty() || targetPredecessors.back() != instructionIndex)
                    addEdge(instructionIndex, targetInstructionIndex);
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

    const uint32_t endOfLinearEdges = instructionCount - 1;
    for (; nextLinearEdge < endOfLinearEdges; ++nextLinearEdge)
        addEdge(nextLinearEdge, nextLinearEdge + 1);

    for (const uint32_t tableLabel : jumpTableLabels)
    {
        const auto it = std::ranges::find(addressTakenLabelIndices_, tableLabel);
        if (it != addressTakenLabelIndices_.end())
            addressTakenLabelIndices_.erase(it);
    }
}

SWC_END_NAMESPACE();
