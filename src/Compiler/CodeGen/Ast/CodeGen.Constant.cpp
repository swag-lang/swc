#include "pch.h"
#include "Compiler/CodeGen/Core/CodeGen.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Compiler/CodeGen/Core/CodeGenConstantHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenFloatConstant.h"
#include "Compiler/CodeGen/Core/CodeGenFunctionHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenMemoryHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenPointerConstant.h"
#include "Compiler/CodeGen/Core/CodeGenTypeHelpers.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Constant/ConstantLower.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Helpers/SemaError.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Helpers/SemaRuntime.h"
#include "Compiler/Sema/Helpers/SemaTagged.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Main/Command/CommandLine.h"
#include "Support/Core/DataSegment.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    struct AggregateElementLayout
    {
        AstNodeRef valueRef = AstNodeRef::invalid();
        TypeRef    typeRef  = TypeRef::invalid();
        uint32_t   offset   = 0;
    };

    uint64_t alignUpTo(uint64_t value, uint32_t alignment)
    {
        SWC_ASSERT(alignment != 0);
        const uint64_t align = alignment;
        return ((value + align - 1) / align) * align;
    }

    AstNodeRef codeGenErrorNodeRef(CodeGen& codeGen)
    {
        const AstNodeRef currentNodeRef = codeGen.resolvedNodeRef(codeGen.curNodeRef());
        if (currentNodeRef.isValid())
            return currentNodeRef;

        const AstNodeRef functionDeclRef = codeGen.resolvedNodeRef(codeGen.function().declNodeRef());
        SWC_ASSERT(functionDeclRef.isValid());
        return functionDeclRef;
    }

    Result raiseConstantMaterializationError(CodeGen& codeGen, std::string_view because)
    {
        return CodeGenFunctionHelpers::raiseInternalFailure(codeGen, codeGenErrorNodeRef(codeGen), SemaError::ReportLocation::Children, because);
    }

    void emitPayloadBytesToAddress(CodeGen& codeGen, MicroReg dstReg, std::span<const std::byte> bytes)
    {
        MicroBuilder& builder = codeGen.builder();
        uint32_t      offset  = 0;
        while (offset < bytes.size())
        {
            const uint32_t remaining = static_cast<uint32_t>(bytes.size() - offset);
            uint32_t       chunkSize = 1;
            auto           storeBits = MicroOpBits::B8;
            if (remaining >= 8)
            {
                chunkSize = 8;
                storeBits = MicroOpBits::B64;
            }
            else if (remaining >= 4)
            {
                chunkSize = 4;
                storeBits = MicroOpBits::B32;
            }
            else if (remaining >= 2)
            {
                chunkSize = 2;
                storeBits = MicroOpBits::B16;
            }

            uint64_t value = 0;
            for (uint32_t i = 0; i < chunkSize; ++i)
                value |= static_cast<uint64_t>(static_cast<uint8_t>(bytes[offset + i])) << (i * 8);

            builder.emitLoadMemImm(dstReg, offset, ApInt(value, 64), storeBits);
            offset += chunkSize;
        }
    }

    bool tryRuntimeStorageAddressReg(CodeGen& codeGen, const SymbolVariable& storageSym, MicroReg& outStorageReg)
    {
        outStorageReg = MicroReg::invalid();

        if (CodeGenFunctionHelpers::usesCallerReturnStorage(codeGen, storageSym))
        {
            const CodeGenNodePayload storagePayload = CodeGenFunctionHelpers::resolveCallerReturnStoragePayload(codeGen, storageSym);
            SWC_ASSERT(storagePayload.isAddress());
            outStorageReg = storagePayload.reg;
            return outStorageReg.isValid();
        }

        if (storageSym.hasExtraFlag(SymbolVariableFlagsE::Parameter))
        {
            const CodeGenNodePayload storagePayload = CodeGenFunctionHelpers::materializeFunctionParameter(codeGen, codeGen.function(), storageSym);
            if (!storagePayload.isAddress())
                return false;

            outStorageReg = storagePayload.reg;
            return outStorageReg.isValid();
        }

        if (codeGen.localStackBaseReg().isValid() && (storageSym.hasExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack) || storageSym.hasExtraFlag(SymbolVariableFlagsE::FunctionLocal)))
        {
            const CodeGenNodePayload storagePayload = codeGen.resolveLocalStackPayload(storageSym);
            SWC_ASSERT(storagePayload.isAddress());
            outStorageReg = storagePayload.reg;
            return outStorageReg.isValid();
        }

        if (storageSym.hasGlobalStorage())
        {
            outStorageReg = codeGen.nextVirtualIntRegister();
            CodeGenMemoryHelpers::emitGlobalVariableAddress(codeGen, outStorageReg, storageSym);
            return outStorageReg.isValid();
        }

        return false;
    }

    Result tryEmitRuntimeStorageConstant(CodeGen& codeGen, CodeGenNodePayload& payload, AstNodeRef storageNodeRef, ConstantRef cstRef, TypeRef targetTypeRef, bool& outHandled)
    {
        outHandled = false;
        if (storageNodeRef.isInvalid() || payload.runtimeStorageSym == nullptr || cstRef.isInvalid())
            return Result::Continue;

        TypeRef storageTypeRef = payload.runtimeStorageSym->typeRef();
        if (storageTypeRef.isInvalid())
            storageTypeRef = targetTypeRef;
        if (storageTypeRef.isInvalid())
            return Result::Continue;

        const TypeInfo& storageType = codeGen.typeMgr().get(storageTypeRef);
        if (!storageType.isArray() && !storageType.isStruct())
            return Result::Continue;

        const uint64_t storageSize = storageType.sizeOf(codeGen.ctx());
        SWC_ASSERT(storageSize <= std::numeric_limits<uint32_t>::max());
        if (storageSize > std::numeric_limits<uint32_t>::max())
            return raiseConstantMaterializationError(codeGen, "constant runtime storage is too large");

        MicroReg storageReg = MicroReg::invalid();
        if (!tryRuntimeStorageAddressReg(codeGen, *payload.runtimeStorageSym, storageReg))
            return Result::Continue;

        const ConstantRef staticCstRef = CodeGenConstantHelpers::ensureStaticPayloadConstant(codeGen, cstRef, storageTypeRef);
        if (staticCstRef.isValid())
        {
            const ConstantValue&             staticCst   = codeGen.cstMgr().get(staticCstRef);
            const std::span<const std::byte> staticBytes = staticCst.isArray() ? staticCst.getArray() : staticCst.getStruct();
            SWC_ASSERT(staticBytes.size() == storageSize);
            if (!staticBytes.empty())
            {
                const MicroReg staticReg = codeGen.nextVirtualIntRegister();
                codeGen.builder().emitLoadRegPtrReloc(staticReg, reinterpret_cast<uint64_t>(staticBytes.data()), staticCstRef);
                CodeGenMemoryHelpers::emitMemCopy(codeGen, storageReg, staticReg, static_cast<uint32_t>(storageSize));
            }

            payload.reg     = storageReg;
            payload.typeRef = storageTypeRef;
            payload.setIsAddress();
            outHandled = true;
            return Result::Continue;
        }

        SmallVector<std::byte> storageBytes;
        storageBytes.resize(storageSize);
        if (storageSize)
            SWC_RESULT(ConstantLower::lowerToBytes(codeGen.sema(), std::span{storageBytes.data(), storageBytes.size()}, cstRef, storageType));

        emitPayloadBytesToAddress(codeGen, storageReg, std::span{storageBytes.data(), storageBytes.size()});

        payload.reg     = storageReg;
        payload.typeRef = storageTypeRef;
        payload.setIsAddress();
        outHandled = true;
        return Result::Continue;
    }

    bool computeLiteralLayout(CodeGen& codeGen, TypeRef storageTypeRef, std::span<const AstNodeRef> elementRefs, SmallVector<AggregateElementLayout>& outLayout, uint32_t& outTotalSize)
    {
        outTotalSize = 0;
        if (storageTypeRef.isInvalid())
            return false;

        const TypeInfo& storageType = codeGen.typeMgr().get(storageTypeRef);
        if (storageType.isAggregate())
        {
            const auto& elementTypes = storageType.payloadAggregate().types;
            if (elementTypes.size() != elementRefs.size())
                return false;

            outLayout.reserve(elementRefs.size());

            uint32_t maxAlignment = 1;
            uint64_t offset       = 0;
            for (size_t i = 0; i < elementRefs.size(); ++i)
            {
                const TypeRef   elementTypeRef = elementTypes[i];
                const TypeInfo& elementType    = codeGen.typeMgr().get(elementTypeRef);
                uint32_t        alignment      = elementType.alignOf(codeGen.ctx());
                if (!alignment)
                    alignment = 1;

                const uint64_t elementSize = elementType.sizeOf(codeGen.ctx());
                if (!elementSize)
                    continue;

                SWC_ASSERT(elementSize <= std::numeric_limits<uint32_t>::max());
                offset        = alignUpTo(offset, alignment);
                auto& elem    = outLayout.emplace_back();
                elem.valueRef = elementRefs[i];
                elem.typeRef  = elementTypeRef;
                elem.offset   = static_cast<uint32_t>(offset);
                offset += elementSize;
                maxAlignment = std::max(maxAlignment, alignment);
            }

            offset = alignUpTo(offset, maxAlignment);
            SWC_ASSERT(offset <= std::numeric_limits<uint32_t>::max());
            outTotalSize = static_cast<uint32_t>(offset);
            return true;
        }

        if (storageType.isArray())
        {
            const auto& dims = storageType.payloadArrayDims();
            if (dims.empty())
                return false;
            if (elementRefs.size() > dims[0])
                return false;

            SWC_ASSERT(!dims.empty());
            const TypeRef   elementTypeRef = codeGen.typeMgr().arrayElementTypeRef(storageType);
            const TypeInfo& elementType    = codeGen.typeMgr().get(elementTypeRef);
            const uint64_t  elementSize    = elementType.sizeOf(codeGen.ctx());
            SWC_ASSERT(elementSize <= std::numeric_limits<uint32_t>::max());

            outLayout.reserve(elementRefs.size());
            for (size_t i = 0; i < elementRefs.size(); ++i)
            {
                const uint64_t elementOffset = i * elementSize;
                SWC_ASSERT(elementOffset <= std::numeric_limits<uint32_t>::max());

                auto& elem    = outLayout.emplace_back();
                elem.valueRef = elementRefs[i];
                elem.typeRef  = elementTypeRef;
                elem.offset   = static_cast<uint32_t>(elementOffset);
            }

            const uint64_t totalSize = storageType.sizeOf(codeGen.ctx());
            SWC_ASSERT(totalSize <= std::numeric_limits<uint32_t>::max());
            outTotalSize = static_cast<uint32_t>(totalSize);
            return true;
        }

        if (!storageType.isStruct())
            return false;

        const auto& fields = storageType.payloadSymStruct().fields();
        if (elementRefs.size() > fields.size())
            return false;

        outLayout.reserve(elementRefs.size());

        std::vector fieldUsed(fields.size(), false);
        bool        seenNamed = false;
        size_t      nextPos   = 0;
        for (const auto elementRef : elementRefs)
        {
            AstNodeRef     valueRef  = elementRef;
            IdentifierRef  fieldName = IdentifierRef::invalid();
            const AstNode& valueNode = codeGen.node(elementRef);
            // Same placement as Sema's aggregate-to-struct mapping: a bare identifier naming a
            // field lands in it, and a positional value takes its own slot.
            size_t           fieldIndex    = static_cast<size_t>(-1);
            const AstNodeRef identifierRef = SemaHelpers::fieldShorthandIdentifier(codeGen.ast(), elementRef);
            if (valueNode.is(AstNodeId::NamedArgument) && identifierRef.isInvalid())
            {
                seenNamed = true;
                fieldName = codeGen.idMgr().addIdentifier(codeGen.ctx(), valueNode.codeRef());
                valueRef  = valueNode.cast<AstNamedArgument>().nodeArgRef;
                if (!storageType.payloadSymStruct().tryGetFieldIndexByName(fieldIndex, fieldName))
                    return false;
            }
            else
            {
                while (nextPos < fields.size() && !fields[nextPos])
                    ++nextPos;

                bool byIdentifier = false;
                if (identifierRef.isValid())
                {
                    valueRef     = identifierRef;
                    byIdentifier = storageType.payloadSymStruct().tryGetFieldIndexByName(fieldIndex, codeGen.idMgr().addIdentifier(codeGen.ctx(), valueNode.codeRef()));
                }
                if (!byIdentifier)
                {
                    if (seenNamed)
                        return false;
                    fieldIndex = nextPos;
                }

                ++nextPos;
            }

            if (fieldIndex >= fields.size())
                return false;
            if (fieldUsed[fieldIndex])
                return false;

            const SymbolVariable* field = fields[fieldIndex];
            if (!field)
                return false;

            fieldUsed[fieldIndex] = true;

            const TypeRef   fieldTypeRef = field->typeRef();
            const TypeInfo& fieldType    = codeGen.typeMgr().get(fieldTypeRef);
            const uint64_t  fieldSize    = fieldType.sizeOf(codeGen.ctx());
            if (!fieldSize)
                continue;

            auto& elem    = outLayout.emplace_back();
            elem.valueRef = valueRef;
            elem.typeRef  = fieldTypeRef;
            elem.offset   = field->offset();
        }

        const uint64_t totalSize = storageType.sizeOf(codeGen.ctx());
        SWC_ASSERT(totalSize <= std::numeric_limits<uint32_t>::max());
        outTotalSize = static_cast<uint32_t>(totalSize);
        return true;
    }

    bool literalOverwritesZeroDefault(CodeGen& codeGen, const TypeInfo& storageType, std::span<const AggregateElementLayout> layout)
    {
        if (!storageType.isStruct())
            return false;

        const SymbolStruct& symStruct = storageType.payloadSymStruct();
        if (symStruct.isUnion())
            return false;
        symStruct.computeImplicitDefaultFlags(codeGen.sema());
        if (!symStruct.hasImplicitAllZeroDefault())
            return false;

        // A literal lists each field at most once. Require all nonempty fields
        // to cover the storage without padding or overlapping explicit offsets.
        uint64_t coveredBytes = 0;
        size_t   fieldCount   = 0;
        for (const SymbolVariable* field : symStruct.fields())
        {
            if (!field)
                continue;
            const uint64_t size = field->typeInfo(codeGen.ctx()).sizeOf(codeGen.ctx());
            if (!size)
                continue;
            if (field->offset() != coveredBytes)
                return false;
            coveredBytes += size;
            ++fieldCount;
        }
        if (fieldCount != layout.size() || coveredBytes != storageType.sizeOf(codeGen.ctx()))
            return false;

        for (const auto& entry : layout)
        {
            const auto* payload = codeGen.safePayload(entry.valueRef);
            if (!payload || !payload->reg.isValid() || !payload->isValue() || payload->typeRef != entry.typeRef)
                return false;

            // Restrict this to values already in registers. Copying an
            // address-backed value or running a lifecycle hook could read the
            // destination between default initialization and field stores.
            const TypeInfo& type = codeGen.typeMgr().get(entry.typeRef);
            const auto      bits = CodeGenTypeHelpers::scalarStoreBits(type, codeGen.ctx());
            if (bits == MicroOpBits::Zero || getNumBytes(bits) != type.sizeOf(codeGen.ctx()))
                return false;
        }

        return true;
    }

    bool tryResolveExistingAggregateElementPayload(CodeGenNodePayload& outPayload, CodeGen& codeGen, AstNodeRef valueRef, TypeRef targetTypeRef)
    {
        const CodeGenNodePayload* existingPayload = codeGen.safePayload(valueRef);
        if (!existingPayload)
            return false;

        if (existingPayload->reg.isValid())
        {
            const SemaNodeView valueView = codeGen.viewTypeConstant(valueRef);
            if (valueView.cstRef().isValid() && existingPayload->typeRef.isValid() && targetTypeRef.isValid() && existingPayload->typeRef != targetTypeRef)
            {
                const TypeInfo& existingType = codeGen.typeMgr().get(existingPayload->typeRef);
                if (existingType.isAggregate())
                    return false;
            }

            outPayload = *existingPayload;
            return true;
        }

        const SymbolVariable* storageSym = codeGen.runtimeStorageSymbol(valueRef);
        if (storageSym == nullptr)
            return false;

        outPayload                   = *existingPayload;
        outPayload.runtimeStorageSym = const_cast<SymbolVariable*>(storageSym);
        outPayload.reg               = codeGen.runtimeStorageAddressReg(valueRef);
        outPayload.setIsAddress();
        if (!outPayload.typeRef.isValid())
            outPayload.typeRef = targetTypeRef;

        return true;
    }

    void emitAggregateElementStore(CodeGen& codeGen, MicroReg dstElementReg, const CodeGenNodePayload& elementPayload, TypeRef sourceTypeRef, TypeRef targetTypeRef, uint32_t elementSize)
    {
        const TypeInfo& targetType = codeGen.typeMgr().get(targetTypeRef).unwrapAliasEnumTypeOrSelf(codeGen.ctx());
        if (targetType.isSimd())
        {
            MicroReg valueReg = elementPayload.reg;
            if (elementPayload.isAddress())
            {
                valueReg = codeGen.nextVirtualFloatRegister();
                codeGen.builder().emitLoadVecRegMem(valueReg, elementPayload.reg, 0, microOpBitsFromChunkSize(elementSize));
            }

            codeGen.builder().emitStoreVecMemReg(dstElementReg, 0, valueReg, microOpBitsFromChunkSize(elementSize));
            return;
        }

        const MicroOpBits scalarStoreBits = CodeGenTypeHelpers::scalarStoreBits(codeGen.typeMgr().get(targetTypeRef), codeGen.ctx());
        if (scalarStoreBits != MicroOpBits::Zero)
        {
            const MicroReg valueReg = CodeGenMemoryHelpers::materializeScalarPayloadForStore(codeGen, elementPayload, sourceTypeRef, targetTypeRef);
            codeGen.builder().emitLoadMemReg(dstElementReg, 0, valueReg, scalarStoreBits);
            return;
        }

        const MicroOpBits storeBits = CodeGenTypeHelpers::bitsFromStorageSize(elementSize);
        if (elementPayload.isAddress() || storeBits == MicroOpBits::Zero)
        {
            CodeGenMemoryHelpers::emitMemCopy(codeGen, dstElementReg, elementPayload.reg, elementSize);
            return;
        }

        codeGen.builder().emitLoadMemReg(dstElementReg, 0, elementPayload.reg, storeBits);
    }

    TypeRef resolvedLiteralStorageTypeRef(CodeGen& codeGen, AstNodeRef nodeRef)
    {
        if (const SymbolVariable* storageSym = codeGen.runtimeStorageSymbol(nodeRef); storageSym != nullptr)
        {
            const TypeRef runtimeStorageTypeRef = storageSym->typeRef();
            if (runtimeStorageTypeRef.isValid())
            {
                const TypeInfo& runtimeStorageType = codeGen.typeMgr().get(runtimeStorageTypeRef);
                if (runtimeStorageType.isStructOrArray())
                    return runtimeStorageTypeRef;
            }
        }

        const SemaNodeView storedView    = codeGen.sema().viewStored(nodeRef, SemaNodeViewPartE::Type);
        const TypeRef      storedTypeRef = storedView.typeRef();
        if (storedTypeRef.isValid())
        {
            const TypeInfo& storedType = *storedView.type();
            if (storedType.isStructOrArray())
                return storedTypeRef;
        }

        const SemaNodeView currentView    = codeGen.viewType(nodeRef);
        const TypeRef      currentTypeRef = currentView.typeRef();
        if (currentTypeRef.isValid())
        {
            const TypeInfo& currentType = *currentView.type();
            if (currentType.isStructOrArray() || currentType.isAggregate())
                return currentTypeRef;
        }

        if (storedTypeRef.isValid())
            return storedTypeRef;

        return currentTypeRef;
    }

    // Whether a slice constant's descriptor sits in a constant segment that relocates its data
    // pointer, so the elements it views are runtime data already.
    bool hasRelocatedSliceDescriptor(CodeGen& codeGen, const ConstantValue& cst)
    {
        const DataSegmentRef descriptorRef = cst.dataSegmentRef();
        if (!descriptorRef.isValid())
            return false;

        DataSegmentRelocation relocation;
        return codeGen.cstMgr().shardDataSegment(descriptorRef.shardIndex).findRelocation(relocation, descriptorRef.offset + offsetof(Runtime::Slice<std::byte>, ptr), DataSegmentRelocationKind::DataSegmentOffset);
    }

    ConstantRef materializeBorrowedStorageConstant(CodeGen& codeGen, ConstantRef cstRef, TypeRef typeRef)
    {
        if (typeRef.isInvalid())
            return ConstantRef::invalid();

        const TypeInfo& typeInfo       = codeGen.typeMgr().get(typeRef);
        TypeRef         storageTypeRef = typeInfo.isAlias() ? typeInfo.unwrap(codeGen.ctx(), typeRef, TypeExpandE::Alias) : typeRef;
        if (storageTypeRef.isInvalid())
            storageTypeRef = typeRef;
        if (cstRef.isValid())
            storageTypeRef = SemaHelpers::deduceConcretizedAggregateLiteralType(codeGen.sema(), storageTypeRef, cstRef);

        const TypeInfo& storageType = storageTypeRef == typeRef ? typeInfo : codeGen.typeMgr().get(storageTypeRef);
        if (!storageType.isStruct() && !storageType.isArray() && !storageType.isAggregateStruct() && !storageType.isAggregateArray() && !storageType.isSimd())
            return ConstantRef::invalid();

        const uint64_t storageSize = storageType.sizeOf(codeGen.ctx());
        SWC_ASSERT(storageSize <= std::numeric_limits<uint32_t>::max());

        SmallVector<std::byte> storageBytes;
        storageBytes.resize(storageSize);
        if (storageSize)
            SWC_INTERNAL_CHECK(ConstantLower::lowerToBytes(codeGen.sema(), std::span{storageBytes.data(), storageBytes.size()}, cstRef, storageType) == Result::Continue);

        return CodeGenConstantHelpers::materializeStaticPayloadConstant(codeGen, storageTypeRef, std::span{storageBytes.data(), storageBytes.size()});
    }

    Result emitConstantToPayload(CodeGen& codeGen, CodeGenNodePayload& payload, ConstantRef cstRef, const ConstantValue& cst, TypeRef targetTypeRef, AstNodeRef storageNodeRef = AstNodeRef::invalid())
    {
        MicroBuilder& builder = codeGen.builder();

        switch (cst.kind())
        {
            case ConstantKind::Bool:
            {
                builder.emitLoadRegImm(payload.reg, ApInt(cst.getBool() ? 1 : 0, 64), MicroOpBits::B64);
                payload.setIsValue();
                return Result::Continue;
            }

            case ConstantKind::Char:
            {
                builder.emitLoadRegImm(payload.reg, ApInt(cst.getChar(), 64), MicroOpBits::B64);
                payload.setIsValue();
                return Result::Continue;
            }

            case ConstantKind::Rune:
            {
                builder.emitLoadRegImm(payload.reg, ApInt(cst.getRune(), 64), MicroOpBits::B64);
                payload.setIsValue();
                return Result::Continue;
            }

            case ConstantKind::Int:
            {
                const ApsInt& val = cst.getInt();
                SWC_ASSERT(val.fits64());
                builder.emitLoadRegImm(payload.reg, ApInt(static_cast<uint64_t>(val.asI64()), 64), MicroOpBits::B64);
                payload.setIsValue();
                return Result::Continue;
            }

            case ConstantKind::Float:
            {
                if (!CodeGenFloatConstant::emit(codeGen, builder, payload, cst.getFloat()))
                    SWC_UNREACHABLE();
                return Result::Continue;
            }

            case ConstantKind::String:
            {
                const std::string_view value               = cst.getString();
                const ConstantRef      runtimeStringCstRef = CodeGenConstantHelpers::materializeRuntimeStringConstant(codeGen, codeGen.typeMgr().typeString(), value);
                SWC_ASSERT(runtimeStringCstRef.isValid());

                const ConstantValue& runtimeStringCst = codeGen.cstMgr().get(runtimeStringCstRef);
                builder.emitLoadRegPtrReloc(payload.reg, reinterpret_cast<uint64_t>(runtimeStringCst.getStruct().data()), runtimeStringCstRef);
                payload.setIsValue();
                return Result::Continue;
            }

            case ConstantKind::ValuePointer:
            case ConstantKind::BlockPointer:
            {
                const uint64_t pointer = cst.kind() == ConstantKind::ValuePointer ? cst.getValuePointer() : cst.getBlockPointer();
                if (pointer && cst.isCompilerRunPointer() && codeGen.isNativeBuild() && codeGen.compiler().nativeBackendStarted() &&
                    codeGen.ctx().cmdLine().testNative && codeGen.ctx().cmdLine().output &&
                    SemaRuntime::isRuntimeArtifactFunction(codeGen.compiler(), codeGen.function()))
                {
                    DataSegmentRef segmentRef;
                    if (!codeGen.cstMgr().resolveConstantDataSegmentRef(segmentRef, cstRef, reinterpret_cast<const void*>(pointer)))
                        return SemaError::raise(codeGen.sema(), DiagnosticId::sema_err_constant_storage_not_static, codeGenErrorNodeRef(codeGen));
                }

                CodeGenPointerConstant::emitPointerConstant(codeGen, payload.reg, pointer, cstRef);
                payload.setIsValue();
                return Result::Continue;
            }

            case ConstantKind::Null:
            {
                if (targetTypeRef.isValid())
                {
                    const TypeInfo& targetType = codeGen.typeMgr().get(targetTypeRef);
                    const uint64_t  sizeOfType = targetType.sizeOf(codeGen.ctx());
                    if (sizeOfType > sizeof(uint64_t))
                    {
                        SWC_ASSERT(sizeOfType <= std::numeric_limits<uint32_t>::max());
                        SmallVector<std::byte> typedNullBytes;
                        typedNullBytes.resize(sizeOfType);
                        SWC_RESULT(ConstantLower::lowerToBytes(codeGen.sema(), std::span{typedNullBytes.data(), typedNullBytes.size()}, cstRef, targetType));

                        const ConstantRef    typedNullCstRef = CodeGenConstantHelpers::materializeStaticPayloadConstant(codeGen, targetTypeRef, std::span{typedNullBytes.data(), typedNullBytes.size()});
                        const ConstantValue& typedNullCst    = codeGen.cstMgr().get(typedNullCstRef);
                        builder.emitLoadRegPtrReloc(payload.reg, reinterpret_cast<uint64_t>(typedNullCst.getStruct().data()), typedNullCstRef);
                        payload.setIsValue();
                        return Result::Continue;
                    }
                }

                builder.emitLoadRegImm(payload.reg, ApInt(0, 64), MicroOpBits::B64);
                payload.setIsValue();
                return Result::Continue;
            }

            case ConstantKind::TypeValue:
            {
                ConstantRef typeInfoCstRef = ConstantRef::invalid();
                SWC_RESULT(codeGen.cstMgr().makeTypeInfo(codeGen.sema(), typeInfoCstRef, cst.getTypeValue(), codeGen.curNodeRef()));
                SWC_ASSERT(typeInfoCstRef.isValid());

                const ConstantValue& typeInfoCst = codeGen.cstMgr().get(typeInfoCstRef);
                SWC_ASSERT(typeInfoCst.isValuePointer());

                builder.emitLoadRegPtrReloc(payload.reg, typeInfoCst.getValuePointer(), typeInfoCstRef);
                payload.typeRef = codeGen.typeMgr().typeTypeInfo();
                payload.setIsValue();
                return Result::Continue;
            }

            case ConstantKind::EnumValue:
            {
                TypeRef storageTypeRef = targetTypeRef;
                if (storageTypeRef.isValid())
                    storageTypeRef = codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), storageTypeRef).typeRef();

                return emitConstantToPayload(codeGen, payload, cst.getEnumValue(), codeGen.cstMgr().get(cst.getEnumValue()), storageTypeRef);
            }

            case ConstantKind::Struct:
            {
                bool handled = false;
                SWC_RESULT(tryEmitRuntimeStorageConstant(codeGen, payload, storageNodeRef, cstRef, cst.typeRef(), handled));
                if (handled)
                    return Result::Continue;

                ConstantRef safeCstRef = CodeGenConstantHelpers::ensureStaticPayloadConstant(codeGen, cstRef, cst.typeRef());
                if (safeCstRef.isInvalid())
                    safeCstRef = materializeBorrowedStorageConstant(codeGen, cstRef, cst.typeRef());
                if (safeCstRef.isInvalid())
                    return SemaError::raise(codeGen.sema(), DiagnosticId::sema_err_constant_storage_not_static, codeGenErrorNodeRef(codeGen));

                const ConstantValue&             safeCst     = codeGen.cstMgr().get(safeCstRef);
                const std::span<const std::byte> structBytes = safeCst.getStruct();
                if (targetTypeRef.isValid())
                {
                    const TypeInfo& targetType = codeGen.typeMgr().get(targetTypeRef);
                    if (targetType.isReference())
                    {
                        builder.emitLoadRegPtrReloc(payload.reg, reinterpret_cast<uint64_t>(structBytes.data()), safeCstRef);
                        payload.setIsValue();
                        return Result::Continue;
                    }
                }

                const uint64_t storageSize = cst.type(codeGen.ctx()).sizeOf(codeGen.ctx());
                SWC_ASSERT(structBytes.size() == storageSize);
                builder.emitLoadRegPtrReloc(payload.reg, reinterpret_cast<uint64_t>(structBytes.data()), safeCstRef);
                payload.setIsAddress();
                return Result::Continue;
            }

            case ConstantKind::Array:
            {
                bool handled = false;
                SWC_RESULT(tryEmitRuntimeStorageConstant(codeGen, payload, storageNodeRef, cstRef, cst.typeRef(), handled));
                if (handled)
                    return Result::Continue;

                const std::span<const std::byte> arrayBytes = cst.getArray();
                if (targetTypeRef.isValid())
                {
                    const TypeInfo& targetType = codeGen.typeMgr().get(targetTypeRef);
                    if (targetType.isString())
                    {
                        const ConstantRef runtimeStringCstRef = CodeGenConstantHelpers::materializeRuntimeBufferConstant(codeGen, targetTypeRef, arrayBytes.data(), arrayBytes.size());
                        SWC_ASSERT(runtimeStringCstRef.isValid());

                        const ConstantValue& runtimeStringCst = codeGen.cstMgr().get(runtimeStringCstRef);
                        builder.emitLoadRegPtrReloc(payload.reg, reinterpret_cast<uint64_t>(runtimeStringCst.getStruct().data()), runtimeStringCstRef);
                        payload.setIsValue();
                        return Result::Continue;
                    }

                    if (targetType.isSlice())
                    {
                        const TypeInfo&   elementType     = codeGen.typeMgr().get(targetType.payloadTypeRef());
                        const TypeInfo&   sourceArrayType = cst.type(codeGen.ctx());
                        const ConstantRef safeArrayCstRef = CodeGenConstantHelpers::ensureStaticPayloadConstant(codeGen, cstRef, cst.typeRef());
                        if (safeArrayCstRef.isInvalid())
                            return raiseConstantMaterializationError(codeGen, "cannot materialize an array constant payload");

                        const ConstantValue& safeArrayCst       = codeGen.cstMgr().get(safeArrayCstRef);
                        const ConstantRef    runtimeSliceCstRef = CodeGenConstantHelpers::materializeRuntimeBufferConstant(codeGen, targetTypeRef, safeArrayCst.getArray().data(), sourceArrayType.sliceCountFromArrayCast(codeGen.ctx(), elementType));
                        SWC_ASSERT(runtimeSliceCstRef.isValid());

                        const ConstantValue& runtimeSliceCst = codeGen.cstMgr().get(runtimeSliceCstRef);
                        builder.emitLoadRegPtrReloc(payload.reg, reinterpret_cast<uint64_t>(runtimeSliceCst.getStruct().data()), runtimeSliceCstRef);
                        payload.setIsValue();
                        return Result::Continue;
                    }
                }

                ConstantRef safeCstRef = CodeGenConstantHelpers::ensureStaticPayloadConstant(codeGen, cstRef, cst.typeRef());
                if (safeCstRef.isInvalid())
                    safeCstRef = materializeBorrowedStorageConstant(codeGen, cstRef, cst.typeRef());
                if (safeCstRef.isInvalid())
                    return raiseConstantMaterializationError(codeGen, "cannot materialize an array constant payload");

                const ConstantValue& safeCst = codeGen.cstMgr().get(safeCstRef);

                const uint64_t storageSize = cst.type(codeGen.ctx()).sizeOf(codeGen.ctx());
                SWC_ASSERT(safeCst.getArray().size() == storageSize);
                builder.emitLoadRegPtrReloc(payload.reg, reinterpret_cast<uint64_t>(safeCst.getArray().data()), safeCstRef);
                payload.setIsAddress();
                return Result::Continue;
            }

            case ConstantKind::Slice:
            {
                const std::span<const std::byte> sliceBytes = cst.getSlice();
                const TypeInfo&                  sliceType  = cst.type(codeGen.ctx());
                SWC_ASSERT(sliceType.isSlice());
                const uint64_t elementCount = cst.getSliceCount();

                // Relocated descriptors already view runtime data, such as reflected field
                // or slot tables. Preserve their element addresses: reflected structs
                // locate their own slots by address.
                const void* targetPtr = sliceBytes.data();
                if (!sliceBytes.empty() && !hasRelocatedSliceDescriptor(codeGen, cst))
                {
                    const ConstantRef safeArrayCstRef = CodeGenConstantHelpers::materializeStaticArrayBufferConstant(codeGen, sliceType.payloadTypeRef(), sliceBytes, elementCount);
                    if (safeArrayCstRef.isInvalid())
                        return raiseConstantMaterializationError(codeGen, "cannot materialize a slice constant payload");

                    targetPtr = codeGen.cstMgr().get(safeArrayCstRef).getArray().data();
                }

                const ConstantRef runtimeSliceCstRef = CodeGenConstantHelpers::materializeRuntimeBufferConstant(codeGen, cst.typeRef(), targetPtr, elementCount);
                SWC_ASSERT(runtimeSliceCstRef.isValid());

                const ConstantValue& runtimeSliceCst = codeGen.cstMgr().get(runtimeSliceCstRef);
                builder.emitLoadRegPtrReloc(payload.reg, reinterpret_cast<uint64_t>(runtimeSliceCst.getStruct().data()), runtimeSliceCstRef);
                payload.setIsValue();
                return Result::Continue;
            }

            case ConstantKind::AggregateStruct:
            case ConstantKind::AggregateArray:
            {
                bool handled = false;
                SWC_RESULT(tryEmitRuntimeStorageConstant(codeGen, payload, storageNodeRef, cstRef, targetTypeRef, handled));
                if (handled)
                    return Result::Continue;

                const ConstantRef storageCstRef = materializeBorrowedStorageConstant(codeGen, cstRef, targetTypeRef);
                if (storageCstRef.isInvalid())
                    return raiseConstantMaterializationError(codeGen, "cannot materialize an aggregate constant payload");

                const ConstantValue& storageCst = codeGen.cstMgr().get(storageCstRef);

                if (storageCst.isArray())
                {
                    const std::span<const std::byte> storageBytes = storageCst.getArray();
                    if (storageBytes.empty())
                        builder.emitLoadRegImm(payload.reg, ApInt(0, 64), MicroOpBits::B64);
                    else
                        builder.emitLoadRegPtrReloc(payload.reg, reinterpret_cast<uint64_t>(storageBytes.data()), storageCstRef);
                    payload.setIsAddress();
                    return Result::Continue;
                }

                SWC_ASSERT(storageCst.isStruct());
                const std::span<const std::byte> storageBytes = storageCst.getStruct();
                if (storageBytes.empty())
                    builder.emitLoadRegImm(payload.reg, ApInt(0, 64), MicroOpBits::B64);
                else
                    builder.emitLoadRegPtrReloc(payload.reg, reinterpret_cast<uint64_t>(storageBytes.data()), storageCstRef);
                payload.setIsAddress();
                return Result::Continue;
            }

            default:
                SWC_UNREACHABLE();
        }
    }

    Result resolveConstantAggregateElementPayload(CodeGenNodePayload& outPayload, CodeGen& codeGen, AstNodeRef valueRef, TypeRef targetTypeRef)
    {
        const SemaNodeView valueView = codeGen.viewTypeConstant(valueRef);
        if (!valueView.cstRef().isValid())
            SWC_INTERNAL_CHECK(false);

        outPayload         = {};
        outPayload.reg     = codeGen.nextVirtualRegisterForType(targetTypeRef);
        outPayload.typeRef = targetTypeRef;
        outPayload.setIsValue();
        return emitConstantToPayload(codeGen, outPayload, valueView.cstRef(), *valueView.cst(), targetTypeRef);
    }

    Result resolveAggregateElementPayload(CodeGenNodePayload& outPayload, CodeGen& codeGen, AstNodeRef valueRef, TypeRef targetTypeRef)
    {
        if (tryResolveExistingAggregateElementPayload(outPayload, codeGen, valueRef, targetTypeRef))
            return Result::Continue;

        return resolveConstantAggregateElementPayload(outPayload, codeGen, valueRef, targetTypeRef);
    }

    // 'taggedCaseRef' is the case a tagged union literal writes into its tag before its payload.
    Result emitAggregateLiteralLayout(CodeGen& codeGen, AstNodeRef nodeRef, std::span<const AggregateElementLayout> layout, TypeRef aggregateTypeRef, ConstantRef taggedCaseRef = ConstantRef::invalid())
    {
        const TypeInfo& storageType = codeGen.typeMgr().get(aggregateTypeRef);

        // Build variable initializers and whole-function-body literals directly in their
        // destination, avoiding later copies, moves and cleanup. Sema already assigns
        // return-statement storage; these destinations are only known during lowering.
        MicroReg        dstBaseReg     = MicroReg::invalid();
        SymbolVariable* destinationSym = nullptr;
        bool            buildsInPlace  = true;
        if (!CodeGenFunctionHelpers::tryUseDirectVarInitStorage(codeGen, nodeRef, aggregateTypeRef, dstBaseReg, destinationSym) &&
            !CodeGenFunctionHelpers::tryUseShortBodyReturnStorage(codeGen, nodeRef, aggregateTypeRef, dstBaseReg))
        {
            buildsInPlace = false;
            dstBaseReg    = codeGen.runtimeStorageAddressReg(nodeRef);
        }

        const SymbolVariable* storageSym = buildsInPlace ? destinationSym : codeGen.runtimeStorageSymbol(nodeRef);

        // Frame stores already benefit from dead-store elimination. A short
        // function body can use the caller's slot without a storage symbol.
        const bool usesCallerSlot = !codeGen.frame().hasCurrentInlineContext() &&
                                    (storageSym ? CodeGenFunctionHelpers::usesCallerReturnStorage(codeGen, *storageSym) : buildsInPlace);
        if (storageType.isStructOrArray() && !(usesCallerSlot && literalOverwritesZeroDefault(codeGen, storageType, layout)))
            SWC_RESULT(CodeGenFunctionHelpers::emitTypeDefaultValue(codeGen, aggregateTypeRef, dstBaseReg));

        if (taggedCaseRef.isValid())
        {
            const SymbolStruct* tagged  = SemaTagged::unionOf(codeGen.ctx(), aggregateTypeRef);
            const MicroOpBits   tagBits = CodeGenTypeHelpers::bitsFromStorageSize(tagged->taggedTagSize(codeGen.ctx()));
            codeGen.builder().emitLoadMemImm(dstBaseReg, 0, ApInt(SemaTagged::valueBits(codeGen.ctx(), taggedCaseRef), 64), tagBits);
        }

        // The literal owns its destructor even when every field is scalar or copied from
        // an existing value; ownership does not require adopting another temporary.
        const bool canDropFields = codeGen.hasLifecycle(aggregateTypeRef, CodeGen::LifecycleKind::Drop);
        bool       ownsValue     = canDropFields;
        for (const AggregateElementLayout& entry : layout)
        {
            CodeGenNodePayload elementPayload;
            SWC_RESULT(resolveAggregateElementPayload(elementPayload, codeGen, entry.valueRef, entry.typeRef));

            const uint64_t elementSize = codeGen.typeMgr().get(entry.typeRef).sizeOf(codeGen.ctx());
            if (!elementSize)
                continue;

            SWC_ASSERT(elementSize <= std::numeric_limits<uint32_t>::max());
            const MicroReg dstElementReg = codeGen.offsetAddressReg(dstBaseReg, entry.offset, false);
            const TypeRef  sourceTypeRef = elementPayload.effectiveTypeRef(entry.typeRef);
            emitAggregateElementStore(codeGen, dstElementReg, elementPayload, sourceTypeRef, entry.typeRef, static_cast<uint32_t>(elementSize));

            // A field adopts owned call results, including inline calls without a pending
            // temporary drop. A projection or a borrowed branch leaves its owner in place.
            //
            // Nested literals also move out of their own storage, even when no field owns
            // resources. Their post-move hook must repair pointers into that old storage.
            const AstNodeRef sourceRef            = codeGen.resolvedNodeRef(entry.valueRef);
            const bool       sourceBorrowsStorage = sourceRef.isValid() && SemaHelpers::expressionBorrowsStorage(codeGen.sema(), sourceRef);
            const bool       adoptsTemporary      = canDropFields && !sourceBorrowsStorage && elementPayload.runtimeStorageSym && codeGen.hasTemporaryDrop(*elementPayload.runtimeStorageSym);
            const bool       adoptsCall           = elementPayload.isAddress() && !codeGen.viewConstant(entry.valueRef).hasConstant() && CodeGenFunctionHelpers::isOwnedCallResult(codeGen, entry.valueRef);
            const bool       adoptsLiteral        = elementPayload.isAddress() && CodeGenFunctionHelpers::isFreshAggregateLiteral(codeGen, entry.valueRef);

            if (elementPayload.ownsValue || adoptsTemporary || adoptsCall || adoptsLiteral)
            {
                ownsValue = true;
                if (codeGen.hasLifecycle(entry.typeRef, CodeGen::LifecycleKind::PostMove))
                    SWC_RESULT(codeGen.emitLifecycle(entry.typeRef, CodeGen::LifecycleKind::PostMove, dstElementReg));
                if (elementPayload.runtimeStorageSym)
                    codeGen.cancelTemporaryDrop(*elementPayload.runtimeStorageSym);

                continue;
            }

            if (sourceBorrowsStorage && codeGen.hasLifecycle(entry.typeRef, CodeGen::LifecycleKind::PostCopy))
                SWC_RESULT(codeGen.emitLifecycle(entry.typeRef, CodeGen::LifecycleKind::PostCopy, dstElementReg));
        }

        SWC_RESULT(CodeGenMemoryHelpers::emitDynamicIdentity(codeGen, aggregateTypeRef, dstBaseReg));

        CodeGenNodePayload& nodePayload = codeGen.setPayloadAddressReg(nodeRef, dstBaseReg, aggregateTypeRef);
        nodePayload.ownsValue           = ownsValue;
        if (buildsInPlace)
        {
            nodePayload.setRuntimeStorageSymbol(destinationSym);
            return Result::Continue;
        }

        // Only a compiler temporary is dropped with its statement. The caller's return slot
        // belongs to the caller, who drops the value it receives.
        const bool isTemporary = storageSym->hasExtraFlag(SymbolVariableFlagsE::RuntimeStorage) && !storageSym->hasExtraFlag(SymbolVariableFlagsE::RetVal);
        if (ownsValue && isTemporary && codeGen.hasLifecycle(aggregateTypeRef, CodeGen::LifecycleKind::Drop))
            codeGen.registerTemporaryDrop(nodeRef, aggregateTypeRef, *storageSym);

        return Result::Continue;
    }

    Result emitAggregateLiteralPayload(CodeGen& codeGen, AstNodeRef nodeRef, std::span<const AstNodeRef> elementRefs, TypeRef aggregateTypeRef)
    {
        SmallVector<AggregateElementLayout> layout;
        uint32_t                            totalSize = 0;

        const bool hasLayout = computeLiteralLayout(codeGen, aggregateTypeRef, elementRefs, layout, totalSize);
        SWC_INTERNAL_CHECK(hasLayout);
        SWC_INTERNAL_CHECK(totalSize == codeGen.typeMgr().get(aggregateTypeRef).sizeOf(codeGen.ctx()));

        return emitAggregateLiteralLayout(codeGen, nodeRef, layout.span(), aggregateTypeRef);
    }

    bool resolveRuntimeArrayFillLayout(uint32_t& outElementSize, uint32_t& outElementCount, CodeGen& codeGen, TypeRef arrayTypeRef, TypeRef elementTypeRef)
    {
        outElementSize  = 0;
        outElementCount = 0;
        if (!arrayTypeRef.isValid() || !elementTypeRef.isValid())
            return false;

        const TypeInfo& arrayType = codeGen.typeMgr().get(arrayTypeRef);
        if (!arrayType.isArray())
            return false;

        const uint64_t elementSize = codeGen.typeMgr().get(elementTypeRef).sizeOf(codeGen.ctx());
        const uint64_t totalSize   = arrayType.sizeOf(codeGen.ctx());
        if (!elementSize || !totalSize)
            return false;
        if (totalSize % elementSize)
            return false;

        const uint64_t elementCount = totalSize / elementSize;
        SWC_ASSERT(elementSize <= std::numeric_limits<uint32_t>::max());
        SWC_ASSERT(elementCount <= std::numeric_limits<uint32_t>::max());
        outElementSize  = static_cast<uint32_t>(elementSize);
        outElementCount = static_cast<uint32_t>(elementCount);
        return true;
    }

    Result tryEmitRuntimeArrayFill(CodeGen& codeGen, AstNodeRef nodeRef, const CodeGenNodePayload& payload, TypeRef targetTypeRef, bool& outHandled)
    {
        outHandled = false;
        if (!payload.hasRuntimeArrayFill() || payload.runtimeStorageSym == nullptr)
            return Result::Continue;

        uint32_t elementSize  = 0;
        uint32_t elementCount = 0;
        if (!resolveRuntimeArrayFillLayout(elementSize, elementCount, codeGen, targetTypeRef, payload.runtimeArrayFillTypeRef))
            return Result::Continue;

        CodeGenNodePayload fillPayload;
        fillPayload.reg = payload.reg;
        SWC_RESULT(emitConstantToPayload(codeGen, fillPayload, payload.runtimeArrayFillCstRef, codeGen.cstMgr().get(payload.runtimeArrayFillCstRef), payload.runtimeArrayFillTypeRef));

        const MicroReg dstReg = codeGen.runtimeStorageAddressReg(nodeRef);
        if (fillPayload.isValue() && (elementSize == 1 || elementSize == 2 || elementSize == 4 || elementSize == 8))
            CodeGenMemoryHelpers::emitMemFill(codeGen, dstReg, fillPayload.reg, elementSize, elementCount);
        else
            CodeGenMemoryHelpers::emitMemRepeatCopy(codeGen, dstReg, fillPayload.reg, elementSize, elementCount);

        codeGen.setPayloadAddressReg(nodeRef, dstReg, targetTypeRef);
        outHandled = true;
        return Result::Continue;
    }

    Result emitCompoundLiteral(CodeGen& codeGen, SpanRef childrenRef)
    {
        SmallVector<AstNodeRef> elementRefs;
        AstNode::collectChildren(elementRefs, codeGen.ast(), childrenRef);

        const TypeRef aggregateTypeRef = resolvedLiteralStorageTypeRef(codeGen, codeGen.curNodeRef());
        return emitAggregateLiteralPayload(codeGen, codeGen.curNodeRef(), elementRefs.span(), aggregateTypeRef);
    }
}

Result CodeGen::emitConstant(AstNodeRef nodeRef)
{
    const CodeGenNodePayload* existingPayload = safePayload(nodeRef);
    if (existingPayload && existingPayload->reg.isValid())
        return Result::Continue;

    SemaNodeView view = viewTypeConstant(nodeRef);
    if (view.cstRef().isInvalid() && keepsFoldedConstant(nodeRef))
        view = sema().viewStored(nodeRef, SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
    if (view.cstRef().isInvalid())
        return Result::Continue;

    const ConstantValue& cst     = *view.cst();
    CodeGenNodePayload&  payload = setPayload(nodeRef, view.typeRef());
    bool                 handled = false;
    SWC_RESULT(tryEmitRuntimeArrayFill(*this, nodeRef, payload, view.typeRef(), handled));
    if (handled)
        return Result::SkipChildren;

    SWC_RESULT(emitConstantToPayload(*this, payload, view.cstRef(), cst, view.typeRef(), nodeRef));
    return Result::SkipChildren;
}

Result AstNullLiteral::codeGenPostNode(CodeGen& codeGen)
{
    const CodeGenNodePayload* existingPayload = codeGen.safePayload(codeGen.curNodeRef());
    if (existingPayload && existingPayload->reg.isValid())
        return Result::Continue;

    const SemaNodeView targetView    = codeGen.curViewType();
    const TypeRef      targetTypeRef = targetView.typeRef();
    if (targetTypeRef.isValid())
    {
        const TypeInfo& targetType = *targetView.type();
        const uint64_t  sizeOfType = targetType.sizeOf(codeGen.ctx());
        if (sizeOfType > sizeof(uint64_t))
        {
            SWC_ASSERT(sizeOfType <= std::numeric_limits<uint32_t>::max());

            // ABI-direct address-backed values still need a typed zero storage, not a raw null pointer.
            SmallVector<std::byte> typedNullBytes;
            typedNullBytes.resize(sizeOfType);
            SWC_RESULT(ConstantLower::lowerToBytes(codeGen.sema(), std::span{typedNullBytes.data(), typedNullBytes.size()}, codeGen.cstMgr().cstNull(), targetType));

            const ConstantRef         typedNullCstRef = CodeGenConstantHelpers::materializeStaticPayloadConstant(codeGen, targetTypeRef, std::span{typedNullBytes.data(), typedNullBytes.size()});
            const ConstantValue&      typedNullCst    = codeGen.cstMgr().get(typedNullCstRef);
            const CodeGenNodePayload& payload         = codeGen.setPayloadValue(codeGen.curNodeRef(), targetTypeRef);
            codeGen.builder().emitLoadRegPtrReloc(payload.reg, reinterpret_cast<uint64_t>(typedNullCst.getStruct().data()), typedNullCstRef);
            return Result::Continue;
        }
    }

    const CodeGenNodePayload& payload = codeGen.setPayloadValue(codeGen.curNodeRef(), targetTypeRef);
    codeGen.builder().emitLoadRegImm(payload.reg, ApInt(0, 64), MicroOpBits::B64);
    return Result::Continue;
}

Result AstInitializerExpr::codeGenPostNode(CodeGen& codeGen) const
{
    CodeGenNodePayload& payload   = codeGen.inheritPayload(codeGen.curNodeRef(), nodeExprRef, codeGen.transparentPayloadTypeRef());
    const SemaNodeView  view      = codeGen.curViewType();
    const SemaNodeView  childView = codeGen.viewType(nodeExprRef);
    if (view.type() && view.type()->isReference() && payload.isAddress() && childView.type() && !childView.type()->isReference())
        payload.setIsValue();
    return Result::Continue;
}

Result AstArrayLiteral::codeGenPostNode(CodeGen& codeGen) const
{
    return emitCompoundLiteral(codeGen, spanChildrenRef);
}

Result AstStructLiteral::codeGenPostNode(CodeGen& codeGen) const
{
    return emitCompoundLiteral(codeGen, spanChildrenRef);
}

// A runtime case literal is a one-element aggregate: the tag, then the payload at its offset.
Result AstTaggedUnionLiteral::codeGenPostNode(CodeGen& codeGen) const
{
    const SymbolStruct* tagged = SemaTagged::unionOf(codeGen.ctx(), unionTypeRef);
    SWC_ASSERT(tagged != nullptr);

    const SymbolVariable* member = tagged->taggedCaseMember(tagCstRef);
    SWC_ASSERT(member != nullptr && nodePayloadRef.isValid());

    const AggregateElementLayout payloadLayout{.valueRef = nodePayloadRef, .typeRef = member->typeRef(), .offset = member->offset()};
    return emitAggregateLiteralLayout(codeGen, codeGen.curNodeRef(), {&payloadLayout, 1}, unionTypeRef, tagCstRef);
}

Result AstStructInitializerList::codeGenPostNode(CodeGen& codeGen) const
{
    SmallVector<AstNodeRef> elementRefs;
    codeGen.ast().appendNodes(elementRefs, spanArgsRef);

    const TypeRef aggregateTypeRef = resolvedLiteralStorageTypeRef(codeGen, codeGen.curNodeRef());
    return emitAggregateLiteralPayload(codeGen, codeGen.curNodeRef(), elementRefs.span(), aggregateTypeRef);
}

SWC_END_NAMESPACE();
