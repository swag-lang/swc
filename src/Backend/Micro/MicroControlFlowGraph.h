#pragma once
#include "Backend/Micro/MicroStorage.h"
#include "Support/Core/RefTypes.h"
#include "Support/Core/SmallVector.h"

SWC_BEGIN_NAMESPACE();

// The edges of every instruction, packed in instruction order: those of instruction i sit
// between offsets[i] and offsets[i + 1].
struct MicroEdgeLists
{
    std::span<const uint32_t> offsets;
    const uint32_t*           edges = nullptr;

    size_t                    size() const { return offsets.empty() ? 0 : offsets.size() - 1; }
    bool                      empty() const { return size() == 0; }
    std::span<const uint32_t> operator[](const size_t index) const
    {
        SWC_ASSERT(index < size());
        return {edges + offsets[index], edges + offsets[index + 1]};
    }
};

class MicroControlFlowGraph
{
public:
    using EdgeList = std::span<const uint32_t>;

    uint32_t                       instructionCount() const { return static_cast<uint32_t>(instructionRefs_.size()); }
    std::span<const MicroInstrRef> instructionRefs() const { return instructionRefs_; }
    MicroEdgeLists                 successors() const { return {std::span{successorOffsets_}.first(offsetCount_), successorEdges_.data()}; }
    EdgeList                       successors(uint32_t instructionIndex) const { return {successorEdges_.data() + successorOffsets_[instructionIndex], successorEdges_.data() + successorOffsets_[instructionIndex + 1]}; }
    MicroEdgeLists                 predecessors() const { return {std::span{predecessorOffsets_}.first(offsetCount_), predecessorEdges_.data()}; }
    EdgeList                       predecessors(uint32_t instructionIndex) const { return {predecessorEdges_.data() + predecessorOffsets_[instructionIndex], predecessorEdges_.data() + predecessorOffsets_[instructionIndex + 1]}; }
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
    void addFallthroughs(uint32_t begin, uint32_t end);
    void buildPredecessors(uint32_t instructionCount);
    void build(const MicroStorage& storage, const MicroOperandStorage& operands);

    std::vector<MicroInstrRef>    instructionRefs_;
    mutable std::vector<uint32_t> indexBySlot_;
    mutable uint32_t              singleEntry_      = K_NO_INDEX;
    mutable bool                  singleEntryReady_ = false;
    uint32_t                      maxSlot_          = 0;
    uint64_t                      buildId_          = 0;
    std::vector<uint32_t>         labelToInstructionIndex_;
    SmallVector<uint32_t, 2>      addressTakenLabelIndices_;
    // The four edge tables keep the size of the largest graph they held: only the first
    // offsetCount_ offsets and edgeCount_ edges describe this one.
    std::vector<uint32_t>         successorOffsets_;
    std::vector<uint32_t>         successorEdges_;
    std::vector<uint32_t>         predecessorOffsets_;
    std::vector<uint32_t>         predecessorEdges_;
    uint32_t                      offsetCount_                             = 0;
    uint32_t                      edgeCount_                               = 0;
    bool                          hasUnsupportedControlFlowForCfgLiveness_ = false;
    bool                          supportsDeadCodeLiveness_                = true;
    bool                          hasLoop_                                 = false;

    friend class MicroBuilder;
};

SWC_END_NAMESPACE();
