#include "pch.h"
#include "Compiler/CodeGen/Core/CodeGen.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Compiler/CodeGen/Core/CodeGenCString.h"
#include "Compiler/CodeGen/Core/CodeGenCallHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenCompareHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenConstantHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenExprView.h"
#include "Compiler/CodeGen/Core/CodeGenFunctionHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenIntegerConversion.h"
#include "Compiler/CodeGen/Core/CodeGenInterfaceHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenMemoryHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenReferenceHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenSafety.h"
#include "Compiler/CodeGen/Core/CodeGenStructHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenTaggedHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenTypeHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenVectorHelpers.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Ast/Sema.Switch.h"
#include "Compiler/Sema/Cast/Cast.h"
#include "Compiler/Sema/Constant/ConstantLower.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Constant/ConstantValue.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Helpers/SemaSpecOp.h"
#include "Compiler/Sema/Helpers/SemaTagged.h"
#include "Compiler/Sema/Symbol/IdentifierManager.h"
#include "Compiler/Sema/Symbol/Symbol.Enum.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Interface.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/Sema/Type/TypeInfo.h"
#include "Compiler/Sema/Type/TypeManager.h"
#include "Main/CompilerInstance.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    using CodeGenInterfaceHelpers::InterfaceCastInfo;

    MicroReg emitUnsignedIntToFloatReg(CodeGen& codeGen, MicroReg srcReg, const TypeInfo& srcType, TypeRef dstTypeRef, AstNodeRef srcNodeRef = AstNodeRef::invalid());

    bool isExplicitBitCast(const CodeGen& codeGen)
    {
        const AstNode& node = codeGen.node(codeGen.curNodeRef());
        return node.is(AstNodeId::CastExpr) && node.cast<AstCastExpr>().modifierFlags.has(AstModifierFlagsE::Bit);
    }

    TypeRef sliceCastSourceArrayTypeRef(CodeGen& codeGen, AstNodeRef srcNodeRef, TypeRef srcTypeRef, const TypeInfo& srcType, const TypeInfo& dstType)
    {
        if (srcType.isArray())
            return srcTypeRef;
        if (!srcType.isAggregateArray())
            return TypeRef::invalid();

        const SymbolVariable* storageSym = codeGen.runtimeStorageSymbol(srcNodeRef);
        if (!storageSym || storageSym->typeRef().isInvalid())
            return TypeRef::invalid();

        const TypeRef   storageTypeRef = storageSym->typeRef();
        const TypeInfo& storageType    = codeGen.typeMgr().get(storageTypeRef);
        if (!storageType.isArray())
        {
            const auto& elemTypes = srcType.payloadAggregate().types;
            for (const TypeRef elemTypeRef : elemTypes)
            {
                if (elemTypeRef != dstType.payloadTypeRef())
                    return TypeRef::invalid();
            }

            const std::array<uint64_t, 1> dims = {elemTypes.size()};
            return codeGen.typeMgr().addArrayType(dims, dstType.payloadTypeRef());
        }

        return storageTypeRef;
    }

    using CodeGenInterfaceHelpers::emitLoadInterfaceMethodTableAddress;
    using CodeGenInterfaceHelpers::prepareInterfaceMethodTable;
    using CodeGenInterfaceHelpers::resolveInterfaceCastInfo;

    MicroReg materializePointerLikeInterfaceObjectReg(CodeGen& codeGen, const CodeGenNodePayload& srcPayload)
    {
        if (!srcPayload.isAddress())
            return srcPayload.reg;

        const MicroReg objectReg = codeGen.nextVirtualIntRegister();
        codeGen.builder().emitLoadRegMem(objectReg, srcPayload.reg, 0, MicroOpBits::B64);
        return objectReg;
    }

    CodeGenNodePayload sourcePayloadForCast(CodeGen& codeGen, AstNodeRef srcNodeRef)
    {
        if (codeGen.resolvedNodeRef(srcNodeRef) == codeGen.curNodeRef())
        {
            const auto* payload = codeGen.safeNodePayload<CodeGenNodePayload>(srcNodeRef);
            if (payload && payload->reg.isValid())
                return *payload;
        }

        return codeGen.payload(srcNodeRef);
    }

    MicroReg materializeCastSourceAddress(CodeGen& codeGen, AstNodeRef srcNodeRef, const CodeGenNodePayload& srcPayload, const TypeInfo& srcType)
    {
        if (srcPayload.isAddress())
            return srcPayload.reg;

        const uint64_t sourceSize = srcType.sizeOf(codeGen.ctx());
        if (sourceSize != 1 && sourceSize != 2 && sourceSize != 4 && sourceSize != 8)
            return srcPayload.reg;

        AstNodeRef spillOwnerRef = codeGen.curNodeRef();
        if (const CodeGenNodePayload* spillPayload = codeGen.safePayload(srcNodeRef))
        {
            if (spillPayload->runtimeStorageSym != nullptr)
                spillOwnerRef = srcNodeRef;
        }

        MicroBuilder&  builder      = codeGen.builder();
        const MicroReg spillAddrReg = codeGen.runtimeStorageAddressReg(spillOwnerRef);
        builder.emitLoadMemReg(spillAddrReg, 0, srcPayload.reg, CodeGenTypeHelpers::bitsFromStorageSize(sourceSize));
        return spillAddrReg;
    }

    bool resolveUsingStructCastPath(CodeGen& codeGen, TypeRef srcStructTypeRef, TypeRef dstStructTypeRef, SmallVector<SymbolStructUsingPathStep>& outSteps)
    {
        const TypeManager& typeMgr = codeGen.typeMgr();

        if (!srcStructTypeRef.isValid() || !dstStructTypeRef.isValid())
            return false;

        const TypeInfo& srcStructType = typeMgr.unwrapAliasEnumTypeOrSelf(codeGen.ctx(), srcStructTypeRef);
        const TypeInfo& dstStructType = typeMgr.unwrapAliasEnumTypeOrSelf(codeGen.ctx(), dstStructTypeRef);
        if (!srcStructType.isStruct() || !dstStructType.isStruct())
            return false;

        if (!srcStructType.payloadSymStruct().resolveUsingFieldPath(codeGen.ctx(), dstStructType.payloadSymStruct(), outSteps))
            return false;

        return !outSteps.empty() && !SymbolStruct::usingPathHasPointerStep(outSteps);
    }

    bool resolveUsingPointerLikeCastPath(CodeGen& codeGen, TypeRef sourceTypeRef, TypeRef dstTypeRef, SmallVector<SymbolStructUsingPathStep>& outSteps)
    {
        if (!sourceTypeRef.isValid() || !dstTypeRef.isValid())
            return false;

        const TypeManager& typeMgr    = codeGen.typeMgr();
        const TypeInfo&    sourceType = typeMgr.unwrapAliasEnumTypeOrSelf(codeGen.ctx(), sourceTypeRef);
        const TypeInfo&    dstType    = typeMgr.unwrapAliasEnumTypeOrSelf(codeGen.ctx(), dstTypeRef);
        if (!sourceType.isPointerOrReference())
            return false;
        if (!dstType.isPointerOrReference())
            return false;

        return resolveUsingStructCastPath(codeGen, sourceType.payloadTypeRef(), dstType.payloadTypeRef(), outSteps);
    }

    bool tryEmitAddressBackedPointerLikeCast(CodeGen& codeGen, const CodeGenNodePayload& srcPayload, TypeRef sourceTypeRef, TypeRef dstTypeRef)
    {
        if (!sourceTypeRef.isValid())
            return false;

        const TypeManager& typeMgr           = codeGen.typeMgr();
        const TypeInfo&    sourceType        = typeMgr.unwrapAliasEnumTypeOrSelf(codeGen.ctx(), sourceTypeRef);
        const TypeRef      sourceTypeToCheck = sourceType.typeRef();
        const TypeInfo&    dstType           = typeMgr.get(dstTypeRef);

        // Wide non-vector values also carry a backing address when classified as
        // values (slice expressions and constant descriptors, for example).
        if (!srcPayload.isAddress() && (sourceType.sizeOf(codeGen.ctx()) <= 8 || srcPayload.reg.isAnyFloat()))
            return false;
        if (sourceType.isPointerOrReference() || sourceType.isTypeInfo() || sourceType.isNull())
            return false;
        if (!dstType.isPointerOrReference())
            return false;

        const TypeRef resolvedDstPointeeRef = typeMgr.unwrapAliasEnumOrSelf(codeGen.ctx(), dstType.payloadTypeRef());
        const TypeRef dstPointeeTypeRef     = resolvedDstPointeeRef.isValid() ? resolvedDstPointeeRef : dstType.payloadTypeRef();
        if (!dstPointeeTypeRef.isValid())
            return false;

        MicroReg pointeeAddressReg = srcPayload.reg;
        if (sourceTypeToCheck != dstPointeeTypeRef)
        {
            if (dstType.isAnyPointer() && dstPointeeTypeRef == typeMgr.typeVoid())
            {
                // A pointer to anything narrows to '*void' without an offset.
            }
            else
            {
                // Follow by-value using fields to the pointee subobject.
                SmallVector<SymbolStructUsingPathStep> usingPath;
                if (!resolveUsingStructCastPath(codeGen, sourceTypeRef, dstType.payloadTypeRef(), usingPath))
                    return false;

                for (const auto& step : usingPath)
                {
                    SWC_ASSERT(step.field != nullptr);
                    SWC_ASSERT(!step.isPointer);
                    pointeeAddressReg = codeGen.offsetAddressReg(pointeeAddressReg, step.field->offset());
                }
            }
        }

        // Publish the pointer value itself. An address payload would make later
        // member/index lowering dereference one level too far.
        CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
        dstPayload.reg                 = pointeeAddressReg;
        dstPayload.markMaterializedPointerLikeValue();
        return true;
    }

    bool tryEmitValueBackedPointerLikeCast(CodeGen& codeGen, const CodeGenNodePayload& srcPayload, TypeRef sourceTypeRef, TypeRef dstTypeRef, const CodeGenLoweringPayload* castPayload)
    {
        if (!srcPayload.isValue() || srcPayload.hasMaterializedPointerLikeValue())
            return false;
        if (!castPayload || castPayload->runtimeStorageSym == nullptr)
            return false;

        if (!sourceTypeRef.isValid())
            return false;

        const TypeManager& typeMgr           = codeGen.typeMgr();
        const TypeInfo&    sourceType        = typeMgr.unwrapAliasEnumTypeOrSelf(codeGen.ctx(), sourceTypeRef);
        const TypeRef      sourceTypeToCheck = sourceType.typeRef();
        const TypeInfo&    dstType           = typeMgr.get(dstTypeRef);
        if (sourceType.isPointerOrReference() || sourceType.isTypeInfo() || sourceType.isNull())
            return false;
        if (!dstType.isPointerOrReference())
            return false;

        const TypeRef resolvedDstPointeeRef = typeMgr.unwrapAliasEnumOrSelf(codeGen.ctx(), dstType.payloadTypeRef());
        const TypeRef dstPointeeTypeRef     = resolvedDstPointeeRef.isValid() ? resolvedDstPointeeRef : dstType.payloadTypeRef();
        if (!dstPointeeTypeRef.isValid())
            return false;

        SmallVector<SymbolStructUsingPathStep> usingPath;
        if (sourceTypeToCheck != dstPointeeTypeRef)
        {
            const bool narrowsToVoidPtr = dstType.isAnyPointer() && dstPointeeTypeRef == typeMgr.typeVoid();
            if (!narrowsToVoidPtr && !resolveUsingStructCastPath(codeGen, sourceTypeRef, dstType.payloadTypeRef(), usingPath))
                return false;
        }

        const uint64_t sourceSize = sourceType.sizeOf(codeGen.ctx());
        SWC_ASSERT(sourceSize > 0);
        if (sourceSize != 1 && sourceSize != 2 && sourceSize != 4 && sourceSize != 8)
            return false;

        MicroReg storageReg = codeGen.runtimeStorageAddressReg(codeGen.curNodeRef());
        codeGen.builder().emitLoadMemReg(storageReg, 0, srcPayload.reg, CodeGenTypeHelpers::bitsFromStorageSize(sourceSize));

        for (const auto& step : usingPath)
        {
            SWC_ASSERT(step.field != nullptr);
            SWC_ASSERT(!step.isPointer);
            storageReg = codeGen.offsetAddressReg(storageReg, step.field->offset());
        }

        CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
        dstPayload.reg                 = storageReg;
        dstPayload.markMaterializedPointerLikeValue();
        return true;
    }

    bool tryEmitReferenceToPointerCast(CodeGen& codeGen, const CodeGenNodePayload& srcPayload, TypeRef sourceTypeRef, TypeRef dstTypeRef)
    {
        if (!sourceTypeRef.isValid() || !dstTypeRef.isValid())
            return false;

        const TypeManager& typeMgr    = codeGen.typeMgr();
        const TypeInfo&    sourceType = typeMgr.unwrapAliasEnumTypeOrSelf(codeGen.ctx(), sourceTypeRef);
        const TypeInfo&    dstType    = typeMgr.unwrapAliasEnumTypeOrSelf(codeGen.ctx(), dstTypeRef);
        SWC_ASSERT(sourceType.isReference() && dstType.isAnyPointer());

        const TypeRef sourcePointeeTypeRef = typeMgr.unwrapAliasEnumOrSelf(codeGen.ctx(), sourceType.payloadTypeRef());
        const TypeRef dstPointeeTypeRef    = typeMgr.unwrapAliasEnumOrSelf(codeGen.ctx(), dstType.payloadTypeRef());
        if (!sourcePointeeTypeRef.isValid() || !dstPointeeTypeRef.isValid())
            return false;
        if (sourcePointeeTypeRef != dstPointeeTypeRef && dstPointeeTypeRef != typeMgr.typeVoid())
            return false;

        MicroReg pointerReg = srcPayload.reg;
        if (srcPayload.isAddress())
        {
            pointerReg = codeGen.nextVirtualIntRegister();
            codeGen.builder().emitLoadRegMem(pointerReg, srcPayload.reg, 0, MicroOpBits::B64);
        }

        CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
        dstPayload.reg                 = pointerReg;
        dstPayload.markMaterializedPointerLikeValue();
        return true;
    }

    bool tryEmitIndirectValueCast(CodeGen& codeGen, AstNodeRef srcNodeRef, TypeRef sourceTypeRef, TypeRef dstTypeRef)
    {
        if (!Cast::indirectValueCastTypeRef(codeGen.sema(), sourceTypeRef, dstTypeRef).isValid())
            return false;

        TypeRef            readTypeRef = sourceTypeRef;
        CodeGenNodePayload readPayload = sourcePayloadForCast(codeGen, srcNodeRef);
        const TypeManager& typeMgr     = codeGen.typeMgr();
        const TypeInfo&    sourceType  = typeMgr.unwrapAliasEnumTypeOrSelf(codeGen.ctx(), sourceTypeRef);
        const TypeInfo*    readTypeInfo;
        if (sourceType.isAnyPointer())
        {
            if (readPayload.isAddress())
            {
                const MicroReg pointerReg = codeGen.nextVirtualIntRegister();
                codeGen.builder().emitLoadRegMem(pointerReg, readPayload.reg, 0, MicroOpBits::B64);
                readPayload.reg = pointerReg;
            }

            readTypeRef         = sourceType.payloadTypeRef();
            readTypeInfo        = &typeMgr.get(readTypeRef);
            readPayload.typeRef = readTypeRef;
            readPayload.setIsAddress();
        }
        else
        {
            readTypeInfo = CodeGenReferenceHelpers::unwrapAliasRefPayload(codeGen, readPayload, readTypeRef);
        }

        SWC_ASSERT(readTypeRef.isValid());
        SWC_ASSERT(readTypeInfo && !readTypeInfo->isReference());
        SWC_ASSERT(readPayload.isAddress());

        const TypeInfo&   readType   = readTypeInfo->unwrapAliasEnumTypeOrSelf(codeGen.ctx());
        const MicroOpBits directBits = CodeGenTypeHelpers::scalarStoreBits(readType, codeGen.ctx());
        MicroBuilder&     builder    = codeGen.builder();
        if (directBits != MicroOpBits::Zero)
        {
            CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
            dstPayload.reg                 = codeGen.nextVirtualRegisterForType(dstTypeRef);
            builder.emitLoadRegMem(dstPayload.reg, readPayload.reg, 0, directBits);
            return true;
        }

        const auto* castPayload = codeGen.loweringPayload(codeGen.curNodeRef());
        SWC_ASSERT(castPayload != nullptr);
        SWC_ASSERT(castPayload->runtimeStorageSym != nullptr);

        const MicroReg storageReg = codeGen.runtimeStorageAddressReg(codeGen.curNodeRef());
        const uint64_t valueSize  = readType.sizeOf(codeGen.ctx());
        if (valueSize)
        {
            SWC_ASSERT(valueSize <= std::numeric_limits<uint32_t>::max());
            CodeGenMemoryHelpers::emitMemCopy(codeGen, storageReg, readPayload.reg, static_cast<uint32_t>(valueSize));
        }

        codeGen.setPayloadAddressReg(codeGen.curNodeRef(), storageReg, dstTypeRef);
        return true;
    }

    Result tryEmitReferenceScalarNumericCast(CodeGen& codeGen, AstNodeRef srcNodeRef, TypeRef sourceTypeRef, TypeRef dstTypeRef, bool& outHandled)
    {
        outHandled = false;
        if (!sourceTypeRef.isValid() || !dstTypeRef.isValid())
            return Result::Continue;

        const TypeManager& typeMgr    = codeGen.typeMgr();
        const TypeInfo&    sourceType = typeMgr.unwrapAliasEnumTypeOrSelf(codeGen.ctx(), sourceTypeRef);
        const TypeInfo&    dstType    = typeMgr.unwrapAliasEnumTypeOrSelf(codeGen.ctx(), dstTypeRef);
        SWC_ASSERT(sourceType.isReference());

        if (!sourceType.payloadTypeRef().isValid())
            return Result::Continue;

        const TypeInfo& pointeeType = typeMgr.unwrapAliasEnumTypeOrSelf(codeGen.ctx(), sourceType.payloadTypeRef());
        if (!pointeeType.isScalarNumeric() || !dstType.isScalarNumeric())
            return Result::Continue;

        const bool srcFloatType   = pointeeType.isFloat();
        const bool srcIntLikeType = pointeeType.isNumericIntLike();
        const bool dstFloatType   = dstType.isFloat();
        const bool dstIntLikeType = dstType.isNumericIntLike();
        if (!((srcIntLikeType && dstIntLikeType) || (srcIntLikeType && dstFloatType) || (srcFloatType && dstFloatType) || (srcFloatType && dstIntLikeType)))
            return Result::Continue;

        CodeGenNodePayload readPayload  = sourcePayloadForCast(codeGen, srcNodeRef);
        TypeRef            readTypeRef  = sourceTypeRef;
        const TypeInfo*    readTypeInfo = CodeGenReferenceHelpers::unwrapAliasRefPayload(codeGen, readPayload, readTypeRef);
        SWC_ASSERT(readTypeRef.isValid());
        SWC_ASSERT(readTypeInfo);
        SWC_ASSERT(readPayload.isAddress());

        const TypeInfo&   readType  = readTypeInfo->unwrapAliasEnumTypeOrSelf(codeGen.ctx());
        const MicroOpBits srcOpBits = CodeGenTypeHelpers::numericOrBoolBits(readType);
        const MicroOpBits dstOpBits = CodeGenTypeHelpers::numericOrBoolBits(dstType);
        SWC_ASSERT(srcOpBits != MicroOpBits::Zero);
        SWC_ASSERT(dstOpBits != MicroOpBits::Zero);
        if (srcOpBits == MicroOpBits::Zero || dstOpBits == MicroOpBits::Zero)
            return Result::Continue;

        MicroBuilder& builder = codeGen.builder();
        MicroReg      srcReg  = codeGen.nextVirtualRegisterForType(readTypeRef, *readTypeInfo);
        builder.emitLoadRegMem(srcReg, readPayload.reg, 0, srcOpBits);

        CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
        outHandled                     = true;

        if (srcIntLikeType && dstIntLikeType)
        {
            SWC_RESULT(CodeGenSafety::emitIntLikeCastOverflowCheck(codeGen, codeGen.node(codeGen.curNodeRef()), srcReg, readType, dstType));

            if (dstType.isBool())
            {
                dstPayload.reg = codeGen.nextVirtualIntRegister();
                CodeGenCompareHelpers::emitTruthyBool(codeGen, dstPayload.reg, srcReg, readType, srcOpBits);
                return Result::Continue;
            }

            MicroReg convertedReg = srcReg;
            CodeGenIntegerConversion::convertOperand(codeGen, convertedReg, readType, srcOpBits, dstOpBits);
            dstPayload.reg = convertedReg;
            return Result::Continue;
        }

        if (srcIntLikeType && dstFloatType)
        {
            if (pointeeType.isIntLikeUnsigned())
            {
                dstPayload.reg = emitUnsignedIntToFloatReg(codeGen, srcReg, pointeeType, dstTypeRef);
                return Result::Continue;
            }

            dstPayload.reg = codeGen.nextVirtualRegisterForType(dstTypeRef, dstType);
            CodeGenMemoryHelpers::emitConvertIntToFloat(codeGen, dstPayload.reg, srcReg, srcOpBits, dstOpBits, /*unsignedSource=*/false);
            return Result::Continue;
        }

        if (srcFloatType && dstFloatType)
        {
            if (srcOpBits == dstOpBits)
            {
                dstPayload.reg = srcReg;
                return Result::Continue;
            }

            dstPayload.reg = codeGen.nextVirtualRegisterForType(dstTypeRef, dstType);
            builder.emitClearReg(dstPayload.reg, dstOpBits);
            builder.emitOpBinaryRegReg(dstPayload.reg, srcReg, MicroOp::ConvertFloatToFloat, srcOpBits);
            return Result::Continue;
        }

        if (srcFloatType && dstType.isBool())
        {
            dstPayload.reg = codeGen.nextVirtualIntRegister();
            CodeGenCompareHelpers::emitTruthyBool(codeGen, dstPayload.reg, srcReg, readType, srcOpBits);
            return Result::Continue;
        }

        dstPayload.reg = codeGen.nextVirtualRegisterForType(dstTypeRef, dstType);
        SWC_RESULT(CodeGenSafety::emitFloatToIntCastOverflowCheck(codeGen, codeGen.node(codeGen.curNodeRef()), srcReg, readType, dstType));
        CodeGenMemoryHelpers::emitConvertFloatToInt(codeGen, dstPayload.reg, srcReg, readType, dstType);
        return Result::Continue;
    }

    Result emitUsingPointerLikeCast(CodeGen& codeGen, AstNodeRef srcNodeRef, TypeRef sourceTypeRef, TypeRef dstTypeRef, const SmallVector<SymbolStructUsingPathStep>& usingPath)
    {
        const TypeRef resolvedSourceTypeRef = codeGen.typeMgr().unwrapAliasEnumOrSelf(codeGen.ctx(), sourceTypeRef);
        SWC_ASSERT(resolvedSourceTypeRef.isValid());

        const CodeGenNodePayload srcPayload = sourcePayloadForCast(codeGen, srcNodeRef);
        MicroBuilder&            builder    = codeGen.builder();

        MicroReg objectReg = srcPayload.reg;
        if (srcPayload.isAddress())
        {
            objectReg = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegMem(objectReg, srcPayload.reg, 0, MicroOpBits::B64);
        }

        const TypeInfo& resolvedSourceType = codeGen.typeMgr().get(resolvedSourceTypeRef);
        SWC_ASSERT(resolvedSourceType.isPointerOrReference());

        for (const auto& step : usingPath)
        {
            SWC_ASSERT(step.field != nullptr);
            SWC_ASSERT(!step.isPointer);
            objectReg = codeGen.offsetAddressReg(objectReg, step.field->offset());
        }

        CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
        dstPayload.reg                 = objectReg;
        return Result::Continue;
    }

    MicroReg narrowF64ToFloatBits(CodeGen& codeGen, MicroReg f64Reg, MicroOpBits dstBits, const TypeInfo& dstType)
    {
        if (dstBits == MicroOpBits::B64)
            return f64Reg;

        MicroBuilder&  builder = codeGen.builder();
        const MicroReg dstReg  = codeGen.nextVirtualRegisterForType(dstType.typeRef(), dstType);
        builder.emitClearReg(dstReg, dstBits);
        builder.emitOpBinaryRegReg(dstReg, f64Reg, MicroOp::ConvertFloatToFloat, MicroOpBits::B64);
        return dstReg;
    }

    std::optional<uint64_t> nonnegativeIntegerConstant(CodeGen& codeGen, AstNodeRef ref)
    {
        const auto view = codeGen.viewConstant(ref);
        if (!view.cst() || !view.cst()->isInt())
            return std::nullopt;

        const ApsInt& value = view.cst()->getInt();
        if (value.isNegative() || !value.fits64())
            return std::nullopt;
        return value.as64();
    }

    uint32_t unsignedCastSourceBits(CodeGen& codeGen, AstNodeRef ref, MicroReg srcReg, MicroOpBits srcBits)
    {
        const uint32_t width = getNumBits(srcBits);
        if (ref.isInvalid() || width < 32)
            return width;

        ref = codeGen.resolvedNodeRef(ref);
        while (const auto* paren = codeGen.node(ref).safeCast<AstParenExpr>())
            ref = codeGen.resolvedNodeRef(paren->nodeExprRef);

        const auto* binary = codeGen.node(ref).safeCast<AstBinaryExpr>();
        if (!binary)
            return width;
        const TokenId tokId = codeGen.token(binary->codeRef()).id;
        if (tokId != TokenId::SymGreaterGreater && tokId != TokenId::SymAmpersand)
            return width;

        // A special operator can return a value unrelated to its apparent operands.
        const auto* specialOp = codeGen.sema().semaPayload<BinarySpecOpPayload>(ref);
        if ((specialOp && specialOp->calledFn) || codeGen.sema().currentNodePayloadContext().hasResolvedCallArguments(ref))
            return width;

        const auto* value = codeGen.safePayload(ref);
        if (!value || !value->isValue() || value->reg != srcReg)
            return width;

        const AstNode& leftNode = codeGen.node(binary->nodeLeftRef);
        const auto     leftView = leftNode.is(AstNodeId::CastExpr) || leftNode.is(AstNodeId::AsCastExpr)
                                      ? CodeGenExprView::storedOrType(codeGen, binary->nodeLeftRef)
                                      : codeGen.viewType(binary->nodeLeftRef);
        if (!leftView.type())
            return width;
        const TypeInfo& leftType = leftView.type()->unwrapAliasEnumTypeOrSelf(codeGen.ctx());
        if (!leftType.isIntLikeUnsigned() || CodeGenTypeHelpers::numericOrBoolBits(leftType) != srcBits)
            return width;

        const auto right = nonnegativeIntegerConstant(codeGen, binary->nodeRightRef);
        if (tokId == TokenId::SymGreaterGreater)
        {
            // Out-of-range shifts can use a masked hardware count without overflow safety.
            return right && *right < width ? width - static_cast<uint32_t>(*right) : width;
        }

        const auto mask = right ? right : nonnegativeIntegerConstant(codeGen, binary->nodeLeftRef);
        return mask ? std::min(width, static_cast<uint32_t>(std::bit_width(*mask))) : width;
    }

    MicroReg emitUnsignedIntToFloatReg(CodeGen& codeGen, MicroReg srcReg, const TypeInfo& srcType, TypeRef dstTypeRef, AstNodeRef srcNodeRef)
    {
        MicroBuilder&     builder = codeGen.builder();
        const TypeInfo&   dstType = codeGen.typeMgr().get(dstTypeRef);
        const MicroOpBits srcBits = CodeGenTypeHelpers::numericOrBoolBits(srcType);
        const MicroOpBits dstBits = CodeGenTypeHelpers::numericOrBoolBits(dstType);
        SWC_ASSERT(srcType.isIntLikeUnsigned());
        SWC_ASSERT(dstType.isFloat());
        SWC_ASSERT(srcBits != MicroOpBits::Zero);
        SWC_ASSERT(dstBits == MicroOpBits::B32 || dstBits == MicroOpBits::B64);

        const uint32_t valueBits = unsignedCastSourceBits(codeGen, srcNodeRef, srcReg, srcBits);
        if (valueBits == 64)
        {
            // Build exact low and high 32-bit contributions as packed doubles.
            // Each subtraction is exact; only their final sum rounds to f64.
            const TypeRef vecTypeRef = codeGen.typeMgr().addType(TypeInfo::makeSimd(codeGen.typeMgr().typeU64(), 2));

            const std::array<uint64_t, 2> seedBits = {0x4530000043300000ULL, 0};
            const std::array<uint64_t, 2> biasBits = {0x4330000000000000ULL, 0x4530000000000000ULL};

            const MicroReg seedReg = CodeGenVectorHelpers::loadVectorConstant(codeGen, vecTypeRef, std::as_bytes(std::span{seedBits}));
            const MicroReg biasReg = CodeGenVectorHelpers::loadVectorConstant(codeGen, vecTypeRef, std::as_bytes(std::span{biasBits}));

            const MicroReg sourceVecReg = codeGen.nextVirtualFloatRegister();
            builder.emitLoadRegReg(sourceVecReg, srcReg, MicroOpBits::B64);

            const MicroReg splitReg = codeGen.nextVirtualFloatRegister();
            builder.emitOpBinaryRegRegReg(splitReg, sourceVecReg, seedReg, MicroOp::VecUnpackLo32, MicroOpBits::B128);

            const MicroReg partsReg = codeGen.nextVirtualFloatRegister();
            builder.emitOpBinaryRegRegReg(partsReg, splitReg, biasReg, MicroOp::VecSubF64, MicroOpBits::B128);

            const MicroReg upperReg = codeGen.nextVirtualFloatRegister();
            builder.emitOpBinaryRegRegReg(upperReg, partsReg, partsReg, MicroOp::VecUnpackHi64, MicroOpBits::B128);

            const MicroReg dstF64Reg = codeGen.nextVirtualFloatRegister();
            builder.emitOpBinaryRegRegReg(dstF64Reg, partsReg, upperReg, MicroOp::FloatAdd, MicroOpBits::B64);
            return narrowF64ToFloatBits(codeGen, dstF64Reg, dstBits, dstType);
        }

        const MicroOpBits convertSrcBits = valueBits <= std::numeric_limits<int32_t>::digits ? MicroOpBits::B32 : MicroOpBits::B64;
        if (getNumBits(srcBits) < getNumBits(convertSrcBits))
        {
            const MicroReg widenedReg = codeGen.nextVirtualIntRegister();
            builder.emitLoadZeroExtendRegReg(widenedReg, srcReg, convertSrcBits, srcBits);
            srcReg = widenedReg;
        }

        // Preserve the intermediate f64 rounding whenever the integer might not fit its mantissa.
        const MicroOpBits convertDstBits = valueBits > std::numeric_limits<double>::digits ? MicroOpBits::B64 : dstBits;
        const MicroReg    resultReg      = codeGen.nextVirtualFloatRegister();
        builder.emitClearReg(resultReg, convertDstBits);
        builder.emitConvertIntToFloat(resultReg, srcReg, convertDstBits, convertSrcBits);
        if (convertDstBits != dstBits)
            return narrowF64ToFloatBits(codeGen, resultReg, dstBits, dstType);
        return resultReg;
    }

    Result emitDynamicStructCast(CodeGen& codeGen, AstNodeRef sourceRef, TypeRef targetTypeRef, bool checkOnly)
    {
        const CodeGenNodePayload& sourcePayload = codeGen.payload(sourceRef);
        const TypeRef             sourceTypeRef = codeGen.viewType(sourceRef).typeRef();

        DynamicStructCastSourceInfo sourceInfo;
        const bool                  hasSourceInfo = resolveDynamicStructCastSourceInfo(codeGen.sema(), sourceRef, sourceTypeRef, sourceInfo);
        SWC_ASSERT(hasSourceInfo);

        const TypeRef targetResolvedTypeRef = codeGen.typeMgr().unwrapAliasEnum(codeGen.ctx(), targetTypeRef);

        const auto* runtimePayload = codeGen.loweringPayload(codeGen.curNodeRef());
        SWC_ASSERT(runtimePayload != nullptr);
        SWC_ASSERT(runtimePayload->runtimeFunctionSymbol != nullptr);

        const auto& runtimeFunction = *runtimePayload->runtimeFunctionSymbol;

        const TypeRef       resultTypeRef = codeGen.curViewType().typeRef();
        CodeGenNodePayload& resultPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef);
        MicroBuilder&       builder       = codeGen.builder();
        const MicroOpBits   resultBits    = checkOnly ? MicroOpBits::B8 : MicroOpBits::B64;
        resultPayload.reg                 = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegImm(resultPayload.reg, ApInt(0, 64), resultBits);

        MicroReg targetTypeReg = MicroReg::invalid();
        SWC_RESULT(CodeGenConstantHelpers::loadTypeInfoConstantReg(targetTypeReg, codeGen, targetResolvedTypeRef));

        MicroReg sourceTypeReg = MicroReg::invalid();
        MicroReg sourcePtrReg  = MicroReg::invalid();
        switch (sourceInfo.kind)
        {
            case DynamicStructCastSourceKind::StructAddress:
                SWC_RESULT(CodeGenConstantHelpers::loadTypeInfoConstantReg(sourceTypeReg, codeGen, sourceInfo.structTypeRef));
                sourcePtrReg = sourcePayload.reg;
                if (!sourcePtrReg.isValid())
                    return Result::Error;
                break;

            case DynamicStructCastSourceKind::StructPointerLike:
                SWC_RESULT(CodeGenConstantHelpers::loadTypeInfoConstantReg(sourceTypeReg, codeGen, sourceInfo.structTypeRef));
                sourcePtrReg = codeGen.nextVirtualIntRegister();
                if (sourcePayload.isAddress())
                    builder.emitLoadRegMem(sourcePtrReg, sourcePayload.reg, 0, MicroOpBits::B64);
                else
                    builder.emitLoadRegReg(sourcePtrReg, sourcePayload.reg, MicroOpBits::B64);
                break;

            case DynamicStructCastSourceKind::Interface:
            {
                SWC_ASSERT(sourcePayload.isAddress());
                const MicroReg itableReg = codeGen.nextVirtualIntRegister();
                builder.emitLoadRegMem(itableReg, sourcePayload.reg, offsetof(Runtime::Interface, itable), MicroOpBits::B64);

                sourceTypeReg = codeGen.nextVirtualIntRegister();
                builder.emitLoadRegImm(sourceTypeReg, ApInt(0, 64), MicroOpBits::B64);

                const MicroLabelRef typeDoneLabel = builder.createLabel();
                builder.emitCmpRegImm(itableReg, ApInt(0, 64), MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, typeDoneLabel);
                builder.emitLoadRegMem(sourceTypeReg, itableReg, 0, MicroOpBits::B64);
                builder.placeLabel(typeDoneLabel);

                sourcePtrReg = codeGen.nextVirtualIntRegister();
                builder.emitLoadRegMem(sourcePtrReg, sourcePayload.reg, offsetof(Runtime::Interface, obj), MicroOpBits::B64);
                break;
            }

            case DynamicStructCastSourceKind::Any:
            {
                SWC_ASSERT(sourcePayload.isAddress());
                sourceTypeReg = codeGen.nextVirtualIntRegister();
                builder.emitLoadRegMem(sourceTypeReg, sourcePayload.reg, offsetof(Runtime::Any, type), MicroOpBits::B64);

                if (!checkOnly)
                {
                    sourcePtrReg = codeGen.nextVirtualIntRegister();
                    builder.emitLoadRegMem(sourcePtrReg, sourcePayload.reg, offsetof(Runtime::Any, value), MicroOpBits::B64);
                }
                break;
            }

            default:
                return Result::Error;
        }

        if (checkOnly)
        {
            const MicroReg args[] = {targetTypeReg, sourceTypeReg};
            return CodeGenCallHelpers::emitRuntimeCallWithDirectArgsToReg(codeGen, runtimeFunction, args, resultPayload.reg);
        }

        const MicroReg args[] = {targetTypeReg, sourceTypeReg, sourcePtrReg};
        return CodeGenCallHelpers::emitRuntimeCallWithDirectArgsToReg(codeGen, runtimeFunction, args, resultPayload.reg);
    }

    Result emitArrayToStringCast(CodeGen& codeGen, AstNodeRef srcNodeRef, TypeRef dstTypeRef, const TypeInfo& srcType)
    {
        MicroBuilder&            builder    = codeGen.builder();
        const CodeGenNodePayload srcPayload = sourcePayloadForCast(codeGen, srcNodeRef);

        const SemaNodeView srcConstView = codeGen.viewConstant(srcNodeRef);
        if (srcConstView.hasConstant())
        {
            const ConstantValue& srcConst = *srcConstView.cst();
            if (srcConst.isArray())
            {
                const std::span<const std::byte> arrayBytes       = srcConst.getArray();
                const ConstantRef                runtimeStringRef = CodeGenConstantHelpers::materializeRuntimeBufferConstant(codeGen, dstTypeRef, arrayBytes.data(), arrayBytes.size());
                SWC_ASSERT(runtimeStringRef.isValid());

                const ConstantValue&      runtimeStringCst = codeGen.cstMgr().get(runtimeStringRef);
                const CodeGenNodePayload& dstPayload       = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
                builder.emitLoadRegPtrReloc(dstPayload.reg, reinterpret_cast<uint64_t>(runtimeStringCst.getStruct().data()), runtimeStringRef);
                return Result::Continue;
            }
        }

        const uint64_t length          = srcType.sizeOf(codeGen.ctx());
        const MicroReg runtimeValueReg = codeGen.runtimeStorageAddressReg(codeGen.curNodeRef());
        const MicroReg srcDataReg      = materializeCastSourceAddress(codeGen, srcNodeRef, srcPayload, srcType);

        builder.emitLoadMemReg(runtimeValueReg, offsetof(Runtime::String, ptr), srcDataReg, MicroOpBits::B64);

        const MicroReg lengthReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegImm(lengthReg, ApInt(length, 64), MicroOpBits::B64);
        builder.emitLoadMemReg(runtimeValueReg, offsetof(Runtime::String, length), lengthReg, MicroOpBits::B64);

        const CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
        builder.emitLoadRegReg(dstPayload.reg, runtimeValueReg, MicroOpBits::B64);
        return Result::Continue;
    }

    Result emitArrayToSliceCast(CodeGen& codeGen, AstNodeRef srcNodeRef, TypeRef dstTypeRef, const TypeInfo& srcType, const TypeInfo& dstType)
    {
        SWC_ASSERT(dstType.isSlice());

        const TypeInfo& dstElementType = codeGen.typeMgr().get(dstType.payloadTypeRef());
        const uint64_t  elementCount   = srcType.sliceCountFromArrayCast(codeGen.ctx(), dstElementType);

        MicroBuilder&            builder    = codeGen.builder();
        const CodeGenNodePayload srcPayload = sourcePayloadForCast(codeGen, srcNodeRef);

        const SemaNodeView srcConstView = codeGen.viewConstant(srcNodeRef);
        if (srcConstView.hasConstant())
        {
            const ConstantValue& srcConst = *srcConstView.cst();
            if (srcConst.isArray())
            {
                const ConstantRef safeArrayCstRef = CodeGenConstantHelpers::ensureStaticPayloadConstant(codeGen, srcConstView.cstRef(), srcConst.typeRef());
                SWC_ASSERT(safeArrayCstRef.isValid());

                const ConstantValue& safeArrayCst    = codeGen.cstMgr().get(safeArrayCstRef);
                const ConstantRef    runtimeSliceRef = CodeGenConstantHelpers::materializeRuntimeBufferConstant(codeGen, dstTypeRef, safeArrayCst.getArray().data(), elementCount);
                SWC_ASSERT(runtimeSliceRef.isValid());

                const ConstantValue&      runtimeSliceCst = codeGen.cstMgr().get(runtimeSliceRef);
                const CodeGenNodePayload& dstPayload      = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
                builder.emitLoadRegPtrReloc(dstPayload.reg, reinterpret_cast<uint64_t>(runtimeSliceCst.getStruct().data()), runtimeSliceRef);
                return Result::Continue;
            }
        }

        const MicroReg runtimeValueReg = codeGen.runtimeStorageAddressReg(codeGen.curNodeRef());
        const MicroReg srcDataReg      = materializeCastSourceAddress(codeGen, srcNodeRef, srcPayload, srcType);

        builder.emitLoadMemReg(runtimeValueReg, offsetof(Runtime::Slice<std::byte>, ptr), srcDataReg, MicroOpBits::B64);

        const MicroReg countReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegImm(countReg, ApInt(elementCount, 64), MicroOpBits::B64);
        builder.emitLoadMemReg(runtimeValueReg, offsetof(Runtime::Slice<std::byte>, count), countReg, MicroOpBits::B64);

        const CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
        builder.emitLoadRegReg(dstPayload.reg, runtimeValueReg, MicroOpBits::B64);
        return Result::Continue;
    }

    Result emitArrayToPointerCast(CodeGen& codeGen, AstNodeRef srcNodeRef, TypeRef dstTypeRef, const TypeInfo& srcType)
    {
        MicroBuilder&            builder    = codeGen.builder();
        const CodeGenNodePayload srcPayload = sourcePayloadForCast(codeGen, srcNodeRef);

        const SemaNodeView srcConstView = codeGen.viewConstant(srcNodeRef);
        if (srcConstView.hasConstant())
        {
            const ConstantValue& srcConst = *srcConstView.cst();
            if (srcConst.isArray())
            {
                const ConstantRef safeArrayCstRef = CodeGenConstantHelpers::ensureStaticPayloadConstant(codeGen, srcConstView.cstRef(), srcConst.typeRef());
                SWC_ASSERT(safeArrayCstRef.isValid());

                const ConstantValue& safeArrayCst = codeGen.cstMgr().get(safeArrayCstRef);

                CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
                builder.emitLoadRegPtrReloc(dstPayload.reg, reinterpret_cast<uint64_t>(safeArrayCst.getArray().data()), safeArrayCstRef);
                dstPayload.markMaterializedPointerLikeValue();
                return Result::Continue;
            }
        }

        CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
        dstPayload.reg                 = materializeCastSourceAddress(codeGen, srcNodeRef, srcPayload, srcType);
        dstPayload.markMaterializedPointerLikeValue();
        return Result::Continue;
    }

    Result emitCStringToStringOrSliceCast(CodeGen& codeGen, AstNodeRef srcNodeRef, TypeRef dstTypeRef, const TypeInfo& dstType)
    {
        SWC_ASSERT(dstType.isStringOrSlice());

        MicroBuilder&            builder    = codeGen.builder();
        const CodeGenNodePayload srcPayload = sourcePayloadForCast(codeGen, srcNodeRef);
        const MicroReg           cstrReg    = CodeGenCString::emitLoadCStringReg(codeGen, srcPayload);

        const MicroReg countReg = codeGen.nextVirtualIntRegister();
        CodeGenMemoryHelpers::emitCStringCountReg(codeGen, countReg, cstrReg);

        const MicroReg runtimeValueReg = codeGen.runtimeStorageAddressReg(codeGen.curNodeRef());
        builder.emitLoadMemReg(runtimeValueReg, offsetof(Runtime::Slice<std::byte>, ptr), cstrReg, MicroOpBits::B64);

        const uint32_t countOffset = dstType.isString() ? offsetof(Runtime::String, length) : offsetof(Runtime::Slice<std::byte>, count);
        builder.emitLoadMemReg(runtimeValueReg, countOffset, countReg, MicroOpBits::B64);

        const CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
        builder.emitLoadRegReg(dstPayload.reg, runtimeValueReg, MicroOpBits::B64);
        return Result::Continue;
    }

    Result emitDynCastPanic(CodeGen& codeGen, const AstNode& node)
    {
        const auto* lowering = codeGen.loweringPayload(codeGen.curNodeRef());
        if (lowering && lowering->fallibleDynamicCast)
            return CodeGenCallHelpers::emitFallibleCastFailure(codeGen);

        SymbolFunction* panicFn = codeGen.compiler().runtimeFunctionSymbol(IdentifierManager::RuntimeFunctionKind::SafetyPanic);
        SWC_ASSERT(panicFn != nullptr);
        return CodeGenSafety::emitDynCastCheck(codeGen, *panicFn, node);
    }

    Result emitRuntimeTargetCast(CodeGen& codeGen, const AstCastExpr& node, const CodeGenLoweringPayload& lowering)
    {
        MicroBuilder&            builder    = codeGen.builder();
        const MicroReg           targetReg  = materializePointerLikeInterfaceObjectReg(codeGen, codeGen.payload(node.nodeTypeRef));
        const CodeGenNodePayload source     = sourcePayloadForCast(codeGen, node.nodeExprRef);
        const MicroReg           resultReg  = codeGen.nextVirtualIntRegister();
        MicroReg                 storageReg = MicroReg::invalid();
        const SemaNodeView       resultView = codeGen.curViewType();
        SWC_ASSERT(lowering.runtimeFunctionSymbol);

        if (lowering.runtimeTypeCast)
        {
            const MicroReg sourceReg = materializePointerLikeInterfaceObjectReg(codeGen, source);
            const MicroReg args[]    = {targetReg, sourceReg};
            SWC_RESULT(CodeGenCallHelpers::emitRuntimeCallWithDirectArgsToReg(codeGen, *lowering.runtimeFunctionSymbol, args, resultReg));
        }
        else
        {
            SWC_ASSERT(source.isAddress());
            storageReg                 = codeGen.runtimeStorageAddressReg(codeGen.curNodeRef());
            const MicroReg readOnlyReg = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegImm(readOnlyReg, ApInt(resultView.type()->isConst() ? 1 : 0, 64), MicroOpBits::B64);

            const MicroReg args[] = {targetReg, source.reg, storageReg, readOnlyReg};
            SWC_RESULT(CodeGenCallHelpers::emitRuntimeCallWithDirectArgsToReg(codeGen, *lowering.runtimeFunctionSymbol, args, resultReg));
        }

        if (lowering.assumedDynamicCast && lowering.hasDynamicCastCheck())
        {
            const MicroLabelRef valid = builder.createLabel();
            const MicroOpBits   bits  = lowering.runtimeTypeCast ? MicroOpBits::B64 : MicroOpBits::B8;
            builder.emitCmpRegImm(resultReg, ApInt(0, getNumBits(bits)), bits);
            builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, valid);
            SWC_RESULT(emitDynCastPanic(codeGen, node));
            builder.placeLabel(valid);
        }

        if (lowering.runtimeTypeCast)
            codeGen.setPayloadValue(codeGen.curNodeRef(), resultView.typeRef()).reg = resultReg;
        else
            codeGen.setPayloadAddressReg(codeGen.curNodeRef(), storageReg, resultView.typeRef());

        return Result::Continue;
    }

    uint32_t countFixedUsingPaths(const TaskContext& ctx, const SymbolStruct& source, const SymbolStruct& target)
    {
        if (&source == &target)
            return 1;

        uint32_t count = 0;
        for (const SymbolVariable* field : source.fields())
        {
            if (!field->isUsingField())
                continue;

            const TypeInfo& fieldType = ctx.typeMgr().unwrapAliasEnumTypeOrSelf(ctx, field->typeRef());
            if (!fieldType.isStruct())
                continue;

            count += countFixedUsingPaths(ctx, fieldType.payloadSymStruct(), target);
            if (count > 1)
                return 2;
        }

        return count;
    }

    Result emitCheckedDynamicCast(CodeGen& codeGen, AstNodeRef sourceRef, TypeRef resultTypeRef)
    {
        const auto* lowering = codeGen.loweringPayload(codeGen.curNodeRef());
        SWC_ASSERT(lowering && lowering->dynamicCast);

        const TypeRef            sourceTypeRef = codeGen.viewType(sourceRef).typeRef();
        const CodeGenNodePayload sourcePayload = sourcePayloadForCast(codeGen, sourceRef);
        const TypeInfo&          resultType    = codeGen.typeMgr().get(resultTypeRef);
        TypeRef                  targetTypeRef = TypeRef::invalid();
        if (resultType.isInterface())
        {
            targetTypeRef = resultTypeRef;
            if (resultType.isNullable() || resultType.isConst())
            {
                TypeInfo interfaceType = resultType;
                interfaceType.removeFlag(TypeInfoFlagsE::Nullable);
                interfaceType.removeFlag(TypeInfoFlagsE::Const);
                targetTypeRef = codeGen.typeMgr().addType(interfaceType);
            }
        }
        else
            targetTypeRef = resultType.payloadTypeRef();

        DynamicStructCastSourceInfo sourceInfo;
        SWC_INTERNAL_CHECK(resolveDynamicStructCastSourceInfo(codeGen.sema(), sourceRef, sourceTypeRef, sourceInfo));

        MicroBuilder& builder       = codeGen.builder();
        MicroReg      sourcePtrReg  = codeGen.nextVirtualIntRegister();
        MicroReg      sourceTypeReg = MicroReg::invalid();

        const SemaNodeView sourceConstant = codeGen.viewConstant(sourceRef);
        if (sourceConstant.hasConstant() && sourceConstant.cst()->isNullValue(codeGen.ctx()))
        {
            // Folded null interfaces and boxes have no addressable two-word payload.
            sourceTypeReg = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegImm(sourceTypeReg, ApInt(0, 64), MicroOpBits::B64);
            builder.emitLoadRegImm(sourcePtrReg, ApInt(0, 64), MicroOpBits::B64);
        }
        else if (sourceInfo.structTypeRef.isValid())
        {
            if (sourceInfo.kind == DynamicStructCastSourceKind::StructPointerLike && sourcePayload.isAddress())
                builder.emitLoadRegMem(sourcePtrReg, sourcePayload.reg, 0, MicroOpBits::B64);
            else
                builder.emitLoadRegReg(sourcePtrReg, sourcePayload.reg, MicroOpBits::B64);

            // An asserted downcast along a known by-value composition needs only
            // its fixed address adjustment when the dynamic guard is disabled.
            if (lowering->assumedDynamicCast && !lowering->hasDynamicCastCheck() && resultType.isValuePointer())
            {
                const TypeInfo& targetType = codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), targetTypeRef);
                if (targetType.isStruct())
                {
                    const SymbolStruct& sourceStruct = codeGen.typeMgr().get(sourceInfo.structTypeRef).payloadSymStruct();
                    const SymbolStruct& targetStruct = targetType.payloadSymStruct();

                    SmallVector<SymbolStructUsingPathStep> path;
                    bool                                   found     = sourceStruct.resolveUsingFieldPath(codeGen.ctx(), targetStruct, path);
                    int64_t                                direction = 1;
                    if (!found)
                    {
                        path.clear();
                        found     = targetStruct.resolveUsingFieldPath(codeGen.ctx(), sourceStruct, path);
                        direction = -1;
                    }

                    const uint32_t pathCount = direction > 0 ? countFixedUsingPaths(codeGen.ctx(), sourceStruct, targetStruct) : countFixedUsingPaths(codeGen.ctx(), targetStruct, sourceStruct);
                    if (found && pathCount == 1 && std::ranges::none_of(path, [](const auto& step) { return step.isPointer; }))
                    {
                        int64_t offset = 0;
                        for (const auto& step : path)
                            offset += direction * step.field->offset();

                        const MicroLabelRef done = builder.createLabel();
                        if (offset)
                        {
                            if (resultType.isNullable() && codeGen.typeMgr().get(sourceTypeRef).isNullable())
                            {
                                builder.emitCmpRegImm(sourcePtrReg, ApInt(0, 64), MicroOpBits::B64);
                                builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, done);
                            }

                            builder.emitOpBinaryRegImm(sourcePtrReg, ApInt(static_cast<uint64_t>(offset), 64), MicroOp::Add, MicroOpBits::B64);
                        }

                        builder.placeLabel(done);
                        codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef).reg = sourcePtrReg;
                        return Result::Continue;
                    }
                }
            }

            SWC_RESULT(CodeGenConstantHelpers::loadTypeInfoConstantReg(sourceTypeReg, codeGen, sourceInfo.structTypeRef));
        }
        else if (sourceInfo.kind == DynamicStructCastSourceKind::Interface)
        {
            SWC_ASSERT(sourcePayload.isAddress());
            const MicroReg tableReg = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegMem(tableReg, sourcePayload.reg, offsetof(Runtime::Interface, itable), MicroOpBits::B64);

            sourceTypeReg = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegImm(sourceTypeReg, ApInt(0, 64), MicroOpBits::B64);

            const MicroLabelRef done = builder.createLabel();
            builder.emitCmpRegImm(tableReg, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, done);
            builder.emitLoadRegMem(sourceTypeReg, tableReg, 0, MicroOpBits::B64);
            builder.placeLabel(done);

            builder.emitLoadRegMem(sourcePtrReg, sourcePayload.reg, offsetof(Runtime::Interface, obj), MicroOpBits::B64);
        }
        else
        {
            SWC_ASSERT(sourceInfo.kind == DynamicStructCastSourceKind::Any && sourcePayload.isAddress());
            sourceTypeReg = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegMem(sourceTypeReg, sourcePayload.reg, offsetof(Runtime::Any, type), MicroOpBits::B64);
            builder.emitLoadRegMem(sourcePtrReg, sourcePayload.reg, offsetof(Runtime::Any, value), MicroOpBits::B64);
        }

        MicroReg targetTypeReg = MicroReg::invalid();

        // Qualify the borrowed view, not the nominal interface type used to find
        // its table. In particular, '#try' adds nullability only to the result.
        const TypeRef runtimeTargetTypeRef = resultType.isInterface()
                                                 ? codeGen.typeMgr().addType(TypeInfo::makeValuePointer(targetTypeRef, resultType.isConst() ? TypeInfoFlagsE::Const : TypeInfoFlagsE::Zero))
                                                 : resultTypeRef;
        SWC_RESULT(CodeGenConstantHelpers::loadTypeInfoConstantReg(targetTypeReg, codeGen, runtimeTargetTypeRef));

        MicroReg interfaceReg = codeGen.nextVirtualIntRegister();
        if (resultType.isInterface())
            interfaceReg = codeGen.runtimeStorageAddressReg(codeGen.curNodeRef());
        else
            builder.emitLoadRegImm(interfaceReg, ApInt(0, 64), MicroOpBits::B64);

        const MicroReg resultReg          = codeGen.nextVirtualIntRegister();
        const MicroReg allowNullObjectReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegImm(allowNullObjectReg, ApInt(sourceInfo.kind == DynamicStructCastSourceKind::Interface ? 1 : 0, 64), MicroOpBits::B64);

        const bool checksBoxedNull = lowering->assumedDynamicCast && resultType.isNullable() && !resultType.isInterface() &&
                                     sourceInfo.kind == DynamicStructCastSourceKind::Any && lowering->hasDynamicCastCheck();

        MicroReg matchedNullReg = codeGen.nextVirtualIntRegister();
        if (checksBoxedNull)
            matchedNullReg = codeGen.runtimeStorageAddressReg(codeGen.curNodeRef());
        else
            builder.emitLoadRegImm(matchedNullReg, ApInt(0, 64), MicroOpBits::B64);

        const MicroReg args[] = {targetTypeReg, sourceTypeReg, sourcePtrReg, interfaceReg, allowNullObjectReg, matchedNullReg};
        SWC_RESULT(CodeGenCallHelpers::emitRuntimeCallWithDirectArgsToReg(codeGen, *lowering->runtimeFunctionSymbol, args, resultReg));

        if (lowering->assumedDynamicCast && lowering->hasDynamicCastCheck())
        {
            const MicroLabelRef valid    = builder.createLabel();
            MicroReg            matchReg = resultReg;
            if (resultType.isInterface())
            {
                matchReg = codeGen.nextVirtualIntRegister();
                builder.emitLoadRegMem(matchReg, interfaceReg, offsetof(Runtime::Interface, itable), MicroOpBits::B64);
            }

            builder.emitCmpRegImm(matchReg, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, valid);

            if (resultType.isNullable())
            {
                if (checksBoxedNull)
                {
                    const MicroReg nullMatchReg = codeGen.nextVirtualIntRegister();
                    builder.emitLoadRegMem(nullMatchReg, matchedNullReg, 0, MicroOpBits::B8);
                    builder.emitCmpRegImm(nullMatchReg, ApInt(0, 8), MicroOpBits::B8);
                    builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, valid);
                }

                const MicroReg nullReg = sourceInfo.kind == DynamicStructCastSourceKind::Interface ? sourceTypeReg : sourcePtrReg;
                builder.emitCmpRegImm(nullReg, ApInt(0, 64), MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, valid);
            }

            SWC_RESULT(emitDynCastPanic(codeGen, codeGen.curNode()));
            builder.placeLabel(valid);
        }

        if (resultType.isInterface())
        {
            builder.emitLoadMemReg(interfaceReg, offsetof(Runtime::Interface, obj), resultReg, MicroOpBits::B64);
            codeGen.setPayloadAddressReg(codeGen.curNodeRef(), interfaceReg, resultTypeRef);
        }
        else
            codeGen.setPayloadValue(codeGen.curNodeRef(), resultTypeRef).reg = resultReg;

        return Result::Continue;
    }

    Result emitAnyRuntimeAsCall(
        MicroReg&             outResultReg,
        CodeGen&              codeGen,
        const SymbolFunction& asFn,
        TypeRef               targetTypeRef,
        MicroReg              sourceTypeReg,
        MicroReg              valueAddrReg,
        bool                  copyValue = false)
    {
        MicroBuilder& builder = codeGen.builder();

        MicroReg targetTypeReg = MicroReg::invalid();
        SWC_RESULT(CodeGenConstantHelpers::loadTypeInfoConstantReg(targetTypeReg, codeGen, targetTypeRef));

        MicroReg castSourceTypeReg = sourceTypeReg;
        if (copyValue)
        {
            // User-authored type descriptions may not have an unqualified descriptor.
            castSourceTypeReg                       = codeGen.nextVirtualIntRegister();
            const MicroReg      unqualifiedTypeReg  = codeGen.nextVirtualIntRegister();
            const MicroLabelRef keepSourceTypeLabel = builder.createLabel();
            builder.emitLoadRegReg(castSourceTypeReg, sourceTypeReg, MicroOpBits::B64);
            builder.emitCmpRegImm(sourceTypeReg, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, keepSourceTypeLabel);
            builder.emitLoadRegMem(
                unqualifiedTypeReg,
                sourceTypeReg,
                offsetof(Runtime::TypeInfo, unqualified),
                MicroOpBits::B64);
            builder.emitCmpRegImm(unqualifiedTypeReg, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, keepSourceTypeLabel);
            builder.emitLoadRegReg(castSourceTypeReg, unqualifiedTypeReg, MicroOpBits::B64);
            builder.placeLabel(keepSourceTypeLabel);
        }

        outResultReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegImm(outResultReg, ApInt(0, 64), MicroOpBits::B64);

        const MicroReg args[] = {targetTypeReg, castSourceTypeReg, valueAddrReg};
        return CodeGenCallHelpers::emitRuntimeCallWithDirectArgsToReg(codeGen, asFn, args, outResultReg);
    }

    Result emitAnyReferenceCast(CodeGen& codeGen, const CodeGenNodePayload& srcPayload, const TypeInfo& dstType, TypeRef dstTypeRef, const CodeGenLoweringPayload* castPayload, bool hasDynCastSafety, MicroReg valueAddrReg)
    {
        MicroBuilder& builder           = codeGen.builder();
        MicroReg      finalValueAddrReg = valueAddrReg;
        if (castPayload && castPayload->runtimeFunctionSymbol)
        {
            const auto&    runtimeAsFn   = *castPayload->runtimeFunctionSymbol;
            const MicroReg sourceTypeReg = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegMem(sourceTypeReg, srcPayload.reg, offsetof(Runtime::Any, type), MicroOpBits::B64);

            MicroReg asResultReg = MicroReg::invalid();
            SWC_RESULT(emitAnyRuntimeAsCall(asResultReg, codeGen, runtimeAsFn, dstType.payloadTypeRef(), sourceTypeReg, valueAddrReg));

            if (hasDynCastSafety)
            {
                const MicroLabelRef okLabel = builder.createLabel();
                builder.emitCmpRegImm(asResultReg, ApInt(0, 64), MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, okLabel);
                SWC_RESULT(emitDynCastPanic(codeGen, codeGen.node(codeGen.curNodeRef())));
                builder.placeLabel(okLabel);

                finalValueAddrReg = asResultReg;
            }
            else
            {
                finalValueAddrReg = codeGen.nextVirtualIntRegister();
                builder.emitLoadRegReg(finalValueAddrReg, valueAddrReg, MicroOpBits::B64);

                const MicroLabelRef keepOriginalLabel = builder.createLabel();
                builder.emitCmpRegImm(asResultReg, ApInt(0, 64), MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, keepOriginalLabel);
                builder.emitLoadRegReg(finalValueAddrReg, asResultReg, MicroOpBits::B64);
                builder.placeLabel(keepOriginalLabel);
            }
        }

        CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
        dstPayload.reg                 = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegReg(dstPayload.reg, finalValueAddrReg, MicroOpBits::B64);
        return Result::Continue;
    }

    Result emitAnyPointerCast(CodeGen& codeGen, const CodeGenNodePayload& srcPayload, const TypeInfo& dstType, TypeRef dstTypeRef, const CodeGenLoweringPayload* castPayload, MicroReg valueAddrReg)
    {
        MicroBuilder& builder = codeGen.builder();

        MicroReg asValueAddrReg   = MicroReg::invalid();
        MicroReg asPointerAddrReg = MicroReg::invalid();
        MicroReg asMutablePtrReg  = MicroReg::invalid();
        if (castPayload && castPayload->runtimeFunctionSymbol)
        {
            const auto& runtimeAsFn = *castPayload->runtimeFunctionSymbol;

            const MicroReg sourceTypeReg = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegMem(sourceTypeReg, srcPayload.reg, offsetof(Runtime::Any, type), MicroOpBits::B64);

            SWC_RESULT(emitAnyRuntimeAsCall(asPointerAddrReg, codeGen, runtimeAsFn, dstTypeRef, sourceTypeReg, valueAddrReg));

            if (dstType.isConst())
            {
                SWC_RESULT(emitAnyRuntimeAsCall(
                    asValueAddrReg,
                    codeGen,
                    runtimeAsFn,
                    dstType.payloadTypeRef(),
                    sourceTypeReg,
                    valueAddrReg,
                    true));

                TypeInfoFlags mutableFlags = dstType.flags();
                mutableFlags.remove(TypeInfoFlagsE::Const);

                const TypeRef mutablePtrTypeRef = dstType.isBlockPointer() ? codeGen.typeMgr().addType(TypeInfo::makeBlockPointer(dstType.payloadTypeRef(), mutableFlags)) : codeGen.typeMgr().addType(TypeInfo::makeValuePointer(dstType.payloadTypeRef(), mutableFlags));
                if (mutablePtrTypeRef != dstTypeRef)
                    SWC_RESULT(emitAnyRuntimeAsCall(asMutablePtrReg, codeGen, runtimeAsFn, mutablePtrTypeRef, sourceTypeReg, valueAddrReg));
            }
        }

        const MicroOpBits valueBits = CodeGenTypeHelpers::scalarStoreBits(dstType, codeGen.ctx());
        if (valueBits != MicroOpBits::Zero)
        {
            CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
            dstPayload.reg                 = codeGen.nextVirtualRegisterForType(dstTypeRef, dstType);

            if (asValueAddrReg.isValid() || asPointerAddrReg.isValid() || asMutablePtrReg.isValid())
            {
                const MicroLabelRef tryPointerLabel = builder.createLabel();
                const MicroLabelRef tryMutableLabel = builder.createLabel();
                const MicroLabelRef fallbackLabel   = builder.createLabel();
                const MicroLabelRef doneLabel       = builder.createLabel();

                if (asValueAddrReg.isValid())
                {
                    builder.emitCmpRegImm(asValueAddrReg, ApInt(0, 64), MicroOpBits::B64);
                    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, tryPointerLabel);
                    builder.emitLoadRegReg(dstPayload.reg, asValueAddrReg, MicroOpBits::B64);
                    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);
                }
                else
                {
                    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, tryPointerLabel);
                }

                builder.placeLabel(tryPointerLabel);
                if (asPointerAddrReg.isValid())
                {
                    const MicroLabelRef pointerMissLabel = asMutablePtrReg.isValid() ? tryMutableLabel : fallbackLabel;
                    builder.emitCmpRegImm(asPointerAddrReg, ApInt(0, 64), MicroOpBits::B64);
                    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, pointerMissLabel);
                    builder.emitLoadRegMem(dstPayload.reg, asPointerAddrReg, 0, valueBits);
                    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);
                }
                else if (asMutablePtrReg.isValid())
                {
                    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, tryMutableLabel);
                }
                else
                {
                    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, fallbackLabel);
                }

                if (asMutablePtrReg.isValid())
                {
                    builder.placeLabel(tryMutableLabel);
                    builder.emitCmpRegImm(asMutablePtrReg, ApInt(0, 64), MicroOpBits::B64);
                    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, fallbackLabel);
                    builder.emitLoadRegMem(dstPayload.reg, asMutablePtrReg, 0, valueBits);
                    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);
                }

                builder.placeLabel(fallbackLabel);
                builder.emitLoadRegMem(dstPayload.reg, valueAddrReg, 0, valueBits);
                builder.placeLabel(doneLabel);

                SWC_RESULT(CodeGenSafety::emitNullExtractCheck(codeGen, codeGen.node(codeGen.curNodeRef()), dstPayload.reg, false, dstTypeRef));
                return Result::Continue;
            }

            builder.emitLoadRegMem(dstPayload.reg, valueAddrReg, 0, valueBits);
            SWC_RESULT(CodeGenSafety::emitNullExtractCheck(codeGen, codeGen.node(codeGen.curNodeRef()), dstPayload.reg, false, dstTypeRef));
            return Result::Continue;
        }

        const CodeGenNodePayload& dstPayload = codeGen.setPayloadAddressReg(codeGen.curNodeRef(), codeGen.nextVirtualIntRegister(), dstTypeRef);
        builder.emitLoadRegReg(dstPayload.reg, valueAddrReg, MicroOpBits::B64);
        SWC_RESULT(CodeGenSafety::emitNullExtractCheck(codeGen, codeGen.node(codeGen.curNodeRef()), dstPayload.reg, true, dstTypeRef));
        return Result::Continue;
    }

    Result emitAnyCast(CodeGen& codeGen, AstNodeRef srcNodeRef, TypeRef dstTypeRef)
    {
        if (dstTypeRef.isInvalid())
        {
            codeGen.inheritPayload(codeGen.curNodeRef(), srcNodeRef);
            return Result::Continue;
        }

        const CodeGenNodePayload srcPayload = sourcePayloadForCast(codeGen, srcNodeRef);

        const SemaNodeView srcView = codeGen.viewType(srcNodeRef);
        SWC_ASSERT(srcView.type());
        const TypeInfo& resolvedSrcType = srcView.type()->unwrapAliasEnumTypeOrSelf(codeGen.ctx());
        if (!resolvedSrcType.isAny())
        {
            codeGen.inheritPayload(codeGen.curNodeRef(), srcNodeRef, dstTypeRef);
            return Result::Continue;
        }

        const TypeInfo& dstType = codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), dstTypeRef);
        if (dstType.isAny())
        {
            codeGen.inheritPayload(codeGen.curNodeRef(), srcNodeRef, dstTypeRef);
            return Result::Continue;
        }

        const AstNode& castNode = codeGen.node(codeGen.curNodeRef());

        const bool isImplicitNullableAnyStringCast = castNode.is(AstNodeId::CastExpr) &&
                                                     !castNode.cast<AstCastExpr>().hasFlag(AstCastExprFlagsE::Explicit) &&
                                                     resolvedSrcType.isNullable() &&
                                                     dstType.isString() &&
                                                     dstType.isNullable();

        SWC_ASSERT(srcPayload.isAddress());

        const auto* castPayload      = codeGen.loweringPayload(codeGen.curNodeRef());
        const bool  hasDynCastSafety = castPayload && castPayload->hasDynamicCastCheck();

        MicroBuilder& builder = codeGen.builder();

        // Runtime `any` stores a type pointer plus an address to the erased value.
        const MicroReg valueAddrReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegMem(valueAddrReg, srcPayload.reg, offsetof(Runtime::Any, value), MicroOpBits::B64);

        if (dstType.isReference())
            return emitAnyReferenceCast(codeGen, srcPayload, dstType, dstTypeRef, castPayload, hasDynCastSafety, valueAddrReg);

        if (dstType.isAnyPointer())
            return emitAnyPointerCast(codeGen, srcPayload, dstType, dstTypeRef, castPayload, valueAddrReg);

        MicroReg finalValueAddrReg = valueAddrReg;
        if (castPayload && castPayload->runtimeFunctionSymbol)
        {
            const auto& runtimeAsFn = *castPayload->runtimeFunctionSymbol;

            const MicroReg sourceTypeReg = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegMem(sourceTypeReg, srcPayload.reg, offsetof(Runtime::Any, type), MicroOpBits::B64);

            MicroReg asResultReg = MicroReg::invalid();
            // These targets are copied values, so their result does not expose Any storage.
            const bool copyValue = dstType.isScalarNumeric() || dstType.isBool() || dstType.isRune() ||
                                   dstType.isEnum() || dstType.isString() ||
                                   dstType.isStructOrAggregateStruct() || dstType.isAggregateArray();
            SWC_RESULT(emitAnyRuntimeAsCall(
                asResultReg,
                codeGen,
                runtimeAsFn,
                dstTypeRef,
                sourceTypeReg,
                valueAddrReg,
                copyValue));

            if (hasDynCastSafety)
            {
                const MicroLabelRef okLabel = builder.createLabel();
                builder.emitCmpRegImm(asResultReg, ApInt(0, 64), MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, okLabel);
                SWC_RESULT(emitDynCastPanic(codeGen, codeGen.node(codeGen.curNodeRef())));
                builder.placeLabel(okLabel);

                finalValueAddrReg = asResultReg;
            }
            else if (isImplicitNullableAnyStringCast)
            {
                finalValueAddrReg = asResultReg;
            }
            else
            {
                finalValueAddrReg = codeGen.nextVirtualIntRegister();
                builder.emitLoadRegReg(finalValueAddrReg, valueAddrReg, MicroOpBits::B64);

                const MicroLabelRef keepOriginalLabel = builder.createLabel();
                builder.emitCmpRegImm(asResultReg, ApInt(0, 64), MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, keepOriginalLabel);
                builder.emitLoadRegReg(finalValueAddrReg, asResultReg, MicroOpBits::B64);
                builder.placeLabel(keepOriginalLabel);
            }
        }

        if (dstType.isStringOrSlice() || dstType.isInterface() || dstType.isAnyVariadic())
        {
            CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
            dstPayload.reg                 = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegReg(dstPayload.reg, finalValueAddrReg, MicroOpBits::B64);
            SWC_RESULT(CodeGenSafety::emitNullExtractCheck(codeGen, codeGen.node(codeGen.curNodeRef()), dstPayload.reg, true, dstTypeRef));
            return Result::Continue;
        }

        const MicroOpBits valueBits = CodeGenTypeHelpers::scalarStoreBits(dstType, codeGen.ctx());
        if (valueBits != MicroOpBits::Zero)
        {
            CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
            dstPayload.reg                 = codeGen.nextVirtualRegisterForType(dstTypeRef, dstType);
            builder.emitLoadRegMem(dstPayload.reg, finalValueAddrReg, 0, valueBits);
            SWC_RESULT(CodeGenSafety::emitNullExtractCheck(codeGen, codeGen.node(codeGen.curNodeRef()), dstPayload.reg, false, dstTypeRef));
            return Result::Continue;
        }

        const CodeGenNodePayload& dstPayload = codeGen.setPayloadAddressReg(codeGen.curNodeRef(), codeGen.nextVirtualIntRegister(), dstTypeRef);
        builder.emitLoadRegReg(dstPayload.reg, finalValueAddrReg, MicroOpBits::B64);
        SWC_RESULT(CodeGenSafety::emitNullExtractCheck(codeGen, codeGen.node(codeGen.curNodeRef()), dstPayload.reg, true, dstTypeRef));
        return Result::Continue;
    }

    Result emitFunctionToClosureCast(CodeGen& codeGen, AstNodeRef srcNodeRef, TypeRef srcTypeRef, TypeRef dstTypeRef)
    {
        const TypeInfo& srcType = codeGen.typeMgr().get(srcTypeRef);
        const TypeInfo& dstType = codeGen.typeMgr().get(dstTypeRef);
        if (srcType.isLambdaClosure())
        {
            codeGen.inheritPayload(codeGen.curNodeRef(), srcNodeRef, dstTypeRef);
            return Result::Continue;
        }

        const auto* castPayload = codeGen.loweringPayload(codeGen.curNodeRef());
        SWC_ASSERT(castPayload != nullptr);
        SWC_ASSERT(castPayload->runtimeStorageSym != nullptr);

        auto&           dstFunc = dstType.payloadSymFunction();
        SymbolFunction* adapter = nullptr;
        SWC_RESULT(dstFunc.ensureClosureAdapter(codeGen.ctx(), adapter));
        SWC_ASSERT(adapter != nullptr);
        codeGen.function().addCallDependency(adapter);

        MicroBuilder&            builder         = codeGen.builder();
        const CodeGenNodePayload srcPayload      = sourcePayloadForCast(codeGen, srcNodeRef);
        const MicroReg           runtimeValueReg = codeGen.runtimeStorageAddressReg(codeGen.curNodeRef());
        CodeGenMemoryHelpers::emitMemZero(codeGen, runtimeValueReg, sizeof(Runtime::ClosureValue));

        const MicroReg invokeReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegPtrReloc(invokeReg, 0, ConstantRef::invalid(), adapter);
        builder.emitLoadMemReg(runtimeValueReg, offsetof(Runtime::ClosureValue, invoke), invokeReg, MicroOpBits::B64);

        MicroReg targetReg = srcPayload.reg;
        if (srcPayload.isAddress())
        {
            targetReg = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegMem(targetReg, srcPayload.reg, 0, MicroOpBits::B64);
        }

        const MicroReg captureDstReg = codeGen.offsetAddressReg(runtimeValueReg, offsetof(Runtime::ClosureValue, capture));
        builder.emitLoadMemReg(captureDstReg, 0, targetReg, MicroOpBits::B64);
        codeGen.setPayloadAddressReg(codeGen.curNodeRef(), runtimeValueReg, dstTypeRef);
        return Result::Continue;
    }

    Result emitStructSetCast(CodeGen& codeGen, AstNodeRef srcNodeRef, TypeRef dstTypeRef, const CastSetPayload& setPayload)
    {
        SWC_UNUSED(srcNodeRef);

        const auto* castPayload = codeGen.loweringPayload(codeGen.curNodeRef());
        SWC_ASSERT(castPayload != nullptr);
        SWC_ASSERT(castPayload->runtimeStorageSym != nullptr);
        SWC_ASSERT(setPayload.calledFn != nullptr);

        const AstNodeRef receiverRef = codeGen.sema().getResolvedCallArgument(codeGen.curNodeRef(), 0).argRef;
        SWC_ASSERT(receiverRef.isValid());

        const MicroReg runtimeStorageReg = codeGen.runtimeStorageAddressReg(codeGen.curNodeRef());
        if (!setPayload.calledFn->hasFullInitialization())
            SWC_RESULT(CodeGenFunctionHelpers::emitStructDefaultValue(codeGen, codeGen.typeMgr().get(dstTypeRef), runtimeStorageReg));

        CodeGenNodePayload& receiverArg = codeGen.setPayload(receiverRef, dstTypeRef);
        receiverArg.reg                 = runtimeStorageReg;
        receiverArg.typeRef             = dstTypeRef;
        receiverArg.setIsAddress();

        const auto* receiverSym = codeGen.viewSymbol(receiverRef).sym();
        if (receiverSym && receiverSym->isVariable())
            codeGen.setVariablePayload(receiverSym->cast<SymbolVariable>(), receiverArg);

        SWC_RESULT(CodeGenCallHelpers::codeGenCallExprCommon(codeGen, AstNodeRef::invalid(), setPayload.calledFn));
        codeGen.setPayloadAddressReg(codeGen.curNodeRef(), runtimeStorageReg, dstTypeRef);

        // The temporary owns the constructed value, as for a call result.
        // Borrowers leave its drop in place; consumers that store it cancel the drop.
        const SymbolVariable& storageSym = *castPayload->runtimeStorageSym;
        if (storageSym.hasExtraFlag(SymbolVariableFlagsE::RuntimeStorage) && !storageSym.hasExtraFlag(SymbolVariableFlagsE::RetVal) && codeGen.hasLifecycle(dstTypeRef, CodeGen::LifecycleKind::Drop))
            codeGen.registerTemporaryDrop(codeGen.curNodeRef(), dstTypeRef, storageSym);

        return Result::Continue;
    }

    Result emitStructOpCast(CodeGen& codeGen, const CastSpecOpPayload& castPayload)
    {
        SWC_ASSERT(castPayload.calledFn != nullptr);
        return CodeGenCallHelpers::codeGenCallExprCommon(codeGen, AstNodeRef::invalid(), castPayload.calledFn);
    }

    void emitAggregateFieldsCast(CodeGen& codeGen, MicroReg destination, MicroReg source, const TypeInfo& srcType, const TypeInfo& dstType)
    {
        const size_t dstFieldCount  = CodeGenStructHelpers::structLikeFieldCount(dstType);
        bool         sameFieldOrder = dstFieldCount >= 8 && CodeGenStructHelpers::structLikeFieldCount(srcType) == dstFieldCount &&
                              !dstType.isPositionalTuple();
        if (sameFieldOrder)
        {
            for (size_t i = 0; i < dstFieldCount; ++i)
            {
                const IdentifierRef srcName = srcType.isStruct() ? srcType.payloadSymStruct().fields()[i]->idRef() : srcType.payloadAggregate().names[i];
                const IdentifierRef dstName = dstType.isStruct() ? dstType.payloadSymStruct().fields()[i]->idRef() : dstType.payloadAggregate().names[i];
                if (!srcName.isValid() || srcName != dstName)
                {
                    sameFieldOrder = false;
                    break;
                }
            }
        }

        CodeGenStructHelpers::StructLikeFieldLayoutCursor dstCursor;
        for (size_t i = 0; i < dstFieldCount; ++i)
        {
            size_t sourceIndex = i;
            if (!dstType.isPositionalTuple() && !sameFieldOrder)
            {
                const IdentifierRef name  = dstType.isStruct() ? dstType.payloadSymStruct().fields()[i]->idRef() : dstType.payloadAggregate().names[i];
                const bool          found = srcType.isStruct() ? srcType.payloadSymStruct().tryGetFieldIndexByName(sourceIndex, name) : srcType.tryGetAggregateMemberIndexByName(sourceIndex, codeGen.ctx(), name);
                SWC_ASSERT(found);
            }
            CodeGenStructHelpers::StructLikeFieldLayoutCursor srcCursor;
            const auto                                        srcLayout    = CodeGenStructHelpers::structLikeFieldLayout(codeGen, srcCursor, srcType, sourceIndex);
            const auto                                        dstLayout    = CodeGenStructHelpers::structLikeFieldLayout(codeGen, dstCursor, dstType, i);
            const MicroReg                                    srcAddress   = codeGen.offsetAddressReg(source, srcLayout.offset);
            const MicroReg                                    dstAddress   = codeGen.offsetAddressReg(destination, dstLayout.offset);
            const TypeInfo&                                   srcFieldType = codeGen.typeMgr().get(srcLayout.typeRef);
            const TypeInfo&                                   dstFieldType = codeGen.typeMgr().get(dstLayout.typeRef);
            if (srcFieldType.isStructOrAggregateStruct() && dstFieldType.isStructOrAggregateStruct() && srcLayout.typeRef != dstLayout.typeRef)
                emitAggregateFieldsCast(codeGen, dstAddress, srcAddress, srcFieldType, dstFieldType);
            else if (srcLayout.typeRef != dstLayout.typeRef && CodeGenTypeHelpers::scalarStoreBits(dstFieldType, codeGen.ctx()) != MicroOpBits::Zero)
            {
                CodeGenNodePayload fieldPayload;
                fieldPayload.reg     = srcAddress;
                fieldPayload.typeRef = srcLayout.typeRef;
                fieldPayload.setIsAddress();
                const MicroReg value = CodeGenMemoryHelpers::materializeScalarPayloadForStore(codeGen, fieldPayload, srcLayout.typeRef, dstLayout.typeRef);
                codeGen.builder().emitLoadMemReg(dstAddress, 0, value, CodeGenTypeHelpers::scalarStoreBits(dstFieldType, codeGen.ctx()));
            }
            else
                CodeGenMemoryHelpers::emitMemCopy(codeGen, dstAddress, srcAddress, static_cast<uint32_t>(dstFieldType.sizeOf(codeGen.ctx())));
        }
    }

    Result emitNumericCast(CodeGen& codeGen, AstNodeRef srcNodeRef, TypeRef dstTypeRef)
    {
        const auto* castPayload = codeGen.loweringPayload(codeGen.curNodeRef());
        if (castPayload && castPayload->dynamicCast)
            return emitCheckedDynamicCast(codeGen, srcNodeRef, dstTypeRef);

        MicroBuilder&            builder             = codeGen.builder();
        const CodeGenNodePayload srcPayload          = sourcePayloadForCast(codeGen, srcNodeRef);
        const bool               needsRuntimeStorage = castPayload && castPayload->runtimeStorageSym != nullptr;

        const TypeRef storedSourceTypeRef = codeGen.sema().viewStored(srcNodeRef, SemaNodeViewPartE::Type).typeRef();
        TypeRef       sourceTypeRef       = storedSourceTypeRef;
        if (!sourceTypeRef.isValid())
            sourceTypeRef = srcPayload.typeRef;

        if (dstTypeRef.isInvalid())
        {
            codeGen.inheritPayload(codeGen.curNodeRef(), srcNodeRef);
            return Result::Continue;
        }

        if (!sourceTypeRef.isValid())
        {
            codeGen.inheritPayload(codeGen.curNodeRef(), srcNodeRef, dstTypeRef);
            return Result::Continue;
        }

        const auto* specOpPayload = codeGen.sema().semaPayload<CastSpecOpPayload>(codeGen.curNodeRef());
        if (specOpPayload &&
            specOpPayload->kind == CastSpecialOpPayloadKind::OpCast &&
            specOpPayload->calledFn != nullptr)
            return emitStructOpCast(codeGen, *specOpPayload);

        const auto* setPayload = codeGen.sema().semaPayload<CastSetPayload>(codeGen.curNodeRef());
        if (setPayload &&
            setPayload->kind == CastSpecialOpPayloadKind::Set &&
            setPayload->calledFn != nullptr)
            return emitStructSetCast(codeGen, srcNodeRef, dstTypeRef, *setPayload);

        const AstNodeRef resolvedSrcNodeRef = codeGen.resolvedNodeRef(srcNodeRef);
        const AstNode&   srcNode            = codeGen.node(resolvedSrcNodeRef);
        if (!needsRuntimeStorage &&
            srcNode.is(AstNodeId::CastExpr) &&
            srcPayload.typeRef.isValid() &&
            srcPayload.typeRef == dstTypeRef &&
            storedSourceTypeRef.isValid() &&
            storedSourceTypeRef != dstTypeRef)
        {
            codeGen.inheritPayload(codeGen.curNodeRef(), srcNodeRef, dstTypeRef);
            return Result::Continue;
        }

        TypeManager& typeMgr = codeGen.typeMgr();

        const TypeInfo& srcType            = typeMgr.get(sourceTypeRef);
        const TypeInfo& dstType            = typeMgr.get(dstTypeRef);
        const TypeInfo& resolvedSrcType    = srcType.unwrapAliasEnumTypeOrSelf(codeGen.ctx());
        const TypeInfo& resolvedDstType    = dstType.unwrapAliasEnumTypeOrSelf(codeGen.ctx());
        const TypeRef   resolvedSrcTypeRef = resolvedSrcType.typeRef();
        const TypeRef   resolvedDstTypeRef = resolvedDstType.typeRef();

        const bool recordStructCast = resolvedSrcType.isStruct() && resolvedDstType.isStruct() &&
                                      (resolvedSrcType.payloadSymStruct().hasExtraFlag(SymbolStructFlagsE::Anonymous) || resolvedDstType.payloadSymStruct().hasExtraFlag(SymbolStructFlagsE::Anonymous));
        if (resolvedSrcTypeRef != resolvedDstTypeRef && ((resolvedSrcType.isStructOrAggregateStruct() && resolvedDstType.isAggregateStruct()) || recordStructCast))
        {
            const MicroReg destination = codeGen.runtimeStorageAddressReg(codeGen.curNodeRef());
            const MicroReg source      = materializeCastSourceAddress(codeGen, srcNodeRef, srcPayload, resolvedSrcType);
            emitAggregateFieldsCast(codeGen, destination, source, resolvedSrcType, resolvedDstType);
            const bool                   copiesSource = codeGen.sema().isLValueStored(srcNodeRef);
            const CodeGen::LifecycleKind postKind     = copiesSource ? CodeGen::LifecycleKind::PostCopy : CodeGen::LifecycleKind::PostMove;
            if (codeGen.hasLifecycle(dstTypeRef, postKind))
                SWC_RESULT(codeGen.emitLifecycle(dstTypeRef, postKind, destination));
            // A transparent expression can share the contextual cast's payload
            // while its address and pending drop still belong to a separate slot.
            const SymbolVariable* sourceStorage     = codeGen.runtimeStorageSymbol(srcNodeRef);
            const bool            usesTrackedSource = srcPayload.runtimeStorageOverridden &&
                                           srcPayload.runtimeStorageSym &&
                                           srcPayload.runtimeStorageSym != castPayload->runtimeStorageSym &&
                                           codeGen.hasTemporaryDrop(*srcPayload.runtimeStorageSym);
            if (usesTrackedSource)
                sourceStorage = srcPayload.runtimeStorageSym;
            if (!copiesSource && sourceStorage && codeGen.hasTemporaryDrop(*sourceStorage))
                codeGen.cancelTemporaryDrop(*sourceStorage);

            CodeGenNodePayload& result = codeGen.setPayloadAddressReg(codeGen.curNodeRef(), destination, dstTypeRef);
            if (usesTrackedSource)
                result.setRuntimeStorageSymbol(castPayload->runtimeStorageSym);
            result.ownsValue = true;
            if (codeGen.hasLifecycle(dstTypeRef, CodeGen::LifecycleKind::Drop))
                codeGen.registerTemporaryDrop(codeGen.curNodeRef(), dstTypeRef, *castPayload->runtimeStorageSym);
            return Result::Continue;
        }

        // Address homes refer to the descriptor itself, including an 'any' value.
        // Resolve them before unboxing or converting the descriptor's contents.
        if (castPayload && castPayload->ufcsReceiverAddress && resolvedDstType.isAnyPointer())
        {
            if (tryEmitAddressBackedPointerLikeCast(codeGen, srcPayload, sourceTypeRef, dstTypeRef))
                return Result::Continue;
            if (tryEmitValueBackedPointerLikeCast(codeGen, srcPayload, sourceTypeRef, dstTypeRef, castPayload))
                return Result::Continue;
        }

        if (resolvedSrcType.isAny())
        {
            // A bool conversion inserted by a condition or an 'is' pattern tests presence.
            // Only '#assume (bool)' extracts an actual boxed bool.
            const auto* castNode        = codeGen.node(codeGen.curNodeRef()).safeCast<AstCastExpr>();
            const bool  anyPresenceTest = resolvedDstType.isBool() && castNode && !castNode->modifierFlags.has(AstModifierFlagsE::Assume);
            if (!anyPresenceTest)
                return emitAnyCast(codeGen, srcNodeRef, dstTypeRef);
        }

        if (srcType.isFunction() && dstType.isFunction() && !srcType.isLambdaClosure() && dstType.isLambdaClosure())
            return emitFunctionToClosureCast(codeGen, srcNodeRef, sourceTypeRef, dstTypeRef);

        if (resolvedSrcType.isInterface() && resolvedDstType.isAnyPointer())
        {
            const TypeRef dstPointeeTypeRef = typeMgr.unwrapAliasEnumOrSelf(codeGen.ctx(), resolvedDstType.payloadTypeRef());

            // The base of 'interface I is Base' starts every implementation: it is the object.
            if (dstPointeeTypeRef.isValid() && dstPointeeTypeRef == resolvedSrcType.payloadSymInterface().baseTypeRef())
            {
                SWC_ASSERT(srcPayload.isAddress());
                CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
                dstPayload.reg                 = codeGen.nextVirtualIntRegister();
                builder.emitLoadRegMem(dstPayload.reg, srcPayload.reg, offsetof(Runtime::Interface, obj), MicroOpBits::B64);
                return Result::Continue;
            }

            if (dstPointeeTypeRef.isValid() && typeMgr.get(dstPointeeTypeRef).isStruct())
                return emitDynamicStructCast(codeGen, srcNodeRef, dstPointeeTypeRef, false);
        }

        if (resolvedSrcType.isAnyPointer() &&
            resolvedSrcType.payloadTypeRef() == typeMgr.typeVoid() &&
            dstType.isFunction() &&
            !dstType.isLambdaClosure())
        {
            MicroReg srcReg = srcPayload.reg;
            if (srcPayload.isAddress())
            {
                srcReg = codeGen.nextVirtualIntRegister();
                builder.emitLoadRegMem(srcReg, srcPayload.reg, 0, MicroOpBits::B64);
            }

            CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
            dstPayload.reg                 = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegReg(dstPayload.reg, srcReg, MicroOpBits::B64);
            return Result::Continue;
        }

        const bool srcFloatType   = resolvedSrcType.isFloat();
        const bool srcIntLikeType = resolvedSrcType.isNumericIntLike();
        const bool dstFloatType   = resolvedDstType.isFloat();
        const bool dstIntLikeType = resolvedDstType.isNumericIntLike();

        if (resolvedSrcType.isNull() && resolvedDstType.isPointerLike())
        {
            const uint64_t dstSize = dstType.sizeOf(codeGen.ctx());
            if (dstSize <= sizeof(uint64_t))
            {
                codeGen.inheritPayload(codeGen.curNodeRef(), srcNodeRef, dstTypeRef);
                return Result::Continue;
            }

            SWC_ASSERT(dstSize <= std::numeric_limits<uint32_t>::max());

            // Wide pointer-like layouts need a typed zero blob matching their
            // runtime representation, rather than a raw zero immediate.
            SmallVector<std::byte> typedNullBytes;
            typedNullBytes.resize(dstSize);

            const SemaNodeView srcConstView = codeGen.viewTypeConstant(srcNodeRef);
            const ConstantRef  nullCstRef   = srcConstView.cstRef().isValid() ? srcConstView.cstRef() : codeGen.cstMgr().cstNull();
            SWC_RESULT(ConstantLower::lowerToBytes(codeGen.sema(), std::span{typedNullBytes.data(), typedNullBytes.size()}, nullCstRef, dstType));

            const ConstantRef         typedNullCstRef = CodeGenConstantHelpers::materializeStaticPayloadConstant(codeGen, dstTypeRef, std::span{typedNullBytes.data(), typedNullBytes.size()});
            const ConstantValue&      typedNullCst    = codeGen.cstMgr().get(typedNullCstRef);
            const CodeGenNodePayload& dstPayload      = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
            builder.emitLoadRegPtrReloc(dstPayload.reg, reinterpret_cast<uint64_t>(typedNullCst.getStruct().data()), typedNullCstRef);
            return Result::Continue;
        }

        if (srcType.isString() &&
            dstType.isAnyPointer() &&
            dstType.isConst() &&
            (dstType.payloadTypeRef() == typeMgr.typeU8() || dstType.payloadTypeRef() == typeMgr.typeVoid()))
        {
            CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
            dstPayload.reg                 = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegMem(dstPayload.reg, srcPayload.reg, offsetof(Runtime::String, ptr), MicroOpBits::B64);
            return Result::Continue;
        }

        if (srcIntLikeType && resolvedDstType.isAnyPointer())
        {
            const MicroOpBits srcOpBits = CodeGenTypeHelpers::numericOrBoolBits(resolvedSrcType);
            SWC_ASSERT(srcOpBits != MicroOpBits::Zero);

            MicroReg srcReg = srcPayload.reg;
            if (srcPayload.isAddress())
            {
                srcReg = codeGen.nextVirtualIntRegister();
                builder.emitLoadRegMem(srcReg, srcPayload.reg, 0, srcOpBits);
            }

            CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
            dstPayload.reg                 = codeGen.nextVirtualIntRegister();
            if (srcOpBits == MicroOpBits::B64)
                builder.emitLoadRegReg(dstPayload.reg, srcReg, MicroOpBits::B64);
            else
                builder.emitLoadZeroExtendRegReg(dstPayload.reg, srcReg, MicroOpBits::B64, srcOpBits);

            return Result::Continue;
        }

        if (resolvedSrcType.isReference())
        {
            bool handledReferenceScalarNumericCast = false;
            SWC_RESULT(tryEmitReferenceScalarNumericCast(codeGen, srcNodeRef, sourceTypeRef, dstTypeRef, handledReferenceScalarNumericCast));
            if (handledReferenceScalarNumericCast)
                return Result::Continue;
        }

        if (tryEmitIndirectValueCast(codeGen, srcNodeRef, sourceTypeRef, dstTypeRef))
            return Result::Continue;

        if (resolvedSrcType.isReference() && resolvedDstType.isAnyPointer() && tryEmitReferenceToPointerCast(codeGen, srcPayload, sourceTypeRef, dstTypeRef))
            return Result::Continue;

        if (tryEmitAddressBackedPointerLikeCast(codeGen, srcPayload, sourceTypeRef, dstTypeRef))
            return Result::Continue;

        if (tryEmitValueBackedPointerLikeCast(codeGen, srcPayload, sourceTypeRef, dstTypeRef, castPayload))
            return Result::Continue;

        if (resolvedSrcType.isArray() && resolvedDstType.isAnyPointer())
            return emitArrayToPointerCast(codeGen, srcNodeRef, dstTypeRef, resolvedSrcType);

        if (resolvedDstType.isString() && resolvedSrcType.isArray())
            return emitArrayToStringCast(codeGen, srcNodeRef, dstTypeRef, resolvedSrcType);

        if (resolvedDstType.isStringOrSlice() && resolvedSrcType.isCString())
            return emitCStringToStringOrSliceCast(codeGen, srcNodeRef, dstTypeRef, resolvedDstType);

        if (resolvedDstType.isSlice())
        {
            const TypeRef sourceArrayTypeRef = sliceCastSourceArrayTypeRef(codeGen, srcNodeRef, resolvedSrcTypeRef, resolvedSrcType, resolvedDstType);
            if (sourceArrayTypeRef.isValid())
                return emitArrayToSliceCast(codeGen, srcNodeRef, dstTypeRef, codeGen.typeMgr().get(sourceArrayTypeRef), resolvedDstType);
        }

        if (resolvedDstType.isAny() && !resolvedSrcType.isAny())
        {
            if (!castPayload || castPayload->runtimeStorageSym == nullptr)
            {
                codeGen.inheritPayload(codeGen.curNodeRef(), srcNodeRef, dstTypeRef);
                return Result::Continue;
            }

            const MicroReg runtimeAnyReg = codeGen.runtimeStorageAddressReg(codeGen.curNodeRef());
            TypeRef        anyTypeRef    = sourceTypeRef;
            if (srcType.isChar())
                anyTypeRef = typeMgr.typeRune();
            const SemaNodeView sourceView = codeGen.viewTypeConstant(srcNodeRef);
            anyTypeRef                    = SemaHelpers::preciseAnyBoxedValueTypeRef(codeGen.sema(), anyTypeRef, sourceView.cstRef(), srcNodeRef);

            MicroReg valuePtrReg = srcPayload.reg;
            if (!srcPayload.isAddress())
            {
                const MicroOpBits srcValueBits = CodeGenTypeHelpers::scalarStoreBits(resolvedSrcType, codeGen.ctx());
                if (srcValueBits == MicroOpBits::Zero)
                {
                    const uint64_t sourceSize = srcType.sizeOf(codeGen.ctx());
                    if (sourceSize == 1 || sourceSize == 2 || sourceSize == 4 || sourceSize == 8)
                    {
                        valuePtrReg = codeGen.nextVirtualIntRegister();
                        builder.emitLoadRegReg(valuePtrReg, runtimeAnyReg, MicroOpBits::B64);
                        builder.emitOpBinaryRegImm(valuePtrReg, ApInt(sizeof(Runtime::Any), 64), MicroOp::Add, MicroOpBits::B64);
                        builder.emitLoadMemReg(valuePtrReg, 0, srcPayload.reg, CodeGenTypeHelpers::bitsFromStorageSize(sourceSize));
                    }
                    else if (sourceSize == 0)
                    {
                        valuePtrReg = codeGen.nextVirtualIntRegister();
                        builder.emitLoadRegReg(valuePtrReg, runtimeAnyReg, MicroOpBits::B64);
                        builder.emitOpBinaryRegImm(valuePtrReg, ApInt(sizeof(Runtime::Any), 64), MicroOp::Add, MicroOpBits::B64);
                    }
                    else
                    {
                        codeGen.inheritPayload(codeGen.curNodeRef(), srcNodeRef, dstTypeRef);
                        return Result::Continue;
                    }
                }
                else
                {
                    valuePtrReg = codeGen.nextVirtualIntRegister();
                    builder.emitLoadRegReg(valuePtrReg, runtimeAnyReg, MicroOpBits::B64);
                    builder.emitOpBinaryRegImm(valuePtrReg, ApInt(sizeof(Runtime::Any), 64), MicroOp::Add, MicroOpBits::B64);
                    builder.emitLoadMemReg(valuePtrReg, 0, srcPayload.reg, srcValueBits);
                }
            }

            builder.emitLoadMemReg(runtimeAnyReg, offsetof(Runtime::Any, value), valuePtrReg, MicroOpBits::B64);

            ConstantRef typeInfoCstRef = ConstantRef::invalid();
            SWC_RESULT(codeGen.cstMgr().makeTypeInfo(codeGen.sema(), typeInfoCstRef, anyTypeRef, codeGen.curNodeRef()));

            const ConstantValue& typeInfoCst = codeGen.cstMgr().get(typeInfoCstRef);
            SWC_ASSERT(typeInfoCst.isValuePointer());

            const MicroReg typeInfoReg = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegPtrReloc(typeInfoReg, typeInfoCst.getValuePointer(), typeInfoCstRef);
            builder.emitLoadMemReg(runtimeAnyReg, offsetof(Runtime::Any, type), typeInfoReg, MicroOpBits::B64);

            codeGen.setPayloadAddressReg(codeGen.curNodeRef(), runtimeAnyReg, dstTypeRef);
            return Result::Continue;
        }

        const TypeRef interfaceObjectTypeRef = interfaceObjectStructTypeRef(codeGen.typeMgr(), codeGen.ctx(), sourceTypeRef);
        if (interfaceObjectTypeRef.isValid() && dstType.isInterface())
        {
            SWC_ASSERT(castPayload && castPayload->runtimeStorageSym != nullptr);

            const TypeInfo& objectType = typeMgr.get(interfaceObjectTypeRef);
            const auto&     srcStruct  = objectType.payloadSymStruct();
            const auto&     dstItf     = dstType.payloadSymInterface();

            InterfaceCastInfo castInfo;
            const bool        hasCastInfo = resolveInterfaceCastInfo(codeGen, srcStruct, dstItf, castInfo);
            SWC_ASSERT(hasCastInfo);
            SWC_ASSERT(castInfo.implSym != nullptr);

            ConstantRef interfaceTableCstRef = ConstantRef::invalid();
            SWC_RESULT(prepareInterfaceMethodTable(interfaceTableCstRef, codeGen, castInfo));

            constexpr uint64_t interfaceStorageSize = sizeof(Runtime::Interface);
            const bool         sourceIsPointerLike  = resolvedSrcType.isPointerOrReference();

            const MicroReg runtimeItfReg = codeGen.runtimeStorageAddressReg(codeGen.curNodeRef());
            MicroReg       objectReg     = MicroReg::invalid();
            if (sourceIsPointerLike)
            {
                objectReg = materializePointerLikeInterfaceObjectReg(codeGen, srcPayload);
            }
            else
            {
                const uint64_t objectStorageSize     = objectType.sizeOf(codeGen.ctx());
                const bool     preserveSourceAddress = srcPayload.isAddress() && codeGen.sema().isLValueStored(srcNodeRef);

                objectReg = srcPayload.reg;
                if (!preserveSourceAddress)
                {
                    MicroReg objectStorageReg = codeGen.nextVirtualIntRegister();
                    builder.emitLoadRegReg(objectStorageReg, runtimeItfReg, MicroOpBits::B64);
                    builder.emitOpBinaryRegImm(objectStorageReg, ApInt(interfaceStorageSize, 64), MicroOp::Add, MicroOpBits::B64);

                    if (objectStorageSize)
                    {
                        if (srcPayload.isAddress())
                        {
                            SWC_ASSERT(objectStorageSize <= std::numeric_limits<uint32_t>::max());
                            CodeGenMemoryHelpers::emitMemCopy(codeGen, objectStorageReg, srcPayload.reg, static_cast<uint32_t>(objectStorageSize));
                        }
                        else
                        {
                            const MicroOpBits storeBits = microOpBitsFromChunkSize(static_cast<uint32_t>(objectStorageSize));
                            SWC_ASSERT(storeBits != MicroOpBits::Zero);
                            builder.emitLoadMemReg(objectStorageReg, 0, srcPayload.reg, storeBits);
                        }
                    }

                    objectReg = objectStorageReg;
                }
            }

            const bool          nullableObject = sourceIsPointerLike && resolvedSrcType.isNullable() && dstType.isNullable();
            const MicroLabelRef interfaceDone  = builder.createLabel();
            if (nullableObject)
            {
                const MicroLabelRef nonNullObject = builder.createLabel();
                builder.emitCmpRegImm(objectReg, ApInt(0, 64), MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, nonNullObject);
                builder.emitLoadMemReg(runtimeItfReg, offsetof(Runtime::Interface, obj), objectReg, MicroOpBits::B64);
                builder.emitLoadMemReg(runtimeItfReg, offsetof(Runtime::Interface, itable), objectReg, MicroOpBits::B64);
                builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, interfaceDone);
                builder.placeLabel(nonNullObject);
            }

            if (castInfo.usingField)
            {
                const SymbolVariable& usingField = *castInfo.usingField;

                // Target the using field implementation in both borrowed source
                // storage and spilled temporary copies.
                if (castInfo.usingFieldIsPointer)
                {
                    const MicroReg baseObjectReg = objectReg;
                    objectReg                    = codeGen.nextVirtualIntRegister();
                    builder.emitLoadRegMem(objectReg, baseObjectReg, usingField.offset(), MicroOpBits::B64);
                }
                else
                {
                    const MicroReg baseObjectReg = objectReg;
                    objectReg                    = codeGen.nextVirtualIntRegister();
                    builder.emitLoadRegReg(objectReg, baseObjectReg, MicroOpBits::B64);
                    if (usingField.offset())
                        builder.emitOpBinaryRegImm(objectReg, ApInt(usingField.offset(), 64), MicroOp::Add, MicroOpBits::B64);
                }
            }

            builder.emitLoadMemReg(runtimeItfReg, offsetof(Runtime::Interface, obj), objectReg, MicroOpBits::B64);

            MicroReg itableReg = MicroReg::invalid();
            emitLoadInterfaceMethodTableAddress(itableReg, codeGen, interfaceTableCstRef);
            builder.emitLoadMemReg(runtimeItfReg, offsetof(Runtime::Interface, itable), itableReg, MicroOpBits::B64);
            builder.placeLabel(interfaceDone);

            codeGen.setPayloadAddressReg(codeGen.curNodeRef(), runtimeItfReg, dstTypeRef);
            return Result::Continue;
        }

        SmallVector<SymbolStructUsingPathStep> usingPath;
        if (resolveUsingPointerLikeCastPath(codeGen, sourceTypeRef, dstTypeRef, usingPath))
            return emitUsingPointerLikeCast(codeGen, srcNodeRef, sourceTypeRef, dstTypeRef, usingPath);

        if (resolvedDstType.isBool() && srcType.isEnum())
        {
            const TypeRef     enumSourceTypeRef = srcType.payloadSymEnum().underlyingTypeRef();
            const TypeInfo&   enumSourceType    = typeMgr.get(enumSourceTypeRef);
            const MicroOpBits srcOpBits         = CodeGenTypeHelpers::numericOrBoolBits(enumSourceType);
            SWC_ASSERT(srcOpBits != MicroOpBits::Zero);

            MicroReg srcReg = srcPayload.reg;
            if (srcPayload.isAddress())
            {
                srcReg = codeGen.nextVirtualRegisterForType(enumSourceTypeRef, enumSourceType);
                builder.emitLoadRegMem(srcReg, srcPayload.reg, 0, srcOpBits);
            }

            CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
            dstPayload.reg                 = codeGen.nextVirtualIntRegister();
            builder.emitCmpRegImm(srcReg, ApInt(0, 64), srcOpBits);
            builder.emitSetCondReg(dstPayload.reg, MicroCond::NotEqual);
            return Result::Continue;
        }

        if (resolvedDstType.isBool() && (resolvedSrcType.isPointerLikeOrReference() || resolvedSrcType.isNull()))
        {
            const MicroReg srcReg = CodeGenCompareHelpers::materializeConditionOperand(codeGen, srcPayload, resolvedSrcTypeRef, resolvedSrcType, MicroOpBits::B64);

            CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
            dstPayload.reg                 = codeGen.nextVirtualIntRegister();
            builder.emitCmpRegImm(srcReg, ApInt(0, 64), MicroOpBits::B64);
            builder.emitSetCondReg(dstPayload.reg, MicroCond::NotEqual);
            return Result::Continue;
        }

        if (resolvedSrcType.isAnyPointer() && dstTypeRef == typeMgr.typeU64())
        {
            MicroReg srcReg = srcPayload.reg;
            if (srcPayload.isAddress())
            {
                srcReg = codeGen.nextVirtualIntRegister();
                builder.emitLoadRegMem(srcReg, srcPayload.reg, 0, MicroOpBits::B64);
            }

            CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
            dstPayload.reg                 = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegReg(dstPayload.reg, srcReg, MicroOpBits::B64);
            return Result::Continue;
        }

        if (isExplicitBitCast(codeGen) && resolvedSrcType.isScalarNumeric() && resolvedDstType.isScalarNumeric())
        {
            const MicroOpBits srcOpBits = CodeGenTypeHelpers::numericOrBoolBits(resolvedSrcType);
            const MicroOpBits dstOpBits = CodeGenTypeHelpers::numericOrBoolBits(resolvedDstType);
            SWC_ASSERT(srcOpBits != MicroOpBits::Zero);
            SWC_ASSERT(dstOpBits != MicroOpBits::Zero);

            MicroReg srcReg = srcPayload.reg;
            if (srcPayload.isAddress())
            {
                srcReg = codeGen.nextVirtualRegisterForType(resolvedSrcTypeRef, resolvedSrcType);
                builder.emitLoadRegMem(srcReg, srcPayload.reg, 0, srcOpBits);
            }

            CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
            dstPayload.reg                 = codeGen.nextVirtualRegisterForType(resolvedDstTypeRef, resolvedDstType);

            const uint32_t srcWidth = getNumBits(srcOpBits);
            const uint32_t dstWidth = getNumBits(dstOpBits);
            if (srcWidth >= dstWidth)
            {
                builder.emitLoadRegReg(dstPayload.reg, srcReg, dstOpBits);
                return Result::Continue;
            }

            if (resolvedSrcType.isIntSigned())
                builder.emitLoadSignedExtendRegReg(dstPayload.reg, srcReg, dstOpBits, srcOpBits);
            else
                builder.emitLoadZeroExtendRegReg(dstPayload.reg, srcReg, dstOpBits, srcOpBits);

            return Result::Continue;
        }

        if (srcIntLikeType && dstIntLikeType)
        {
            const MicroOpBits srcOpBits = CodeGenTypeHelpers::numericOrBoolBits(resolvedSrcType);
            const MicroOpBits dstOpBits = CodeGenTypeHelpers::numericOrBoolBits(resolvedDstType);
            SWC_ASSERT(srcOpBits != MicroOpBits::Zero);
            SWC_ASSERT(dstOpBits != MicroOpBits::Zero);

            MicroReg srcReg = srcPayload.reg;
            if (srcPayload.isAddress())
            {
                srcReg = codeGen.nextVirtualIntRegister();
                builder.emitLoadRegMem(srcReg, srcPayload.reg, 0, srcOpBits);
            }

            SWC_RESULT(CodeGenSafety::emitIntLikeCastOverflowCheck(codeGen, codeGen.node(codeGen.curNodeRef()), srcReg, resolvedSrcType, resolvedDstType));

            CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);

            if (resolvedDstType.isBool())
            {
                dstPayload.reg = codeGen.nextVirtualIntRegister();
                CodeGenCompareHelpers::emitTruthyBool(codeGen, dstPayload.reg, srcReg, resolvedSrcType, srcOpBits);
                return Result::Continue;
            }

            MicroReg convertedReg = srcReg;
            CodeGenIntegerConversion::convertOperand(codeGen, convertedReg, resolvedSrcType, srcOpBits, dstOpBits);
            dstPayload.reg = convertedReg;
            return Result::Continue;
        }

        if (sourceTypeRef == dstTypeRef)
        {
            codeGen.inheritPayload(codeGen.curNodeRef(), srcNodeRef, dstTypeRef);
            return Result::Continue;
        }

        // A scalar of the lane type broadcasts into every lane of the vector.
        if (resolvedDstType.isSimd() && resolvedSrcType.isScalarNumeric())
        {
            const TypeInfo&   laneType  = typeMgr.get(resolvedDstType.payloadSimdLaneTypeRef());
            const MicroOpBits laneBits  = CodeGenTypeHelpers::numericBits(laneType);
            MicroReg          scalarReg = srcPayload.reg;
            if (srcPayload.isAddress())
            {
                scalarReg = codeGen.nextVirtualRegisterForType(resolvedDstType.payloadSimdLaneTypeRef(), laneType);
                builder.emitLoadRegMem(scalarReg, srcPayload.reg, 0, laneBits);
            }

            CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
            dstPayload.reg                 = CodeGenVectorHelpers::splatScalarLane(codeGen, scalarReg, laneType, CodeGenTypeHelpers::scalarStoreBits(resolvedDstType, codeGen.ctx()));
            return Result::Continue;
        }

        // Array consumers need an address, so spill a vector held in a register.
        if (resolvedSrcType.isSimd() && resolvedDstType.isArray() && !srcPayload.isAddress())
        {
            const MicroReg storageReg = codeGen.runtimeStorageAddressReg(codeGen.curNodeRef());
            builder.emitStoreVecMemReg(storageReg, 0, srcPayload.reg, microOpBitsFromChunkSize(static_cast<uint32_t>(resolvedSrcType.sizeOf(codeGen.ctx()))));
            codeGen.setPayloadAddressReg(codeGen.curNodeRef(), storageReg, dstTypeRef);
            return Result::Continue;
        }

        if (!((srcIntLikeType && dstFloatType) || (srcFloatType && dstFloatType) || (srcFloatType && dstIntLikeType)))
        {
            codeGen.inheritPayload(codeGen.curNodeRef(), srcNodeRef, dstTypeRef);
            return Result::Continue;
        }

        const MicroOpBits srcOpBits = CodeGenTypeHelpers::numericOrBoolBits(resolvedSrcType);
        const MicroOpBits dstOpBits = CodeGenTypeHelpers::numericOrBoolBits(resolvedDstType);
        if (srcOpBits == MicroOpBits::Zero || dstOpBits == MicroOpBits::Zero)
        {
            codeGen.inheritPayload(codeGen.curNodeRef(), srcNodeRef, dstTypeRef);
            return Result::Continue;
        }

        MicroReg srcReg = srcPayload.reg;
        if (srcPayload.isAddress())
        {
            srcReg = codeGen.nextVirtualRegisterForType(resolvedSrcTypeRef, resolvedSrcType);
            builder.emitLoadRegMem(srcReg, srcPayload.reg, 0, srcOpBits);
        }

        if (srcIntLikeType && dstFloatType)
        {
            CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
            if (resolvedSrcType.isIntLikeUnsigned())
            {
                dstPayload.reg = emitUnsignedIntToFloatReg(codeGen, srcReg, resolvedSrcType, dstTypeRef, srcPayload.isValue() ? srcNodeRef : AstNodeRef::invalid());
                return Result::Continue;
            }

            dstPayload.reg = codeGen.nextVirtualRegisterForType(dstTypeRef, resolvedDstType);
            CodeGenMemoryHelpers::emitConvertIntToFloat(codeGen, dstPayload.reg, srcReg, srcOpBits, dstOpBits, /*unsignedSource=*/false);
            return Result::Continue;
        }

        if (srcFloatType && dstFloatType)
        {
            CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
            if (srcOpBits == dstOpBits)
            {
                dstPayload.reg = srcReg;
                return Result::Continue;
            }

            dstPayload.reg = codeGen.nextVirtualRegisterForType(dstTypeRef, resolvedDstType);
            builder.emitClearReg(dstPayload.reg, dstOpBits);
            builder.emitOpBinaryRegReg(dstPayload.reg, srcReg, MicroOp::ConvertFloatToFloat, srcOpBits);
            return Result::Continue;
        }

        if (srcFloatType && resolvedDstType.isBool())
        {
            CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
            dstPayload.reg                 = codeGen.nextVirtualIntRegister();
            CodeGenCompareHelpers::emitTruthyBool(codeGen, dstPayload.reg, srcReg, resolvedSrcType, srcOpBits);
            return Result::Continue;
        }

        CodeGenNodePayload& dstPayload = codeGen.setPayloadValue(codeGen.curNodeRef(), dstTypeRef);
        dstPayload.reg                 = codeGen.nextVirtualRegisterForType(dstTypeRef, resolvedDstType);
        SWC_RESULT(CodeGenSafety::emitFloatToIntCastOverflowCheck(codeGen, codeGen.node(codeGen.curNodeRef()), srcReg, resolvedSrcType, resolvedDstType));
        CodeGenMemoryHelpers::emitConvertFloatToInt(codeGen, dstPayload.reg, srcReg, resolvedSrcType, resolvedDstType);

        return Result::Continue;
    }
}

Result AstAsCastExpr::codeGenPreNodeChild(const CodeGen& codeGen, const AstNodeRef& childRef) const
{
    if (childRef == nodeTypeRef && codeGen.sema().semaPayload<DynamicStructSwitchAsCastPayload>(codeGen.curNodeRef()))
        return Result::SkipChildren;

    return Result::Continue;
}

void CodeGenStructHelpers::emitRecordOrTupleCast(CodeGen& codeGen, MicroReg destination, MicroReg source, TypeRef sourceType, TypeRef targetType)
{
    const TypeInfo& sourceInfo = codeGen.typeMgr().get(sourceType).unwrapAliasTypeOrSelf(codeGen.ctx());
    const TypeInfo& targetInfo = codeGen.typeMgr().get(targetType).unwrapAliasTypeOrSelf(codeGen.ctx());
    emitAggregateFieldsCast(codeGen, destination, source, sourceInfo, targetInfo);
}

Result AstCastExpr::codeGenPreNodeChild(const CodeGen& codeGen, const AstNodeRef& childRef) const
{
    if (childRef == nodeTypeRef)
    {
        // A generic target can be a bare identifier. Only runtime targets need
        // expression code; a static type has no value or storage to generate.
        const auto* lowering = codeGen.loweringPayload(codeGen.curNodeRef());
        if (!lowering || (!lowering->runtimeTypeCast && !lowering->runtimeValueCast))
            return Result::SkipChildren;
    }

    return Result::Continue;
}

Result AstCastExpr::codeGenPostNode(CodeGen& codeGen) const
{
    const auto* lowering = codeGen.loweringPayload(codeGen.curNodeRef());
    if (lowering && lowering->moveValue)
    {
        const TypeRef             typeRef   = codeGen.transparentPayloadTypeRef();
        const CodeGenNodePayload& source    = codeGen.payload(nodeExprRef);
        MicroReg                  sourceReg = source.reg;
        if (source.isAddress())
        {
            sourceReg = codeGen.nextVirtualIntRegister();
            codeGen.builder().emitLoadRegMem(sourceReg, source.reg, 0, MicroOpBits::B64);
        }

        const MicroReg dstReg = codeGen.runtimeStorageAddressReg(codeGen.curNodeRef());
        SWC_RESULT(CodeGenFunctionHelpers::emitMoveValue(codeGen, typeRef, dstReg, sourceReg, nodeExprRef));
        codeGen.setPayloadAddressReg(codeGen.curNodeRef(), dstReg, typeRef).ownsValue = true;

        if (codeGen.hasLifecycle(typeRef, CodeGen::LifecycleKind::Drop))
            codeGen.registerTemporaryDrop(codeGen.curNodeRef(), typeRef, *lowering->runtimeStorageSym);

        return Result::Continue;
    }

    if (lowering && (lowering->runtimeTypeCast || lowering->runtimeValueCast))
        return emitRuntimeTargetCast(codeGen, *this, *lowering);

    SWC_RESULT(emitNumericCast(codeGen, nodeExprRef, codeGen.transparentPayloadTypeRef()));

    if (hasFlag(AstCastExprFlagsE::NullabilityOnly))
    {
        const auto& value = codeGen.payload(codeGen.curNodeRef());
        SWC_RESULT(CodeGenSafety::emitNullExtractCheck(codeGen, *this, value.reg, value.isAddress(), codeGen.transparentPayloadTypeRef()));
    }

    return Result::Continue;
}

Result AstAsCastExpr::codeGenPostNode(CodeGen& codeGen) const
{
    if (codeGen.sema().semaPayload<DynamicStructSwitchAsCastPayload>(codeGen.curNodeRef()))
        return Result::Continue;

    return emitDynamicStructCast(codeGen, nodeExprRef, codeGen.viewType(nodeTypeRef).typeRef(), false);
}

Result AstIsTypeExpr::codeGenPostNode(CodeGen& codeGen) const
{
    if (const auto* tagged = codeGen.sema().semaPayload<TaggedIsPayload>(codeGen.curNodeRef()))
    {
        const CodeGenNodePayload& exprPayload = codeGen.payload(nodeExprRef);
        const TypeRef             exprTypeRef = CodeGenExprView::payloadTypeRef(codeGen, exprPayload, nodeExprRef);
        const MicroReg            tagReg      = CodeGenTaggedHelpers::loadTag(codeGen, exprPayload, exprTypeRef, *tagged->tagged);

        CodeGenNodePayload& result = codeGen.setPayloadValue(codeGen.curNodeRef(), codeGen.typeMgr().typeBool());
        result.reg                 = codeGen.nextVirtualIntRegister();

        MicroBuilder&     builder = codeGen.builder();
        const MicroOpBits bits    = CodeGenTypeHelpers::bitsFromStorageSize(tagged->tagged->taggedTagSize(codeGen.ctx()));
        builder.emitCmpRegImm(tagReg, ApInt(SemaTagged::valueBits(codeGen.ctx(), tagged->caseRef), 64), bits);
        builder.emitSetCondReg(result.reg, MicroCond::Equal);
        builder.emitLoadZeroExtendRegReg(result.reg, result.reg, MicroOpBits::B32, MicroOpBits::B8);
        return Result::Continue;
    }

    return emitDynamicStructCast(codeGen, nodeExprRef, codeGen.viewType(nodeTypeRef).typeRef(), true);
}

SWC_END_NAMESPACE();
