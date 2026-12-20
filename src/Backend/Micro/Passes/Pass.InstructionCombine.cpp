#include "pch.h"
#include "Backend/Micro/Passes/Pass.InstructionCombine.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroPassContext.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/Passes/Pass.InstructionCombine.Internal.h"
#include "Backend/Micro/Passes/Pass.SlpVectorize.Internal.h"
#include "Compiler/Sema/Symbol/IdentifierManager.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.h"
#include "Main/TaskContext.h"
#include "Support/Report/Assert.h"

// Pre-RA instruction combiner on virtual registers.
//
// Architecture
// ------------
// Each combine rule is a self-contained function (one per file, see
// Pass.InstructionCombine.*.cpp) that receives a Context and an anchor
// instruction, decides whether it applies, and emits typed Actions
// describing the rewrite. Patterns are registered against the opcode(s)
// they anchor on, so the scan loop does one table lookup per instruction
// rather than a cascading if/else.
//
// SSA queries run on the un-mutated IR throughout the scan; actions are
// applied as a batch once every pattern has had a chance. The pass manager
// invalidates the shared SSA state afterwards and the next optimization
// iteration rebuilds it.

SWC_BEGIN_NAMESPACE();

namespace
{
    using namespace InstructionCombine;

    PatternRegistry buildRegistry()
    {
        PatternRegistry r;
        r.add(MicroInstrOpcode::OpBinaryRegImm, tryDivideBoundedByConstant);
        r.add(MicroInstrOpcode::OpBinaryRegImm, tryPairRemainderWithDivision);
        r.add(MicroInstrOpcode::OpBinaryRegImm, tryOpBinaryRegImm);
        r.add(MicroInstrOpcode::OpBinaryRegImm, tryFoldRedundantMaskBeforeShift);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryDivideBoundedByConstant);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryPairRemainderWithDivision);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryDropFloatOrderedGuard);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryFoldSelfUnorderedTest);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryAccumulateFloatCompareMask);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryBypassShiftCountMask);
        r.add(MicroInstrOpcode::OpBinaryRegRegReg, tryBypassShiftCountMask);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryBypassShiftCountExtension);
        r.add(MicroInstrOpcode::OpBinaryRegRegReg, tryBypassShiftCountExtension);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryFoldAbsoluteValueSignMask);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryOpBinaryRegReg);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryFoldConstBinaryRhs);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryFoldConstantLhs);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryFuseInPlaceUpdate);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryReadCopyInSelfOperation);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryFoldShiftAddIntoScaledAddress);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryFoldMultiplyAddIntoScaledAddress);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryFoldCopyAddIntoAddress);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryFoldPureResultCopy);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryFoldCaseRangePair);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryThreeOperandShift);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryRecognizeByteSwap);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryPackAdjacentByteLoads);
        r.add(MicroInstrOpcode::LoadAddrAmcRegMem, tryFoldPureResultCopy);
        r.add(MicroInstrOpcode::LoadAddrAmcRegMem, trySplitWideAddressScale);
        r.add(MicroInstrOpcode::LoadAddrAmcRegMem, tryPeelScaledIndexConstant);
        r.add(MicroInstrOpcode::LoadAddrAmcRegMem, tryFoldAddressOperandConstant);
        r.add(MicroInstrOpcode::LoadAddrRegMem, tryFoldComplementPlusOne);
        r.add(MicroInstrOpcode::OpUnaryReg, tryFoldComplementOfDecrement);
        r.add(MicroInstrOpcode::OpUnaryReg, tryFoldComplementedSum);
        r.add(MicroInstrOpcode::OpBinaryRegRegReg, tryFoldPureResultCopy);
        r.add(MicroInstrOpcode::OpBinaryRegImm, tryFuseInPlaceUpdate);
        r.add(MicroInstrOpcode::OpBinaryRegMem, tryFactorReloadedProduct);
        r.add(MicroInstrOpcode::OpBinaryRegMem, tryFuseInPlaceUpdate);
        r.add(MicroInstrOpcode::LoadRegMem, tryMemoryFoldTriple);
        r.add(MicroInstrOpcode::LoadAmcRegMem, tryExtractIndexedVectorLane);
        r.add(MicroInstrOpcode::LoadAmcRegMem, tryMemoryFoldAmcTriple);
        r.add(MicroInstrOpcode::LoadAmcRegMem, tryReuseAmcLoadForClearLowestBit);
        r.add(MicroInstrOpcode::LoadAmcRegMem, tryFoldAmcLoadIntoRegOp);
        r.add(MicroInstrOpcode::LoadZeroExtAmcRegMem, tryFoldAmcLoadIntoRegOp);
        r.add(MicroInstrOpcode::LoadVecRegMem, tryFoldVecLoadIntoWiden);
        r.add(MicroInstrOpcode::LoadRegMem, tryFoldVecLoadIntoWiden);
        r.add(MicroInstrOpcode::LoadAmcRegMem, tryFoldVecLoadIntoWiden);
        r.add(MicroInstrOpcode::LoadVecRegMem, tryFoldVecLoadIntoFullUnary);
        r.add(MicroInstrOpcode::LoadRegMem, tryFoldVecLoadIntoFullUnary);
        r.add(MicroInstrOpcode::LoadAmcRegMem, tryFoldVecLoadIntoFullUnary);
        r.add(MicroInstrOpcode::LoadRegPtrReloc, tryFoldGlobalMemoryOp);
        r.add(MicroInstrOpcode::LoadVecRegMem, tryScalarizeVectorLoad);
        r.add(MicroInstrOpcode::LoadRegMem, tryScalarizeVectorLoad);
        r.add(MicroInstrOpcode::LoadVecRegMem, tryBuildVectorFromStores);
        r.add(MicroInstrOpcode::LoadRegMem, tryBuildVectorFromStores);
        r.add(MicroInstrOpcode::LoadRegMem, tryBuildScalarFromStores);
        r.add(MicroInstrOpcode::VecUnaryAmcRegMem, tryFoldConstIndexAmc);
        r.add(MicroInstrOpcode::VecUnaryAmcRegMem, tryFoldLeaConstIntoAmcIndex);
        r.add(MicroInstrOpcode::VecUnaryRegMem, tryFoldLeaConstIntoMemBase);
        r.add(MicroInstrOpcode::VecUnaryRegMem, tryFoldMemoryAddressing);
        // The address computation folds into the load before the load folds
        // into its consumer: an indexed access has no memory-operand form, and
        // a plain one gets both folds across two sweeps.
        r.add(MicroInstrOpcode::LoadRegMem, tryFoldMemoryAddressing);
        r.add(MicroInstrOpcode::LoadRegMem, tryFoldAmcAddressedLoadIntoRegOp);
        r.add(MicroInstrOpcode::LoadRegMem, tryFoldLoadIntoRegOp);
        r.add(MicroInstrOpcode::LoadZeroExtRegMem, tryFoldLoadIntoRegOp);
        r.add(MicroInstrOpcode::LoadRegMem, tryFoldIndexedAddressIntoAccess);
        r.add(MicroInstrOpcode::OpBinaryRegMem, tryFoldIndexedAddressIntoAccess);
        r.add(MicroInstrOpcode::CmpMemImm, tryFoldIndexedAddressIntoCompare);
        r.add(MicroInstrOpcode::CmpMemReg, tryFoldIndexedAddressIntoCompare);
        r.add(MicroInstrOpcode::LoadAddrAmcRegMem, tryFoldIndexedAddressIntoAccesses);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryFoldCopiedSumIntoVectorAccesses);
        r.add(MicroInstrOpcode::LoadRegMem, tryFoldMergedIndexedAddressIntoAccess);
        r.add(MicroInstrOpcode::LoadMemReg, tryFoldMergedIndexedAddressIntoAccess);
        r.add(MicroInstrOpcode::LoadAmcRegMem, trySplitBoundedIndexSum);
        r.add(MicroInstrOpcode::OpBinaryRegAmcMem, trySplitBoundedIndexSum);
        r.add(MicroInstrOpcode::OpBinaryRegImm, trySplitWideLoopImmediate);
        r.add(MicroInstrOpcode::OpBinaryRegRegReg, tryCommuteFloatConstantLhs);
        r.add(MicroInstrOpcode::OpBinaryRegRegReg, tryPackLaneTrees);
        r.add(MicroInstrOpcode::LoadRegMem, tryLoadDirectlyIntoFloat);
        r.add(MicroInstrOpcode::LoadAmcRegMem, tryLoadDirectlyIntoFloat);
        r.add(MicroInstrOpcode::LoadMemReg, tryStoreLaneFromVectorRegister);
        r.add(MicroInstrOpcode::LoadAmcMemReg, tryStoreLaneFromVectorRegister);
        r.add(MicroInstrOpcode::LoadRegReg, tryReturnLaneWithoutGeneralRegister);
        r.add(MicroInstrOpcode::LoadRegReg, tryForwardStoredFloatLane);
        r.add(MicroInstrOpcode::LoadRegMem, tryFoldLoadIntoExtend);
        r.add(MicroInstrOpcode::LoadRegMem, tryFoldLoadIntoRegCompare);
        r.add(MicroInstrOpcode::LoadAmcRegMem, tryFoldAmcLoadIntoSignExtend);
        r.add(MicroInstrOpcode::LoadAmcRegMem, tryFoldAmcLoadIntoZeroExtend);
        r.add(MicroInstrOpcode::LoadAmcRegMem, tryFoldAmcLoadIntoCompare);
        r.add(MicroInstrOpcode::LoadAmcRegMem, tryFoldRightAmcLoadIntoCompare);
        r.add(MicroInstrOpcode::LoadZeroExtAmcRegMem, tryFoldZeroExtAmcLoadIntoCompare);
        r.add(MicroInstrOpcode::LoadAmcRegMem, tryFoldConstIndexAmc);
        r.add(MicroInstrOpcode::LoadAmcRegMem, tryUseOffsetRelatedIndex);
        r.add(MicroInstrOpcode::LoadSignedExtAmcRegMem, tryFoldConstIndexAmc);
        r.add(MicroInstrOpcode::LoadZeroExtAmcRegMem, tryFoldConstIndexAmc);
        r.add(MicroInstrOpcode::LoadAddrAmcRegMem, tryFoldConstIndexAmc);
        r.add(MicroInstrOpcode::LoadAmcMemReg, tryFoldConstIndexAmc);
        r.add(MicroInstrOpcode::LoadAmcMemImm, tryFoldConstIndexAmc);
        r.add(MicroInstrOpcode::CmpAmcImm, tryFoldConstIndexAmc);
        r.add(MicroInstrOpcode::CmpAmcReg, tryFoldConstIndexAmc);
        r.add(MicroInstrOpcode::OpBinaryRegAmcMem, tryFoldConstIndexAmc);
        r.add(MicroInstrOpcode::OpBinaryAmcMemReg, tryFoldConstIndexAmc);
        r.add(MicroInstrOpcode::OpBinaryAmcMemImm, tryFoldConstIndexAmc);
        r.add(MicroInstrOpcode::OpUnaryAmcMem, tryFoldConstIndexAmc);
        r.add(MicroInstrOpcode::LoadAmcRegMem, tryFoldLeaConstIntoAmcIndex);
        r.add(MicroInstrOpcode::LoadSignedExtAmcRegMem, tryFoldLeaConstIntoAmcIndex);
        r.add(MicroInstrOpcode::LoadZeroExtAmcRegMem, tryFoldLeaConstIntoAmcIndex);
        r.add(MicroInstrOpcode::LoadAddrAmcRegMem, tryFoldLeaConstIntoAmcIndex);
        r.add(MicroInstrOpcode::LoadAmcMemReg, tryFoldLeaConstIntoAmcIndex);
        r.add(MicroInstrOpcode::LoadAmcMemImm, tryFoldLeaConstIntoAmcIndex);
        r.add(MicroInstrOpcode::CmpAmcImm, tryFoldLeaConstIntoAmcIndex);
        r.add(MicroInstrOpcode::CmpAmcImm, tryFoldIndexedSignBit);
        r.add(MicroInstrOpcode::CmpAmcReg, tryFoldLeaConstIntoAmcIndex);
        r.add(MicroInstrOpcode::OpBinaryRegAmcMem, tryFoldLeaConstIntoAmcIndex);
        r.add(MicroInstrOpcode::OpBinaryAmcMemReg, tryFoldLeaConstIntoAmcIndex);
        r.add(MicroInstrOpcode::LoadRegMem, tryFoldLeaConstIntoMemBase);
        r.add(MicroInstrOpcode::LoadMemReg, tryFoldLeaConstIntoMemBase);
        r.add(MicroInstrOpcode::LoadMemReg, tryFoldConstStore);
        r.add(MicroInstrOpcode::LoadMemReg, tryEraseStoreOfLoadedValue);
        r.add(MicroInstrOpcode::LoadMemReg, tryFoldMemoryAddressing);
        r.add(MicroInstrOpcode::LoadRegMem, tryFoldRelocatedAddressIntoAccess);
        r.add(MicroInstrOpcode::LoadVecRegMem, tryFoldRelocatedAddressIntoAccess);
        r.add(MicroInstrOpcode::LoadMemReg, tryFoldRelocatedAddressIntoAccess);
        r.add(MicroInstrOpcode::CmpRegReg, tryDropDeadCompare);
        r.add(MicroInstrOpcode::CmpRegReg, tryReuseSubtractionFlags);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryFoldThreeWaySignTest);
        r.add(MicroInstrOpcode::CmpRegReg, tryReuseSaturatingAddFlags);
        r.add(MicroInstrOpcode::CmpRegImm, tryDropDeadCompare);
        r.add(MicroInstrOpcode::CmpRegImm, tryFoldVectorEqualityMask);
        r.add(MicroInstrOpcode::CmpRegImm, tryFoldWordCompareMask);
        r.add(MicroInstrOpcode::CmpRegImm, tryNormalizeSingleBitMaskCompare);
        r.add(MicroInstrOpcode::CmpRegImm, tryFoldMaskCompareIntoTest);
        r.add(MicroInstrOpcode::CmpRegImm, tryForwardBooleanByteRetest);
        r.add(MicroInstrOpcode::CmpRegImm, tryFoldThreeWaySignTest);
        r.add(MicroInstrOpcode::CmpRegImm, tryForwardMergedBooleanRetest);
        r.add(MicroInstrOpcode::CmpRegImm, tryFoldKnownCompareIntoSetcc);
        r.add(MicroInstrOpcode::CmpRegReg, tryFoldConstCompare);
        r.add(MicroInstrOpcode::TestRegImm, tryReuseShiftCarryForLowBitTest);
        r.add(MicroInstrOpcode::CmpAmcReg, tryFoldConstAmcCompare);
        r.add(MicroInstrOpcode::CmpAmcReg, tryBypassByteCopyInIndexedCompare);
        r.add(MicroInstrOpcode::CmpAmcReg, trySelectComparedIndexedLoad);
        r.add(MicroInstrOpcode::CmpAmcReg, tryReuseComparedIndexedLoad);
        r.add(MicroInstrOpcode::CmpRegImm, tryDropRangeProvedCompare);
        r.add(MicroInstrOpcode::CmpRegImm, tryNarrowByteRangeCompare);
        r.add(MicroInstrOpcode::CmpRegImm, tryNarrowCompareOfZeroExtension);
        r.add(MicroInstrOpcode::CmpRegImm, tryResolveRangeProvedBranch);
        r.add(MicroInstrOpcode::CmpRegReg, tryResolveRangeProvedBranch);
        r.add(MicroInstrOpcode::CmpRegImm, tryDropRepeatedGuard);
        r.add(MicroInstrOpcode::CmpRegReg, tryDropRepeatedGuard);
        r.add(MicroInstrOpcode::OpBinaryRegImm, tryResolveRangeProvedBranch);
        r.add(MicroInstrOpcode::OpBinaryRegImm, tryResolveDominatedOverflowGuard);
        r.add(MicroInstrOpcode::OpBinaryRegReg, tryResolveRangeProvedBranch);
        r.add(MicroInstrOpcode::LoadRegReg, tryFoldConstCopy);
        r.add(MicroInstrOpcode::LoadRegReg, tryDelayCopiedAddressIncrement);
        r.add(MicroInstrOpcode::LoadCondRegReg, tryReuseCompareOperandForSelect);
        r.add(MicroInstrOpcode::LoadCondRegReg, tryFoldBooleanSelect);
        r.add(MicroInstrOpcode::LoadCondRegReg, tryAddSelectedBoolean);
        r.add(MicroInstrOpcode::LoadCondRegReg, trySelectOnFloatCompareFlags);
        r.add(MicroInstrOpcode::LoadCondRegReg, tryFoldThreeWaySelects);
        r.add(MicroInstrOpcode::LoadCondRegReg, tryFoldChainedSelect);
        r.add(MicroInstrOpcode::LoadCondRegReg, deferNarrowSelect);
        // Narrowing the masked operation keeps the extend's work in a 32-bit
        // operation; dropping the extend first would leave the operation wide.
        r.add(MicroInstrOpcode::LoadZeroExtRegReg, tryNarrowMaskedArithmetic);
        r.add(MicroInstrOpcode::LoadZeroExtRegReg, tryWidenMaskedNarrowValue);
        r.add(MicroInstrOpcode::LoadZeroExtRegReg, tryNarrowExtend);
        r.add(MicroInstrOpcode::LoadZeroExtRegReg, tryDropRedundantZeroExtend);
        r.add(MicroInstrOpcode::LoadZeroExtRegReg, tryDropBooleanZeroExtend);
        r.add(MicroInstrOpcode::LoadSignedExtRegReg, tryNarrowBooleanDifference);
        r.add(MicroInstrOpcode::LoadRegReg, tryNarrowBooleanDifference);
        r.add(MicroInstrOpcode::LoadSignedExtRegReg, tryDropNonNegativeSignExtend);
        r.add(MicroInstrOpcode::LoadSignedExtRegReg, tryWidenBoundedSignedOffset);
        r.add(MicroInstrOpcode::LoadSignedExtRegReg, tryNarrowExtend);
        return r;
    }

    const PatternRegistry& registry()
    {
        static const PatternRegistry R = buildRegistry();
        return R;
    }

    bool runPerInstructionPatterns(Context& ctx, bool& outHasSecondStore)
    {
        // An instruction that carries a relocation is normally opaque to the combiner:
        // rewriting it to another opcode would leave the relocation pointing
        // at an encoding whose displacement the emitter no longer binds, and
        // the patch would then overwrite the first bytes of the function.
        // The global immediate-memory rule explicitly transfers its relocation to
        // the consumer. Skipping other anchors here handles rules rewriting their own anchor;
        // claimAll's relocated check handles rules that consume neighboring
        // instructions (a fused load-op-store must not swallow a RIP access).
        const PatternRegistry& reg                = registry();
        const auto             view               = ctx.storage->view();
        const auto             endIt              = view.end();
        bool                   hasMemoryProducer  = false;
        bool                   hasForwardableLoad = false;
        bool                   hasStore           = false;
        for (auto it = view.begin(); it != endIt; ++it)
        {
            if (it->op == MicroInstrOpcode::LoadRegMem || it->op == MicroInstrOpcode::LoadVecRegMem)
            {
                hasForwardableLoad |= hasMemoryProducer;
                hasMemoryProducer = true;
            }
            else if (it->op == MicroInstrOpcode::LoadMemReg)
            {
                // Only a store behind an earlier one can overwrite it.
                outHasSecondStore |= hasStore;
                hasStore          = true;
                hasMemoryProducer = true;
            }
            else if (it->op == MicroInstrOpcode::StoreVecMemReg)
            {
                hasMemoryProducer = true;
            }
            else if (it->op == MicroInstrOpcode::LoadMemImm)
            {
                outHasSecondStore |= hasStore;
                hasStore = true;
            }
            if (!ctx.relocated.empty() && ctx.isRelocated(it.current) && it->op != MicroInstrOpcode::LoadRegPtrReloc)
            {
                if (it->op == MicroInstrOpcode::LoadRegMem)
                    tryFoldGlobalUnaryMemoryOp(ctx, it.current, *it);
                else if (it->frameWriteGuard)
                    tryDropFrameWriteGuard(ctx, it.current, *it);
                continue;
            }
            for (const PatternFn fn : reg.patternsFor(it->op))
            {
                if (fn(ctx, it.current, *it))
                    break;
            }
        }
        // Forwarding needs a load after an earlier load or store.
        return hasForwardableLoad;
    }
}

Result MicroInstructionCombinePass::run(MicroPassContext& context)
{
    SWC_ASSERT(context.instructions != nullptr);
    SWC_ASSERT(context.operands != nullptr);
    if (context.instructions->count() == 0)
        return Result::Continue;

    // The optimization loop supplies shared SSA. Construct the fallback only
    // when this pass is run standalone.
    std::optional<MicroSsaState> localSsa;
    MicroSsaState&               ssaScratch = context.ssaState ? *context.ssaState : localSsa.emplace();
    const MicroSsaState*         ssa        = MicroSsaState::ensureFor(context, ssaScratch);

    // Retain the rewrite, relocation and loop-set capacities on this worker.
    // Every fact below describes one function and is reset before scanning it.
    thread_local Context ctx;
    ctx.claimed.clear();
    ctx.laneSourcePins.clear();
    ctx.actions.clear();
    ctx.relocated.clear();
    ctx.booleanMerges.clear();
    ctx.booleanMergesReady = false;
    ctx.pendingNarrowSelects.clear();
    ctx.narrowedSelects.clear();
    ctx.loopSlots.clear();
    ctx.reportCalls.clear();
    ctx.reportCallsReady         = false;
    ctx.guardDominatorsReady     = false;
    ctx.loopSlotsReady           = false;
    ctx.immutableBasesReady      = false;
    ctx.zeroExtendedFrameReady   = false;
    ctx.loopSlotsAll             = false;
    ctx.lastFrameDerivedAddress  = {};
    ctx.lastRelocatedAddress     = {};
    ctx.lastFlagsDeadRef         = MicroInstrRef::invalid();
    ctx.nextVirtualFloatRegIndex = 0;
    ctx.nextVirtualIntRegIndex   = 0;
    ctx.floatReadFits.fill(Context::FloatReadFit::Unknown);
    ctx.passContext  = &context;
    ctx.storage      = context.instructions;
    ctx.operands     = context.operands;
    ctx.ssa          = ssa;
    ctx.builder      = context.builder;
    ctx.stackPointer = CallConv::get(context.callConvKind).stackPointer;
    FlatKeyMap<uint32_t> borrowArgs;
    if (ctx.builder)
    {
        const auto& relocations = ctx.builder->codeRelocations();
        ctx.relocated.reserve(relocations.size());
        const bool    hasCompiler = context.taskContext && context.taskContext->hasCompiler();
        IdentifierRef enterBorrowId;
        IdentifierRef leaveBorrowId;
        if (!relocations.empty() && hasCompiler)
        {
            const IdentifierManager& idMgr = context.taskContext->idMgr();
            enterBorrowId                  = idMgr.runtimeFunction(IdentifierManager::RuntimeFunctionKind::ValueBorrowEnter);
            leaveBorrowId                  = idMgr.runtimeFunction(IdentifierManager::RuntimeFunctionKind::ValueBorrowLeave);
        }
        for (size_t index = 0; index < relocations.size(); ++index)
        {
            const MicroRelocation& reloc = relocations[index];
            if (reloc.instructionRef.isValid())
            {
                size_t& slot = ctx.relocated.getOrInsert(reloc.instructionRef.get());
                slot         = slot ? Context::K_NO_UNIQUE_RELOCATION : index + 1;
                if (hasCompiler && reloc.targetSymbol)
                {
                    const IdentifierRef idRef = reloc.targetSymbol->idRef();
                    // Registration passes four arguments; release passes the record alone.
                    if (idRef == enterBorrowId)
                        borrowArgs.getOrInsert(reloc.instructionRef.get()) = 4;
                    else if (idRef == leaveBorrowId)
                        borrowArgs.getOrInsert(reloc.instructionRef.get()) = 1;
                    else if (reloc.targetSymbol->isFunction() && reloc.targetSymbol->cast<SymbolFunction>().isPure() && !reloc.targetSymbol->cast<SymbolFunction>().isForeign())
                        borrowArgs.getOrInsert(reloc.instructionRef.get()) = K_PURE_CALLEE;
                }
            }
        }
    }

    // Balance complete chains before a local scaled-add rule breaks them apart.
    runBalancedAffineChains(ctx);

    bool       hasSecondStore       = false;
    const bool hasForwardableMemory = runPerInstructionPatterns(ctx, hasSecondStore);

    // Whole-IR scans with per-position state don't fit the anchor-per-instruction
    // dispatch. They emit into the same action queue so claim tracking works
    // uniformly with per-instruction patterns.
    if (hasForwardableMemory)
        runStoreToLoadForwarding(ctx);
    if (hasSecondStore)
        runDeadStoreElimination(ctx);
    runDropUnobservedBorrows(ctx, borrowArgs);

    runSelectNarrowing(ctx);

    // Widening a 32-bit copy changes a fact other rules read (its upper half
    // being zero) and claims the copy's readers. It runs only once no other
    // rule has anything left to do, so it neither races them in a sweep nor
    // takes their operands away.
    if (ctx.actions.empty())
    {
        const auto view  = ctx.storage->view();
        const auto endIt = view.end();
        for (auto it = view.begin(); it != endIt; ++it)
        {
            const bool widenable = it->op == MicroInstrOpcode::LoadRegReg || it->op == MicroInstrOpcode::LoadRegImm;
            if (widenable && (ctx.relocated.empty() || !ctx.isRelocated(it.current)))
                tryWidenCopyWithNarrowReaders(ctx, it.current, *it);
        }
    }

    // A narrow load widens after the copies: a copy it feeds is one of its
    // readers, and the copy's own widening would otherwise wait a sweep.
    if (ctx.actions.empty())
    {
        const auto view  = ctx.storage->view();
        const auto endIt = view.end();
        for (auto it = view.begin(); it != endIt; ++it)
        {
            if (it->op == MicroInstrOpcode::LoadRegMem || it->op == MicroInstrOpcode::LoadAmcRegMem)
                tryWidenLoadWithNarrowReaders(ctx, it.current, *it);
        }
    }

    if (ctx.actions.empty())
    {
        // Packed loop promotion exposes whole inputs only during the cleanup
        // after SLP. Fold their scalar lanes once the ordinary combines settle.
        SlpVectorize::foldPackedLaneSubtracts(context);
        return Result::Continue;
    }

    for (const Action& action : ctx.actions)
    {
        if (action.insert)
            ctx.storage->insertDerivedBefore(*ctx.operands, action.ref, action.newOp, std::span<const MicroInstrOperand>(action.ops, action.numOps));
        else
            MicroPeephole::applyAction(ctx, action);
    }

    context.passChanged = true;
    return Result::Continue;
}

SWC_END_NAMESPACE();
