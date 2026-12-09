#pragma once
#include "Backend/Micro/MicroGuardReport.h"
#include "Backend/Micro/MicroReg.h"
#include "Backend/Micro/MicroTypes.h"
#include "Compiler/Parser/Ast/Ast.h"
#include "Support/Core/RefTypes.h"
#include "Support/Core/Result.h"
#include "Support/Math/Fold.h"

SWC_BEGIN_NAMESPACE();

class CodeGen;
class SymbolFunction;
class SymbolVariable;
class TypeInfo;
struct AstIntrinsicCallExpr;
struct CodeGenNodePayload;

namespace CodeGenSafety
{
    struct ShiftIntLikeContext
    {
        AstNodeRef countOperandRef;
        MicroReg   valueReg;
        MicroReg   countReg;

        const TypeInfo* valueType = nullptr;
        const TypeInfo* countType = nullptr;

        MicroOpBits valueBits = MicroOpBits::Zero;
        MicroOpBits countBits = MicroOpBits::Zero;
        TokenId     op        = TokenId::Invalid;
    };

    struct SliceBounds
    {
        MicroReg startReg;
        MicroReg endReg;
        MicroReg lengthReg;
        bool     startSigned = false;
        bool     endSigned   = false;
        bool     inclusive   = false;
    };

    using LoadNumericOperandFn        = void (*)(MicroReg& outReg, CodeGen& codeGen, const CodeGenNodePayload& operandPayload, TypeRef operandTypeRef);
    using MaterializeNumericOperandFn = void (*)(MicroReg& outReg, CodeGen& codeGen, const CodeGenNodePayload& operandPayload, TypeRef operandTypeRef, TypeRef resultTypeRef);

    void   configureValueBorrowSites(CodeGen& codeGen, AstNodeRef bodyRef, uint64_t& frameSize);
    void   initializeValueBorrowSites(CodeGen& codeGen);
    Result emitValueBorrowSite(CodeGen& codeGen, AstNodeRef homeRef);

    bool isBorrowedValueType(CodeGen& codeGen, TypeRef typeRef);
    // The kind of value a borrow registers, for the guard report.
    MicroGuardReport::BorrowValueKind borrowValueKind(CodeGen& codeGen, TypeRef typeRef);
    bool                              hasValueBorrowSafety(const CodeGen& codeGen);
    bool                              isUnborrowableLocalWrite(CodeGen& codeGen, AstNodeRef targetRef);
    // The caller owns the check of the return slot it hands to a native Swag callee: the slot
    // must not overlap a borrow that is open at the call. A slot no open local borrow can cover
    // needs none. 'slotSym' names the variable the result is built in, when there is one.
    Result emitCallerReturnSlotCheck(CodeGen& codeGen, MicroReg slotReg, uint64_t size, const SymbolVariable* slotSym);
    // A write into this function's own return slot, which was checked when the slot was handed over.
    bool isCheckedReturnStorageWrite(CodeGen& codeGen, AstNodeRef targetRef);

    Result prepareValueBorrowSafety(CodeGen& codeGen);
    Utf8   valueBorrowerName(CodeGen& codeGen, const SymbolVariable* param, const SymbolFunction* function, std::string_view role);
    Result emitValueBorrowBegin(CodeGen& codeGen, uint32_t recordOffset, MicroReg address, uint64_t size, const SourceCodeRange& borrowRange, std::string_view borrower, TypeRef borrowedTypeRef, bool atEntry);
    Result emitValueBorrowEnd(CodeGen& codeGen, uint32_t recordOffset);
    // 'refinedClass' only names the kind of write in the guard report; it changes no code.
    Result emitValueBorrowWrite(CodeGen& codeGen, MicroReg address, uint64_t size, uint8_t refinedClass = MicroGuardReport::K_BORROW_WRITE_CLASS);
    Result emitValueBorrowWrite(CodeGen& codeGen, MicroReg address, MicroReg size, uint8_t refinedClass = MicroGuardReport::K_BORROW_WRITE_CLASS);
    Result emitValueBorrowWriteElements(CodeGen& codeGen, MicroReg address, MicroReg count, uint64_t elementSize, uint8_t refinedClass = MicroGuardReport::K_BORROW_WRITE_CLASS);
    // The report class of an assignment to 'targetRef', by the root of the path it names.
    uint8_t borrowWriteClassOfTarget(CodeGen& codeGen, AstNodeRef targetRef);

    bool hasMathRuntimeSafety(const CodeGen& codeGen);
    bool hasOverflowRuntimeSafety(const CodeGen& codeGen);
    bool hasLifecycleRuntimeSafety(const CodeGen& codeGen);
    bool hasLifecycleSanity(const CodeGen& codeGen);
    bool hasLifecycleInvalidate(const CodeGen& codeGen);

    Result emitLifecyclePoison(CodeGen& codeGen, MicroReg addrReg, uint64_t sizeInBytes);
    Result emitLifecyclePoisonLoop(CodeGen& codeGen, MicroReg addrReg, MicroReg countReg, uint64_t elementSizeInBytes);
    Result emitLifecycleInvalidate(CodeGen& codeGen, MicroReg addrReg, TypeRef typeRef, AstNodeRef sourceRef);

    Result emitBoundCheck(CodeGen& codeGen, AstNodeRef indexRef, const TypeInfo& indexedType, const CodeGenNodePayload& indexedPayload, MicroReg indexReg, bool indexSigned);
    Result emitFixedArraySliceStorageCheck(CodeGen& codeGen, SymbolFunction& panicFunction, MicroReg indexReg, MicroReg countReg, uint64_t arrayCount);
    Result emitFixedArrayByteCountCheck(CodeGen& codeGen, SymbolFunction& panicFunction, MicroReg byteCountReg, uint64_t availableBytes, bool rejectAll);
    Result emitDynamicFixedArrayByteCountCheck(CodeGen& codeGen, SymbolFunction& panicFunction, MicroReg indexReg, MicroReg byteCountReg, uint64_t arrayCount, uint64_t arrayBytes, uint64_t elementSize);
    Result emitLoopBoundCheck(CodeGen& codeGen, AstNodeRef nodeRef, MicroReg lowerReg, MicroReg upperReg, const TypeInfo& indexType, bool dynamicCount);
    Result normalizeAndCheckSliceBounds(CodeGen& codeGen, AstNodeRef nodeRef, const SliceBounds& bounds);
    Result emitSwitchCheck(CodeGen& codeGen, const AstNode& node, SymbolFunction* panicFunction);

    Result emitOverflowCheck(CodeGen& codeGen, const AstNode& node);
    Result emitOverflowTrapOnFailure(CodeGen& codeGen, const AstNode& node, MicroCond successCond);
    Result emitIntArithmeticOverflowCheck(CodeGen& codeGen, const AstNode& node, TokenId binaryTokId, bool isSigned);
    Result emitShiftIntLike(CodeGen& codeGen, const AstNode& node, const ShiftIntLikeContext& shiftCtx);
    Result emitDivOrModIntLike(CodeGen& codeGen, const AstNode& node, MicroReg leftReg, MicroReg rightReg, MicroOp op, MicroOpBits opBits, bool isSigned, bool zeroOnOverflow);

    Result emitIntLikeCastOverflowCheck(CodeGen& codeGen, const AstNode& node, MicroReg srcReg, const TypeInfo& srcType, const TypeInfo& dstType);
    Result emitFloatToIntCastOverflowCheck(CodeGen& codeGen, const AstNode& node, MicroReg srcReg, const TypeInfo& srcType, const TypeInfo& dstType);
    Result emitShiftAmountCheck(CodeGen& codeGen, const AstNode& node);
    Result emitMathCheck(CodeGen& codeGen, const AstNode& node);

    Result emitNotNullCheck(CodeGen& codeGen, const AstNode& node);
    Result emitNotNullGuard(CodeGen& codeGen, AstNodeRef ownerRef, AstNodeRef valueRef, std::string_view what);
    Result emitNullExtractCheck(CodeGen& codeGen, const AstNode& node, MicroReg valueReg, bool valueIsAddress, TypeRef resultTypeRef);
    Result emitLateReadCheck(CodeGen& codeGen, const AstNode& node, MicroReg addrReg, TypeRef lateTypeRef, AstNodeRef ownerRef = AstNodeRef::invalid(), bool force = false);
    Result emitTaggedCaseCheck(CodeGen& codeGen, const AstNode& node, MicroReg unionAddressReg, const SymbolVariable& member);

    Result emitUnaryMathDomainCheck(CodeGen& codeGen, MicroReg valueReg, const TypeInfo& floatType, Math::FoldIntrinsicUnaryFloatOp op, MicroLabelRef failLabel);
    Result emitFloatNanCheck(CodeGen& codeGen, const AstNode& node, MicroReg valueReg, const TypeInfo& floatType);
    Result emitUnaryMathIntrinsicCall(CodeGen& codeGen, const AstIntrinsicCallExpr& node, Math::FoldIntrinsicUnaryFloatOp op, MaterializeNumericOperandFn materializeOperandFn);
    Result emitPowIntrinsicCall(CodeGen& codeGen, const AstIntrinsicCallExpr& node, LoadNumericOperandFn loadOperandFn);

    Result emitDynCastCheck(CodeGen& codeGen, SymbolFunction& panicFunction, const AstNode& node);
    Result emitUnreachableCheck(CodeGen& codeGen, const AstNode& node);
}

SWC_END_NAMESPACE();
