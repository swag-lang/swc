#pragma once
#include "Backend/ABI/CallConv.h"
#include "Backend/Encoder/EncoderDebugInfo.h"
#include "Backend/Encoder/EncoderTypes.h"
#include "Backend/Micro/MicroReg.h"
#include "Backend/Micro/MicroTypes.h"
#include "Backend/RuntimeBackendConfig.h"
#include "Support/Core/ByteArray.h"
#include "Support/Core/PagedStore.h"
#include "Support/Math/ApInt.h"

SWC_BEGIN_NAMESPACE();

class TaskContext;
class SourceFile;
struct MicroInstr;
struct MicroInstrOperand;
struct MicroInstrUseDef;
class MicroBuilder;
class MicroEmitPass;
class MicroLegalizePass;
class Symbol;

enum class MicroConformanceIssueKind : uint8_t
{
    None,
    ClampImmediate,
    NormalizeOpBits,
    SplitLoadMemImm64,
    SplitLoadAmcMemImm64,
    RewriteLoadAddrAmcScale,
    RewriteLoadFloatRegImm,
    RewriteRegImmToRegReg,
    RewriteMemRegToRegReg,
    RewriteRegRegOperandToFixedReg,
    RewriteRegRegOperandAwayFromFixedReg,
};

struct MicroConformanceIssue
{
    MicroConformanceIssueKind kind             = MicroConformanceIssueKind::None;
    uint8_t                   operandIndex     = 0;
    uint64_t                  valueLimitU64    = 0;
    MicroOpBits               normalizedOpBits = MicroOpBits::Zero;
    MicroReg                  requiredReg;
    MicroReg                  forbiddenReg;
    MicroReg                  helperReg;
    MicroReg                  scratchReg;
    // A lowered operation can read a fixed operand and return in another register.
    MicroReg               resultReg;
    std::optional<MicroOp> replacementOp;
};

class Encoder
{
    friend class MicroBuilder;
    friend class MicroEmitPass;
    friend class MicroLegalizePass;
    friend struct MicroInstr;

public:
    uint32_t                                    size() const { return store_.size(); }
    const uint8_t*                              data() const;
    uint8_t                                     byteAt(uint32_t index) const;
    void                                        copyTo(std::span<std::byte> dst) const;
    void                                        clearDebugSourceRanges() { debugSourceRanges_.clear(); }
    void                                        addDebugSourceRange(uint32_t codeStartOffset, uint32_t codeEndOffset, const DebugSourceInfo& debugSourceInfo);
    const std::vector<EncoderDebugSourceRange>& debugSourceRanges() const { return debugSourceRanges_; }
    std::vector<EncoderDebugSourceRange>        releaseDebugSourceRanges() { return std::move(debugSourceRanges_); }
    // Whether the target can compute `dst = src1 op src2` for floats without
    // writing into one of its inputs. Where it cannot, the post-RA peephole
    // leaves the copy-then-operate pair alone.
    virtual bool                    supportsNonDestructiveFloatBinary() const { return false; }
    virtual bool                    supportsFusedFloatMultiplyAdd() const { return false; }
    virtual bool                    supportsCarryArithmetic() const { return false; }
    virtual bool                    supportsWideZeroStores() const { return false; }
    virtual bool                    supportsHighByteExtract(MicroReg, MicroReg) const { return false; }
    void                            setBackendBuildCfg(const Runtime::BuildCfgBackend& value) { backendBuildCfg_ = value; }
    const Runtime::BuildCfgBackend& backendBuildCfg() const { return backendBuildCfg_; }

    virtual void buildUnwindInfo(ByteArray&) const {}
    virtual void prepareUnwind(MicroBuilder& builder, CallConvKind callConv)
    {
        SWC_UNUSED(builder);
        SWC_UNUSED(callConv);
    }
    // Names the calling convention's frame register before encoding, so the
    // unwind builder can tell it from the other stack-pointer copies a prologue
    // makes.
    virtual void        setUnwindFrameRegister(MicroReg reg) { SWC_UNUSED(reg); }
    virtual void        beginUnwindRange(uint32_t offset) { SWC_UNUSED(offset); }
    virtual std::string formatRegisterName(MicroReg reg) const;
    virtual MicroReg    stackPointerReg() const = 0;

    // Whether legalization may still demand this exact register for some instruction, after
    // register allocation has already run. Those demands appear as conformance issues on a later
    // legalize sweep, so nothing in the instruction stream announces them beforehand - which is
    // why a register allocator cannot hand such a register to a value for a whole live range on
    // the strength of the claims it can see. Conservative default: assume any register may be
    // demanded, so a target that does not answer loses nothing but the opportunity.
    virtual bool mayDemandFixedRegisterLate(MicroReg reg) const
    {
        SWC_UNUSED(reg);
        return true;
    }

protected:
    TaskContext&       ctx() { return *(ctx_); }
    const TaskContext& ctx() const { return *(ctx_); }

    explicit Encoder(TaskContext& ctx);
    virtual ~Encoder() = default;
    virtual void resetCode();
    // Points the encoder at another function's job and drops what the previous function
    // encoded, keeping the pages. A worker lowers its functions through one encoder rather
    // than building one per function.
    virtual void     reset(TaskContext& ctx);
    virtual uint64_t currentOffset() const = 0;

    virtual void encodePush(MicroReg reg)                                                                                               = 0;
    virtual void encodePop(MicroReg reg)                                                                                                = 0;
    virtual void encodeNop()                                                                                                            = 0;
    virtual void encodeNopPadding(uint32_t numBytes)                                                                                    = 0;
    virtual void encodeTrap()                                                                                                           = 0;
    virtual void encodeBreakpoint()                                                                                                     = 0;
    virtual void encodeCpuId()                                                                                                          = 0;
    virtual void encodeXGetBv()                                                                                                         = 0;
    virtual void encodeVecClmulXorPair(MicroReg value, MicroReg factor, MicroReg addend, uint8_t first, uint8_t second, bool finishRun) = 0;
    virtual void encodeVecClmulXorQuad(MicroReg value, MicroReg factor, MicroReg addend, uint8_t first, uint8_t second, bool finishRun) = 0;
    virtual void encodeVecClmulXorQuadRun(MicroReg state, MicroReg input, MicroReg groups, bool shuffle)                                = 0;
    virtual void encodeVecWeightedByteSums(MicroReg result, MicroReg input, MicroReg groups)                                            = 0;
    virtual void encodeVecCarrylessProductSum16(MicroReg result, MicroReg input, MicroReg factors, bool finishRun)                      = 0;
    virtual void encodePrefetch(MicroReg memReg)                                                                                        = 0;
    virtual void encodeRet()                                                                                                            = 0;
    virtual void encodeVZeroUpper()                                                                                                     = 0;
    virtual void encodeCallRelative(Symbol* targetSymbol, CallConvKind callConv)                                                        = 0;
    virtual void encodeCallExtern(Symbol* targetSymbol, uint64_t targetAddress, CallConvKind callConv)                                  = 0;
    virtual void encodeCallReg(MicroReg reg, CallConvKind callConv)                                                                     = 0;
    virtual void encodeAlignedCallReg(MicroReg reg, CallConvKind callConv, AlignedCallStack stack)                                      = 0;
    virtual void encodeJump(MicroJump& jump, MicroCond cpuCond, MicroOpBits opBits)                                                     = 0;
    virtual void encodePatchJump(const MicroJump& jump, uint64_t offsetDestination)                                                     = 0;
    virtual void encodePatchJump(const MicroJump& jump)                                                                                 = 0;
    virtual void encodeJumpReg(MicroReg reg)                                                                                            = 0;
    virtual void encodeLoadRegMem(MicroReg reg, MicroReg memReg, uint64_t memOffset, MicroOpBits opBits)                                = 0;
    virtual void encodeLoadRegTlsSlot(MicroReg regDst, MicroReg indexReg)
    {
        SWC_UNUSED(regDst);
        SWC_UNUSED(indexReg);
    }
    virtual void encodeLoadRegThreadMem(MicroReg regDst, MicroReg offsetReg)
    {
        SWC_UNUSED(regDst);
        SWC_UNUSED(offsetReg);
    }

    virtual void encodeLoadVecRegMem(MicroReg regDst, MicroReg memReg, uint64_t memOffset, MicroOpBits opBits)                                                                                = 0;
    virtual void encodeVecUnaryRegMem(MicroReg regDst, MicroReg memReg, uint64_t memOffset, MicroOp op, MicroOpBits opBits)                                                                   = 0;
    virtual void encodeVecInsertHigh64Amc(MicroReg regDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsBaseMul)                                = 0;
    virtual void encodeVecUnaryAmcRegMem(MicroReg regDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsBaseMul, MicroOp op, MicroOpBits opBits) = 0;
    virtual void encodeStoreVecMemReg(MicroReg memReg, uint64_t memOffset, MicroReg regSrc, MicroOpBits opBits)                                                                               = 0;
    virtual void encodeVecShuffleRegRegImm(MicroReg regDst, MicroReg regSrc, uint64_t control, MicroOpBits opBits)                                                                            = 0;
    virtual void encodeVecGatherS32(MicroReg regDst, MicroReg baseReg, MicroReg indicesReg)                                                                                                   = 0;
    virtual void encodeLoadRegImm(MicroReg reg, const ApInt& value, MicroOpBits opBits)                                                                                                       = 0;
    virtual void encodeLoadRegImmCompact(MicroReg reg, const ApInt& value, MicroOpBits opBits)                                                                                                = 0;
    virtual void encodeLoadRegReg(MicroReg regDst, MicroReg regSrc, MicroOpBits opBits)                                                                                                       = 0;
    virtual void encodeLoadSignedExtendRegMem(MicroReg reg, MicroReg memReg, uint64_t memOffset, MicroOpBits numBitsDst, MicroOpBits numBitsSrc)                                              = 0;
    virtual void encodeLoadSignedExtendRegReg(MicroReg regDst, MicroReg regSrc, MicroOpBits numBitsDst, MicroOpBits numBitsSrc)                                                               = 0;
    virtual void encodeLoadZeroExtendRegMem(MicroReg reg, MicroReg memReg, uint64_t memOffset, MicroOpBits numBitsDst, MicroOpBits numBitsSrc)                                                = 0;
    virtual void encodeAddCarryRegImm(MicroReg regDst, uint64_t value, MicroOpBits bits)                                                                                                      = 0;
    virtual void encodeSubtractBorrowRegImm(MicroReg regDst, uint64_t value, MicroOpBits bits)                                                                                                = 0;
    virtual void encodeSubtractBorrowRegReg(MicroReg regDst, MicroReg regSrc, MicroOpBits bits)                                                                                               = 0;
    virtual void encodeLoadHighByteRegReg(MicroReg regDst, MicroReg regSrc)                                                                                                                   = 0;
    virtual void encodeLoadZeroExtendRegReg(MicroReg regDst, MicroReg regSrc, MicroOpBits numBitsDst, MicroOpBits numBitsSrc)                                                                 = 0;
    virtual void encodeLoadAddressRegMem(MicroReg reg, MicroReg memReg, uint64_t memOffset, MicroOpBits opBits)                                                                               = 0;
    virtual void encodeLoadAmcRegMem(MicroReg regDst, MicroOpBits opBitsDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsSrc)                  = 0;
    virtual void encodeLoadSignedExtendAmcRegMem(MicroReg regDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits numBitsDst, MicroOpBits numBitsSrc)    = 0;
    virtual void encodeLoadZeroExtendAmcRegMem(MicroReg regDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits numBitsDst, MicroOpBits numBitsSrc)      = 0;
    virtual void encodeLoadAmcMemReg(MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsBaseMul, MicroReg regSrc, MicroOpBits opBitsSrc)              = 0;
    virtual void encodeLoadAmcMemImm(MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsBaseMul, const ApInt& value, MicroOpBits opBitsValue)         = 0;
    virtual void encodeLoadAddressAmcRegMem(MicroReg regDst, MicroOpBits opBitsDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsValue)         = 0;
    virtual void encodeStoreZero32MemReg(MicroReg memReg, uint64_t memOffset, MicroReg zeroReg, bool finishRun)                                                                               = 0;
    virtual void encodeLoadMemReg(MicroReg memReg, uint64_t memOffset, MicroReg reg, MicroOpBits opBits)                                                                                      = 0;
    virtual void encodeLoadMemImm(MicroReg memReg, uint64_t memOffset, const ApInt& value, MicroOpBits opBits)                                                                                = 0;
    virtual void encodeTestRegReg(MicroReg reg0, MicroReg reg1, MicroOpBits opBits)                                                                                                           = 0;
    virtual void encodeVecTestReg(MicroReg reg)                                                                                                                                               = 0;
    virtual void encodeCmpRegReg(MicroReg reg0, MicroReg reg1, MicroOpBits opBits)                                                                                                            = 0;
    virtual void encodeTestMemReg(MicroReg memReg, uint64_t memOffset, MicroReg reg, MicroOpBits opBits)                                                                                      = 0;
    virtual void encodeCmpMemReg(MicroReg memReg, uint64_t memOffset, MicroReg reg, MicroOpBits opBits)                                                                                       = 0;
    virtual void encodeTestMemImm(MicroReg memReg, uint64_t memOffset, const ApInt& value, MicroOpBits opBits)                                                                                = 0;
    virtual void encodeCmpMemImm(MicroReg memReg, uint64_t memOffset, const ApInt& value, MicroOpBits opBits)                                                                                 = 0;
    virtual void encodeCmpAmcImm(MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, const ApInt& value, MicroOpBits opBits)                                             = 0;
    virtual void encodeCmpAmcReg(MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroReg regSrc, MicroOpBits opBits)                                                = 0;
    virtual void encodeCmpRegAmc(MicroReg regLhs, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBits)                                                = 0;
    virtual void encodeTestRegImm(MicroReg reg, const ApInt& value, MicroOpBits opBits)                                                                                                       = 0;
    virtual void encodeCmpRegImm(MicroReg reg, const ApInt& value, MicroOpBits opBits)                                                                                                        = 0;
    virtual void encodeSetCondReg(MicroReg reg, MicroCond cpuCond)                                                                                                                            = 0;
    virtual void encodeLoadCondRegReg(MicroReg regDst, MicroReg regSrc, MicroCond setType, MicroOpBits opBits)                                                                                = 0;
    virtual void encodeClearReg(MicroReg reg, MicroOpBits opBits)                                                                                                                             = 0;
    virtual void encodeOpUnaryMem(MicroReg memReg, uint64_t memOffset, MicroOp op, MicroOpBits opBits)                                                                                        = 0;
    virtual void encodeOpUnaryAmcMem(MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOp op, MicroOpBits opBits)                                                 = 0;
    virtual void encodeOpUnaryReg(MicroReg reg, MicroOp op, MicroOpBits opBits)                                                                                                               = 0;
    virtual void encodeOpBinaryRegReg(MicroReg regDst, MicroReg regSrc, MicroOp op, MicroOpBits opBits)                                                                                       = 0;
    virtual void encodeOpBinaryRegMem(MicroReg regDst, MicroReg memReg, uint64_t memOffset, MicroOp op, MicroOpBits opBits)                                                                   = 0;
    virtual void encodeOpBinaryRegAmcMem(MicroReg regDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOp op, MicroOpBits opBits)                            = 0;
    virtual void encodeOpBinaryAmcMemReg(MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroReg regSrc, MicroOp op, MicroOpBits opBits)                            = 0;
    virtual void encodeOpBinaryAmcMemImm(MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, const ApInt& value, MicroOp op, MicroOpBits opBits)                         = 0;
    virtual void encodeOpBinaryMemReg(MicroReg memReg, uint64_t memOffset, MicroReg reg, MicroOp op, MicroOpBits opBits)                                                                      = 0;
    virtual void encodeOpBinaryRegImm(MicroReg reg, const ApInt& value, MicroOp op, MicroOpBits opBits)                                                                                       = 0;
    virtual void encodeOpBinaryMemImm(MicroReg memReg, uint64_t memOffset, const ApInt& value, MicroOp op, MicroOpBits opBits)                                                                = 0;
    virtual void encodeOpTernaryRegRegReg(MicroReg reg0, MicroReg reg1, MicroReg reg2, MicroOp op, MicroOpBits opBits)                                                                        = 0;
    virtual void encodeCompareExchangeRegMemReg(MicroReg reg0, MicroReg memReg, uint64_t memOffset, MicroReg reg2, MicroOpBits opBits)                                                        = 0;
    virtual void encodeOpBinaryRegRegReg(MicroReg regDst, MicroReg regSrc1, MicroReg regSrc2, MicroOp op, MicroOpBits opBits)                                                                 = 0;
    virtual void encodeOpBinaryRegRegMem(MicroReg regDst, MicroReg regLeft, MicroReg memBase, uint64_t memOffset, MicroOp op, MicroOpBits opBits)                                             = 0;
    virtual void encodeOpBinaryRegRegAmcMem(MicroReg regDst, MicroReg regLeft, MicroReg memBase, MicroReg memIndex, uint64_t scale, uint64_t offset, MicroOp op, MicroOpBits opBits)          = 0;
    virtual void encodeOpTernaryRegRegMem(MicroReg regDst, MicroReg regLeft, MicroReg memBase, uint64_t memOffset, MicroOp op, MicroOpBits opBits)                                            = 0;
    virtual void encodeOpBinaryRegRegImm(MicroReg regDst, MicroReg regSrc, MicroOp op, MicroOpBits opBits, uint64_t value)                                                                    = 0;
    virtual void encodeVecUnaryRegReg(MicroReg regDst, MicroReg regSrc, MicroOp op, MicroOpBits opBits)                                                                                       = 0;
    virtual void encodeOpTernaryRegRegRegImm(MicroReg regDst, MicroReg regSrc1, MicroReg regSrc2, MicroOp op, MicroOpBits opBits, uint64_t value)                                             = 0;

    virtual void updateRegUseDef(const MicroInstr& inst, const MicroInstrOperand* ops, MicroInstrUseDef& info) const
    {
        SWC_UNUSED(inst);
        SWC_UNUSED(ops);
        SWC_UNUSED(info);
    }

public:
    virtual bool queryConformanceIssue(MicroConformanceIssue& outIssue, const MicroInstr& inst, const MicroInstrOperand* ops) const
    {
        SWC_UNUSED(outIssue);
        SWC_UNUSED(inst);
        SWC_UNUSED(ops);
        return false;
    }

protected:
    static void addSymbolRelocation(uint32_t, uint32_t, uint16_t);

    virtual void onInstructionEncoded(const MicroInstr& inst, const MicroInstrOperand* ops, uint32_t codeStartOffset, uint32_t codeEndOffset)
    {
        SWC_UNUSED(inst);
        SWC_UNUSED(ops);
        SWC_UNUSED(codeStartOffset);
        SWC_UNUSED(codeEndOffset);
    }

    TaskContext*                         ctx_ = nullptr;
    PagedStore                           store_{PagedStore::K_DEFAULT_PAGE_SIZE, PagedStore::ReverseLookup::Disabled};
    uint32_t                             textSectionOffset_ = 0;
    uint32_t                             symCsIndex_        = 0;
    EncoderFunction*                     cpuFct_            = nullptr;
    Runtime::BuildCfgBackend             backendBuildCfg_{};
    std::vector<EncoderDebugSourceRange> debugSourceRanges_;
};

SWC_END_NAMESPACE();
