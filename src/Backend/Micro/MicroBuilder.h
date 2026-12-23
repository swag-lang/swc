#pragma once
#include "Backend/Encoder/EncoderDebugInfo.h"
#include "Backend/Micro/MicroControlFlowGraph.h"
#include "Backend/Micro/MicroInstr.h"
#include "Backend/Micro/MicroRegPrintMode.h"
#include "Backend/Micro/MicroRelocation.h"
#include "Backend/Micro/MicroStorage.h"
#include "Backend/RuntimeBackendConfig.h"
#include "Compiler/Lexer/SourceCodeRange.h"
#include "Support/Core/Flags.h"
#include "Support/Core/RefTypes.h"
#include "Support/Core/Result.h"
#include "Support/Core/SmallVector.h"
#include "Support/Core/Utf8.h"
#include <algorithm>
#include <utility>
#include <vector>

SWC_BEGIN_NAMESPACE();

class Symbol;
class Encoder;
class WarningPolicy;
class MicroPassManager;
struct MicroPassContext;
enum class DataSegmentKind : uint8_t;

enum class MicroBuilderFlagsE : uint8_t
{
    Zero = 0,
};
using MicroBuilderFlags = EnumFlags<MicroBuilderFlagsE>;

class MicroBuilder
{
public:
    static constexpr uint8_t K_CALL_ARG_MASK_ALL = CallConv::K_CALL_ARG_MASK_ALL;

    MicroBuilder() = default;

    explicit MicroBuilder(TaskContext& ctx) :
        ctx_(&ctx)
    {
    }

    MicroBuilder(const MicroBuilder&)                = delete;
    MicroBuilder& operator=(const MicroBuilder&)     = delete;
    MicroBuilder(MicroBuilder&&) noexcept            = default;
    MicroBuilder& operator=(MicroBuilder&&) noexcept = default;

    void               setContext(TaskContext& ctx) { ctx_ = &ctx; }
    TaskContext&       ctx() { return *(ctx_); }
    const TaskContext& ctx() const { return *(ctx_); }

    MicroStorage&              instructions() { return instructions_; }
    const MicroStorage&        instructions() const { return instructions_; }
    MicroOperandStorage&       operands() { return operands_; }
    const MicroOperandStorage& operands() const { return operands_; }

    void                                printInstructions(MicroRegPrintMode regPrintMode = MicroRegPrintMode::Default, const Encoder* encoder = nullptr) const;
    void                                setFlags(MicroBuilderFlags flags) { flags_ = flags; }
    MicroBuilderFlags                   flags() const { return flags_; }
    bool                                hasFlag(MicroBuilderFlagsE flag) const { return flags_.has(flag); }
    void                                setCurrentDebugSourceCodeRef(const SourceCodeRef& sourceCodeRef);
    const SourceCodeRef&                currentDebugSourceCodeRef() const { return currentDebugSourceInfo_.sourceCodeRef; }
    uint32_t                            currentDebugInlineSite() const { return currentDebugSourceInfo_.inlineSite; }
    void                                setCurrentDebugInlineSite(uint32_t value) { currentDebugSourceInfo_.inlineSite = value; }
    uint32_t                            addDebugInlineSite(const DebugInlineSite& site);
    std::vector<DebugInlineSite>        releaseDebugInlineSites() { return std::move(debugInlineSites_); }
    void                                setCurrentDebugNoStep(bool value);
    void                                setCurrentSourceWarningPolicy(const WarningPolicy* policy);
    const WarningPolicy*                currentSourceWarningPolicy() const { return currentSourceWarningPolicy_; }
    const WarningPolicy*                sourceWarningPolicy(MicroInstrRef instruction) const;
    void                                inheritSourceWarningPolicy(MicroInstrRef instruction, MicroInstrRef source);
    void                                appendWarningPolicyCacheIdentity(ByteArray& identity) const;
    bool                                currentDebugNoStep() const { return currentDebugSourceInfo_.debugNoStep; }
    void                                setCurrentSanityMaskOverride(uint16_t mask, bool enabled);
    void                                setPrintPassOptions(std::span<const Utf8> options) { printPassOptions_.assign(options.begin(), options.end()); }
    bool                                hasPrintPassOptions() const { return !printPassOptions_.empty(); }
    void                                setBackendBuildCfg(const Runtime::BuildCfgBackend& value) { backendBuildCfg_ = value; }
    const Runtime::BuildCfgBackend&     backendBuildCfg() const { return backendBuildCfg_; }
    void                                setRetUsesAbiRegs(bool usesIntReturnReg, bool usesFloatReturnReg, uint64_t extraReturnRegs = 0);
    bool                                usesIntReturnRegOnRet() const { return usesIntReturnRegOnRet_; }
    bool                                usesFloatReturnRegOnRet() const { return usesFloatReturnRegOnRet_; }
    uint64_t                            extraReturnRegsOnRet() const { return extraReturnRegsOnRet_; }
    void                                setFloatReturnLaneMask(uint8_t mask) { floatReturnLaneMask_ = mask; }
    uint8_t                             floatReturnLaneMask() const { return floatReturnLaneMask_; }
    void                                setPrintSymbol(const Symbol* symbol) { printSymbol_ = symbol; }
    void                                releaseMemory();
    Utf8                                printSymbolName() const;
    Utf8                                printFilePath() const;
    uint32_t                            printSourceLine() const;
    void                                addRelocation(const MicroRelocation& relocation);
    bool                                invalidateRelocationForInstruction(MicroInstrRef instructionRef);
    bool                                hasRelocationsToPrune() const { return hasRelocationsToPrune_; }
    bool                                pruneDeadRelocations();
    std::vector<MicroRelocation>&       codeRelocations() { return relocations_; }
    const std::vector<MicroRelocation>& codeRelocations() const { return relocations_; }
    // A nonempty table may contain unused labels; an empty table proves there are no label instructions.
    bool                                                       hasLabelReferences() const { return !labels_.empty(); }
    const std::unordered_map<MicroReg, SmallVector<MicroReg>>& virtualRegForbiddenPhysRegs() const;
    SWC_FORCE_INLINE std::vector<std::pair<uint32_t, uint32_t>> sortedVirtualRegForbiddenPhysRegPairs() const
    {
        std::vector<std::pair<uint32_t, uint32_t>> result;
        for (const auto& [virtualReg, physicalRegs] : virtualRegForbiddenPhysRegs())
            for (const MicroReg physicalReg : physicalRegs)
                result.emplace_back(virtualReg.packed, physicalReg.packed);

        std::ranges::sort(result);
        return result;
    }
    const std::unordered_set<MicroReg>& preservedVirtualCopyRegs() const;
    void                                addVirtualRegForbiddenPhysReg(MicroReg virtualReg, MicroReg forbiddenReg);
    void                                addVirtualRegForbiddenPhysRegs(MicroReg virtualReg, MicroRegSpan forbiddenRegs);
    void                                mergeVirtualRegForbiddenPhysRegs(MicroReg fromReg, MicroReg toReg);
    bool                                isVirtualRegPhysRegForbidden(MicroReg virtualReg, MicroReg physReg) const;
    bool                                isVirtualRegPhysRegForbidden(uint32_t virtualRegKey, MicroReg physReg) const;
    void                                preserveVirtualCopy(MicroReg virtualReg);
    bool                                shouldPreserveVirtualCopy(MicroReg virtualReg) const;
    // A register that holds the address of a value-handle parameter the ABI
    // passes by reference. The callee takes the handle as an immutable value,
    // so what the address names does not change while the function runs.
    // `forwardable` is for the value handles - string, slice, interface, any - the function
    // may hand on to a callee as they are: a callee takes them by value too, and cannot write
    // through the address either.
    void                                markImmutableStorageBase(MicroReg virtualReg, bool forwardable = false);
    const std::unordered_set<MicroReg>& immutableStorageBases() const;
    const std::unordered_set<MicroReg>& forwardableStorageBases() const;
    uint32_t                            nextVirtualIntRegIndexHint() const;
    const MicroControlFlowGraph&        controlFlowGraph();
    uint64_t                            controlFlowGraphBuildId() const { return controlFlowGraph_.buildId(); }
    void                                invalidateControlFlowGraph();
    bool                                mayHaveLoop() const;

    Result        runPasses(Encoder* encoder, MicroPassContext& context);
    Result        runPasses(const MicroPassManager& passes, Encoder* encoder, MicroPassContext& context);
    MicroLabelRef createLabel();
    void          placeLabel(MicroLabelRef labelRef);

    void emitPush(MicroReg reg);
    void emitPop(MicroReg reg);
    void emitNop();
    void emitBreakpoint();
    void emitCpuId();
    void emitXGetBv();
    void emitVecClmulXor(MicroReg value, MicroReg factor, MicroReg addend, uint8_t first, uint8_t second, bool quad);
    void emitVecClmulXorQuadRun(MicroReg state, MicroReg input, MicroReg groups, bool shuffle);
    void emitVecWeightedByteSums(MicroReg result, MicroReg input, MicroReg weights, MicroReg groups);
    void emitVecCarrylessProductSum16(MicroReg result, MicroReg input, MicroReg factors, MicroReg shuffle);
    void emitTrap();
    void emitPrefetch(MicroReg addrReg);
    void emitSanityInvalidate(MicroReg addrReg, uint64_t sizeInBytes);
    // Releases the pointer stored at [addrReg + offset], not the storage holding it.
    void emitSanityRelease(MicroReg addrReg, uint64_t offset);
    void emitSanityIntDivision(MicroReg dividend, MicroReg divisor, MicroOpBits bits);
    void emitRet();
    void emitCallLocal(const Symbol* targetSymbol, CallConvKind callConv, uint8_t intArgMask = K_CALL_ARG_MASK_ALL, CallFloatArgs floatArgMask = K_CALL_ARG_MASK_ALL, bool fixedSystemVPrototype = false);
    void emitCallExtern(const Symbol* targetSymbol, CallConvKind callConv, uint8_t intArgMask = K_CALL_ARG_MASK_ALL, CallFloatArgs floatArgMask = K_CALL_ARG_MASK_ALL, bool fixedSystemVPrototype = false);
    void emitCallReg(MicroReg reg, CallConvKind callConv, uint8_t intArgMask = K_CALL_ARG_MASK_ALL, CallFloatArgs floatArgMask = K_CALL_ARG_MASK_ALL);
    void emitAlignedCallReg(MicroReg reg, CallConvKind callConv, AlignedCallStack stack, uint8_t intArgMask, CallFloatArgs floatArgMask);
    void emitJumpToLabel(MicroCond cpuCond, MicroOpBits opBits, MicroLabelRef labelRef);
    void emitJumpReg(MicroReg reg, std::span<const MicroLabelRef> targetLabels = {});
    void emitLoadLabelAddress(MicroReg reg, MicroLabelRef labelRef);
    void emitJumpTableData(std::span<const MicroLabelRef> targetLabels);
    void emitLoadRegMem(MicroReg reg, MicroReg memReg, uint64_t memOffset, MicroOpBits opBits);
    void emitLoadVolatileRegMem(MicroReg reg, MicroReg memReg, uint64_t memOffset, MicroOpBits opBits);
    void emitStoreVolatileMemReg(MicroReg memReg, uint64_t memOffset, MicroReg reg, MicroOpBits opBits);
    void emitLoadVecRegMem(MicroReg regDst, MicroReg memReg, uint64_t memOffset, MicroOpBits opBits);
    void emitVecUnaryRegMem(MicroReg regDst, MicroReg memReg, uint64_t memOffset, MicroOp op, MicroOpBits opBits);
    void emitVecInsertHigh64Amc(MicroReg regDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsBaseMul);
    void emitVecUnaryAmcRegMem(MicroReg regDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsBaseMul, MicroOp op, MicroOpBits opBits);
    void emitStoreVecMemReg(MicroReg memReg, uint64_t memOffset, MicroReg regSrc, MicroOpBits opBits);
    void emitVecShuffleRegRegImm(MicroReg regDst, MicroReg regSrc, uint8_t control, MicroOpBits opBits);
    void emitVecGatherS32(MicroReg regDst, MicroReg baseReg, MicroReg indicesReg);
    void emitLoadRegImm(MicroReg reg, const ApInt& value, MicroOpBits opBits);
    void emitLoadRegPtrImm(MicroReg reg, uint64_t value);
    void emitLoadRegPtrReloc(MicroReg reg, uint64_t value, ConstantRef constantRef = ConstantRef::invalid(), const Symbol* targetSymbol = nullptr);
    void emitLoadRegTlsSlot(MicroReg dstReg, MicroReg indexReg);
    void emitLoadRegThreadMem(MicroReg dstReg, MicroReg offsetReg);
    void emitLoadRegDataSegmentReloc(MicroReg reg, DataSegmentKind kind, uint32_t offset, bool privateGlobal = false, const Symbol* targetSymbol = nullptr);
    void emitLoadRegReg(MicroReg regDst, MicroReg regSrc, MicroOpBits opBits);
    void emitLoadSignedExtendRegMem(MicroReg reg, MicroReg memReg, uint64_t memOffset, MicroOpBits numBitsDst, MicroOpBits numBitsSrc);
    void emitLoadSignedExtendRegReg(MicroReg regDst, MicroReg regSrc, MicroOpBits numBitsDst, MicroOpBits numBitsSrc);
    void emitLoadZeroExtendRegMem(MicroReg reg, MicroReg memReg, uint64_t memOffset, MicroOpBits numBitsDst, MicroOpBits numBitsSrc);
    void emitLoadZeroExtendRegReg(MicroReg regDst, MicroReg regSrc, MicroOpBits numBitsDst, MicroOpBits numBitsSrc);
    void emitLoadAddressRegMem(MicroReg reg, MicroReg memReg, uint64_t memOffset, MicroOpBits opBits);
    void emitLoadAmcRegMem(MicroReg regDst, MicroOpBits opBitsDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsSrc);
    void emitLoadAmcMemReg(MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsBaseMul, MicroReg regSrc, MicroOpBits opBitsSrc);
    void emitLoadAmcMemImm(MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsBaseMul, const ApInt& value, MicroOpBits opBitsValue);
    void emitLoadAddressAmcRegMem(MicroReg regDst, MicroOpBits opBitsDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsValue);
    void emitLoadMemReg(MicroReg memReg, uint64_t memOffset, MicroReg reg, MicroOpBits opBits);
    void emitLoadMemImm(MicroReg memReg, uint64_t memOffset, const ApInt& value, MicroOpBits opBits);
    void emitCmpRegReg(MicroReg reg0, MicroReg reg1, MicroOpBits opBits);
    void emitVecTestReg(MicroReg reg);
    void emitCmpMemReg(MicroReg memReg, uint64_t memOffset, MicroReg reg, MicroOpBits opBits);
    void emitCmpMemImm(MicroReg memReg, uint64_t memOffset, const ApInt& value, MicroOpBits opBits);
    void emitCmpRegImm(MicroReg reg, const ApInt& value, MicroOpBits opBits);
    void emitSetCondReg(MicroReg reg, MicroCond cpuCond);
    void emitLoadCondRegReg(MicroReg regDst, MicroReg regSrc, MicroCond setType, MicroOpBits opBits);
    void emitClearReg(MicroReg reg, MicroOpBits opBits);
    void emitOpUnaryMem(MicroReg memReg, uint64_t memOffset, MicroOp op, MicroOpBits opBits);
    void emitOpUnaryReg(MicroReg reg, MicroOp op, MicroOpBits opBits);
    void emitConvertIntToFloat(MicroReg regDst, MicroReg regSrc, MicroOpBits dstBits, MicroOpBits srcBits);
    void emitOpBinaryRegReg(MicroReg regDst, MicroReg regSrc, MicroOp op, MicroOpBits opBits);
    void emitOpBinaryRegMem(MicroReg regDst, MicroReg memReg, uint64_t memOffset, MicroOp op, MicroOpBits opBits);
    void emitOpBinaryRegRegMem(MicroReg regDst, MicroReg regLeft, MicroReg memBase, uint64_t memOffset, MicroOp op, MicroOpBits opBits);
    void emitOpBinaryRegRegAmcMem(MicroReg regDst, MicroReg regLeft, MicroReg memBase, MicroReg memIndex, uint64_t scale, uint64_t offset, MicroOp op, MicroOpBits opBits);
    void emitOpTernaryRegRegMem(MicroReg regDst, MicroReg regLeft, MicroReg memBase, uint64_t memOffset, MicroOp op, MicroOpBits opBits);
    void emitOpBinaryRegAmcMem(MicroReg regDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOp op, MicroOpBits opBits);
    void emitOpBinaryMemReg(MicroReg memReg, uint64_t memOffset, MicroReg reg, MicroOp op, MicroOpBits opBits);
    void emitAddCarryRegImm(MicroReg reg, uint64_t value, MicroOpBits opBits);
    void emitOpBinaryRegImm(MicroReg reg, const ApInt& value, MicroOp op, MicroOpBits opBits);
    void emitOpBinaryMemImm(MicroReg memReg, uint64_t memOffset, const ApInt& value, MicroOp op, MicroOpBits opBits);
    void emitOpTernaryRegRegReg(MicroReg reg0, MicroReg reg1, MicroReg reg2, MicroOp op, MicroOpBits opBits);
    void emitCompareExchangeRegMemReg(MicroReg reg0, MicroReg memReg, uint64_t memOffset, MicroReg reg2, MicroOpBits opBits);
    void emitOpBinaryRegRegReg(MicroReg regDst, MicroReg regSrc1, MicroReg regSrc2, MicroOp op, MicroOpBits opBits);
    void emitOpBinaryRegRegImm(MicroReg regDst, MicroReg regSrc, const ApInt& value, MicroOp op, MicroOpBits opBits);
    void emitVecUnaryRegReg(MicroReg regDst, MicroReg regSrc, MicroOp op, MicroOpBits opBits);
    void emitOpTernaryRegRegRegImm(MicroReg regDst, MicroReg regSrc1, MicroReg regSrc2, uint8_t value, MicroOp op, MicroOpBits opBits);

private:
    std::pair<MicroInstrRef, MicroInstr&> addInstructionWithRef(MicroInstrOpcode op, uint8_t numOperands);
    MicroInstr&                           addInstruction(MicroInstrOpcode op, uint8_t numOperands);

    // Appends an instruction, each operand stored through the field its type names.
    template<typename... OPERANDS>
    MicroInstrRef emit(MicroInstrOpcode op, const OPERANDS&... operands);

    TaskContext*                 ctx_ = nullptr;
    MicroStorage                 instructions_;
    MicroOperandStorage          operands_;
    MicroBuilderFlags            flags_ = MicroBuilderFlagsE::Zero;
    DebugSourceInfo              currentDebugSourceInfo_;
    std::vector<DebugInlineSite> debugInlineSites_;
    const WarningPolicy*         currentSourceWarningPolicy_ = nullptr;
    // Sanity consumes this sparse provenance before any optimizing rewrite runs.
    std::optional<std::unordered_map<MicroInstrRef, const WarningPolicy*>> sourceWarningPolicies_;
    const Symbol*                                                          printSymbol_             = nullptr;
    bool                                                                   usesIntReturnRegOnRet_   = true;
    bool                                                                   usesFloatReturnRegOnRet_ = true;
    uint64_t                                                               extraReturnRegsOnRet_    = 0;
    // One bit per 32-bit lane of the float return register that the caller observes.
    uint8_t                      floatReturnLaneMask_ = 15;
    std::vector<Utf8>            printPassOptions_;
    Runtime::BuildCfgBackend     backendBuildCfg_{};
    std::vector<MicroInstrRef>   labels_;
    std::vector<MicroRelocation> relocations_;
    bool                         hasRelocationsToPrune_ = false;
    // A builder is made for every function lowered, and an empty node-based table still
    // allocates: each of these exists once something is recorded in it.
    std::optional<std::unordered_map<MicroReg, SmallVector<MicroReg>>> virtualRegForbiddenPhysRegs_;
    std::optional<std::unordered_set<MicroReg>>                        preservedVirtualCopyRegs_;
    std::optional<std::unordered_set<MicroReg>>                        immutableStorageBases_;
    std::optional<std::unordered_set<MicroReg>>                        forwardableStorageBases_;
    MicroControlFlowGraph                                              controlFlowGraph_;
    uint64_t                                                           controlFlowGraphStorageRevision_ = 0;
    bool                                                               hasControlFlowGraph_             = false;
};

SWC_END_NAMESPACE();
