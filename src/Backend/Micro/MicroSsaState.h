#pragma once
#include "Backend/Micro/MicroDenseRegIndex.h"
#include "Backend/Micro/MicroInstr.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/MicroStorage.h"
#include "Support/Core/RefTypes.h"
#include "Support/Core/SmallVector.h"

SWC_BEGIN_NAMESPACE();

class MicroBuilder;
class MicroControlFlowGraph;
struct MicroPassContext;

class MicroSsaState
{
public:
    static constexpr uint32_t K_INVALID_VALUE = std::numeric_limits<uint32_t>::max();
    static constexpr uint32_t K_INVALID_PHI   = std::numeric_limits<uint32_t>::max();

    struct ReachingDef
    {
        uint32_t      valueId = K_INVALID_VALUE;
        MicroInstrRef instRef = MicroInstrRef::invalid();
        MicroInstr*   inst    = nullptr;
        bool          isPhi   = false;

        bool valid() const { return valueId != K_INVALID_VALUE; }

        // A phi and a value live into the function name no defining instruction.
        bool isInstruction() const { return valid() && !isPhi && inst; }
        bool isInstruction(MicroInstrOpcode op) const { return isInstruction() && inst->op == op; }
    };

    struct UseSite
    {
        MicroInstrRef instRef  = MicroInstrRef::invalid();
        uint32_t      phiIndex = K_INVALID_PHI;

        // A phi carries its own index. The invalid sentinel distinguishes instruction uses.
        bool isPhi() const { return phiIndex != K_INVALID_PHI; }
    };

#if !SWC_HAS_REF_DEBUG_INFO
    static_assert(sizeof(UseSite) == 8);
#endif

    struct ValueInfo
    {
        MicroReg                reg        = MicroReg::invalid();
        MicroInstrRef           instRef    = MicroInstrRef::invalid();
        uint32_t                blockIndex = 0;
        uint32_t                phiIndex   = K_INVALID_PHI;
        SmallVector<UseSite, 3> uses;

        bool isPhi() const { return phiIndex != K_INVALID_PHI; }
    };

    struct PhiInfo
    {
        MicroReg                  reg           = MicroReg::invalid();
        uint32_t                  regIndex      = K_INVALID_VALUE;
        uint32_t                  blockIndex    = 0;
        uint32_t                  resultValueId = K_INVALID_VALUE;
        std::span<const uint32_t> predecessorBlocks;
        SmallVector<uint32_t, 2>  incomingValueIds;
    };

    void build(MicroBuilder& builder, MicroStorage& storage, MicroOperandStorage& operands, const Encoder* encoder);

    // Returns the shared SSA from the pass context if available, rebuilding it
    // lazily if invalid. Otherwise builds it into 'localState' and returns that.
    // Used by passes that may run either inside the pre-RA optimization loop
    // (shared SSA) or standalone.
    static const MicroSsaState* ensureFor(const MicroPassContext& context, MicroSsaState& localState);

    void clear();
    void clear(uint32_t nextFunctionSlotCount);
    void invalidate();
    bool isValid() const { return valid_; }
    // A valid analysis belongs to one storage object; instruction queries also check the live-slot epoch.
    bool isValidFor(const MicroStorage& storage) const { return valid_ && storage_ == &storage; }

    uint32_t    reachingValueId(MicroReg reg, MicroInstrRef beforeInstRef) const;
    ReachingDef definition(uint32_t valueId) const;
    ReachingDef reachingDef(MicroReg reg, MicroInstrRef beforeInstRef) const;
    // Whether `reg` holds one value before every listed instruction.
    bool sameValueAt(MicroReg reg, MicroInstrRef first, MicroInstrRef second) const;
    template<typename... REFS>
        requires(sizeof...(REFS) > 1)
    bool sameValueAt(MicroReg reg, MicroInstrRef first, REFS... others) const
    {
        return (sameValueAt(reg, first, others) && ...);
    }
    bool isRegUsedAfter(MicroReg reg, MicroInstrRef afterInstRef) const;
    // Number of distinct instruction uses a value reaches, counting transitively
    // through phis and capped at `cap`. Phi edges that lead only to dead phis
    // (results nothing reads) contribute nothing — unlike valueInfo()->uses.size(),
    // which counts those phantom phi inputs and over-reports the fan-out of loop
    // scratch temporaries.
    uint32_t                transitiveInstructionUseCount(uint32_t valueId, uint32_t cap) const;
    const MicroInstrUseDef* instrUseDef(MicroInstrRef instRef) const;
    bool                    defValue(MicroReg reg, MicroInstrRef instRef, uint32_t& outValueId) const;
    // Dominance from the first instruction, excluding unreachable components.
    // Uses this SSA snapshot even if a later pass has erased an instruction.
    bool definitionDominates(uint32_t valueId, MicroInstrRef instRef) const;
    // Copy the rename walk's dominance intervals only when they describe this
    // exact graph. They are a function of the graph alone, so an operand-only
    // rewrite that invalidated the values leaves them exact; another function
    // or changed control flow must use the CFG analysis.
    bool copyInstructionDominators(MicroPassHelpers::MicroDomTree& out, const MicroControlFlowGraph& cfg) const;
    // The natural loops of this exact graph, on the same contract as the block graph: found once
    // per graph identity, and read by every pass of the sweep that asks while the graph holds.
    // 'dom' must be the dominator tree of that graph.
    const MicroPassHelpers::NaturalLoopMap& naturalLoops(const MicroControlFlowGraph& cfg, const MicroPassHelpers::MicroDomTree& dom);
    const ValueInfo*                        valueInfo(uint32_t valueId) const;
    const PhiInfo*                          phiInfo(uint32_t phiIndex) const;
    const PhiInfo*                          phiInfoForValue(uint32_t valueId) const;
    std::span<const ValueInfo>              values() const { return std::span(valueInfos_.data(), valueInfoCount_); }
    std::span<const PhiInfo>                phis() const { return std::span(phiInfos_.data(), phiInfoCount_); }
    // Instruction membership of a basic block in this immutable SSA snapshot.
    std::span<const MicroInstrRef> blockInstructions(uint32_t blockIndex) const;

private:
    struct InstrInfo
    {
        uint32_t         renamePosition = K_INVALID_VALUE;
        MicroInstrUseDef useDef;
        // renameBlock creates an instruction's definitions consecutively.
        uint32_t               firstDefValue = K_INVALID_VALUE;
        SmallVector4<uint32_t> defRegIndices;

        // Incremental use/def cache. `useDef` is a pure function of the instruction's
        // opcode and its operands' raw words (the register/mode fields; the arbitrary
        // precision immediate never affects use/def), so across the many SSA rebuilds
        // of one function we recompute collectUseDef only for instructions whose
        // opcode or operand words actually changed since the previous build. The key
        // is conservative — any change that could alter use/def also changes a word —
        // so a stale hit is impossible. Slots are reset between builds but this cache
        // is deliberately preserved.
        MicroInstrOpcode       cachedOp         = MicroInstrOpcode::OpBinaryRegImm;
        uint32_t               useDefCacheEpoch = 0;
        SmallVector4<uint64_t> cachedOperandWords;
    };

    struct BlockInfo
    {
        uint32_t                 instructionBegin = 0;
        uint32_t                 instructionEnd   = 0;
        SmallVector<uint32_t, 2> predecessors;
        SmallVector<uint32_t, 2> successors;
        SmallVector<uint32_t, 2> domChildren;
        SmallVector<uint32_t, 2> dominanceFrontier;
        SmallVector<uint32_t, 2> phis;
        uint32_t                 idom      = std::numeric_limits<uint32_t>::max();
        uint32_t                 renameEnd = 0;
    };

    struct RestorePoint
    {
        uint32_t regIndex;
        uint32_t previousId;
    };

    struct RenameState
    {
        std::vector<uint32_t>      currentValues;
        SmallVector8<RestorePoint> restores;
        uint32_t                   position = 0;
    };

    struct DominatorFrame
    {
        uint32_t blockIndex;
        uint32_t nextSuccessor;
    };

    struct ReachingValue
    {
        uint32_t position;
        uint32_t valueId;
    };

    static constexpr uint32_t K_INVALID_BLOCK = std::numeric_limits<uint32_t>::max();

    static bool isTrackedReg(MicroReg reg);

    bool            updateUseDef(InstrInfo& info, const MicroInstr& inst, const MicroOperandStorage& operands, const Encoder* encoder, bool comparePrevious);
    bool            removeUsesWithoutRenaming(const InstrInfo& info, const MicroInstrUseDef& replacement);
    void            pruneRemovedUses();
    uint32_t        findReachingValue(uint32_t regIndex, uint32_t position) const;
    void            resetForBuild(MicroStorage& storage);
    uint8_t         nextBlockMarkEpoch();
    void            buildBlocks(const MicroControlFlowGraph& controlFlowGraph);
    bool            computeDominators(bool acyclic); // true when any dominance frontier exists
    bool            finalizeDominators(std::vector<uint32_t>& idomValues);
    void            placePhiNodes();
    void            renameIntoSsa();
    void            renameBlock(uint32_t blockIndex, RenameState& state);
    static uint32_t currentValue(const RenameState& state, uint32_t regIndex);
    void            assignPhiInputs(uint32_t predecessorBlock, uint32_t successorBlock, const RenameState& state);
    void            pushCurrentValue(RenameState& state, uint32_t regIndex, uint32_t valueId, uint32_t blockIndex);
    void            setCurrentValue(RenameState& state, uint32_t regIndex, uint32_t valueId);
    uint32_t        createValue(MicroReg reg, uint32_t blockIndex, MicroInstrRef instRef, uint32_t phiIndex);
    uint32_t        createPhi(uint32_t blockIndex, MicroReg reg, uint32_t regIndex);
    void            appendValueUse(uint32_t valueId, const UseSite& useSite);

    MicroStorage*              storage_ = nullptr;
    MicroDenseRegIndex         trackedRegs_;
    std::vector<InstrInfo>     instrInfos_;
    uint32_t                   useDefCacheEpoch_ = 1;
    std::vector<MicroInstrRef> instructionRefs_;
    // The block graph, the dominator tree and the frontiers are a function of the control-flow
    // graph alone, so a rebuild that follows a transform which only rewrote operands reuses
    // them. The graph's own build identity is the contract: it changes exactly when a pass
    // invalidated the graph, which is exactly when the blocks stop describing the function.
    const MicroControlFlowGraph* blocksCfg_          = nullptr;
    uint64_t                     blocksCfgBuildId_   = 0;
    bool                         blocksHaveFrontier_ = false;
    // Same contract for the loops: they belong to one build of one graph.
    const MicroControlFlowGraph*     loopsCfg_        = nullptr;
    uint64_t                         loopsCfgBuildId_ = 0;
    MicroPassHelpers::NaturalLoopMap loops_;
    // Reused across builds: every entry is cleared before it is read.
    std::vector<SmallVector4<uint32_t>> defBlocksByReg_;
    // Registers with collected frontier-relevant definitions; cleared at the next placement.
    std::vector<uint32_t> phiActiveDefRegs_;
    // Phi placement and renaming overwrite these workspaces on every build.
    std::vector<uint32_t> phiInWorkStamps_;
    std::vector<uint32_t> phiHasPhiStamps_;
    uint32_t              phiStamp_ = 1;
    std::vector<uint32_t> phiWorkList_;
    RenameState           renameState_;
    // Snapshot membership stays valid across erasures until the next build.
    std::vector<uint8_t>   liveInstructionSlots_;
    uint8_t                liveInstructionEpoch_ = 0;
    std::vector<uint32_t>  instructionToBlock_;
    std::vector<BlockInfo> blocks_;
    // Block discovery and dominator construction are sequential. Keep their
    // temporary capacities across SSA rebuilds and functions on this worker.
    std::vector<uint8_t>        blockMarks_;
    uint8_t                     blockMarkEpoch_ = 0;
    std::vector<uint32_t>       domIdomValues_;
    std::vector<uint32_t>       domRpoPosition_;
    std::vector<uint32_t>       domRpoStamp_;
    uint32_t                    domRpoNextStamp_ = 1;
    std::vector<DominatorFrame> domDfsStack_;
    std::vector<uint32_t>       domPostOrder_;
    std::vector<ValueInfo>      valueInfos_;
    std::vector<PhiInfo>        phiInfos_;
    // Changes to each register's value along the dominator-tree rename walk.
    // Restores delimit sibling scopes without copying every live value per block.
    std::vector<SmallVector4<ReachingValue>> reachingValuesByReg_;
    mutable std::vector<uint32_t>            useVisitStamps_;
    mutable std::vector<uint32_t>            useVisitStack_;
    std::vector<uint32_t>                    removedUseValues_;
    uint32_t                                 removedUseStamp_ = 0;
    uint32_t                                 trackedDefCount_ = 0;
    uint32_t                                 valueInfoCount_  = 0;
    uint32_t                                 phiInfoCount_    = 0;
    mutable uint32_t                         useVisitStamp_   = 1;
    bool                                     valid_           = false;
};

SWC_END_NAMESPACE();
