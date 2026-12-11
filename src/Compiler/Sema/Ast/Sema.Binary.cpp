#include "pch.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Cast/Cast.h"
#include "Compiler/Sema/Constant/ConstantHelpers.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Helpers/SemaCheck.Modifier.h"
#include "Compiler/Sema/Helpers/SemaCheck.h"
#include "Compiler/Sema/Helpers/SemaError.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Helpers/SemaSpecOp.h"
#include "Main/CompilerInstance.h"
#include "Support/Math/ApFloat.h"
#include "Support/Math/ApsInt.h"
#include "Support/Math/Fold.h"
#include "Support/Math/Helpers.h"
#include "Support/Report/Assert.h"
#include "Support/Report/Diagnostic.h"
#include "Support/Report/DiagnosticTypes.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    bool needsBinaryOverflowRuntimeSafety(Sema& sema, const AstBinaryExpr& node, TokenId op, const SemaNodeView& nodeLeftView, const SemaNodeView& nodeRightView)
    {
        if (!nodeLeftView.type() || !nodeRightView.type())
            return false;
        if (!SemaHelpers::aliasType(sema, nodeLeftView).isIntLike() || !SemaHelpers::aliasType(sema, nodeRightView).isIntLike())
            return false;
        // A shift amount has to stay below the value's width whatever its sign; a constant one
        // is checked when it folds, so only a runtime amount needs the guard.
        if (op == TokenId::SymLowerLower || op == TokenId::SymGreaterGreater)
            return !nodeRightView.hasConstant();
        return SemaHelpers::binaryOpNeedsOverflowSafety(op, node.modifierFlags);
    }

    // Integer division by a runtime divisor needs the '.Math' guard: division by zero
    // traps without source context and can terminate the compile-time JIT. Constant
    // divisors are checked statically; floating-point division follows IEEE behavior.
    bool needsBinaryDivideRuntimeSafety(Sema& sema, TokenId op, const SemaNodeView& nodeLeftView, const SemaNodeView& nodeRightView)
    {
        if (op != TokenId::SymSlash && op != TokenId::SymPercent)
            return false;
        if (!nodeLeftView.type() || !nodeRightView.type())
            return false;
        if (nodeRightView.hasConstant())
            return false;

        return SemaHelpers::aliasType(sema, nodeRightView).isIntLike();
    }

    bool mapTokenToFoldBinaryOp(Math::FoldBinaryOp& outOp, TokenId op)
    {
        switch (op)
        {
            case TokenId::SymPlus:
                outOp = Math::FoldBinaryOp::Add;
                return true;
            case TokenId::SymMinus:
                outOp = Math::FoldBinaryOp::Subtract;
                return true;
            case TokenId::SymAsterisk:
                outOp = Math::FoldBinaryOp::Multiply;
                return true;
            case TokenId::SymSlash:
                outOp = Math::FoldBinaryOp::Divide;
                return true;
            case TokenId::SymPercent:
                outOp = Math::FoldBinaryOp::Modulo;
                return true;
            case TokenId::SymAmpersand:
                outOp = Math::FoldBinaryOp::BitwiseAnd;
                return true;
            case TokenId::SymPipe:
                outOp = Math::FoldBinaryOp::BitwiseOr;
                return true;
            case TokenId::SymCircumflex:
                outOp = Math::FoldBinaryOp::BitwiseXor;
                return true;
            case TokenId::SymGreaterGreater:
                outOp = Math::FoldBinaryOp::ShiftRight;
                return true;
            case TokenId::SymLowerLower:
                outOp = Math::FoldBinaryOp::ShiftLeft;
                return true;
            default:
                return false;
        }
    }

    bool keepEnumFlagsResult(const SemaNodeView& nodeLeftView, const SemaNodeView& nodeRightView, const TypeInfo& leftType, const TypeInfo& rightType, TokenId op)
    {
        if (op != TokenId::SymPipe && op != TokenId::SymAmpersand && op != TokenId::SymCircumflex)
            return false;
        if (!leftType.isEnumFlags() || !rightType.isEnumFlags())
            return false;
        return nodeLeftView.typeRef() == nodeRightView.typeRef();
    }

    bool canDeclineUnsafeConstantFold(Sema& sema)
    {
        return !sema.isConstExprRequired() && sema.frame().currentInlinePayload() != nullptr;
    }

    bool shouldKeepLeftAliasResult(const SemaNodeView& nodeLeftView)
    {
        return nodeLeftView.type() && nodeLeftView.type()->isAlias();
    }

    ConstantValue makeFoldedIntLikeValue(Sema& sema, const ApsInt& foldedValue, const TypeInfo& storageType, const SemaNodeView& nodeLeftView)
    {
        ConstantValue resultValue = ConstantValue::makeFromIntLike(sema.ctx(), foldedValue, storageType);
        if (shouldKeepLeftAliasResult(nodeLeftView))
            resultValue.setTypeRef(nodeLeftView.typeRef());
        return resultValue;
    }

    ConstantValue makeFoldedFloatValue(Sema& sema, const ApFloat& foldedValue, const TypeInfo& storageType, const SemaNodeView& nodeLeftView)
    {
        ConstantValue resultValue = ConstantValue::makeFloat(sema.ctx(), foldedValue, storageType.payloadFloatBits());
        if (shouldKeepLeftAliasResult(nodeLeftView))
            resultValue.setTypeRef(nodeLeftView.typeRef());
        return resultValue;
    }

    Result constantFoldOp(Sema& sema, ConstantRef& result, TokenId op, const AstBinaryExpr& node, const SemaNodeView& nodeLeftView, const SemaNodeView& nodeRightView)
    {
        const TaskContext& ctx         = sema.ctx();
        ConstantRef        leftCstRef  = nodeLeftView.cstRef();
        ConstantRef        rightCstRef = nodeRightView.cstRef();
        const TypeInfo&    leftType    = SemaHelpers::aliasType(sema, nodeLeftView);
        const TypeInfo&    rightType   = SemaHelpers::aliasType(sema, nodeRightView);
        const bool         keepEnumRes = keepEnumFlagsResult(nodeLeftView, nodeRightView, leftType, rightType, op);

        if (keepEnumRes)
        {
            const ConstantValue& leftVal  = sema.cstMgr().get(leftCstRef);
            const ConstantValue& rightVal = sema.cstMgr().get(rightCstRef);
            SWC_ASSERT(leftVal.isEnumValue() && rightVal.isEnumValue());
            leftCstRef  = leftVal.getEnumValue();
            rightCstRef = rightVal.getEnumValue();
        }

        const bool promote         = node.modifierFlags.has(AstModifierFlagsE::Promote);
        const bool hasAliasOperand = (nodeLeftView.type() && nodeLeftView.type()->isAlias()) ||
                                     (nodeRightView.type() && nodeRightView.type()->isAlias());
        // A concrete shift operates and folds at the left operand's exact width.
        // Unsized operands retain the usual constant-promotion path.
        const bool isShift               = op == TokenId::SymLowerLower || op == TokenId::SymGreaterGreater;
        const bool preserveShiftLeftType = isShift && leftType.isIntLike() && !leftType.isIntUnsized();
        if (!keepEnumRes && !hasAliasOperand && !preserveShiftLeftType)
        {
            if (!leftType.isScalarNumeric() || !rightType.isScalarNumeric())
                return Result::Continue;
            SWC_RESULT(Cast::promoteConstants(sema, nodeLeftView, nodeRightView, leftCstRef, rightCstRef, promote, isShift));
        }

        const ConstantValue& leftCst     = sema.cstMgr().get(leftCstRef);
        const ConstantValue& rightCst    = sema.cstMgr().get(rightCstRef);
        const TypeInfo&      leftCstType = leftCst.type(sema.ctx());

        // A concrete shift keeps the left operand's storage type. The count's
        // type influences validity only, never the result type.
        const TypeInfo& storageType = preserveShiftLeftType || shouldKeepLeftAliasResult(nodeLeftView) ? leftType : leftCstType;

        // Wrap and promote modifiers can only be applied to int-like values.
        if (node.modifierFlags.hasAny({AstModifierFlagsE::Wrap, AstModifierFlagsE::Promote}) && !storageType.isIntLike())
            return SemaError::raiseModifierOnlyInteger(sema, node, nodeLeftView.typeRef());

        if (storageType.isFloat())
        {
            Math::FoldBinaryOp foldOp;
            const bool         mapped = mapTokenToFoldBinaryOp(foldOp, op);
            SWC_ASSERT(mapped);
            if (!mapped)
                return Result::Error;

            ApFloat                foldedValue;
            const Math::FoldStatus foldStatus = Math::foldBinaryFloat(foldedValue, leftCst.getFloat(), rightCst.getFloat(), foldOp);
            if (foldStatus != Math::FoldStatus::Ok)
            {
                if (Math::isSafetyError(foldStatus) && canDeclineUnsafeConstantFold(sema))
                    return Result::Continue;
                if (Math::isSafetyError(foldStatus))
                    return SemaError::raiseFoldSafety(sema, foldStatus, sema.curNodeRef(), node.nodeRightRef, SemaError::ReportLocation::Token);
                return Result::Error;
            }

            result = sema.cstMgr().addConstant(ctx, makeFoldedFloatValue(sema, foldedValue, storageType, nodeLeftView));
            return Result::Continue;
        }

        if (storageType.isIntLike())
        {
            ApsInt     val1 = leftCst.getIntLike();
            ApsInt     val2 = rightCst.getIntLike();
            const bool wrap = node.modifierFlags.has(AstModifierFlagsE::Wrap);

            if (storageType.isIntUnsized())
            {
                val1.setSigned(true);
                val2.setSigned(true);
            }
            else if (isShift && storageType.isIntLike() && !storageType.isIntUnsized())
            {
                // Shift direction and result width belong to the left operand;
                // the count keeps its independent width and signedness.
                val1.setSigned(!storageType.isIntLikeUnsigned());
            }

            Math::FoldBinaryOp foldOp;
            const bool         mapped = mapTokenToFoldBinaryOp(foldOp, op);
            SWC_ASSERT(mapped);
            if (!mapped)
                return Result::Error;

            Math::FoldBinaryIntOptions foldOptions;
            if (op == TokenId::SymLowerLower)
                foldOptions.ignoreShiftOverflow = true;

            // A sized value shifts by an amount below its width only; an unsized constant has
            // no width to exceed.
            if (isShift && storageType.isIntLike() && !storageType.isIntUnsized())
                foldOptions.shiftBitWidth = storageType.payloadIntLikeBits();

            ApsInt           foldedValue;
            Math::FoldStatus foldStatus = Math::foldBinaryInt(foldedValue, val1, val2, foldOp, foldOptions);
            if (foldStatus == Math::FoldStatus::Overflow && (wrap || storageType.payloadIntLikeBits() == 0))
                foldStatus = Math::FoldStatus::Ok;

            if (foldStatus != Math::FoldStatus::Ok)
            {
                if (Math::isSafetyError(foldStatus) && canDeclineUnsafeConstantFold(sema))
                    return Result::Continue;
                if (foldStatus == Math::FoldStatus::Overflow)
                {
                    auto diag = SemaError::reportFoldSafety(sema, foldStatus, sema.curNodeRef(), SemaError::ReportLocation::Children);
                    diag.addArgument(Diagnostic::ARG_TYPE, nodeLeftView.typeRef());
                    diag.addArgument(Diagnostic::ARG_LEFT, leftCstRef);
                    diag.addArgument(Diagnostic::ARG_RIGHT, rightCstRef);
                    diag.report(sema.ctx());
                    return Result::Error;
                }

                if (Math::isSafetyError(foldStatus))
                {
                    auto       diag         = SemaError::reportFoldSafety(sema, foldStatus, sema.curNodeRef(), SemaError::ReportLocation::Token);
                    const bool isShiftFault = foldStatus == Math::FoldStatus::NegativeShift || foldStatus == Math::FoldStatus::LargeShift;
                    if (isShiftFault)
                        diag.addArgument(Diagnostic::ARG_RIGHT, rightCstRef);
                    if (foldStatus == Math::FoldStatus::DivisionByZero || isShiftFault)
                    {
                        DiagnosticId labelId = DiagnosticId::sema_note_zero_divisor_here;
                        if (foldStatus == Math::FoldStatus::NegativeShift)
                            labelId = DiagnosticId::sema_note_negative_shift_amount_here;
                        else if (foldStatus == Math::FoldStatus::LargeShift)
                            labelId = DiagnosticId::sema_note_large_shift_amount_here;
                        diag.last().addSpan(sema.node(node.nodeRightRef).codeRangeWithChildren(sema.ctx(), sema.ast()), labelId, DiagnosticSeverity::Note);
                    }
                    diag.report(sema.ctx());
                    return Result::Error;
                }

                return Result::Error;
            }

            const ConstantRef intResult = sema.cstMgr().addConstant(ctx, makeFoldedIntLikeValue(sema, foldedValue, storageType, nodeLeftView));
            if (keepEnumRes)
            {
                const ConstantValue enumResult = ConstantValue::makeEnumValue(ctx, intResult, nodeLeftView.typeRef());
                result                         = sema.cstMgr().addConstant(ctx, enumResult);
            }
            else
            {
                result = intResult;
            }
            return Result::Continue;
        }

        return Result::Continue;
    }

    Result constantFold(Sema& sema, ConstantRef& result, TokenId op, const AstBinaryExpr& node, const SemaNodeView& nodeLeftView, const SemaNodeView& nodeRightView)
    {
        if (Token::isOpArithmeticOrBitwise(op))
            return constantFoldOp(sema, result, op, node, nodeLeftView, nodeRightView);

        return Result::Error;
    }

    Result checkOp(Sema& sema, AstNodeRef nodeRef, TokenId op, const AstBinaryExpr& node, const SemaNodeView& nodeLeftView, const SemaNodeView& nodeRightView)
    {
        SWC_RESULT(SemaHelpers::checkBinaryOperandTypes(sema, nodeRef, op, node.nodeLeftRef, node.nodeRightRef, nodeLeftView, nodeRightView));

        switch (op)
        {
            case TokenId::SymSlash:
            case TokenId::SymPercent:
                SWC_RESULT(SemaCheck::modifiers(sema, node, node.modifierFlags, AstModifierFlagsE::Promote));
                break;

            case TokenId::SymPlus:
            case TokenId::SymMinus:
            case TokenId::SymAsterisk:
                SWC_RESULT(SemaCheck::modifiers(sema, node, node.modifierFlags, AstModifierFlagsE::Wrap | AstModifierFlagsE::Promote));
                break;

            case TokenId::SymAmpersand:
            case TokenId::SymPipe:
            case TokenId::SymCircumflex:
                SWC_RESULT(SemaCheck::modifiers(sema, node, node.modifierFlags, AstModifierFlagsE::Zero));
                break;

            case TokenId::SymGreaterGreater:
            case TokenId::SymLowerLower:
                SWC_RESULT(SemaCheck::modifiers(sema, node, node.modifierFlags, AstModifierFlagsE::Wrap));
                break;

            default:
                break;
        }

        if (node.modifierFlags.hasAny({AstModifierFlagsE::Wrap, AstModifierFlagsE::Promote}))
            SWC_RESULT(SemaCheck::checkIntegerModifierTarget(sema, node, nodeLeftView));
        return Result::Continue;
    }

    Result promote(Sema& sema, TokenId op, AstNodeRef nodeRef, const AstBinaryExpr& node, SemaNodeView& nodeLeftView, SemaNodeView& nodeRightView)
    {
        if (op == TokenId::SymPipe || op == TokenId::SymAmpersand || op == TokenId::SymCircumflex)
        {
            const TypeInfo& leftType       = SemaHelpers::aliasType(sema, nodeLeftView);
            const TypeInfo& rightType      = SemaHelpers::aliasType(sema, nodeRightView);
            const bool      leftEnumFlags  = leftType.isEnumFlags();
            const bool      rightEnumFlags = rightType.isEnumFlags();

            if (leftType.isEnum())
            {
                if (!leftEnumFlags)
                    return SemaError::raiseInvalidOpEnum(sema, nodeRef, node.nodeLeftRef, nodeLeftView.typeRef());
            }

            if (rightType.isEnum())
            {
                if (!rightEnumFlags)
                    return SemaError::raiseInvalidOpEnum(sema, nodeRef, node.nodeRightRef, nodeRightView.typeRef());
            }

            if (leftEnumFlags && rightEnumFlags && nodeLeftView.typeRef() == nodeRightView.typeRef())
                return Result::Continue;

            if (leftType.isEnum())
                Cast::convertEnumToUnderlying(sema, nodeLeftView);
            if (rightType.isEnum())
                Cast::convertEnumToUnderlying(sema, nodeRightView);
        }

        return Result::Continue;
    }

    template<typename Lane>
    void foldPackedIntegerDivision(Sema& sema, TokenId op, const SemaNodeView& dividend, const SemaNodeView& divisor, bool signedLanes)
    {
        const auto                          bytes = dividend.cst()->getArray();
        std::array<Lane, 32 / sizeof(Lane)> values{};
        SWC_ASSERT(bytes.size() <= sizeof(values) && bytes.size() % sizeof(Lane) == 0);
        std::memcpy(values.data(), bytes.data(), bytes.size());

        const size_t         laneCount = bytes.size() / sizeof(Lane);
        decltype(values)     divisors{};
        const ConstantValue& constantDivisor = *divisor.cst();
        if (constantDivisor.isArray())
        {
            const auto divisorBytes = constantDivisor.getArray();
            SWC_ASSERT(divisorBytes.size() == bytes.size());
            std::memcpy(divisors.data(), divisorBytes.data(), divisorBytes.size());
        }
        else
        {
            std::fill_n(divisors.data(), laneCount, static_cast<Lane>(constantDivisor.getIntLike().as64()));
        }

        const std::span lanes{values.data(), laneCount};
        const bool      remainder = op == TokenId::SymPercent;
        for (size_t index = 0; index < laneCount; ++index)
        {
            SWC_ASSERT(divisors[index] != 0);
            if (!signedLanes)
            {
                lanes[index] = static_cast<Lane>(remainder ? lanes[index] % divisors[index] : lanes[index] / divisors[index]);
                continue;
            }

            // Widen narrow signed lanes. In a full qword the minimum divided by
            // -1 wraps to the input and must not reach the host division.
            using SignedLane           = std::make_signed_t<Lane>;
            const int64_t value        = std::bit_cast<SignedLane>(lanes[index]);
            const int64_t divisorValue = std::bit_cast<SignedLane>(divisors[index]);
            if constexpr (sizeof(Lane) == sizeof(int64_t))
            {
                if (value == std::numeric_limits<int64_t>::min() && divisorValue == -1)
                {
                    if (remainder)
                        lanes[index] = 0;
                    continue;
                }
            }
            lanes[index] = static_cast<Lane>(remainder ? value % divisorValue : value / divisorValue);
        }

        const ConstantRef result = ConstantHelpers::materializeStaticPayloadConstant(sema, dividend.typeRef(), std::as_bytes(lanes));
        SWC_ASSERT(result.isValid());
        sema.setConstant(sema.curNodeRef(), result);
    }

    Result castAndResultType(Sema& sema, TokenId op, const AstBinaryExpr& node, SemaNodeView& nodeLeftView, SemaNodeView& nodeRightView)
    {
        // Constant folding
        if (nodeLeftView.cstRef().isValid() && nodeRightView.cstRef().isValid())
        {
            ConstantRef result;
            SWC_RESULT(constantFold(sema, result, op, node, nodeLeftView, nodeRightView));
            if (result.isValid())
            {
                sema.setConstant(sema.curNodeRef(), result);
                return Result::Continue;
            }
        }

        const TypeInfo& leftAliasType  = SemaHelpers::aliasType(sema, nodeLeftView);
        const TypeInfo& rightAliasType = SemaHelpers::aliasType(sema, nodeRightView);
        const TypeInfo* leftEnumType   = leftAliasType.isEnum() ? leftAliasType.unwrapAliasEnumType(sema.ctx()) : nullptr;
        const TypeInfo* rightEnumType  = rightAliasType.isEnum() ? rightAliasType.unwrapAliasEnumType(sema.ctx()) : nullptr;
        const TypeInfo& leftType       = leftEnumType ? *leftEnumType : leftAliasType;
        const TypeInfo& rightType      = rightEnumType ? *rightEnumType : rightAliasType;

        TypeRef resultTypeRef            = nodeLeftView.typeRef();
        bool    handledPointerArithmetic = false;

        switch (op)
        {
            case TokenId::SymPlus:
                if (leftAliasType.isIntLike() && rightType.isAnyPointer())
                {
                    if (nodeLeftView.type()->isScalarNumeric())
                    {
                        SWC_RESULT(Cast::cast(sema, nodeLeftView, sema.typeMgr().typeS64(), CastKind::Implicit));
                        nodeRightView.compute(sema, node.nodeRightRef, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
                    }

                    resultTypeRef            = nodeRightView.typeRef();
                    handledPointerArithmetic = true;
                }
                else if (leftType.isAnyPointer() && rightAliasType.isIntLike())
                {
                    if (nodeRightView.type()->isScalarNumeric())
                    {
                        SWC_RESULT(Cast::cast(sema, nodeRightView, sema.typeMgr().typeS64(), CastKind::Implicit));
                        nodeLeftView.compute(sema, node.nodeLeftRef, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
                    }

                    resultTypeRef            = nodeLeftView.typeRef();
                    handledPointerArithmetic = true;
                }
                break;

            case TokenId::SymMinus:
                if (leftType.isAnyPointer() && rightAliasType.isIntLike())
                {
                    if (nodeRightView.type()->isScalarNumeric())
                    {
                        SWC_RESULT(Cast::cast(sema, nodeRightView, sema.typeMgr().typeS64(), CastKind::Implicit));
                        nodeLeftView.compute(sema, node.nodeLeftRef, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
                    }
                    resultTypeRef            = nodeLeftView.typeRef();
                    handledPointerArithmetic = true;
                }
                else if (leftType.isAnyPointer() && rightType.isAnyPointer())
                {
                    resultTypeRef            = sema.typeMgr().typeS64();
                    handledPointerArithmetic = true;
                }
                break;

            default:
                break;
        }

        // Element-wise simd arithmetic: the result is the vector side's type,
        // and a scalar operand broadcasts by converting to the lane type. A
        // shift keeps its plain integer count.
        if ((leftAliasType.isSimd() || rightAliasType.isSimd()) && Token::isOpArithmeticOrBitwise(op))
        {
            if (op != TokenId::SymGreaterGreater && op != TokenId::SymLowerLower)
            {
                if (leftAliasType.isSimd() && !rightAliasType.isSimd())
                    SWC_RESULT(Cast::cast(sema, nodeRightView, leftAliasType.payloadSimdLaneTypeRef(), CastKind::Implicit));
                else if (!leftAliasType.isSimd() && rightAliasType.isSimd())
                {
                    SWC_RESULT(Cast::cast(sema, nodeLeftView, rightAliasType.payloadSimdLaneTypeRef(), CastKind::Implicit));
                    resultTypeRef = nodeRightView.typeRef();
                }
            }

            if (leftAliasType.isSimd() && (op == TokenId::SymSlash || op == TokenId::SymPercent) &&
                nodeLeftView.hasConstant() && nodeRightView.hasConstant())
            {
                const TypeInfo& lane = sema.typeMgr().get(leftAliasType.payloadSimdLaneTypeRef());
                if (lane.isInt())
                {
                    if (lane.payloadIntBits() == 16)
                        foldPackedIntegerDivision<uint16_t>(sema, op, nodeLeftView, nodeRightView, lane.isIntSigned());
                    else if (lane.payloadIntBits() == 32)
                        foldPackedIntegerDivision<uint32_t>(sema, op, nodeLeftView, nodeRightView, lane.isIntSigned());
                    else
                        foldPackedIntegerDivision<uint64_t>(sema, op, nodeLeftView, nodeRightView, lane.isIntSigned());
                    return Result::Continue;
                }
            }

            sema.setType(sema.curNodeRef(), resultTypeRef);
            return Result::Continue;
        }

        if (Token::isOpArithmeticOrBitwise(op) && !handledPointerArithmetic)
        {
            if (node.modifierFlags.has(AstModifierFlagsE::Promote) &&
                leftAliasType.isScalarNumeric() &&
                rightAliasType.isScalarNumeric())
            {
                const TypeRef promotedTypeRef = sema.typeMgr().promote(nodeLeftView.typeRef(), nodeRightView.typeRef(), true);
                SWC_RESULT(Cast::castIfNeeded(sema, nodeLeftView, promotedTypeRef, CastKind::Promotion));
                SWC_RESULT(Cast::castIfNeeded(sema, nodeRightView, promotedTypeRef, CastKind::Promotion));
                resultTypeRef = promotedTypeRef;
            }
            else if (leftAliasType.isScalarNumeric() &&
                     rightAliasType.isScalarNumeric() &&
                     !leftAliasType.isCharRune() &&
                     !rightAliasType.isCharRune() &&
                     nodeLeftView.typeRef() != nodeRightView.typeRef() &&
                     op != TokenId::SymGreaterGreater &&
                     op != TokenId::SymLowerLower)
            {
                SWC_RESULT(Cast::castPromote(sema, nodeLeftView, nodeRightView, CastKind::Promotion, node.nodeLeftRef, node.nodeRightRef));
                resultTypeRef = nodeLeftView.typeRef();
            }
            else
            {
                SWC_RESULT(SemaHelpers::castBinaryRightToLeft(sema, op, sema.curNodeRef(), nodeLeftView, nodeRightView, CastKind::Implicit));
            }
        }

        sema.setType(sema.curNodeRef(), resultTypeRef);
        return Result::Continue;
    }

    Result check(Sema& sema, TokenId op, AstNodeRef nodeRef, const AstBinaryExpr& node, const SemaNodeView& nodeLeftView, const SemaNodeView& nodeRightView)
    {
        if (nodeRightView.cstRef().isValid())
            SWC_RESULT(SemaHelpers::checkDivideByZeroConstant(sema, op, sema.curNodeRef(), nodeRightView));

        SWC_INTERNAL_CHECK(Token::isOpArithmeticOrBitwise(op));
        return checkOp(sema, nodeRef, op, node, nodeLeftView, nodeRightView);
    }
}

Result AstBinaryExpr::semaPostNodeChild(Sema& sema, const AstNodeRef& childRef) const
{
    if (childRef == nodeLeftRef && SemaHelpers::canUseContextualBinding(sema, nodeRightRef))
    {
        const SemaNodeView nodeLeftView = sema.viewType(nodeLeftRef);
        auto               frame        = sema.frame();
        frame.pushBindingType(nodeLeftView.typeRef());
        SemaHelpers::preferContextualAutoMemberBindingType(sema, nodeRightRef);
        sema.pushFramePopOnPostChild(std::move(frame), nodeRightRef);
    }

    return Result::Continue;
}

Result AstBinaryExpr::semaPostNode(Sema& sema)
{
    SemaNodeView nodeLeftView  = sema.viewNodeTypeConstant(nodeLeftRef);
    SemaNodeView nodeRightView = sema.viewNodeTypeConstant(nodeRightRef);

    // Value-check
    SWC_RESULT(SemaCheck::isValue(sema, nodeLeftView.nodeRef()));
    SWC_RESULT(SemaCheck::isValue(sema, nodeRightView.nodeRef()));
    sema.setIsValue(*this);

    const TokenId op = Token::canonicalBinary(sema.token(codeRef()).id);

    bool handledSpecialOp = false;
    SWC_RESULT(SemaSpecOp::tryResolveBinary(sema, *this, nodeLeftView, nodeRightView, handledSpecialOp));
    if (handledSpecialOp)
        return Result::Continue;

    SWC_RESULT(SemaHelpers::readReferenceValue(sema, nodeLeftView));
    SWC_RESULT(SemaHelpers::readReferenceValue(sema, nodeRightView));
    SWC_RESULT(promote(sema, op, sema.curNodeRef(), *this, nodeLeftView, nodeRightView));
    SWC_RESULT(check(sema, op, sema.curNodeRef(), *this, nodeLeftView, nodeRightView));
    SWC_RESULT(castAndResultType(sema, op, *this, nodeLeftView, nodeRightView));
    if ((op == TokenId::SymLowerLower || op == TokenId::SymGreaterGreater) && !nodeLeftView.hasConstant() && nodeLeftView.type())
        SWC_RESULT(SemaHelpers::checkConstantShiftAmount(sema, sema.curNodeRef(), SemaHelpers::aliasType(sema, nodeLeftView), nodeRightView, nodeRightRef));
    if (needsBinaryOverflowRuntimeSafety(sema, *this, op, nodeLeftView, nodeRightView))
        SWC_RESULT(SemaHelpers::setupRuntimeSafetyPanic(sema, sema.curNodeRef(), Runtime::SafetyWhat::Overflow, codeRef()));
    if (needsBinaryDivideRuntimeSafety(sema, op, nodeLeftView, nodeRightView))
        SWC_RESULT(SemaHelpers::setupRuntimeSafetyPanic(sema, sema.curNodeRef(), Runtime::SafetyWhat::Math, codeRef()));

    return Result::Continue;
}

SWC_END_NAMESPACE();
