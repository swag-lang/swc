#pragma once
#include "Backend/Micro/MicroInstr.h"
#include "Backend/Micro/MicroMatch.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Backend/Micro/MicroPassHelpers.h"
#include "Backend/Micro/Passes/Pass.Peephole.Core.h"
#include "Support/Core/RefTypes.h"

SWC_BEGIN_NAMESPACE();

class MicroStorage;
class MicroOperandStorage;
class Encoder;
class MicroBuilder;

namespace PostRaPeephole
{
    using MicroOptimizationLimits::PostRAPeepholeLiveness::K_MAX_LIVENESS_WINDOW;

    using Action = MicroPeephole::Action;

    struct Context : MicroPeephole::RewriteQueue<Action>
    {
        const Encoder* encoder        = nullptr;
        MicroBuilder*  builder        = nullptr;
        MicroReg       stackPointer   = MicroReg::invalid();
        MicroReg       framePointer   = MicroReg::invalid();
        MicroReg       localStackBase = MicroReg::invalid();
        MicroReg       floatReturn    = MicroReg::invalid();

        // Copy/const forwarding is only run while this is set (the first
        // post-RA sweep). See MicroPassContext::isFirstOptimizationSweep.
        bool allowForwarding = true;

        const MicroPassContext*             passContext = nullptr;
        MicroPassHelpers::MicroPhysLiveness physicalLiveness;
        uint32_t                            instructionIndex      = 0;
        bool                                physicalLivenessReady = false;

        // Per instruction slot, the integer registers whose upper half is
        // clear on entry, on every path. Computed on first use.
        std::vector<uint32_t> upperHalfZeroIn;
        bool                  upperHalfReady = false;
        bool                  upperHalfValid = false;

        // Whether nothing reads the CPU flags left after `ref`. The rules anchored on one
        // instruction ask it about that instruction in turn, each answer scanning ahead.
        // The scan only queues rewrites, so the last answer stays exact until the run
        // ends; run() forgets it before the next one.
        bool                  areCpuFlagsDeadAfter(MicroInstrRef ref) const;
        mutable MicroInstrRef lastFlagsDeadRef = MicroInstrRef::invalid();
        mutable bool          lastFlagsDead    = false;

        bool isUpperHalfZeroBefore(MicroInstrRef ref, MicroReg reg);
        bool isRegDeadAfterCurrent(MicroReg reg);
        bool isRegDeadAfter(MicroReg reg, uint32_t index);
        bool isFullyDeadAfter(MicroInstrRef ref, MicroReg reg, uint32_t visitLimit);

        bool claimAll(std::span<const MicroInstrRef> refs);
        bool claimAll(std::initializer_list<MicroInstrRef> refs)
        {
            return claimAll(std::span<const MicroInstrRef>{refs.begin(), refs.size()});
        }
        bool isPrivateFrameBase(MicroReg reg) const;
    };

    // The operands of an unclaimed copy between two distinct integer registers, neither of them the
    // private frame base. Null for any other instruction. The other forms also bound its width.
    const MicroInstrOperand* distinctIntCopy(const Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    const MicroInstrOperand* scalarIntCopy(const Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    const MicroInstrOperand* fullIntCopy(const Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);

    // Whether the encoder would still have to legalize this form. Legalization has already run,
    // so a rewrite is only allowed to a form that needs none.
    bool hasConformanceIssue(const Context& ctx, const MicroInstr& inst, const MicroInstrOperand* ops);
    bool hasConformanceIssue(const Context& ctx, const MicroInstr& inst, std::span<const MicroInstrOperand> ops);
    bool hasConformanceIssue(const Context& ctx, MicroInstrOpcode op, std::span<const MicroInstrOperand> ops);

    // The indexed loads of `result` then `other` that end before `afterRef`, with the operands that
    // extend both into a wider value. The second address must not read the widened result.
    struct WidenableAmcLoadPair
    {
        MicroInstrRef     resultRef;
        MicroInstrRef     otherRef;
        MicroInstrOperand resultOps[7];
        MicroInstrOperand otherOps[7];

        bool match(const Context& ctx, MicroInstrRef afterRef, MicroReg result, MicroReg other, MicroOpBits bits, MicroOpBits extendedBits)
        {
            const auto [otherLoadRef, otherLoad, otherLoadOps]    = ctx.previousView(afterRef);
            const auto [resultLoadRef, resultLoad, resultLoadOps] = ctx.previousView(otherLoadRef);
            if (!MicroMatch::isIndexedLoad(otherLoad, otherLoadOps, other, bits) ||
                !MicroMatch::isIndexedLoad(resultLoad, resultLoadOps, result, bits) ||
                result == otherLoadOps[1].reg || result == otherLoadOps[2].reg)
                return false;

            resultRef = resultLoadRef;
            otherRef  = otherLoadRef;
            std::copy_n(resultLoadOps, 7, resultOps);
            std::copy_n(otherLoadOps, 7, otherOps);
            for (MicroInstrOperand* loadOps : {resultOps, otherOps})
            {
                loadOps[3].opBits = extendedBits;
                loadOps[4].opBits = bits;
            }
            return true;
        }
    };

    // The overflow-free average of 'result' and 'other', up to the instruction that adds or subtracts
    // the merged bits:
    //
    //     merged = result
    //     merged &|= other
    //     result ^= other
    //     result >>= 1
    struct AverageSteps
    {
        MicroInstrRef            copyRef;
        MicroInstrRef            mergeRef;
        MicroInstrRef            xorRef;
        MicroInstrRef            shiftRef;
        const MicroInstr*        merge    = nullptr;
        const MicroInstr*        shift    = nullptr;
        const MicroInstrOperand* mergeOps = nullptr;
        const MicroInstrOperand* xorOps   = nullptr;
        const MicroInstrOperand* shiftOps = nullptr;
        MicroReg                 other;

        bool match(const Context& ctx, MicroInstrRef lastRef, MicroReg result, MicroReg merged, MicroOp mergeOp, MicroOpBits bits, MicroOpBits copyBits)
        {
            const auto shiftView = ctx.previousView(lastRef);
            const auto xorView   = ctx.previousView(shiftView.ref);
            const auto mergeView = ctx.previousView(xorView.ref);
            const auto copyView  = ctx.previousView(mergeView.ref);
            if (!MicroMatch::isBinaryImm(shiftView.inst, shiftView.ops, result, bits, MicroOp::ShiftRight, 1) ||
                !MicroMatch::isInstruction(xorView.inst, xorView.ops, MicroInstrOpcode::OpBinaryRegReg))
                return false;
            other = xorView.ops[1].reg;
            if (!other.isInt() || other == result || other == merged ||
                !MicroMatch::isBinary(xorView.inst, xorView.ops, result, other, bits, MicroOp::Xor) ||
                !MicroMatch::isBinary(mergeView.inst, mergeView.ops, merged, other, bits, mergeOp) ||
                !MicroMatch::isCopy(copyView.inst, copyView.ops, merged, result, copyBits))
                return false;

            copyRef  = copyView.ref;
            mergeRef = mergeView.ref;
            xorRef   = xorView.ref;
            shiftRef = shiftView.ref;
            merge    = mergeView.inst;
            shift    = shiftView.inst;
            mergeOps = mergeView.ops;
            xorOps   = xorView.ops;
            shiftOps = shiftView.ops;
            return true;
        }
    };

    using PatternFn = bool (*)(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);

    using PatternRegistry = MicroPeephole::PatternRegistry<PatternFn>;

    bool isTriviallyErasableNoEffect(const MicroInstr& inst, const MicroInstrOperand* ops);
    bool isRedundantFallthroughJumpToNextLabel(const Context& ctx, MicroInstrRef ref, const MicroInstr& inst, const MicroInstrOperand* ops);

    bool tryEraseTrivial(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldDeadScalarMemoryUpdate(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryErasePrivateFrameReloadAfterBranch(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool forwardPrivateFrameReloads(Context& ctx);
    bool reuseLocalStoresForSpillReloads(MicroPassContext& context);
    bool tryFoldClearIntoResultCopy(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryEraseRepeatedImmediate(Context& ctx, MicroInstrRef defRef, const MicroInstr& defInst);
    bool tryEraseRedundantIntegerSelfCopy(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryEraseByteZeroExtendAfterSubtract(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldByteLoadSubtractExtend(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryDropSignExtendBeforeNarrowCompare(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryInvertBranchOverJump(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryThreadJumpToJump(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryMergeWideZeroStores(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryEraseRepeatedVectorClear(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryEraseFloatClearBeforeFullWrite(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldFloatReturnSelectDiamond(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldCarryMask(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldCanonicalMaskTest(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldZeroComparisonMask(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldCarryArithmetic(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldWidenedCarryArithmetic(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldCarrySelectOfStep(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldCarryComparisonSum(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldZeroTestBooleanSum(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryNarrowBitwiseZeroExtensions(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldCarryOffset(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldCarrySelectOfConstants(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryNarrowShiftedBoolean(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryShortenAddressUnitOffset(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryShortenAddressAdd(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldOffsetIntoPriorSum(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldScaledAdd(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldScaledOffsetAddressAdd(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldIndexedAddressIntoLoads(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldMaskedDoubleIntoAddress(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldPointerAddIntoNextLoad(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldAddIntoFieldAddress(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryReuseNegationForSignSelect(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldBooleanOrSelect(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryNarrowZeroExtendedShift(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldZeroExtendedBooleanCompare(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryEraseBooleanRecanonicalization(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldBooleanRetest(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldSubtractBoolean(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryInvertZeroSelect(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryClearZeroBeforeSelect(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryExtractHighByte(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryNarrowTruncatedRightShift(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryExtractSignBoolean(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryClearBeforeSetCondition(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryUseTestForDeadMask(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryEraseDeadCompare(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryEraseRepeatedCompare(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryReuseFlagsForBooleanTest(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryEraseCompareAtJoin(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldConstantBooleanSet(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldConditionalBitwiseNot(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldConditionalAddSubtract(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldFloatReturnXorCopyChain(Context& ctx, MicroInstrRef firstCopyRef, const MicroInstr& firstCopyInst);
    bool tryFoldSignedAddOverflow(Context& ctx, MicroInstrRef testRef, const MicroInstr& testInst);
    bool tryReuseAddFlagsForUnsignedWrap(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryReuseFlagsForCompare(Context& ctx, MicroInstrRef cmpRef, const MicroInstr& cmpInst);
    bool tryReuseFlagsForSelfTest(Context& ctx, MicroInstrRef testRef, const MicroInstr& testInst);
    bool tryReuseMemoryFlagsForCompare(Context& ctx, MicroInstrRef cmpRef, const MicroInstr& cmpInst);
    bool tryFoldZeroBooleanProduct(Context& ctx, MicroInstrRef multiplyRef, const MicroInstr& multiplyInst);
    bool tryFoldUnsignedAverage(Context& ctx, MicroInstrRef addRef, const MicroInstr& addInst);
    bool tryFoldNarrowUnsignedAverage(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryForwardLoadRegImm(Context& ctx, MicroInstrRef defRef, const MicroInstr& defInst);
    bool tryEraseUnobservedFloatSwapPair(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldCopyRoundTrip(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryRetargetUnaryResultCopy(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryInvertResultZeroSelect(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryRetargetAddressResultCopy(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryFoldCommutativeAddressCopy(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryCommuteBinaryResultCopy(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryRetargetFloatConversionBeforeCompare(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryNarrowShiftCountCopy(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryNarrowCopyBefore32BitWrite(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryNarrowCopyOf32BitResult(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldRepeatedZeroExtend(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryHoistNarrowZeroExtendAcrossUnary(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldByteSwapLoad(Context& ctx, MicroInstrRef swapRef, const MicroInstr& swapInst);
    bool tryRetargetNarrowZeroSelect(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryRetargetNarrowAbsoluteDifference(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryRetargetNarrowSelectCascade(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryWidenNarrowSelectGraph(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    void eraseRedundantUpperHalfClears(Context& ctx);
    void rewriteUnobservedPartialWrites(Context& ctx);
    void optimizeFloatInstructions(Context& ctx, bool eraseClears = false);
    void foldFloatMemoryOperands(Context& ctx);
    bool areFloatUpperLanesDeadAfter(Context& ctx, MicroInstrRef afterRef, MicroReg reg, MicroOpBits copiedBits);
    bool tryLoadIntoFirstFloatConsumer(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldAddMultiplyResultCopy(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldIntegerAddResultCopy(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryRetargetLoadedValueBeforeOffset(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryRetargetOffsetSelectResult(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryFoldMaskedIndexIncrement(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryFoldSignedAverage(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryFoldUnsignedCeilAverage64(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryFoldUnsignedCeilAverage(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryRetargetSelectedIntermediate(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryRetargetSelectedValueCopy(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryFoldConditionalCascadeResultCopy(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryFoldConditionalChainResultCopy(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryFoldConditionalResultCopy(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryRetargetNegatedConditionalResultCopy(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryFoldCopyIntoIntegerAdd(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryFactorCommonConditionalShift(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryFactorCommonConditionalShiftNoCopy(Context& ctx, MicroInstrRef compareRef, const MicroInstr& compareInst);
    bool tryFactorCommonConditionalShiftBare(Context& ctx, MicroInstrRef compareRef, const MicroInstr& compareInst);
    bool tryFactorNarrowConditionalShift(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryFoldByteMultiplySelectCopies(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryFoldIndexedByteAverage(Context& ctx, MicroInstrRef loadRef, const MicroInstr& loadInst);
    bool tryFoldIndexedByteSaturatingAdd(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryFactorCommonConditionalBinary(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryFoldSelectedIntegerAdd(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryForwardCopySource(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryCoalesceLocalCopyChain(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryForwardSiblingCopy(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryForwardVectorCopy(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryForwardCopy(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryEraseRedundantCopy(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryCanonicalizeZeroToClear(Context& ctx, MicroInstrRef defRef, const MicroInstr& defInst);
    bool tryFoldCopyIntoFloatBinary(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryFoldCopyIntoIntegerMultiply(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryFoldCopyIntoRotateImm(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryFoldNotIntoAndNot(Context& ctx, MicroInstrRef notRef, const MicroInstr& notInst);
    bool tryFoldMultiplyIntoResultCopy(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryFoldFloatBinaryIntoResultCopy(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryFoldFloatSqrtResultCopy(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryFoldMultiplyShiftResultCopy(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryEraseCompareAfterBranch(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldBorrowDifference(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldCopyIntoVecShiftImm(Context& ctx, MicroInstrRef copyRef, const MicroInstr& copyInst);
    bool tryFoldLoadIntoTest(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldLoadIntoNarrowExtract(Context& ctx, MicroInstrRef ref, const MicroInstr& inst);
    bool tryFoldLoadIntoBinary(Context& ctx, MicroInstrRef loadRef, const MicroInstr& loadInst);
    bool tryFoldIndexedFloatAccumulation(Context& ctx, MicroInstrRef loadRef, const MicroInstr& loadInst);
    bool tryFoldIndexedFloatCompare(Context& ctx, MicroInstrRef loadRef, const MicroInstr& loadInst);
    bool tryFoldIndexedHigh64Insert(Context& ctx, MicroInstrRef loadRef, const MicroInstr& loadInst);
    bool tryEraseScalarReturnConversionClear(Context& ctx, MicroInstrRef clearRef, const MicroInstr& clearInst);
    bool tryShareReturnEpilogue(Context& ctx, MicroInstrRef branchRef, const MicroInstr& branchInst);
    bool tryUseSelfOperandForFloatBinary(Context& ctx, MicroInstrRef opRef, const MicroInstr& opInst);
    bool tryEraseOverwrittenStore(Context& ctx, MicroInstrRef storeRef, const MicroInstr& storeInst);
    bool tryEraseRedundantStoreReload(Context& ctx, MicroInstrRef storeRef, const MicroInstr& storeInst);
    bool tryEraseStoreOfReloadedValue(Context& ctx, MicroInstrRef storeRef, const MicroInstr& storeInst);
    bool tryMoveSpillReloadBeforeSourceOverwrite(Context& ctx, MicroInstrRef storeRef, const MicroInstr& storeInst);
    bool tryForwardStoredValueToReload(Context& ctx, MicroInstrRef storeRef, const MicroInstr& storeInst);
    bool tryForwardStoredValueToIntegerOperand(Context& ctx, MicroInstrRef storeRef, const MicroInstr& storeInst);

    // Proves that a later definition overwrites every materialized bit without
    // an intervening read. Byte/word definitions retain other integer bits.
    bool regIsDeadAfter(const Context& ctx, MicroInstrRef fromRef, MicroReg reg, MicroOpBits materializedBits = MicroOpBits::B64);
}

SWC_END_NAMESPACE();
