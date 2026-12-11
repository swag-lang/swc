#pragma once
#include "Backend/Encoder/Encoder.h"
#include "Backend/Encoder/TlsAccess.X64.h"
#include "Backend/Encoder/Unwind.X64.h"

#ifndef IMAGE_REL_AMD64_ADDR64
#define IMAGE_REL_AMD64_ADDR64 0x0001
#endif
#ifndef IMAGE_REL_AMD64_REL32
#define IMAGE_REL_AMD64_REL32 0x0004
#endif

SWC_BEGIN_NAMESPACE();

struct MicroInstr;

class X64Encoder : public Encoder
{
public:
    explicit X64Encoder(TaskContext& ctx);
    void                      reset(TaskContext& ctx) override;
    std::vector<X64TlsAccess> releaseTlsAccesses() { return std::move(tlsAccesses_); }

    void        buildUnwindInfo(ByteArray& outUnwindInfo) const override;
    void        enableHostUnwind();
    void        buildHostUnwindInfo(ByteArray& outUnwindInfo) const;
    void        prepareUnwind(MicroBuilder& builder, CallConvKind callConv) override;
    std::string formatRegisterName(MicroReg reg) const override;
    MicroReg    stackPointerReg() const override { return MicroReg::intReg(4); }

    // Only rax, rcx and rdx are ever demanded by a late lowering: rcx carries a variable shift
    // count, and rax/rdx are the fixed pair of the wide multiply, the divide and the modulo.
    // Every other integer register reaches the encoder exactly as allocation left it.
    bool mayDemandFixedRegisterLate(MicroReg reg) const override
    {
        if (!reg.isAnyInt())
            return false;
        return reg == MicroReg::intReg(0) || reg == MicroReg::intReg(2) || reg == MicroReg::intReg(3);
    }
    bool supportsCarryArithmetic() const override { return true; }
    bool supportsWideZeroStores() const override { return true; }
    bool supportsHighByteExtract(MicroReg regDst, MicroReg regSrc) const override;
    bool queryConformanceIssue(MicroConformanceIssue& outIssue, const MicroInstr& inst, const MicroInstrOperand* ops) const override;

protected:
    void     resetCode() override;
    uint64_t currentOffset() const override { return store_.size(); }
    void     updateRegUseDef(const MicroInstr& inst, const MicroInstrOperand* ops, MicroInstrUseDef& info) const override;
    void     onInstructionEncoded(const MicroInstr& inst, const MicroInstrOperand* ops, uint32_t codeStartOffset, uint32_t codeEndOffset) override;

    void encodePush(MicroReg reg) override;
    void encodePop(MicroReg reg) override;
    void encodeNop() override;
    void encodeNopPadding(uint32_t numBytes) override;
    void encodeBreakpoint() override;
    void encodeCpuId() override;
    void encodeXGetBv() override;
    void encodeVecClmulXorPair(MicroReg value, MicroReg factor, MicroReg addend, uint8_t first, uint8_t second, bool finishRun) override;
    void encodeVecClmulXorQuad(MicroReg value, MicroReg factor, MicroReg addend, uint8_t first, uint8_t second, bool finishRun) override;
    void encodeVecClmulXorQuadRun(MicroReg state, MicroReg input, MicroReg groups, bool shuffle) override;
    void encodeVecWeightedByteSums(MicroReg result, MicroReg input, MicroReg groups) override;
    void encodeVecCarrylessProductSum16(MicroReg result, MicroReg input, MicroReg factors, bool finishRun) override;
    void encodeTrap() override;
    void encodePrefetch(MicroReg memReg) override;
    void encodeRet() override;
    void encodeVZeroUpper() override;
    void setUnwindFrameRegister(MicroReg reg) override;
    void beginUnwindRange(uint32_t offset) override;
    void encodeCallRelative(Symbol* targetSymbol, CallConvKind callConv) override;
    void encodeCallExtern(Symbol* targetSymbol, uint64_t targetAddress, CallConvKind callConv) override;
    void encodeCallReg(MicroReg reg, CallConvKind callConv) override;
    void encodeAlignedCallReg(MicroReg reg, CallConvKind callConv, AlignedCallStack stack) override;
    void encodeJump(MicroJump& jump, MicroCond cpuCond, MicroOpBits opBits) override;
    void encodePatchJump(const MicroJump& jump, uint64_t offsetDestination) override;
    void encodePatchJump(const MicroJump& jump) override;
    void encodeJumpReg(MicroReg reg) override;
    void encodeLoadRegMem(MicroReg reg, MicroReg memReg, uint64_t memOffset, MicroOpBits opBits) override;
    void encodeLoadVecRegMem(MicroReg regDst, MicroReg memReg, uint64_t memOffset, MicroOpBits opBits) override;
    void encodeLoadRegTlsSlot(MicroReg regDst, MicroReg indexReg) override;
    void encodeLoadRegThreadMem(MicroReg regDst, MicroReg offsetReg) override;
    void encodeVecUnaryRegMem(MicroReg regDst, MicroReg memReg, uint64_t memOffset, MicroOp op, MicroOpBits opBits) override;
    void encodeVecInsertHigh64Amc(MicroReg regDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsBaseMul) override;
    void encodeVecUnaryAmcRegMem(MicroReg regDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsBaseMul, MicroOp op, MicroOpBits opBits) override;
    void encodeStoreVecMemReg(MicroReg memReg, uint64_t memOffset, MicroReg regSrc, MicroOpBits opBits) override;
    void encodeVecShuffleRegRegImm(MicroReg regDst, MicroReg regSrc, uint64_t control, MicroOpBits opBits) override;
    void encodeVecGatherS32(MicroReg regDst, MicroReg baseReg, MicroReg indicesReg) override;
    void encodeLoadRegImm(MicroReg reg, const ApInt& value, MicroOpBits opBits) override;
    void encodeLoadRegImmCompact(MicroReg reg, const ApInt& value, MicroOpBits opBits) override;
    void encodeLoadRegReg(MicroReg regDst, MicroReg regSrc, MicroOpBits opBits) override;
    void encodeLoadSignedExtendRegMem(MicroReg reg, MicroReg memReg, uint64_t memOffset, MicroOpBits numBitsDst, MicroOpBits numBitsSrc) override;
    void encodeLoadSignedExtendRegReg(MicroReg regDst, MicroReg regSrc, MicroOpBits numBitsDst, MicroOpBits numBitsSrc) override;
    void encodeLoadZeroExtendRegMem(MicroReg reg, MicroReg memReg, uint64_t memOffset, MicroOpBits numBitsDst, MicroOpBits numBitsSrc) override;
    void encodeAddCarryRegImm(MicroReg regDst, uint64_t value, MicroOpBits bits) override;
    void encodeSubtractBorrowRegImm(MicroReg regDst, uint64_t value, MicroOpBits bits) override;
    void encodeSubtractBorrowRegReg(MicroReg regDst, MicroReg regSrc, MicroOpBits bits) override;
    void encodeLoadHighByteRegReg(MicroReg regDst, MicroReg regSrc) override;
    void encodeLoadZeroExtendRegReg(MicroReg regDst, MicroReg regSrc, MicroOpBits numBitsDst, MicroOpBits numBitsSrc) override;
    void encodeLoadAddressRegMem(MicroReg reg, MicroReg memReg, uint64_t memOffset, MicroOpBits opBits) override;
    void encodeLoadAmcRegMem(MicroReg regDst, MicroOpBits opBitsDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsSrc) override;
    void encodeLoadSignedExtendAmcRegMem(MicroReg regDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits numBitsDst, MicroOpBits numBitsSrc) override;
    void encodeLoadZeroExtendAmcRegMem(MicroReg regDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits numBitsDst, MicroOpBits numBitsSrc) override;
    void encodeLoadAmcMemReg(MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsBaseMul, MicroReg regSrc, MicroOpBits opBitsSrc) override;
    void encodeLoadAmcMemImm(MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsBaseMul, const ApInt& value, MicroOpBits opBitsValue) override;
    void encodeLoadAddressAmcRegMem(MicroReg regDst, MicroOpBits opBitsDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBitsValue) override;
    void encodeStoreZero32MemReg(MicroReg memReg, uint64_t memOffset, MicroReg zeroReg, bool finishRun) override;
    void encodeLoadMemReg(MicroReg memReg, uint64_t memOffset, MicroReg reg, MicroOpBits opBits) override;
    void encodeLoadMemImm(MicroReg memReg, uint64_t memOffset, const ApInt& value, MicroOpBits opBits) override;
    void encodeTestRegReg(MicroReg reg0, MicroReg reg1, MicroOpBits opBits) override;
    void encodeVecTestReg(MicroReg reg) override;
    void encodeCmpRegReg(MicroReg reg0, MicroReg reg1, MicroOpBits opBits) override;
    void encodeTestMemReg(MicroReg memReg, uint64_t memOffset, MicroReg reg, MicroOpBits opBits) override;
    void encodeCmpMemReg(MicroReg memReg, uint64_t memOffset, MicroReg reg, MicroOpBits opBits) override;
    void encodeTestMemImm(MicroReg memReg, uint64_t memOffset, const ApInt& value, MicroOpBits opBits) override;
    void encodeCmpMemImm(MicroReg memReg, uint64_t memOffset, const ApInt& value, MicroOpBits opBits) override;
    void encodeCmpAmcImm(MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, const ApInt& value, MicroOpBits opBits) override;
    void encodeCmpAmcReg(MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroReg regSrc, MicroOpBits opBits) override;
    void encodeCmpRegAmc(MicroReg regLhs, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOpBits opBits) override;
    void encodeTestRegImm(MicroReg reg, const ApInt& value, MicroOpBits opBits) override;
    void encodeCmpRegImm(MicroReg reg, const ApInt& value, MicroOpBits opBits) override;
    void encodeSetCondReg(MicroReg reg, MicroCond cpuCond) override;
    void encodeLoadCondRegReg(MicroReg regDst, MicroReg regSrc, MicroCond setType, MicroOpBits opBits) override;
    void encodeClearReg(MicroReg reg, MicroOpBits opBits) override;
    void encodeOpUnaryMem(MicroReg memReg, uint64_t memOffset, MicroOp op, MicroOpBits opBits) override;
    void encodeOpUnaryAmcMem(MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOp op, MicroOpBits opBits) override;
    void encodeOpUnaryReg(MicroReg reg, MicroOp op, MicroOpBits opBits) override;
    void encodeOpBinaryRegReg(MicroReg regDst, MicroReg regSrc, MicroOp op, MicroOpBits opBits) override;
    void encodeOpBinaryRegMem(MicroReg regDst, MicroReg memReg, uint64_t memOffset, MicroOp op, MicroOpBits opBits) override;
    void encodeOpBinaryRegAmcMem(MicroReg regDst, MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroOp op, MicroOpBits opBits) override;
    void encodeOpBinaryAmcMemReg(MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, MicroReg regSrc, MicroOp op, MicroOpBits opBits) override;
    void encodeOpBinaryAmcMemImm(MicroReg regBase, MicroReg regMul, uint64_t mulValue, uint64_t addValue, const ApInt& value, MicroOp op, MicroOpBits opBits) override;
    void encodeOpBinaryMemReg(MicroReg memReg, uint64_t memOffset, MicroReg reg, MicroOp op, MicroOpBits opBits) override;
    void encodeOpBinaryRegImm(MicroReg reg, const ApInt& valueInt, MicroOp op, MicroOpBits opBits) override;
    void encodeOpBinaryMemImm(MicroReg memReg, uint64_t memOffset, const ApInt& valueInt, MicroOp op, MicroOpBits opBits) override;
    void encodeOpTernaryRegRegReg(MicroReg reg0, MicroReg reg1, MicroReg reg2, MicroOp op, MicroOpBits opBits) override;
    void encodeCompareExchangeRegMemReg(MicroReg reg0, MicroReg memReg, uint64_t memOffset, MicroReg reg2, MicroOpBits opBits) override;
    void encodeOpBinaryRegRegReg(MicroReg regDst, MicroReg regSrc1, MicroReg regSrc2, MicroOp op, MicroOpBits opBits) override;
    void encodeOpBinaryRegRegMem(MicroReg regDst, MicroReg regLeft, MicroReg memBase, uint64_t memOffset, MicroOp op, MicroOpBits opBits) override;
    void encodeOpBinaryRegRegAmcMem(MicroReg regDst, MicroReg regLeft, MicroReg memBase, MicroReg memIndex, uint64_t scale, uint64_t offset, MicroOp op, MicroOpBits opBits) override;
    void encodeOpTernaryRegRegMem(MicroReg regDst, MicroReg regLeft, MicroReg memBase, uint64_t memOffset, MicroOp op, MicroOpBits opBits) override;
    void encodeOpBinaryRegRegImm(MicroReg regDst, MicroReg regSrc, MicroOp op, MicroOpBits opBits, uint64_t value) override;
    void encodeVecUnaryRegReg(MicroReg regDst, MicroReg regSrc, MicroOp op, MicroOpBits opBits) override;
    void encodeOpTernaryRegRegRegImm(MicroReg regDst, MicroReg regSrc1, MicroReg regSrc2, MicroOp op, MicroOpBits opBits, uint64_t value) override;
    void encodeDivide64(MicroReg regSrc, MicroOp op);

    // AVX is the baseline for generated code, so the three-operand VEX forms are
    // always available.
    bool supportsNonDestructiveFloatBinary() const override { return true; }
    bool supportsFusedFloatMultiplyAdd() const override { return true; }

    std::vector<X64TlsAccess>  tlsAccesses_;
    std::unique_ptr<X64Unwind> unwind_;
    std::unique_ptr<X64Unwind> hostUnwind_;
    Runtime::TargetOs          unwindTargetOs_;
};

SWC_END_NAMESPACE();
