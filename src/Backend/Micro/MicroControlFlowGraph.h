#pragma once
#include "Backend/Micro/MicroStorage.h"
#include "Support/Core/RefTypes.h"
#include "Support/Core/SmallVector.h"

SWC_BEGIN_NAMESPACE();

class MicroControlFlowGraph
{
public:
    using EdgeList = SmallVector<uint32_t, 2>;

    uint32_t                       instructionCount() const { return static_cast<uint32_t>(instructionRefs_.size()); }
    std::span<const MicroInstrRef> instructionRefs() const { return instructionRefs_; }
    std::span<const EdgeList>      successors() const { return successors_; }
    const EdgeList&                successors(uint32_t instructionIndex) const { return successors_[instructionIndex]; }
    std::span<const EdgeList>      predecessors() const { return predecessors_; }
    const EdgeList&                predecessors(uint32_t instructionIndex) const { return predecessors_[instructionIndex]; }
    // The label index is populated only when the instruction stream contains labels.
    bool hasLabels() const { return !labelToInstructionIndex_.empty(); }
    // Targets whose address is materialized anywhere in the instruction stream.
    std::span<const uint32_t> addressTakenLabelIndices() const { return addressTakenLabelIndices_.span(); }
    bool                      isAddressTaken(uint32_t instructionIndex) const { return std::ranges::contains(addressTakenLabelIndices_, instructionIndex); }
    bool                      hasUnsupportedControlFlowForCfgLiveness() const { return hasUnsupportedControlFlowForCfgLiveness_; }
    bool                      supportsDeadCodeLiveness() const { return supportsDeadCodeLiveness_; }
    // Every successor of every instruction is known, as a liveness question over the graph needs.
    bool hasExactFlow() const { return supportsDeadCodeLiveness_ && !hasUnsupportedControlFlowForCfgLiveness_; }

    // True iff the CFG contains a back-edge (a successor pointing to an
    // earlier-or-equal instruction index). A cycle, in any linear layout of
    // its nodes, must contain at least one such backward edge, so the absence
    // of any back-edge proves the function is loop-free. Loop-only passes
    // (e.g. LICM) use this to skip their dominator/loop analysis entirely.
    bool hasLoop() const { return hasLoop_; }

    // Where one instruction sits in this graph. The refs are a dense list in program order, so
    // finding a reference in it means walking the function; the callers that ask do so once per
    // candidate they examine, which makes the search quadratic in the function. The table is
    // built on the first request and lives exactly as long as the graph it describes.
    static constexpr uint32_t K_NO_INDEX = std::numeric_limits<uint32_t>::max();
    uint32_t                  indexOf(MicroInstrRef ref) const;
    uint32_t                  indexOfLabel(uint64_t labelRef) const;

    // The one instruction no edge leads to, or K_NO_INDEX when there is none or more than one.
    // Every analysis rooted at the entry asks for it, several times per sweep; the predecessor
    // lists are scanned for it once per build of the graph.
    uint32_t singleEntry() const;

    // Instructions reachable from any root, including the roots and cycles.
    // An incomplete graph or a missing root conservatively marks every instruction.
    std::vector<uint8_t> reachableFrom(std::span<const MicroInstrRef> roots) const;

    // Identifies this graph's contents during its lifetime. SSA also checks the graph
    // pointer and clears that association before starting another function.
    uint64_t buildId() const { return buildId_; }

private:
    void addEdge(uint32_t source, uint32_t target);
    void build(const MicroStorage& storage, const MicroOperandStorage& operands);

    std::vector<MicroInstrRef>    instructionRefs_;
    mutable std::vector<uint32_t> indexBySlot_;
    mutable uint32_t              singleEntry_      = K_NO_INDEX;
    mutable bool                  singleEntryReady_ = false;
    uint32_t                      maxSlot_          = 0;
    uint64_t                      buildId_          = 0;
    std::vector<uint32_t>         labelToInstructionIndex_;
    SmallVector<uint32_t, 2>      addressTakenLabelIndices_;
    std::vector<EdgeList>         successors_;
    std::vector<EdgeList>         predecessors_;
    bool                          hasUnsupportedControlFlowForCfgLiveness_ = false;
    bool                          supportsDeadCodeLiveness_                = true;
    bool                          hasLoop_                                 = false;

    friend class MicroBuilder;
};

SWC_END_NAMESPACE();
