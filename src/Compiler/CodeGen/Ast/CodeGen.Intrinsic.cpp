#include "pch.h"
#include "Compiler/CodeGen/Core/CodeGen.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Compiler/CodeGen/Core/CodeGenCallHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenExprView.h"
#include "Compiler/CodeGen/Core/CodeGenFunctionHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenMemoryHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenReferenceHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenSafety.h"
#include "Compiler/CodeGen/Core/CodeGenStoredExprPayload.h"
#include "Compiler/CodeGen/Core/CodeGenTypeHelpers.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Constant/ConstantValue.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Helpers/SemaSpecOp.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/Sema/Type/IntrinsicInitType.h"
#include "Compiler/Sema/Type/TypeInfo.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    TypeRef normalizeIntrinsicLifecycleTypeRef(CodeGen& codeGen, TypeRef typeRef)
    {
        if (!typeRef.isValid())
            return typeRef;

        const TypeInfo& typeInfo = codeGen.typeMgr().get(typeRef);
        if (!typeInfo.isAlias())
            return typeRef;

        const TypeRef rawTypeRef = typeInfo.unwrap(codeGen.ctx(), typeRef, TypeExpandE::Alias);
        if (rawTypeRef.isValid())
            return rawTypeRef;

        return typeRef;
    }

    bool intrinsicInitTypeUsesFloatPayload(CodeGen& codeGen, const TypeInfo& typeInfo)
    {
        return typeInfo.unwrapAliasEnumTypeOrSelf(codeGen.ctx()).isFloat();
    }

    // An explicit count covers whole pointees, even when they are arrays. Only 'ref array' written in
    // the call counts the elements of that array: its type is the one a pointer to several arrays has.
    bool countsWholePointees(CodeGen& codeGen, AstNodeRef whatRef, const TypeInfo& whatType)
    {
        if (!whatType.isBlockPointer())
            return false;

        while (const auto* paren = codeGen.node(whatRef).safeCast<AstParenExpr>())
            whatRef = paren->nodeExprRef;

        const AstNode& what = codeGen.node(whatRef);
        return what.isNot(AstNodeId::UnaryExpr) || codeGen.token(what.codeRef()).id != TokenId::KwdRef;
    }

    TypeRef intrinsicLifecycleTargetTypeRef(CodeGen& codeGen, AstNodeRef whatRef, const bool hasExplicitCount)
    {
        TypeRef whatTypeRef = codeGen.viewType(whatRef).typeRef();
        whatTypeRef         = normalizeIntrinsicLifecycleTypeRef(codeGen, whatTypeRef);
        if (!whatTypeRef.isValid())
            return TypeRef::invalid();

        const TypeInfo* currentType = &codeGen.typeMgr().get(whatTypeRef);
        if (currentType->isPointerOrReference())
        {
            const bool wholePointees = countsWholePointees(codeGen, whatRef, *currentType);
            whatTypeRef              = normalizeIntrinsicLifecycleTypeRef(codeGen, currentType->payloadTypeRef());
            if (wholePointees)
                return whatTypeRef;

            if (hasExplicitCount && whatTypeRef.isValid())
                currentType = &codeGen.typeMgr().get(whatTypeRef);
        }

        if (!hasExplicitCount)
            return whatTypeRef;

        while (whatTypeRef.isValid())
        {
            if (!currentType->isArray())
                break;

            whatTypeRef = normalizeIntrinsicLifecycleTypeRef(codeGen, currentType->payloadArrayElemTypeRef());
            if (whatTypeRef.isValid())
                currentType = &codeGen.typeMgr().get(whatTypeRef);
        }

        return whatTypeRef;
    }

    MicroReg materializeIntrinsicLifecycleAddress(CodeGen& codeGen, AstNodeRef whatRef)
    {
        const CodeGenNodePayload& whatPayload = codeGen.payload(whatRef);
        const TypeRef             whatTypeRef = CodeGenExprView::payloadTypeRef(codeGen, whatPayload, whatRef);
        SWC_ASSERT(whatTypeRef.isValid());
        if (whatTypeRef.isInvalid())
            return MicroReg::invalid();

        const TypeRef   normalizedWhatTypeRef = normalizeIntrinsicLifecycleTypeRef(codeGen, whatTypeRef);
        const TypeInfo& whatType              = codeGen.typeMgr().get(normalizedWhatTypeRef);
        if (whatType.isPointerOrReference())
            return codeGen.valueReg(whatPayload);

        SWC_ASSERT(whatPayload.isAddress());
        return whatPayload.reg;
    }

    MicroReg materializeIntrinsicLifecycleCountReg(CodeGen& codeGen, AstNodeRef countRef)
    {
        const CodeGenNodePayload& countPayload = codeGen.payload(countRef);
        const MicroReg            countReg     = codeGen.copyValueReg(countPayload);

        return countReg;
    }

    struct IntrinsicInitTarget
    {
        TypeRef  fillTypeRef   = TypeRef::invalid();
        uint32_t implicitCount = 1;

        // How many values of the fill type one unit of an explicit count covers.
        uint32_t valuesPerCount = 1;
    };

    IntrinsicInitTarget resolveIntrinsicInitTarget(CodeGen& codeGen, AstNodeRef whatRef)
    {
        IntrinsicInitTarget result;
        result.fillTypeRef = IntrinsicInitType::normalizeTypeRef(codeGen.ctx(), codeGen.viewType(whatRef).typeRef());
        if (!result.fillTypeRef.isValid())
            return result;

        const TypeInfo& whatType      = codeGen.typeMgr().get(result.fillTypeRef);
        const bool      wholePointees = countsWholePointees(codeGen, whatRef, whatType);
        if (whatType.isPointerOrReference())
            result.fillTypeRef = IntrinsicInitType::normalizeTypeRef(codeGen.ctx(), whatType.payloadTypeRef());

        uint64_t totalCount = 1;
        while (result.fillTypeRef.isValid())
        {
            const TypeInfo& currentType = codeGen.typeMgr().get(result.fillTypeRef);
            if (!currentType.isArray())
                break;

            for (const uint64_t dim : currentType.payloadArrayDims())
            {
                totalCount *= dim;
                SWC_ASSERT(totalCount <= std::numeric_limits<uint32_t>::max());
            }

            result.fillTypeRef = IntrinsicInitType::normalizeTypeRef(codeGen.ctx(), currentType.payloadArrayElemTypeRef());
        }

        result.implicitCount = static_cast<uint32_t>(totalCount);
        if (wholePointees)
            result.valuesPerCount = result.implicitCount;
        return result;
    }

    Result emitIntrinsicInitStore(CodeGen& codeGen, const TypeInfo& fillType, const CodeGenNodePayload& srcPayload, MicroReg dstAddressReg)
    {
        TaskContext&  ctx         = codeGen.ctx();
        const TypeRef fillTypeRef = fillType.typeRef();
        const auto    storeBits   = CodeGenTypeHelpers::scalarStoreBits(fillType, ctx);
        if (storeBits != MicroOpBits::Zero)
        {
            MicroBuilder&  builder = codeGen.builder();
            const MicroReg srcReg  = codeGen.valueReg(srcPayload, fillTypeRef, fillType, storeBits);

            builder.emitLoadMemReg(dstAddressReg, 0, srcReg, storeBits);
            return CodeGenMemoryHelpers::emitDynamicIdentity(codeGen, fillTypeRef, dstAddressReg);
        }

        const uint64_t sizeOf = fillType.sizeOf(ctx);
        SWC_ASSERT(sizeOf > 0 && sizeOf <= std::numeric_limits<uint32_t>::max());
        if (srcPayload.isAddress())
        {
            CodeGenMemoryHelpers::emitMemCopy(codeGen, dstAddressReg, srcPayload.reg, static_cast<uint32_t>(sizeOf));
            return CodeGenMemoryHelpers::emitDynamicIdentity(codeGen, fillTypeRef, dstAddressReg);
        }

        CodeGenMemoryHelpers::storePayloadToAddress(codeGen, dstAddressReg, srcPayload, static_cast<uint32_t>(sizeOf));
        return CodeGenMemoryHelpers::emitDynamicIdentity(codeGen, fillTypeRef, dstAddressReg);
    }

    Result buildIntrinsicInitTuplePayload(CodeGen& codeGen, const AstIntrinsicInit& node, TypeRef fillTypeRef, const SmallVector<AstNodeRef>& args, CodeGenNodePayload& outPayload)
    {
        SWC_UNUSED(node);

        const TypeInfo& fillType = codeGen.typeMgr().get(fillTypeRef);
        SWC_ASSERT(fillType.isStruct());

        const MicroReg storageReg = codeGen.runtimeStorageAddressReg(codeGen.curNodeRef());
        SWC_RESULT(CodeGenFunctionHelpers::emitStructDefaultValue(codeGen, fillType, storageReg));

        const auto& fields = fillType.payloadSymStruct().fields();
        for (size_t i = 0; i < args.size(); ++i)
        {
            SWC_ASSERT(fields[i] != nullptr);
            const MicroReg fieldAddressReg = fields[i]->offset() ? codeGen.offsetAddressReg(storageReg, fields[i]->offset()) : storageReg;
            SWC_RESULT(emitIntrinsicInitStore(codeGen, codeGen.typeMgr().get(fields[i]->typeRef()), codeGen.payload(args[i]), fieldAddressReg));
        }

        SWC_RESULT(CodeGenMemoryHelpers::emitDynamicIdentity(codeGen, fillTypeRef, storageReg));

        outPayload.typeRef = fillTypeRef;
        outPayload.reg     = storageReg;
        outPayload.setIsAddress();
        return Result::Continue;
    }

    bool tryIntrinsicInitConstantCount(CodeGen& codeGen, AstNodeRef countRef, const uint32_t valuesPerCount, uint32_t& outCount)
    {
        outCount = 0;
        if (!countRef.isValid())
            return false;

        const SemaNodeView countView = codeGen.viewTypeConstant(countRef);
        if (countView.cstRef().isInvalid() || !countView.type() || !countView.type()->isIntLike())
            return false;

        const ConstantValue& countCst = *countView.cst();
        const uint64_t       count    = countCst.getIntLike().as64();
        SWC_ASSERT(count <= std::numeric_limits<uint32_t>::max());
        const uint64_t valueCount = count * valuesPerCount;
        if (valueCount > std::numeric_limits<uint32_t>::max())
            return false;
        outCount = static_cast<uint32_t>(valueCount);
        return true;
    }

    MicroReg materializeIntrinsicInitCountReg(CodeGen& codeGen, AstNodeRef countRef, const uint32_t valuesPerCount)
    {
        const MicroReg countReg = materializeIntrinsicLifecycleCountReg(codeGen, countRef);
        if (valuesPerCount != 1)
            codeGen.builder().emitOpBinaryRegImm(countReg, ApInt(valuesPerCount, 64), MicroOp::MultiplyUnsigned, MicroOpBits::B64);
        return countReg;
    }

    Result emitIntrinsicInitRepeatRuntime(CodeGen& codeGen, const TypeInfo& fillType, const CodeGenNodePayload& srcPayload, MicroReg dstAddressReg, MicroReg countReg);

    Result emitIntrinsicInitRepeatConst(CodeGen& codeGen, TypeRef fillTypeRef, const CodeGenNodePayload& srcPayload, MicroReg dstAddressReg, uint32_t count)
    {
        if (!count)
            return Result::Continue;

        const TypeInfo& fillType = codeGen.typeMgr().get(fillTypeRef);
        if (count == 1)
            return emitIntrinsicInitStore(codeGen, fillType, srcPayload, dstAddressReg);

        if (SymbolStruct::typeHasDynamicStorage(codeGen.ctx(), fillType))
        {
            const MicroReg countReg = codeGen.nextVirtualIntRegister();
            codeGen.builder().emitLoadRegImm(countReg, ApInt(count, 64), MicroOpBits::B64);
            return emitIntrinsicInitRepeatRuntime(codeGen, fillType, srcPayload, dstAddressReg, countReg);
        }

        const uint64_t sizeOf = fillType.sizeOf(codeGen.ctx());
        SWC_ASSERT(sizeOf > 0 && sizeOf <= std::numeric_limits<uint32_t>::max());

        const auto storeBits = CodeGenTypeHelpers::scalarStoreBits(fillType, codeGen.ctx());
        if (storeBits != MicroOpBits::Zero && !intrinsicInitTypeUsesFloatPayload(codeGen, fillType))
        {
            const MicroReg fillReg = codeGen.valueReg(srcPayload, storeBits);

            CodeGenMemoryHelpers::emitMemFill(codeGen, dstAddressReg, fillReg, static_cast<uint32_t>(sizeOf), count);
            return Result::Continue;
        }

        if (srcPayload.isAddress())
        {
            CodeGenMemoryHelpers::emitMemRepeatCopy(codeGen, dstAddressReg, srcPayload.reg, static_cast<uint32_t>(sizeOf), count);
            return Result::Continue;
        }

        const MicroReg cursorReg = codeGen.nextVirtualIntRegister();
        codeGen.builder().emitLoadRegReg(cursorReg, dstAddressReg, MicroOpBits::B64);
        for (uint32_t i = 0; i < count; ++i)
        {
            SWC_RESULT(emitIntrinsicInitStore(codeGen, fillType, srcPayload, cursorReg));
            if (i + 1 != count)
                codeGen.builder().emitOpBinaryRegImm(cursorReg, ApInt(sizeOf, 64), MicroOp::Add, MicroOpBits::B64);
        }

        return Result::Continue;
    }

    Result emitIntrinsicInitRepeatRuntime(CodeGen& codeGen, const TypeInfo& fillType, const CodeGenNodePayload& srcPayload, MicroReg dstAddressReg, MicroReg countReg)
    {
        const uint64_t sizeOf = fillType.sizeOf(codeGen.ctx());
        SWC_ASSERT(sizeOf > 0);

        const CodeGenMemoryHelpers::ElementLoop loop = CodeGenMemoryHelpers::beginElementLoop(codeGen, dstAddressReg, countReg);
        SWC_RESULT(emitIntrinsicInitStore(codeGen, fillType, srcPayload, loop.cursorReg));
        CodeGenMemoryHelpers::endElementLoop(codeGen, loop, sizeOf);
        return Result::Continue;
    }

    Result emitIntrinsicInitStmt(CodeGen& codeGen, const AstIntrinsicInit& node)
    {
        SmallVector<AstNodeRef> args;
        codeGen.ast().appendNodes(args, node.spanArgsRef);

        const CodeGenNodePayload* whatPayload = codeGen.safePayload(node.nodeWhatRef);
        if ((!whatPayload || !whatPayload->reg.isValid()) && node.nodeWhatRef.isValid())
            SWC_RESULT(codeGen.emitNodeNow(node.nodeWhatRef));

        const IntrinsicInitTarget targetInfo = resolveIntrinsicInitTarget(codeGen, node.nodeWhatRef);
        SWC_ASSERT(targetInfo.fillTypeRef.isValid());
        if (targetInfo.fillTypeRef.isInvalid())
            return Result::Continue;

        const MicroReg dstAddressReg = materializeIntrinsicLifecycleAddress(codeGen, node.nodeWhatRef);
        SWC_ASSERT(dstAddressReg.isValid());
        if (!dstAddressReg.isValid())
            return Result::Continue;

        uint32_t       constantCount    = 0;
        const bool     hasConstantCount = tryIntrinsicInitConstantCount(codeGen, node.nodeCountRef, targetInfo.valuesPerCount, constantCount);
        const uint64_t elementSize      = codeGen.typeMgr().get(targetInfo.fillTypeRef).sizeOf(codeGen.ctx());
        if (hasConstantCount || node.nodeCountRef.isInvalid())
            SWC_RESULT(CodeGenSafety::emitValueBorrowWrite(codeGen, dstAddressReg, elementSize * (hasConstantCount ? constantCount : targetInfo.implicitCount), MicroGuardReport::borrowWriteClass(MicroGuardReport::BorrowWriteKind::Intrinsic)));
        else
            SWC_RESULT(CodeGenSafety::emitValueBorrowWriteElements(codeGen, dstAddressReg, materializeIntrinsicInitCountReg(codeGen, node.nodeCountRef, targetInfo.valuesPerCount), elementSize, MicroGuardReport::borrowWriteClass(MicroGuardReport::BorrowWriteKind::Intrinsic)));

        if (args.empty())
        {
            if (hasConstantCount)
                return CodeGenFunctionHelpers::emitTypeDefaultValue(codeGen, targetInfo.fillTypeRef, dstAddressReg, constantCount);

            if (node.nodeCountRef.isValid())
            {
                const MicroReg countReg = materializeIntrinsicInitCountReg(codeGen, node.nodeCountRef, targetInfo.valuesPerCount);
                return CodeGenFunctionHelpers::emitTypeDefaultValue(codeGen, targetInfo.fillTypeRef, dstAddressReg, countReg);
            }

            return CodeGenFunctionHelpers::emitTypeDefaultValue(codeGen, targetInfo.fillTypeRef, dstAddressReg, targetInfo.implicitCount);
        }

        CodeGenNodePayload srcPayload;
        if (SemaHelpers::intrinsicInitTreatsArgsAsStructTuple(codeGen.sema(), targetInfo.fillTypeRef, args))
        {
            SWC_RESULT(buildIntrinsicInitTuplePayload(codeGen, node, targetInfo.fillTypeRef, args, srcPayload));
        }
        else
        {
            srcPayload = codeGen.payload(args.front());
        }

        if (hasConstantCount)
            return emitIntrinsicInitRepeatConst(codeGen, targetInfo.fillTypeRef, srcPayload, dstAddressReg, constantCount);

        if (node.nodeCountRef.isValid())
        {
            const MicroReg countReg = materializeIntrinsicInitCountReg(codeGen, node.nodeCountRef, targetInfo.valuesPerCount);
            return emitIntrinsicInitRepeatRuntime(codeGen, codeGen.typeMgr().get(targetInfo.fillTypeRef), srcPayload, dstAddressReg, countReg);
        }

        return emitIntrinsicInitRepeatConst(codeGen, targetInfo.fillTypeRef, srcPayload, dstAddressReg, targetInfo.implicitCount);
    }

    Result emitIntrinsicLifecycleStmt(CodeGen& codeGen, AstNodeRef whatRef, AstNodeRef countRef, const CodeGen::LifecycleKind lifecycleKind)
    {
        const TypeRef targetTypeRef = intrinsicLifecycleTargetTypeRef(codeGen, whatRef, countRef.isValid());
        const bool    hasLifecycle  = codeGen.hasLifecycle(targetTypeRef, lifecycleKind);
        const bool    checksDrop    = lifecycleKind == CodeGen::LifecycleKind::Drop && CodeGenSafety::hasValueBorrowSafety(codeGen);
        if (!hasLifecycle && !checksDrop)
            return Result::Continue;

        const CodeGenNodePayload* whatPayload = codeGen.safePayload(whatRef);
        if ((!whatPayload || !whatPayload->reg.isValid()) && whatRef.isValid())
            SWC_RESULT(codeGen.emitNodeNow(whatRef));

        const MicroReg addressReg = materializeIntrinsicLifecycleAddress(codeGen, whatRef);
        SWC_ASSERT(addressReg.isValid());
        if (!addressReg.isValid())
            return Result::Continue;

        // The drop of a value with a lifecycle checks the storage itself. Any other one only ends it.
        if (!hasLifecycle)
        {
            const uint64_t elementSize = codeGen.typeMgr().get(targetTypeRef).sizeOf(codeGen.ctx());
            const uint8_t  writeClass  = MicroGuardReport::borrowWriteClass(MicroGuardReport::BorrowWriteKind::Intrinsic);
            if (countRef.isValid())
                return CodeGenSafety::emitValueBorrowWriteElements(codeGen, addressReg, materializeIntrinsicLifecycleCountReg(codeGen, countRef), elementSize, writeClass);
            return CodeGenSafety::emitValueBorrowWrite(codeGen, addressReg, elementSize, writeClass);
        }

        // Under lifecycle safety, 'Swag.drop' poisons the dropped storage: the caller is
        // expected to re-initialize or overwrite it before any further use.
        const bool poisonAfterDrop = lifecycleKind == CodeGen::LifecycleKind::Drop &&
                                     CodeGenSafety::hasLifecycleRuntimeSafety(codeGen);

        if (countRef.isValid())
        {
            const MicroReg countReg = materializeIntrinsicLifecycleCountReg(codeGen, countRef);

            MicroReg stableAddrReg  = addressReg;
            MicroReg stableCountReg = countReg;
            if (poisonAfterDrop)
            {
                MicroBuilder& builder = codeGen.builder();
                stableAddrReg         = codeGen.nextVirtualIntRegister();
                stableCountReg        = codeGen.nextVirtualIntRegister();
                builder.emitLoadRegReg(stableAddrReg, addressReg, MicroOpBits::B64);
                builder.emitLoadRegReg(stableCountReg, countReg, MicroOpBits::B64);
            }

            SWC_RESULT(codeGen.emitLifecycle(targetTypeRef, lifecycleKind, addressReg, countReg));

            if (poisonAfterDrop)
                SWC_RESULT(CodeGenSafety::emitLifecyclePoisonLoop(codeGen, stableAddrReg, stableCountReg, codeGen.typeMgr().get(targetTypeRef).sizeOf(codeGen.ctx())));

            return Result::Continue;
        }

        MicroReg stableAddrReg = addressReg;
        if (poisonAfterDrop)
        {
            stableAddrReg = codeGen.nextVirtualIntRegister();
            codeGen.builder().emitLoadRegReg(stableAddrReg, addressReg, MicroOpBits::B64);
        }

        SWC_RESULT(codeGen.emitLifecycle(targetTypeRef, lifecycleKind, addressReg));

        if (poisonAfterDrop)
            SWC_RESULT(CodeGenSafety::emitLifecyclePoison(codeGen, stableAddrReg, codeGen.typeMgr().get(targetTypeRef).sizeOf(codeGen.ctx())));

        return Result::Continue;
    }

    MicroReg materializeCountLikeBaseReg(const CodeGen& codeGen, const CodeGenNodePayload& payload)
    {
        SWC_UNUSED(codeGen);
        return payload.reg;
    }

    Result codeGenCountOf(CodeGen& codeGen, AstNodeRef exprRef)
    {
        const auto* countPayload = codeGen.sema().semaPayload<CountOfSpecOpPayload>(codeGen.curNodeRef());
        if (countPayload && countPayload->calledFn != nullptr)
            return CodeGenCallHelpers::codeGenCallExprCommon(codeGen, AstNodeRef::invalid(), countPayload->calledFn);

        MicroBuilder&      builder       = codeGen.builder();
        CodeGenNodePayload exprPayload   = CodeGenStoredExprPayload::resolve<CodeGenStoredExprPayload::CallerReturnStorageE::Include>(codeGen, exprRef);
        TypeRef            exprTypeRef   = exprPayload.typeRef.isValid() ? exprPayload.typeRef : CodeGenExprView::storedOrType(codeGen, exprRef).typeRef();
        const TypeRef      resultTypeRef = codeGen.curViewType().typeRef();
        const TypeInfo*    exprTypeInfo  = CodeGenReferenceHelpers::unwrapAliasRefPayload(codeGen, exprPayload, exprTypeRef);
        SWC_ASSERT(exprTypeInfo);

        const TypeInfo& exprType = *exprTypeInfo;

        if (exprType.isInt())
        {
            const CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
            const uint32_t            intBits       = exprType.payloadIntBitsOr(64);
            const MicroOpBits         opBits        = microOpBitsFromBitWidth(intBits);
            if (exprPayload.isAddress())
                builder.emitLoadRegMem(resultPayload.reg, exprPayload.reg, 0, opBits);
            else
                builder.emitLoadRegReg(resultPayload.reg, exprPayload.reg, opBits);
            return Result::Continue;
        }

        // Runtime counts are u64, regardless of surrounding context. Retaining a bool
        // context here truncates the count before comparison (256 becomes zero).
        // Consumers perform any required narrowing through the normal conversion path.
        const CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), codeGen.typeMgr().typeU64());
        const MicroReg            baseReg       = materializeCountLikeBaseReg(codeGen, exprPayload);
        if (exprType.isCString())
        {
            // C strings have no stored length; scan to the terminating zero.
            const MicroReg cstrReg = codeGen.nextVirtualIntRegister();
            if (exprPayload.isAddress())
                builder.emitLoadRegMem(cstrReg, baseReg, 0, MicroOpBits::B64);
            else
                builder.emitLoadRegReg(cstrReg, baseReg, MicroOpBits::B64);

            CodeGenMemoryHelpers::emitCStringCountReg(codeGen, resultPayload.reg, cstrReg);
            return Result::Continue;
        }

        if (exprType.isString())
        {
            builder.emitLoadRegMem(resultPayload.reg, baseReg, offsetof(Runtime::String, length), MicroOpBits::B64);
            return Result::Continue;
        }

        if (exprType.isSlice() || exprType.isAnyVariadic())
        {
            builder.emitLoadRegMem(resultPayload.reg, baseReg, offsetof(Runtime::Slice<std::byte>, count), MicroOpBits::B64);
            return Result::Continue;
        }

        SWC_INTERNAL_ERROR();
    }
}

Result AstIntrinsicInit::codeGenPostNode(CodeGen& codeGen) const
{
    return emitIntrinsicInitStmt(codeGen, *this);
}

Result AstIntrinsicDrop::codeGenPostNode(CodeGen& codeGen) const
{
    return emitIntrinsicLifecycleStmt(codeGen, nodeWhatRef, nodeCountRef, CodeGen::LifecycleKind::Drop);
}

Result AstIntrinsicPostCopy::codeGenPostNode(CodeGen& codeGen) const
{
    return emitIntrinsicLifecycleStmt(codeGen, nodeWhatRef, nodeCountRef, CodeGen::LifecycleKind::PostCopy);
}

Result AstIntrinsicPostMove::codeGenPostNode(CodeGen& codeGen) const
{
    return emitIntrinsicLifecycleStmt(codeGen, nodeWhatRef, nodeCountRef, CodeGen::LifecycleKind::PostMove);
}

Result AstCountOfExpr::codeGenPostNode(CodeGen& codeGen) const
{
    return codeGenCountOf(codeGen, nodeExprRef);
}

SWC_END_NAMESPACE();
