#pragma once
#include "Backend/Micro/MicroControlFlowGraph.h"
#include "Backend/Micro/MicroDenseRegIndex.h"
#include "Backend/Sanitizer/SanitizerState.h"
#include "Support/Core/PointerSet.h"
#include "Support/Core/SmallVector.h"

SWC_BEGIN_NAMESPACE();

struct MicroPassContext;
struct MicroInstr;
struct MicroInstrDef;
struct MicroInstrOperand;
enum class MicroCond : uint8_t;
enum class MicroOpBits : uint8_t;
enum class DiagnosticId;
enum class DiagnosticSeverity;
class SanitizerCheck;
class Symbol;
class SymbolFunction;
class SymbolVariable;
class TaskContext;
class TypeInfo;

// The sanitizer engine: a path-sensitive "must-be-zero" abstract-interpretation
// data-flow over the Micro control-flow graph, shared by all checks.
//
// A monotone forward analysis: each program point holds the state that is true on
// *every* path reaching it (join = keep only what all predecessors agree on;
// disagreement widens to Unknown). This is cheap (linear, no path explosion) and
// cannot produce a false positive — a value is only "zero" if it is provably zero on
// every path. At a zero-test branch each edge narrows the tested slot (so
// `if x != 0 { ... }` and `if p != null { ... }` are handled) and infeasible edges are
// pruned; branches it cannot model drop all provable-zero values, staying sound.
//
// `run` computes the fixpoint, then applies each check to every reachable instruction
// against its converged incoming state — reporting during the fixpoint would flag a
// transient pre-join state that a later merge widens back to Unknown.
class Sanitizer
{
public:
    explicit Sanitizer(MicroPassContext& context);

    // Runs the data-flow, then every check. Returns true if any check reported and records
    // temporary markers for removal in instruction order, even when analysis is skipped.
    bool run(std::span<SanitizerCheck* const> checks, SmallVector<MicroInstrRef, 8>& outMarkersToRemove);

    // Queries usable by checks against a converged state.
    SanitizerValue                 getReg(const SanitizerState& state, MicroReg reg) const;
    static const SanitizerRegInfo* regInfo(const SanitizerState& state, MicroReg reg) { return findReg(state, reg); }
    bool                           resolveStackSlot(const SanitizerState& state, MicroReg base, uint64_t offset, int64_t& outSlot) const;
    // The frame slot a memory access names, in either addressing shape. An indexed form
    // resolves only with a provably constant index, which is what an element written as
    // 'table[0]' has.
    bool resolveAccessStackSlot(int64_t& outSlot, const SanitizerState& state, const MicroInstr& inst, const MicroInstrDef& def, const MicroInstrOperand* ops) const;
    // The place an access names when the frame does not hold it: the object is named by
    // where its POINTER lives, so two accesses through two registers reloaded from the
    // same variable answer the same location.
    bool                    resolveAccessLocation(SanitizerLocation& outLocation, const SanitizerState& state, MicroReg base, int64_t offset) const;
    bool                    resolveGlobalRelocationLocation(SanitizerLocation& outLocation, const MicroInstr& inst, int64_t offset) const;
    TaskContext&            ctx() const;
    const MicroPassContext& passContext() const { return context_; }

    // Extents of the declared variable (local or spilled parameter) whose storage
    // contains 'offset' (relative to the debug stack base). False for compiler
    // temporaries: no declared variable covers them.
    bool findLocalSlotExtents(int64_t offset, int64_t& outStart, uint64_t& outSize) const;

    // True when a callee, or a store through a pointer, can reach this frame slot: the
    // address of the declared local holding it has escaped along some path reaching here.
    // A compiler temporary always answers true - no extent bounds it, so nothing says
    // which writes land in it.
    bool frameObjectReachable(const SanitizerState& state, int64_t slot) const;

    // False when the codegen mutated the stack-base register in place (call-area
    // frame shapes): frame offsets then live in a shifted, self-consistent frame of
    // reference — fine for slot-relative facts, unusable against absolute extents.
    bool stackBaseStable() const { return stackBaseStable_; }

    // The function called by the current instruction, when the check is invoked on a
    // call instruction (resolved from the builder's relocations). Null otherwise.
    const Symbol* currentCallTarget() const { return currentCallTarget_; }

    // Maps one source-level parameter to its integer ABI register for the current call
    // shape. Returns false for stack and floating-point arguments.
    bool callParameterRegister(MicroReg& outReg, const SymbolFunction& fn, CallConvKind callConvKind, size_t paramIndex) const;

    // Reports a diagnostic at an instruction's source location (deduplicated). Marks the
    // run as having found something for the diagnostic; only errors abort codegen.
    void report(const MicroInstr& inst, DiagnosticId id);
    void report(const MicroInstr& inst, DiagnosticId id, const SourceCodeRef& noteSource, DiagnosticId noteId);
    void report(const MicroInstr& inst, DiagnosticId id, std::string_view sym, std::string_view what);

    void reportAccessToMovedRange(const MicroInstr& inst, const MicroInstrDef& def, const MicroInstrOperand* ops, const SanitizerState& state, DiagnosticId id);

private:
    struct EnabledCheck
    {
        SanitizerCheck* check      = nullptr;
        uint8_t         interests  = 0;
        uint16_t        safetyMask = 0;
    };

    struct ReportNote
    {
        SourceCodeRef         source;
        DiagnosticId          id  = {};
        const SymbolVariable* sym = nullptr;
    };

    struct ReportArguments
    {
        std::string_view sym;
        std::string_view what;
    };

    bool            hasSingleDefinition(MicroReg reg) const;
    const TypeInfo* declaredPointerType(TypeRef typeRef, uint64_t offset) const;
    const TypeInfo* stackSlotPointerType(int64_t slot) const;

    // A stack address consumed by anything other than an access it is the base of: the
    // object it names becomes reachable through a pointer for the rest of the path.
    void markFrameObjectEscaped(SanitizerState& state, const SanitizerValue& value) const;
    void markEscapesFromValueOperands(SanitizerState& state, const MicroInstr& inst, const MicroInstrDef& def, const MicroInstrOperand* ops) const;
    void markEscapesFromCallArguments(SmallVector<int64_t>& outReceived, SanitizerState& state, CallConvKind callConvKind) const;

    // Lifecycle facts (released pointers and proven slot copies) invalidated by one
    // store, and by anything that can reach the objects whose address escaped.
    void        forgetWrittenLifecycleFacts(SanitizerState& state, int64_t slot, uint64_t bytes) const;
    void        forgetReachableLifecycleFacts(SanitizerState& state) const;
    bool        writeMayReachFrame(const SanitizerState& state, const MicroInstr& inst, const MicroInstrDef& def, const MicroInstrOperand* ops) const;
    void        recordSlotCopy(SanitizerState& state, int64_t slot, MicroReg valueReg, MicroOpBits opBits) const;
    static void appendAliasClass(SmallVector<int64_t>& out, const SanitizerState& state, int64_t slot);

    // Register / slot access.
    static const SanitizerRegInfo* findReg(const SanitizerState& state, MicroReg reg);
    static void                    setReg(SanitizerState& state, MicroReg reg, const SanitizerRegInfo& info);
    static void                    setRegValue(SanitizerState& state, MicroReg reg, const SanitizerValue& value);
    static SanitizerValue          getUpperReg(const SanitizerState& state, MicroReg reg);
    static void                    setUpperReg(SanitizerState& state, MicroReg reg, const SanitizerValue& value);
    static SanitizerValue          getStackLane(const SanitizerState& state, int64_t slot);
    static void                    setStackValue(SanitizerState& state, int64_t slot, SanitizerValue value, uint8_t size);
    // The pointer-provenance fact of one register, taken out before its destination entry is
    // rewritten and put back afterwards.
    struct PointerOrigin
    {
        bool    valid   = false;
        int64_t slot    = 0;
        bool    hasSlot = false;

        // An address formed from a released pointer addresses released memory too, so the
        // release travels with the provenance rather than with the value.
        bool          released = false;
        SourceCodeRef releasedOrigin;
    };

    static PointerOrigin takePointerOrigin(const SanitizerState& state, MicroReg reg);
    static void          applyPointerOrigin(SanitizerState& state, MicroReg reg, const PointerOrigin& origin);

    // Join + propagation.
    void        propagate(const SanitizerState& edge, uint32_t index, SmallVector<uint32_t, 32>& worklist);
    void        propagate(SanitizerState&& edge, uint32_t index, SmallVector<uint32_t, 32>& worklist);
    static bool joinInto(SanitizerState& into, const SanitizerState& from);

    // Walks the straight-line chain starting at 'head' with a single mutable state:
    // states are only stored (and joined) at chain heads, everything in between is
    // recomputed on the fly. With a worklist it propagates the fixpoint; with checks
    // it applies them to each instruction's pre-state.
    void walkChain(uint32_t head, SanitizerState cur, std::span<const EnabledCheck> checks, SmallVector<uint32_t, 32>* worklist, uint64_t& steps);

    // Virtual registers live on entry to each chain head and on exit from each chain.
    // A fact about a virtual register nothing reads again cannot reach a check, so a
    // stored state keeps only the live ones: without this every head held every register
    // the function had defined so far, which made the stored states grow with the
    // square of a function's length.
    void            computeChainLiveness(std::span<const uint32_t> stateHeadIndices);
    bool            locationOwnerPassed(const SanitizerState& state, const SanitizerLocation& location, CallConvKind callConvKind) const;
    void            pruneDeadRegs(SanitizerState& state, const uint64_t* live) const;
    const uint64_t* chainLiveIn(uint32_t stateIndex) const { return liveWords_ ? chainLiveIn_.data() + static_cast<size_t>(stateIndex) * liveWords_ : nullptr; }
    const uint64_t* chainLiveOut(uint32_t stateIndex) const { return liveWords_ ? chainLiveOut_.data() + static_cast<size_t>(stateIndex) * liveWords_ : nullptr; }

    // Instruction effects (the transfer function).
    void        applyValueEffects(SanitizerState& state, const MicroInstr& inst, const MicroInstrDef& def, const MicroInstrOperand* ops) const;
    static void invalidateDefs(SanitizerState& state, const MicroInstr& inst, const MicroInstrDef& def, const MicroInstrOperand* ops);
    static bool condIsZeroTest(MicroCond cond, bool& outTrueIfZero);

    // Conditional branch handling: guard narrowing + feasibility pruning.
    struct GuardSlot
    {
        int64_t offset            = 0;
        uint8_t bits              = 0;
        bool    zeroIfSubjectZero = false;
    };

    void        propagateConditionalBranch(SanitizerState state, const MicroInstrOperand* ops, const MicroControlFlowGraph::EdgeList& succs, SmallVector<uint32_t, 32>& worklist);
    static bool resolveGuardSlot(GuardSlot& out, const SanitizerRegInfo& subject, uint8_t bits);
    void        queueRefined(SanitizerState state, uint32_t index, const GuardSlot& guard, bool slotIsZero, SmallVector<uint32_t, 32>& worklist);
    static void dropZeros(SanitizerState& state);
    static void markMovedBorrows(SanitizerState& state, int64_t slot, uint64_t size);
    static bool isModelledSingleEdge(const MicroInstrDef& def, const MicroControlFlowGraph::EdgeList& succs);
    void        report(const MicroInstr& inst, DiagnosticId id, const ReportArguments& arguments, std::span<const ReportNote> notes);

    static constexpr uint32_t K_NO_STATE         = std::numeric_limits<uint32_t>::max();
    static constexpr uint32_t K_MAX_INSTRUCTIONS = 20000;
    static constexpr uint64_t K_ITERATION_CAP    = 400000;

    struct LocalSlotExtent
    {
        int64_t               start = 0;
        uint64_t              size  = 0;
        const SymbolVariable* sym   = nullptr;
    };

    const LocalSlotExtent* findLocalSlot(int64_t offset) const;

    MicroPassContext& context_;
    MicroReg          stackBaseReg_;
    // One entry per virtual register the function defines: a flat table, where a node-based map
    // allocated one node per register of every function analysed.
    FlatKeyMap<uint8_t>          definitionCounts_;
    std::vector<LocalSlotExtent> localSlots_;
    bool                         needsReleaseProvenance_ = false;
    bool                         hasMoveInvalidation_    = false;
    bool                         hasCall_                = false;
    bool                         stackBaseStable_        = true;
    // Call target of the instruction currently going through the transfer function
    // (set by the fixpoint loop): lets the call effect apply the callee's summaries.
    const Symbol*                                                   transferCallTarget_ = nullptr;
    const MicroControlFlowGraph*                                    cfg_                = nullptr;
    const Symbol*                                                   currentCallTarget_  = nullptr;
    bool                                                            reported_           = false;
    bool                                                            converged_          = true;
    std::vector<SanitizerState>                                     inState_; // populated only at chain heads
    std::vector<uint32_t>                                           headStateIndex_;
    MicroDenseRegIndex                                              liveRegIndex_;
    std::vector<uint64_t>                                           chainLiveIn_;  // liveWords_ words per stored state
    std::vector<uint64_t>                                           chainLiveOut_; // liveWords_ words per stored state
    uint32_t                                                        liveWords_ = 0;
    std::vector<char>                                               reached_;
    std::vector<char>                                               inWorklist_;
    std::optional<std::unordered_map<uint64_t, DiagnosticSeverity>> reportedLocations_;
    MicroInstrRef                                                   currentInstructionRef_ = MicroInstrRef::invalid();

    RefPointerMap<MicroInstrRef, const Symbol>               callTargets_;
    std::unordered_map<const MicroInstr*, uint64_t>          globalAddressRelocations_;
    std::unordered_map<const MicroInstr*, SanitizerLocation> globalAddressLocations_;
    std::unordered_map<uint64_t, SanitizerLocation>          globalAddressLocationIdentities_;
};

SWC_END_NAMESPACE();
