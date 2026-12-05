#include "pch.h"
#include "Compiler/CodeGen/Core/CodeGenMemoryHelpers.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroOptimizationLimits.h"
#include "Compiler/CodeGen/Core/CodeGen.h"
#include "Compiler/CodeGen/Core/CodeGenArrayTraversal.h"
#include "Compiler/CodeGen/Core/CodeGenCallHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenCompareHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenConstantHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenIntegerConversion.h"
#include "Compiler/CodeGen/Core/CodeGenTypeHelpers.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Main/CompilerInstance.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    Result emitDynamicIdentityRec(CodeGen& codeGen, const TypeInfo& originalType, MicroReg dstReg, bool initializeUsingSlots)
    {
        // The caller has established dynamic storage; array elements retain that property.
        const TypeInfo& type    = originalType.unwrapAliasEnumTypeOrSelf(codeGen.ctx());
        MicroBuilder&   builder = codeGen.builder();
        if (type.isArray())
            return CodeGenArrayTraversal::emit(codeGen, dstReg, type, [&](const TypeInfo& elementType, MicroReg elementReg) {
                return emitDynamicIdentityRec(codeGen, elementType, elementReg, true);
            });

        const SymbolStruct& symStruct = type.payloadSymStruct();
        if (initializeUsingSlots && symStruct.isDynamic())
        {
            MicroReg typeReg = MicroReg::invalid();
            SWC_RESULT(CodeGenConstantHelpers::loadTypeInfoConstantReg(typeReg, codeGen, type.typeRef()));
            const MicroReg descriptorReg = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegMem(descriptorReg, typeReg, offsetof(Runtime::TypeInfoStruct, dynamicSlots.ptr), MicroOpBits::B64);
            for (const uint32_t offset : symStruct.dynamicSlotOffsets())
            {
                builder.emitLoadMemReg(dstReg, offset, descriptorReg, MicroOpBits::B64);
                builder.emitOpBinaryRegImm(descriptorReg, ApInt(sizeof(Runtime::DynamicStructInfo), 64), MicroOp::Add, MicroOpBits::B64);
            }
        }
        for (const SymbolVariable* field : symStruct.fields())
        {
            const TypeInfo& fieldType = codeGen.typeMgr().get(field->typeRef());
            if (!SymbolStruct::typeHasDynamicStorage(codeGen.ctx(), fieldType))
                continue;
            const MicroReg fieldReg = codeGen.offsetAddressReg(dstReg, field->offset());
            // A by-value 'using' subobject keeps the enclosing identity. Ordinary
            // members and array elements start independent complete objects.
            SWC_RESULT(emitDynamicIdentityRec(codeGen, fieldType, fieldReg, !field->isUsingField()));
        }
        return Result::Continue;
    }

    uint32_t getUnrollMemLimit(const Runtime::BuildCfgBackend& buildCfg)
    {
        return MicroOptimizationLimits::configured(buildCfg.optimizer.unroll.memoryBytes, MicroOptimizationLimits::Memory::K_DEFAULT_UNROLL_MEM_LIMIT);
    }

    void emitMemCopyChunk(MicroBuilder& builder, MicroReg dstReg, MicroReg srcReg, uint64_t offset, uint32_t chunkSize, MicroReg tmpIntReg, MicroReg tmpFloatReg, const SourceCodeRef& sourceCodeRef = SourceCodeRef::invalid(), const SourceCodeRef& destinationCodeRef = SourceCodeRef::invalid(), std::optional<const WarningPolicy*> sourcePolicy = std::nullopt)
    {
        if (chunkSize == 16)
        {
            {
                const ScopedDebugSource debugSource(builder, sourceCodeRef, sourcePolicy);
                builder.emitLoadRegMem(tmpFloatReg, srcReg, offset, MicroOpBits::B128);
            }
            {
                const ScopedDebugSource debugSource(builder, destinationCodeRef);
                builder.emitLoadMemReg(dstReg, offset, tmpFloatReg, MicroOpBits::B128);
            }
            return;
        }

        const MicroOpBits opBits = microOpBitsFromChunkSize(chunkSize);
        {
            const ScopedDebugSource debugSource(builder, sourceCodeRef, sourcePolicy);
            builder.emitLoadRegMem(tmpIntReg, srcReg, offset, opBits);
        }
        {
            const ScopedDebugSource debugSource(builder, destinationCodeRef);
            builder.emitLoadMemReg(dstReg, offset, tmpIntReg, opBits);
        }
    }

    void emitMemCopyUnrolled(MicroBuilder& builder, MicroReg dstReg, MicroReg srcReg, uint32_t sizeInBytes, bool allow128, MicroReg tmpIntReg, MicroReg tmpFloatReg, const SourceCodeRef& sourceCodeRef = SourceCodeRef::invalid(), const SourceCodeRef& destinationCodeRef = SourceCodeRef::invalid(), uint64_t startOffset = 0, std::optional<const WarningPolicy*> sourcePolicy = std::nullopt)
    {
        uint64_t offset = startOffset;
        uint32_t remain = sizeInBytes;

        if (allow128)
        {
            while (remain >= 16)
            {
                emitMemCopyChunk(builder, dstReg, srcReg, offset, 16, tmpIntReg, tmpFloatReg, sourceCodeRef, destinationCodeRef, sourcePolicy);
                offset += 16;
                remain -= 16;
            }
        }

        while (remain >= 8)
        {
            emitMemCopyChunk(builder, dstReg, srcReg, offset, 8, tmpIntReg, tmpFloatReg, sourceCodeRef, destinationCodeRef, sourcePolicy);
            offset += 8;
            remain -= 8;
        }

        if (remain >= 4)
        {
            emitMemCopyChunk(builder, dstReg, srcReg, offset, 4, tmpIntReg, tmpFloatReg, sourceCodeRef, destinationCodeRef, sourcePolicy);
            offset += 4;
            remain -= 4;
        }

        if (remain >= 2)
        {
            emitMemCopyChunk(builder, dstReg, srcReg, offset, 2, tmpIntReg, tmpFloatReg, sourceCodeRef, destinationCodeRef, sourcePolicy);
            offset += 2;
            remain -= 2;
        }

        if (remain)
            emitMemCopyChunk(builder, dstReg, srcReg, offset, 1, tmpIntReg, tmpFloatReg, sourceCodeRef, destinationCodeRef, sourcePolicy);
    }

    void emitMemCopyLoop(MicroBuilder& builder, MicroReg dstReg, MicroReg srcReg, uint32_t sizeInBytes, uint32_t chunkSize, MicroReg tmpIntReg, MicroReg tmpFloatReg, MicroReg countReg, const SourceCodeRef& sourceCodeRef = SourceCodeRef::invalid(), const SourceCodeRef& destinationCodeRef = SourceCodeRef::invalid(), std::optional<const WarningPolicy*> sourcePolicy = std::nullopt)
    {
        const uint32_t chunkCount = sizeInBytes / chunkSize;
        const uint32_t tailSize   = sizeInBytes % chunkSize;
        SWC_ASSERT(chunkCount > 0);

        const MicroLabelRef loopLabel = builder.createLabel();

        // The loop walks a byte offset and indexes both objects with it, so the two base
        // registers keep the addresses they were given: an optimizer that follows a frame
        // object through its address sees one indexed access into that object, not a
        // pointer that moves.
        const MicroReg    tmpReg    = chunkSize == 16 ? tmpFloatReg : tmpIntReg;
        const MicroOpBits chunkBits = chunkSize == 16 ? MicroOpBits::B128 : microOpBitsFromChunkSize(chunkSize);
        const uint64_t    loopBytes = static_cast<uint64_t>(chunkCount) * chunkSize;
        builder.emitLoadRegImm(countReg, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(loopLabel);
        {
            const ScopedDebugSource debugSource(builder, sourceCodeRef, sourcePolicy);
            builder.emitLoadAmcRegMem(tmpReg, chunkBits, srcReg, countReg, 1, 0, MicroOpBits::B64);
        }
        {
            const ScopedDebugSource debugSource(builder, destinationCodeRef);
            builder.emitLoadAmcMemReg(dstReg, countReg, 1, 0, MicroOpBits::B64, tmpReg, chunkBits);
        }
        builder.emitOpBinaryRegImm(countReg, ApInt(chunkSize, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(countReg, ApInt(loopBytes, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotZero, MicroOpBits::B32, loopLabel);

        if (tailSize)
            emitMemCopyUnrolled(builder, dstReg, srcReg, tailSize, false, tmpIntReg, tmpFloatReg, sourceCodeRef, destinationCodeRef, loopBytes, sourcePolicy);
    }

    void emitMemCopyUnrolledBackward(MicroBuilder& builder, MicroReg dstReg, MicroReg srcReg, uint32_t sizeInBytes, bool allow128, MicroReg tmpIntReg, MicroReg tmpFloatReg)
    {
        uint32_t remain = sizeInBytes;

        if (allow128)
        {
            while (remain >= 16)
            {
                builder.emitOpBinaryRegImm(srcReg, ApInt(16, 64), MicroOp::Subtract, MicroOpBits::B64);
                builder.emitOpBinaryRegImm(dstReg, ApInt(16, 64), MicroOp::Subtract, MicroOpBits::B64);
                emitMemCopyChunk(builder, dstReg, srcReg, 0, 16, tmpIntReg, tmpFloatReg);
                remain -= 16;
            }
        }

        while (remain >= 8)
        {
            builder.emitOpBinaryRegImm(srcReg, ApInt(8, 64), MicroOp::Subtract, MicroOpBits::B64);
            builder.emitOpBinaryRegImm(dstReg, ApInt(8, 64), MicroOp::Subtract, MicroOpBits::B64);
            emitMemCopyChunk(builder, dstReg, srcReg, 0, 8, tmpIntReg, tmpFloatReg);
            remain -= 8;
        }

        if (remain >= 4)
        {
            builder.emitOpBinaryRegImm(srcReg, ApInt(4, 64), MicroOp::Subtract, MicroOpBits::B64);
            builder.emitOpBinaryRegImm(dstReg, ApInt(4, 64), MicroOp::Subtract, MicroOpBits::B64);
            emitMemCopyChunk(builder, dstReg, srcReg, 0, 4, tmpIntReg, tmpFloatReg);
            remain -= 4;
        }

        if (remain >= 2)
        {
            builder.emitOpBinaryRegImm(srcReg, ApInt(2, 64), MicroOp::Subtract, MicroOpBits::B64);
            builder.emitOpBinaryRegImm(dstReg, ApInt(2, 64), MicroOp::Subtract, MicroOpBits::B64);
            emitMemCopyChunk(builder, dstReg, srcReg, 0, 2, tmpIntReg, tmpFloatReg);
            remain -= 2;
        }

        if (remain)
        {
            builder.emitOpBinaryRegImm(srcReg, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
            builder.emitOpBinaryRegImm(dstReg, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
            emitMemCopyChunk(builder, dstReg, srcReg, 0, 1, tmpIntReg, tmpFloatReg);
        }
    }

    void emitMemCopyLoopBackward(MicroBuilder& builder, MicroReg dstReg, MicroReg srcReg, uint32_t sizeInBytes, uint32_t chunkSize, MicroReg tmpIntReg, MicroReg tmpFloatReg, MicroReg countReg)
    {
        const uint32_t chunkCount = sizeInBytes / chunkSize;
        const uint32_t tailSize   = sizeInBytes % chunkSize;
        SWC_ASSERT(chunkCount > 0);

        const MicroLabelRef loopLabel = builder.createLabel();

        builder.emitOpBinaryRegImm(srcReg, ApInt(sizeInBytes, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(dstReg, ApInt(sizeInBytes, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitLoadRegImm(countReg, ApInt(chunkCount, 64), MicroOpBits::B64);
        builder.placeLabel(loopLabel);
        builder.emitOpBinaryRegImm(srcReg, ApInt(chunkSize, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(dstReg, ApInt(chunkSize, 64), MicroOp::Subtract, MicroOpBits::B64);
        emitMemCopyChunk(builder, dstReg, srcReg, 0, chunkSize, tmpIntReg, tmpFloatReg);
        builder.emitOpBinaryRegImm(countReg, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitCmpRegImm(countReg, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotZero, MicroOpBits::B32, loopLabel);

        if (tailSize)
            emitMemCopyUnrolledBackward(builder, dstReg, srcReg, tailSize, false, tmpIntReg, tmpFloatReg);
    }

    void emitMemRepeatCopyUnrolled(MicroBuilder& builder, MicroReg dstReg, MicroReg srcReg, uint32_t elementSizeInBytes, uint32_t elementCount, MicroReg tmpIntReg, MicroReg tmpFloatReg)
    {
        for (uint32_t i = 0; i < elementCount; ++i)
        {
            emitMemCopyUnrolled(builder, dstReg, srcReg, elementSizeInBytes, true, tmpIntReg, tmpFloatReg);
            builder.emitOpBinaryRegImm(dstReg, ApInt(elementSizeInBytes, 64), MicroOp::Add, MicroOpBits::B64);
        }
    }

    void emitMemRepeatCopyLoop(MicroBuilder& builder, MicroReg dstReg, MicroReg srcReg, uint32_t elementSizeInBytes, uint32_t elementCount, MicroReg tmpIntReg, MicroReg tmpFloatReg, MicroReg countReg)
    {
        SWC_ASSERT(elementCount > 0);

        const MicroLabelRef loopLabel = builder.createLabel();

        builder.emitLoadRegImm(countReg, ApInt(elementCount, 64), MicroOpBits::B64);
        builder.placeLabel(loopLabel);
        emitMemCopyUnrolled(builder, dstReg, srcReg, elementSizeInBytes, true, tmpIntReg, tmpFloatReg);
        builder.emitOpBinaryRegImm(dstReg, ApInt(elementSizeInBytes, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(countReg, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitCmpRegImm(countReg, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotZero, MicroOpBits::B32, loopLabel);
    }

    void emitMemSetChunk(MicroBuilder& builder, MicroReg dstReg, uint64_t offset, uint32_t chunkSize, MicroReg fillReg)
    {
        builder.emitLoadMemReg(dstReg, offset, fillReg, microOpBitsFromChunkSize(chunkSize));
    }

    void emitMemSetUnrolled(MicroBuilder& builder, MicroReg dstReg, uint32_t sizeInBytes, MicroReg fillReg)
    {
        uint32_t offset = 0;
        uint32_t remain = sizeInBytes;

        while (remain >= 8)
        {
            emitMemSetChunk(builder, dstReg, offset, 8, fillReg);
            offset += 8;
            remain -= 8;
        }

        if (remain >= 4)
        {
            emitMemSetChunk(builder, dstReg, offset, 4, fillReg);
            offset += 4;
            remain -= 4;
        }

        if (remain >= 2)
        {
            emitMemSetChunk(builder, dstReg, offset, 2, fillReg);
            offset += 2;
            remain -= 2;
        }

        if (remain)
            emitMemSetChunk(builder, dstReg, offset, 1, fillReg);
    }

    void emitMemSetLoop(MicroBuilder& builder, MicroReg dstReg, uint32_t sizeInBytes, uint32_t chunkSize, MicroReg fillReg, MicroReg countReg)
    {
        const uint32_t chunkCount = sizeInBytes / chunkSize;
        const uint32_t tailSize   = sizeInBytes % chunkSize;
        SWC_ASSERT(chunkCount > 0);

        const MicroLabelRef loopLabel = builder.createLabel();

        builder.emitLoadRegImm(countReg, ApInt(chunkCount, 64), MicroOpBits::B64);
        builder.placeLabel(loopLabel);
        emitMemSetChunk(builder, dstReg, 0, chunkSize, fillReg);
        builder.emitOpBinaryRegImm(dstReg, ApInt(chunkSize, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(countReg, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitCmpRegImm(countReg, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotZero, MicroOpBits::B32, loopLabel);

        if (tailSize)
            emitMemSetUnrolled(builder, dstReg, tailSize, fillReg);
    }

    void emitBuildRepeatedFillReg64(MicroBuilder& builder, MicroReg outReg, MicroReg scratchReg, MicroReg fillValueReg, uint32_t elementSizeInBytes)
    {
        switch (elementSizeInBytes)
        {
            case 8:
                builder.emitLoadRegReg(outReg, fillValueReg, MicroOpBits::B64);
                return;

            case 4:
                builder.emitLoadZeroExtendRegReg(outReg, fillValueReg, MicroOpBits::B64, MicroOpBits::B32);
                builder.emitLoadRegReg(scratchReg, outReg, MicroOpBits::B64);
                builder.emitOpBinaryRegImm(scratchReg, ApInt(32, 64), MicroOp::ShiftLeft, MicroOpBits::B64);
                builder.emitOpBinaryRegReg(outReg, scratchReg, MicroOp::Or, MicroOpBits::B64);
                return;

            case 2:
                builder.emitLoadZeroExtendRegReg(outReg, fillValueReg, MicroOpBits::B64, MicroOpBits::B16);
                builder.emitLoadRegReg(scratchReg, outReg, MicroOpBits::B64);
                builder.emitOpBinaryRegImm(scratchReg, ApInt(16, 64), MicroOp::ShiftLeft, MicroOpBits::B64);
                builder.emitOpBinaryRegReg(outReg, scratchReg, MicroOp::Or, MicroOpBits::B64);
                builder.emitLoadRegReg(scratchReg, outReg, MicroOpBits::B64);
                builder.emitOpBinaryRegImm(scratchReg, ApInt(32, 64), MicroOp::ShiftLeft, MicroOpBits::B64);
                builder.emitOpBinaryRegReg(outReg, scratchReg, MicroOp::Or, MicroOpBits::B64);
                return;

            case 1:
                builder.emitLoadZeroExtendRegReg(outReg, fillValueReg, MicroOpBits::B64, MicroOpBits::B8);
                builder.emitLoadRegReg(scratchReg, outReg, MicroOpBits::B64);
                builder.emitOpBinaryRegImm(scratchReg, ApInt(8, 64), MicroOp::ShiftLeft, MicroOpBits::B64);
                builder.emitOpBinaryRegReg(outReg, scratchReg, MicroOp::Or, MicroOpBits::B64);
                builder.emitLoadRegReg(scratchReg, outReg, MicroOpBits::B64);
                builder.emitOpBinaryRegImm(scratchReg, ApInt(16, 64), MicroOp::ShiftLeft, MicroOpBits::B64);
                builder.emitOpBinaryRegReg(outReg, scratchReg, MicroOp::Or, MicroOpBits::B64);
                builder.emitLoadRegReg(scratchReg, outReg, MicroOpBits::B64);
                builder.emitOpBinaryRegImm(scratchReg, ApInt(32, 64), MicroOp::ShiftLeft, MicroOpBits::B64);
                builder.emitOpBinaryRegReg(outReg, scratchReg, MicroOp::Or, MicroOpBits::B64);
                return;

            default:
                SWC_UNREACHABLE();
        }
    }

    void emitMemFill128Chunk(MicroBuilder& builder, MicroReg dstReg, uint64_t offset, MicroReg fillReg)
    {
        builder.emitLoadMemReg(dstReg, offset, fillReg, MicroOpBits::B128);
    }

    void emitMemFill128Unrolled(MicroBuilder& builder, MicroReg dstReg, uint32_t sizeInBytes, MicroReg fill128Reg, MicroReg fill64Reg)
    {
        uint32_t offset = 0;
        uint32_t remain = sizeInBytes;

        while (remain >= 16)
        {
            emitMemFill128Chunk(builder, dstReg, offset, fill128Reg);
            offset += 16;
            remain -= 16;
        }

        if (remain)
        {
            const MicroReg tailBaseReg = dstReg;
            if (offset)
                builder.emitOpBinaryRegImm(tailBaseReg, ApInt(offset, 64), MicroOp::Add, MicroOpBits::B64);
            emitMemSetUnrolled(builder, tailBaseReg, remain, fill64Reg);
        }
    }

    void emitMemFill128Loop(MicroBuilder& builder, MicroReg dstReg, uint32_t sizeInBytes, MicroReg fill128Reg, MicroReg fill64Reg, MicroReg countReg)
    {
        if (sizeInBytes < 16)
        {
            emitMemSetUnrolled(builder, dstReg, sizeInBytes, fill64Reg);
            return;
        }

        const uint32_t      chunkCount = sizeInBytes / 16;
        const uint32_t      tailSize   = sizeInBytes % 16;
        const MicroLabelRef loopLabel  = builder.createLabel();

        builder.emitLoadRegImm(countReg, ApInt(chunkCount, 64), MicroOpBits::B64);
        builder.placeLabel(loopLabel);
        emitMemFill128Chunk(builder, dstReg, 0, fill128Reg);
        builder.emitOpBinaryRegImm(dstReg, ApInt(16, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(countReg, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitCmpRegImm(countReg, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotZero, MicroOpBits::B32, loopLabel);

        if (tailSize)
            emitMemSetUnrolled(builder, dstReg, tailSize, fill64Reg);
    }

    void emitMemZeroChunk(MicroBuilder& builder, MicroReg dstReg, uint64_t offset, uint32_t chunkSize, MicroReg zeroReg, MicroReg zero128Reg)
    {
        if (chunkSize == 16)
        {
            builder.emitLoadMemReg(dstReg, offset, zero128Reg, MicroOpBits::B128);
            return;
        }

        builder.emitLoadMemReg(dstReg, offset, zeroReg, microOpBitsFromChunkSize(chunkSize));
    }

    void emitMemZeroUnrolled(MicroBuilder& builder, MicroReg dstReg, uint32_t sizeInBytes, bool allow128, MicroReg zeroReg, MicroReg zero128Reg, uint64_t startOffset = 0)
    {
        uint64_t offset = startOffset;
        uint32_t remain = sizeInBytes;

        if (allow128)
        {
            while (remain >= 16)
            {
                emitMemZeroChunk(builder, dstReg, offset, 16, zeroReg, zero128Reg);
                offset += 16;
                remain -= 16;
            }
        }

        while (remain >= 8)
        {
            emitMemZeroChunk(builder, dstReg, offset, 8, zeroReg, zero128Reg);
            offset += 8;
            remain -= 8;
        }

        if (remain >= 4)
        {
            emitMemZeroChunk(builder, dstReg, offset, 4, zeroReg, zero128Reg);
            offset += 4;
            remain -= 4;
        }

        if (remain >= 2)
        {
            emitMemZeroChunk(builder, dstReg, offset, 2, zeroReg, zero128Reg);
            offset += 2;
            remain -= 2;
        }

        if (remain)
            emitMemZeroChunk(builder, dstReg, offset, 1, zeroReg, zero128Reg);
    }

    void emitMemZeroLoop(MicroBuilder& builder, MicroReg dstReg, uint32_t sizeInBytes, uint32_t chunkSize, MicroReg zeroReg, MicroReg zero128Reg, MicroReg countReg)
    {
        const uint32_t chunkCount = sizeInBytes / chunkSize;
        const uint32_t tailSize   = sizeInBytes % chunkSize;
        SWC_ASSERT(chunkCount > 0);

        const MicroLabelRef loopLabel = builder.createLabel();

        // Indexed by a byte offset, like the copy loop: the base register keeps the
        // object's address, so the zero fill of a local array does not turn that
        // address into a moving pointer the optimizer can no longer bound.
        const uint64_t loopBytes = static_cast<uint64_t>(chunkCount) * chunkSize;
        builder.emitLoadRegImm(countReg, ApInt(0, 64), MicroOpBits::B64);
        builder.placeLabel(loopLabel);
        if (chunkSize == 16)
            builder.emitLoadAmcMemReg(dstReg, countReg, 1, 0, MicroOpBits::B64, zero128Reg, MicroOpBits::B128);
        else
            builder.emitLoadAmcMemReg(dstReg, countReg, 1, 0, MicroOpBits::B64, zeroReg, microOpBitsFromChunkSize(chunkSize));
        builder.emitOpBinaryRegImm(countReg, ApInt(chunkSize, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitCmpRegImm(countReg, ApInt(loopBytes, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotZero, MicroOpBits::B32, loopLabel);

        if (tailSize)
            emitMemZeroUnrolled(builder, dstReg, tailSize, false, zeroReg, zero128Reg, loopBytes);
    }

    // One block of a memory comparison. A block only ever answers "these bytes are all equal" or
    // "something in here differs": the value the comparison returns is decided in one place, by
    // the byte scan below, so a wide block never has to say which of its bytes differed.
    void emitMemCompareBlock(CodeGen& codeGen, MicroReg leftReg, MicroReg rightReg, uint64_t offset, uint32_t chunkSize, MicroLabelRef mismatchLabel)
    {
        MicroBuilder& builder = codeGen.builder();

        if (chunkSize == 16)
        {
            const MicroReg leftVecReg  = codeGen.nextVirtualFloatRegister();
            const MicroReg rightVecReg = codeGen.nextVirtualFloatRegister();
            const MicroReg equalVecReg = codeGen.nextVirtualFloatRegister();
            const MicroReg maskReg     = codeGen.nextVirtualIntRegister();
            builder.emitLoadRegMem(leftVecReg, leftReg, offset, MicroOpBits::B128);
            builder.emitLoadRegMem(rightVecReg, rightReg, offset, MicroOpBits::B128);
            builder.emitOpBinaryRegRegReg(equalVecReg, leftVecReg, rightVecReg, MicroOp::VecCmpEq8, MicroOpBits::B128);
            builder.emitVecUnaryRegReg(maskReg, equalVecReg, MicroOp::VecMoveMaskB, MicroOpBits::B128);
            builder.emitCmpRegImm(maskReg, ApInt(0xFFFF, 32), MicroOpBits::B32);
            builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, mismatchLabel);
            return;
        }

        const MicroOpBits opBits     = microOpBitsFromChunkSize(chunkSize);
        const MicroReg    leftChunk  = codeGen.nextVirtualIntRegister();
        const MicroReg    rightChunk = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegMem(leftChunk, leftReg, offset, opBits);
        builder.emitLoadRegMem(rightChunk, rightReg, offset, opBits);
        builder.emitCmpRegReg(leftChunk, rightChunk, opBits);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, mismatchLabel);
    }

    void emitMemCompareUnrolled(CodeGen& codeGen, MicroReg leftReg, MicroReg rightReg, uint32_t sizeInBytes, bool allow128, MicroLabelRef mismatchLabel)
    {
        uint32_t offset = 0;
        uint32_t remain = sizeInBytes;

        if (allow128)
        {
            while (remain >= 16)
            {
                emitMemCompareBlock(codeGen, leftReg, rightReg, offset, 16, mismatchLabel);
                offset += 16;
                remain -= 16;
            }
        }

        while (remain >= 8)
        {
            emitMemCompareBlock(codeGen, leftReg, rightReg, offset, 8, mismatchLabel);
            offset += 8;
            remain -= 8;
        }

        if (remain >= 4)
        {
            emitMemCompareBlock(codeGen, leftReg, rightReg, offset, 4, mismatchLabel);
            offset += 4;
            remain -= 4;
        }

        if (remain >= 2)
        {
            emitMemCompareBlock(codeGen, leftReg, rightReg, offset, 2, mismatchLabel);
            offset += 2;
            remain -= 2;
        }

        if (remain)
            emitMemCompareBlock(codeGen, leftReg, rightReg, offset, 1, mismatchLabel);
    }

    void emitMemCompareLoop(CodeGen& codeGen, MicroReg leftReg, MicroReg rightReg, uint32_t sizeInBytes, uint32_t chunkSize, MicroReg countReg, MicroLabelRef mismatchLabel)
    {
        const uint32_t chunkCount = sizeInBytes / chunkSize;
        const uint32_t tailSize   = sizeInBytes % chunkSize;
        SWC_ASSERT(chunkCount > 0);

        MicroBuilder&       builder   = codeGen.builder();
        const MicroLabelRef loopLabel = builder.createLabel();

        builder.emitLoadRegImm(countReg, ApInt(chunkCount, 64), MicroOpBits::B64);
        builder.placeLabel(loopLabel);
        emitMemCompareBlock(codeGen, leftReg, rightReg, 0, chunkSize, mismatchLabel);
        builder.emitOpBinaryRegImm(leftReg, ApInt(chunkSize, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(rightReg, ApInt(chunkSize, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(countReg, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitCmpRegImm(countReg, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotZero, MicroOpBits::B32, loopLabel);

        if (tailSize)
            emitMemCompareUnrolled(codeGen, leftReg, rightReg, tailSize, false, mismatchLabel);
    }

    // Where the answer comes from once a block reported a difference. It walks from the start of
    // the two ranges to the first byte that differs, which is guaranteed to exist, and reads both
    // bytes unsigned: 'Swag.memcmp' orders byte sequences lexicographically, so a byte of 0xFF is
    // above a byte of 0x01 rather than below it. Reaching it costs a walk over the equal prefix,
    // which only a comparison that already answered "different" ever pays.
    void emitMemCompareFirstDifference(CodeGen& codeGen, MicroReg outResultReg, MicroReg leftAddressReg, MicroReg rightAddressReg)
    {
        MicroBuilder&  builder   = codeGen.builder();
        const MicroReg leftCur   = codeGen.nextVirtualIntRegister();
        const MicroReg rightCur  = codeGen.nextVirtualIntRegister();
        const MicroReg leftByte  = codeGen.nextVirtualIntRegister();
        const MicroReg rightByte = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegReg(leftCur, leftAddressReg, MicroOpBits::B64);
        builder.emitLoadRegReg(rightCur, rightAddressReg, MicroOpBits::B64);

        const MicroLabelRef scanLabel  = builder.createLabel();
        const MicroLabelRef foundLabel = builder.createLabel();

        builder.placeLabel(scanLabel);
        builder.emitLoadZeroExtendRegMem(leftByte, leftCur, 0, MicroOpBits::B64, MicroOpBits::B8);
        builder.emitLoadZeroExtendRegMem(rightByte, rightCur, 0, MicroOpBits::B64, MicroOpBits::B8);
        builder.emitCmpRegReg(leftByte, rightByte, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, foundLabel);
        builder.emitOpBinaryRegImm(leftCur, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(rightCur, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, scanLabel);

        builder.placeLabel(foundLabel);
        builder.emitLoadRegReg(outResultReg, leftByte, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(outResultReg, rightByte, MicroOp::Subtract, MicroOpBits::B64);
    }
}

namespace
{
    // A scalar or pointer global no other module can name, whose address no use in the module
    // binds. Only its direct loads and stores reach it, so a store through any pointer cannot
    // change it. The answer is final only once the module's semantic analysis is complete,
    // which the native backend's start marks; code lowered earlier for compile-time execution
    // stays conservative.
    bool isPrivateGlobal(CodeGen& codeGen, const SymbolVariable& symVar)
    {
        if (!codeGen.isNativeBuild() || !codeGen.compiler().nativeBackendStarted())
            return false;
        if (symVar.isPublic() || symVar.globalAddressEscapes())
            return false;

        const TypeInfo& type = codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), symVar.typeRef());
        return type.isNumericIntLike() || type.isFloat() || type.isAnyPointer();
    }
}

// Materializes the address a use of a global variable resolves to.
//
// An ordinary global is a fixed location, so its address is a relocation against the data segment.
// A 'tls' global is not: the segment holds the value every thread starts from, and the
// address is the calling thread's own copy, which only the runtime can produce. Every path that
// reaches a global goes through here, so the two cannot drift apart.
void CodeGenMemoryHelpers::emitGlobalVariableAddress(CodeGen& codeGen, MicroReg reg, const SymbolVariable& symVar)
{
    MicroBuilder& builder = codeGen.builder();

    if (!symVar.isThreadLocal())
    {
        builder.emitLoadRegDataSegmentReloc(reg, symVar.globalStorageKind(), symVar.offset(), isPrivateGlobal(codeGen, symVar), &symVar);
        return;
    }

    const IdentifierRef   idRef       = codeGen.idMgr().predefined(IdentifierManager::PredefinedName::RuntimeTlsVarPtr);
    const SymbolFunction* tlsVarPtrFn = idRef.isValid() ? codeGen.compiler().runtimeFunctionSymbol(idRef) : nullptr;
    SWC_ASSERT(tlsVarPtrFn);
    if (!tlsVarPtrFn)
    {
        builder.emitLoadRegDataSegmentReloc(reg, symVar.globalStorageKind(), symVar.offset(), false, &symVar);
        return;
    }

    const MicroReg idSlotReg = codeGen.nextVirtualIntRegister();
    builder.emitLoadRegDataSegmentReloc(idSlotReg, DataSegmentKind::GlobalZero, symVar.threadLocalIdOffset());

    const MicroReg sizeReg = codeGen.nextVirtualIntRegister();
    builder.emitLoadRegImm(sizeReg, ApInt(static_cast<uint64_t>(symVar.threadLocalSize()), 64), MicroOpBits::B64);

    const TypeInfo& typeInfo  = codeGen.typeMgr().get(symVar.typeRef());
    uint32_t        alignment = typeInfo.alignOf(codeGen.ctx());
    if (!alignment)
        alignment = 1;
    const MicroReg alignmentReg = codeGen.nextVirtualIntRegister();
    builder.emitLoadRegImm(alignmentReg, ApInt(alignment, 32), MicroOpBits::B32);

    const MicroReg templateReg = codeGen.nextVirtualIntRegister();
    builder.emitLoadRegDataSegmentReloc(templateReg, symVar.globalStorageKind(), symVar.offset(), false, &symVar);

    const MicroReg args[]   = {idSlotReg, sizeReg, alignmentReg, templateReg};
    const Result   callSent = CodeGenCallHelpers::emitRuntimeCallWithDirectArgsToReg(codeGen, *tlsVarPtrFn, args, reg);
    SWC_ASSERT(callSent == Result::Continue);
    SWC_UNUSED(callSent);
}

// Lower a signed - or already narrowed unsigned - integer to a float, widening the
// source only where the conversion instruction cannot read it as it stands.
//
// CVTSI2SS/CVTSI2SD read a dword or a qword and sign-extend the dword themselves, so
// a 32-bit value goes in directly; only something narrower needs a widening move. An
// unsigned dword is the exception: the dword form would read its top bit as a sign,
// so it reaches a double as a zero-extended qword.
void CodeGenMemoryHelpers::emitConvertIntToFloat(CodeGen& codeGen, MicroReg dstReg, MicroReg srcReg, MicroOpBits srcOpBits, MicroOpBits dstOpBits, bool unsignedSource)
{
    MicroBuilder& builder = codeGen.builder();

    MicroOpBits convertSrcBits = MicroOpBits::B32;
    if (getNumBits(srcOpBits) == 64 || (unsignedSource && getNumBits(srcOpBits) == 32))
        convertSrcBits = MicroOpBits::B64;

    if (getNumBits(srcOpBits) < getNumBits(convertSrcBits))
    {
        const MicroReg widenedReg = codeGen.nextVirtualIntRegister();
        if (unsignedSource)
            builder.emitLoadZeroExtendRegReg(widenedReg, srcReg, convertSrcBits, srcOpBits);
        else
            builder.emitLoadSignedExtendRegReg(widenedReg, srcReg, convertSrcBits, srcOpBits);
        srcReg = widenedReg;
    }

    builder.emitClearReg(dstReg, dstOpBits);
    builder.emitConvertIntToFloat(dstReg, srcReg, dstOpBits, convertSrcBits);
}

void CodeGenMemoryHelpers::emitConvertFloatToInt(CodeGen& codeGen, MicroReg dstReg, MicroReg srcReg, const TypeInfo& srcType, const TypeInfo& dstType)
{
    MicroBuilder&     builder = codeGen.builder();
    const MicroOpBits srcBits = CodeGenTypeHelpers::numericOrBoolBits(srcType);
    const MicroOpBits dstBits = CodeGenTypeHelpers::numericOrBoolBits(dstType);

    // The conversion instruction names ONE width for both of its sides: it selects the
    // source float width and the destination integer width together. A 32-bit conversion
    // therefore truncates the result to 32 bits, so a destination that needs the full
    // 64-bit range must convert at 64 bits and take an 'f32' source widened to 'f64'
    // first. That widening is exact, so the truncated value is unchanged. This mirrors
    // the reverse direction, where ConvertIntToFloat widens its integer source instead.
    const uint32_t dstNumBits = getNumBits(dstBits);
    const bool     needs64    = dstNumBits == 64 || (dstNumBits == 32 && dstType.isIntLikeUnsigned());

    MicroOpBits convertBits = srcBits;
    if (needs64 && srcBits != MicroOpBits::B64)
    {
        const MicroReg widenedReg = codeGen.nextVirtualFloatRegister();
        builder.emitClearReg(widenedReg, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(widenedReg, srcReg, MicroOp::ConvertFloatToFloat, srcBits);
        srcReg      = widenedReg;
        convertBits = MicroOpBits::B64;
    }

    if (dstNumBits == 64 && dstType.isIntLikeUnsigned())
    {
        // The hardware conversion is signed. In the upper half of u64, subtracting
        // 2^63 is exact and brings every valid source into its range; restoring the
        // high bit after truncation then produces the unsigned result.
        const MicroReg      boundaryReg = codeGen.nextVirtualFloatRegister();
        const MicroReg      adjustedReg = codeGen.nextVirtualFloatRegister();
        const MicroLabelRef lowerLabel  = builder.createLabel();
        const MicroLabelRef doneLabel   = builder.createLabel();
        builder.emitLoadRegImm(boundaryReg, ApInt(std::bit_cast<uint64_t>(0x1p63), 64), MicroOpBits::B64);
        builder.emitCmpRegReg(srcReg, boundaryReg, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, lowerLabel);
        builder.emitLoadRegReg(adjustedReg, srcReg, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(adjustedReg, boundaryReg, MicroOp::FloatSubtract, MicroOpBits::B64);
        builder.emitClearReg(dstReg, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(dstReg, adjustedReg, MicroOp::ConvertFloatToInt, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(dstReg, ApInt(uint64_t{1} << 63, 64), MicroOp::Xor, MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);
        builder.placeLabel(lowerLabel);
        builder.emitClearReg(dstReg, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(dstReg, srcReg, MicroOp::ConvertFloatToInt, MicroOpBits::B64);
        builder.placeLabel(doneLabel);
        return;
    }

    builder.emitClearReg(dstReg, dstBits);
    builder.emitOpBinaryRegReg(dstReg, srcReg, MicroOp::ConvertFloatToInt, convertBits);
}

void CodeGenMemoryHelpers::loadOperandToRegister(MicroReg& outReg, CodeGen& codeGen, const CodeGenNodePayload& payload, TypeRef regTypeRef, MicroOpBits opBits)
{
    outReg                = codeGen.nextVirtualRegisterForType(regTypeRef);
    MicroBuilder& builder = codeGen.builder();
    if (payload.isAddress())
    {
        const ScopedDebugSource debugSource(builder, payload);
        builder.emitLoadRegMem(outReg, payload.reg, 0, opBits);
    }
    else
        builder.emitLoadRegReg(outReg, payload.reg, opBits);
}

MicroReg CodeGenMemoryHelpers::materializeScalarPayloadForStore(CodeGen& codeGen, const CodeGenNodePayload& srcPayload, TypeRef srcTypeRef, TypeRef targetTypeRef)
{
    srcTypeRef    = CodeGenTypeHelpers::unwrapAliasEnumTypeRef(codeGen.typeMgr(), codeGen.ctx(), srcTypeRef);
    targetTypeRef = CodeGenTypeHelpers::unwrapAliasEnumTypeRef(codeGen.typeMgr(), codeGen.ctx(), targetTypeRef);
    SWC_ASSERT(srcTypeRef.isValid());
    SWC_ASSERT(targetTypeRef.isValid());

    const TypeInfo&   srcType   = codeGen.typeMgr().get(srcTypeRef);
    const TypeInfo&   dstType   = codeGen.typeMgr().get(targetTypeRef);
    const MicroOpBits srcOpBits = CodeGenTypeHelpers::scalarStoreBits(srcType, codeGen.ctx());
    const MicroOpBits dstOpBits = CodeGenTypeHelpers::scalarStoreBits(dstType, codeGen.ctx());
    SWC_ASSERT(dstOpBits != MicroOpBits::Zero);
    if (srcOpBits == MicroOpBits::Zero)
    {
        MicroReg operandReg;
        loadOperandToRegister(operandReg, codeGen, srcPayload, targetTypeRef, dstOpBits);
        return operandReg;
    }

    const bool srcIntLikeType = srcType.isNumericIntLike();
    const bool dstIntLikeType = dstType.isNumericIntLike();
    const bool srcFloatType   = srcType.isFloat();
    const bool dstFloatType   = dstType.isFloat();

    MicroBuilder& builder = codeGen.builder();
    MicroReg      srcReg  = srcPayload.reg;
    if (srcPayload.isAddress())
    {
        MicroReg operandReg;
        loadOperandToRegister(operandReg, codeGen, srcPayload, srcTypeRef, srcOpBits);
        srcReg = operandReg;
    }

    if (srcIntLikeType && dstIntLikeType)
    {
        if (dstType.isBool())
        {
            const MicroReg dstReg = codeGen.nextVirtualIntRegister();
            CodeGenCompareHelpers::emitTruthyBool(codeGen, dstReg, srcReg, srcType, srcOpBits);
            return dstReg;
        }

        MicroReg convertedReg = srcReg;
        CodeGenIntegerConversion::convertOperand(codeGen, convertedReg, srcType, srcOpBits, dstOpBits);
        return convertedReg;
    }

    if (srcIntLikeType && dstFloatType)
    {
        const MicroReg dstReg = codeGen.nextVirtualRegisterForType(targetTypeRef, dstType);
        emitConvertIntToFloat(codeGen, dstReg, srcReg, srcOpBits, dstOpBits, !srcType.isIntSigned());
        return dstReg;
    }

    if (srcFloatType && dstFloatType)
    {
        if (srcOpBits == dstOpBits)
            return srcReg;

        const MicroReg dstReg = codeGen.nextVirtualRegisterForType(targetTypeRef, dstType);
        builder.emitClearReg(dstReg, dstOpBits);
        builder.emitOpBinaryRegReg(dstReg, srcReg, MicroOp::ConvertFloatToFloat, srcOpBits);
        return dstReg;
    }

    if (srcFloatType && dstIntLikeType)
    {
        if (dstType.isBool())
        {
            const MicroReg dstReg = codeGen.nextVirtualIntRegister();
            CodeGenCompareHelpers::emitTruthyBool(codeGen, dstReg, srcReg, srcType, srcOpBits);
            return dstReg;
        }

        const MicroReg dstReg = codeGen.nextVirtualRegisterForType(targetTypeRef, dstType);
        emitConvertFloatToInt(codeGen, dstReg, srcReg, srcType, dstType);
        return dstReg;
    }

    MicroReg operandReg;
    loadOperandToRegister(operandReg, codeGen, srcPayload, srcTypeRef, dstOpBits);
    return operandReg;
}

Result CodeGenMemoryHelpers::emitDynamicIdentity(CodeGen& codeGen, TypeRef typeRef, MicroReg dstReg)
{
    const TypeInfo& type = codeGen.typeMgr().get(typeRef);
    if (!SymbolStruct::typeHasDynamicStorage(codeGen.ctx(), type))
        return Result::Continue;
    return emitDynamicIdentityRec(codeGen, type, dstReg, true);
}

void CodeGenMemoryHelpers::emitCopyPreservingDynamicIdentity(CodeGen& codeGen, const TypeInfo& originalType, MicroReg dstReg, MicroReg srcReg)
{
    const TypeInfo& type = originalType.unwrapAliasEnumTypeOrSelf(codeGen.ctx());
    const uint64_t  size = type.sizeOf(codeGen.ctx());
    SWC_ASSERT(size <= std::numeric_limits<uint32_t>::max());
    if (!SymbolStruct::typeHasDynamicStorage(codeGen.ctx(), type))
    {
        emitMemCopy(codeGen, dstReg, srcReg, static_cast<uint32_t>(size));
        return;
    }

    if (type.isArray())
    {
        const TypeInfo& elementType = codeGen.typeMgr().get(type.payloadArrayElemTypeRef());
        const uint64_t  elementSize = elementType.sizeOf(codeGen.ctx());
        const uint64_t  count       = size / elementSize;
        if (!count)
            return;
        MicroBuilder&  builder       = codeGen.builder();
        const MicroReg dstElementReg = codeGen.nextVirtualIntRegister();
        const MicroReg srcElementReg = codeGen.nextVirtualIntRegister();
        const MicroReg countReg      = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegReg(dstElementReg, dstReg, MicroOpBits::B64);
        builder.emitLoadRegReg(srcElementReg, srcReg, MicroOpBits::B64);
        builder.emitLoadRegImm(countReg, ApInt(count, 64), MicroOpBits::B64);
        const MicroLabelRef loop = builder.createLabel();
        builder.placeLabel(loop);
        emitCopyPreservingDynamicIdentity(codeGen, elementType, dstElementReg, srcElementReg);
        builder.emitOpBinaryRegImm(dstElementReg, ApInt(elementSize, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(srcElementReg, ApInt(elementSize, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(countReg, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitCmpRegImm(countReg, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotZero, MicroOpBits::B32, loop);
        return;
    }

    struct DynamicRange
    {
        uint32_t offset;
        uint32_t size;
        TypeRef  typeRef;
    };
    SmallVector<DynamicRange> ranges;
    const SymbolStruct&       symStruct = type.payloadSymStruct();
    if (symStruct.hasOwnDynamicSlot())
        ranges.push_back({symStruct.dynamicSlotOffsets().front(), sizeof(void*), TypeRef::invalid()});
    for (const SymbolVariable* field : symStruct.fields())
    {
        const TypeInfo& fieldType = codeGen.typeMgr().get(field->typeRef());
        if (SymbolStruct::typeHasDynamicStorage(codeGen.ctx(), fieldType))
            ranges.push_back({field->offset(), static_cast<uint32_t>(fieldType.sizeOf(codeGen.ctx())), field->typeRef()});
    }
    std::ranges::sort(ranges, {}, &DynamicRange::offset);
    uint32_t copiedEnd = 0;
    for (const auto& range : ranges)
    {
        SWC_ASSERT(range.offset >= copiedEnd);
        if (range.offset > copiedEnd)
            emitMemCopy(codeGen, codeGen.offsetAddressReg(dstReg, copiedEnd), codeGen.offsetAddressReg(srcReg, copiedEnd), range.offset - copiedEnd);
        if (range.typeRef.isValid())
            emitCopyPreservingDynamicIdentity(codeGen, codeGen.typeMgr().get(range.typeRef), codeGen.offsetAddressReg(dstReg, range.offset), codeGen.offsetAddressReg(srcReg, range.offset));
        copiedEnd = range.offset + range.size;
    }
    if (size > copiedEnd)
        emitMemCopy(codeGen, codeGen.offsetAddressReg(dstReg, copiedEnd), codeGen.offsetAddressReg(srcReg, copiedEnd), static_cast<uint32_t>(size - copiedEnd));
}

void CodeGenMemoryHelpers::storePayloadToAddress(CodeGen& codeGen, MicroReg dstReg, const CodeGenNodePayload& srcPayload, uint32_t copySize)
{
    MicroBuilder& builder = codeGen.builder();
    if (srcPayload.isAddress())
    {
        if (copySize == 32 && srcPayload.typeRef.isValid() && codeGen.typeMgr().get(srcPayload.typeRef).unwrapAliasEnumTypeOrSelf(codeGen.ctx()).isSimd())
        {
            const auto vec = codeGen.nextVirtualFloatRegister();
            builder.emitLoadVecRegMem(vec, srcPayload.reg, 0, MicroOpBits::B256);
            builder.emitStoreVecMemReg(dstReg, 0, vec, MicroOpBits::B256);
            return;
        }
        emitMemCopy(codeGen, dstReg, srcPayload.reg, copySize, srcPayload.sourceCodeRef, builder.currentDebugSourceCodeRef(), srcPayload.sourceWarningPolicy);
        return;
    }

    // Store the complete value when a vector is held in a register.
    if ((copySize == 16 || copySize == 32) && srcPayload.reg.isAnyFloat())
    {
        builder.emitStoreVecMemReg(dstReg, 0, srcPayload.reg, microOpBitsFromChunkSize(copySize));
        return;
    }

    if (copySize > 8)
    {
        emitMemCopy(codeGen, dstReg, srcPayload.reg, copySize, srcPayload.sourceCodeRef, builder.currentDebugSourceCodeRef(), srcPayload.sourceWarningPolicy);
        return;
    }

    auto copyBits = MicroOpBits::Zero;
    if (copySize == 1)
        copyBits = MicroOpBits::B8;
    else if (copySize == 2)
        copyBits = MicroOpBits::B16;
    else if (copySize == 4)
        copyBits = MicroOpBits::B32;
    else
        copyBits = MicroOpBits::B64;
    builder.emitLoadMemReg(dstReg, 0, srcPayload.reg, copyBits);
}

void CodeGenMemoryHelpers::emitMemCopy(CodeGen& codeGen, MicroReg dstReg, MicroReg srcAddressReg, uint32_t sizeInBytes, const SourceCodeRef& sourceCodeRef, const SourceCodeRef& destinationCodeRef, std::optional<const WarningPolicy*> sourcePolicy)
{
    if (!sizeInBytes)
        return;

    MicroBuilder&                   builder     = codeGen.builder();
    const Runtime::BuildCfgBackend& buildCfg    = builder.backendBuildCfg();
    const bool                      optimize    = buildCfg.optimizes();
    const bool                      allow128    = optimize && sizeInBytes >= 16;
    const uint32_t                  unrollLimit = getUnrollMemLimit(buildCfg);

    const MicroReg dstRegTmp   = codeGen.nextVirtualIntRegister();
    const MicroReg srcReg      = codeGen.nextVirtualIntRegister();
    const MicroReg tmpIntReg   = codeGen.nextVirtualIntRegister();
    const MicroReg tmpFloatReg = allow128 ? codeGen.nextVirtualFloatRegister() : MicroReg::invalid();

    builder.emitLoadRegReg(dstRegTmp, dstReg, MicroOpBits::B64);
    builder.emitLoadRegReg(srcReg, srcAddressReg, MicroOpBits::B64);

    if (!optimize)
    {
        if (sizeInBytes <= unrollLimit)
        {
            emitMemCopyUnrolled(builder, dstRegTmp, srcReg, sizeInBytes, false, tmpIntReg, tmpFloatReg, sourceCodeRef, destinationCodeRef, 0, sourcePolicy);
            return;
        }

        const MicroReg countReg = codeGen.nextVirtualIntRegister();
        emitMemCopyLoop(builder, dstRegTmp, srcReg, sizeInBytes, 8, tmpIntReg, tmpFloatReg, countReg, sourceCodeRef, destinationCodeRef, sourcePolicy);
        return;
    }

    if (sizeInBytes <= unrollLimit)
    {
        emitMemCopyUnrolled(builder, dstRegTmp, srcReg, sizeInBytes, allow128, tmpIntReg, tmpFloatReg, sourceCodeRef, destinationCodeRef, 0, sourcePolicy);
        return;
    }

    const MicroReg countReg  = codeGen.nextVirtualIntRegister();
    const uint32_t chunkSize = allow128 ? 16 : 8;
    emitMemCopyLoop(builder, dstRegTmp, srcReg, sizeInBytes, chunkSize, tmpIntReg, tmpFloatReg, countReg, sourceCodeRef, destinationCodeRef, sourcePolicy);
}

void CodeGenMemoryHelpers::emitMemFill(CodeGen& codeGen, MicroReg dstReg, MicroReg fillValueReg, const uint32_t elementSizeInBytes, const uint32_t elementCount)
{
    if (!elementSizeInBytes || !elementCount)
        return;

    SWC_ASSERT(elementSizeInBytes == 1 || elementSizeInBytes == 2 || elementSizeInBytes == 4 || elementSizeInBytes == 8);

    const uint64_t totalBytes64 = static_cast<uint64_t>(elementSizeInBytes) * elementCount;
    SWC_ASSERT(totalBytes64 <= std::numeric_limits<uint32_t>::max());

    MicroBuilder&                   builder     = codeGen.builder();
    const Runtime::BuildCfgBackend& buildCfg    = builder.backendBuildCfg();
    const bool                      optimize    = buildCfg.optimizes();
    const uint32_t                  unrollLimit = getUnrollMemLimit(buildCfg);
    const uint32_t                  totalBytes  = static_cast<uint32_t>(totalBytes64);
    const bool                      allow128    = optimize && totalBytes >= 32;

    const MicroReg dstRegTmp   = codeGen.nextVirtualIntRegister();
    const MicroReg fill64Reg   = codeGen.nextVirtualIntRegister();
    const MicroReg fillScratch = elementSizeInBytes == 8 ? MicroReg::invalid() : codeGen.nextVirtualIntRegister();
    builder.emitLoadRegReg(dstRegTmp, dstReg, MicroOpBits::B64);
    emitBuildRepeatedFillReg64(builder, fill64Reg, fillScratch, fillValueReg, elementSizeInBytes);

    if (!allow128)
    {
        if (totalBytes <= unrollLimit)
        {
            emitMemSetUnrolled(builder, dstRegTmp, totalBytes, fill64Reg);
            return;
        }

        const MicroReg countReg = codeGen.nextVirtualIntRegister();
        emitMemSetLoop(builder, dstRegTmp, totalBytes, 8, fill64Reg, countReg);
        return;
    }

    emitMemSetChunk(builder, dstRegTmp, 0, 8, fill64Reg);
    emitMemSetChunk(builder, dstRegTmp, 8, 8, fill64Reg);

    const MicroReg fill128Reg = codeGen.nextVirtualFloatRegister();
    builder.emitLoadRegMem(fill128Reg, dstRegTmp, 0, MicroOpBits::B128);

    const uint32_t remainBytes = totalBytes - 16;
    if (!remainBytes)
        return;

    builder.emitOpBinaryRegImm(dstRegTmp, ApInt(16, 64), MicroOp::Add, MicroOpBits::B64);
    if (remainBytes <= unrollLimit)
    {
        emitMemFill128Unrolled(builder, dstRegTmp, remainBytes, fill128Reg, fill64Reg);
        return;
    }

    const MicroReg countReg = codeGen.nextVirtualIntRegister();
    emitMemFill128Loop(builder, dstRegTmp, remainBytes, fill128Reg, fill64Reg, countReg);
}

void CodeGenMemoryHelpers::emitMemRepeatCopy(CodeGen& codeGen, MicroReg dstReg, MicroReg srcAddressReg, const uint32_t elementSizeInBytes, const uint32_t elementCount)
{
    if (!elementSizeInBytes || !elementCount)
        return;

    const uint64_t totalBytes = static_cast<uint64_t>(elementSizeInBytes) * elementCount;
    SWC_ASSERT(totalBytes <= std::numeric_limits<uint32_t>::max());

    MicroBuilder&  builder  = codeGen.builder();
    const uint32_t memLimit = getUnrollMemLimit(codeGen.buildCfgBackend());
    if (elementSizeInBytes > memLimit)
    {
        if (elementCount == 1)
        {
            emitMemCopy(codeGen, dstReg, srcAddressReg, elementSizeInBytes);
            return;
        }

        const MicroReg      dstCursorReg = codeGen.nextVirtualIntRegister();
        const MicroReg      countReg     = codeGen.nextVirtualIntRegister();
        const MicroLabelRef loopLabel    = builder.createLabel();
        builder.emitLoadRegReg(dstCursorReg, dstReg, MicroOpBits::B64);
        builder.emitLoadRegImm(countReg, ApInt(elementCount, 64), MicroOpBits::B64);
        builder.placeLabel(loopLabel);
        emitMemCopy(codeGen, dstCursorReg, srcAddressReg, elementSizeInBytes);
        builder.emitOpBinaryRegImm(dstCursorReg, ApInt(elementSizeInBytes, 64), MicroOp::Add, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(countReg, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
        builder.emitCmpRegImm(countReg, ApInt(0, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::NotZero, MicroOpBits::B32, loopLabel);
        return;
    }

    const MicroReg dstRegTmp   = codeGen.nextVirtualIntRegister();
    const MicroReg srcRegTmp   = codeGen.nextVirtualIntRegister();
    const MicroReg tmpIntReg   = codeGen.nextVirtualIntRegister();
    const MicroReg tmpFloatReg = codeGen.nextVirtualFloatRegister();
    const MicroReg countReg    = codeGen.nextVirtualIntRegister();

    builder.emitLoadRegReg(dstRegTmp, dstReg, MicroOpBits::B64);
    builder.emitLoadRegReg(srcRegTmp, srcAddressReg, MicroOpBits::B64);

    if (totalBytes <= memLimit)
    {
        emitMemRepeatCopyUnrolled(builder, dstRegTmp, srcRegTmp, elementSizeInBytes, elementCount, tmpIntReg, tmpFloatReg);
        return;
    }

    emitMemRepeatCopyLoop(builder, dstRegTmp, srcRegTmp, elementSizeInBytes, elementCount, tmpIntReg, tmpFloatReg, countReg);
}

// Writing one byte value over a range is filling with a one-byte element, so both go through
// the same emitter: 'emitMemFill' is the one that knows when the fill is worth widening to a
// vector register.
void CodeGenMemoryHelpers::emitMemSet(CodeGen& codeGen, MicroReg dstReg, MicroReg fillValueReg, uint32_t sizeInBytes)
{
    emitMemFill(codeGen, dstReg, fillValueReg, 1, sizeInBytes);
}

void CodeGenMemoryHelpers::emitCStringCountReg(CodeGen& codeGen, MicroReg countReg, MicroReg cstrReg)
{
    MicroBuilder& builder = codeGen.builder();
    builder.emitClearReg(countReg, MicroOpBits::B64);

    const MicroLabelRef loopLabel = builder.createLabel();
    const MicroLabelRef doneLabel = builder.createLabel();
    builder.emitCmpRegImm(cstrReg, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, doneLabel);

    const MicroReg scanReg = codeGen.nextVirtualIntRegister();
    builder.emitLoadRegReg(scanReg, cstrReg, MicroOpBits::B64);
    builder.placeLabel(loopLabel);

    const MicroReg charReg = codeGen.nextVirtualIntRegister();
    builder.emitLoadRegMem(charReg, scanReg, 0, MicroOpBits::B8);
    builder.emitCmpRegImm(charReg, ApInt(0, 64), MicroOpBits::B8);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, doneLabel);
    builder.emitOpBinaryRegImm(scanReg, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(countReg, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, loopLabel);
    builder.placeLabel(doneLabel);
}

CodeGenMemoryHelpers::ElementLoop CodeGenMemoryHelpers::beginElementLoop(CodeGen& codeGen, MicroReg addressReg, MicroReg countReg)
{
    MicroBuilder& builder = codeGen.builder();
    ElementLoop   loop;
    loop.loopLabel = builder.createLabel();
    loop.doneLabel = builder.createLabel();
    loop.cursorReg = codeGen.nextVirtualIntRegister();
    loop.iterReg   = codeGen.nextVirtualIntRegister();
    builder.emitLoadRegReg(loop.cursorReg, addressReg, MicroOpBits::B64);
    builder.emitLoadRegReg(loop.iterReg, countReg, MicroOpBits::B64);
    builder.emitCmpRegImm(loop.iterReg, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, loop.doneLabel);
    builder.placeLabel(loop.loopLabel);
    return loop;
}

void CodeGenMemoryHelpers::endElementLoop(CodeGen& codeGen, const ElementLoop& loop, uint64_t elementSize)
{
    MicroBuilder& builder = codeGen.builder();
    builder.emitOpBinaryRegImm(loop.cursorReg, ApInt(elementSize, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(loop.iterReg, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitCmpRegImm(loop.iterReg, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::NotZero, MicroOpBits::B32, loop.loopLabel);
    builder.placeLabel(loop.doneLabel);
}

void CodeGenMemoryHelpers::emitMemZero(CodeGen& codeGen, MicroReg dstReg, uint32_t sizeInBytes)
{
    if (!sizeInBytes)
        return;

    MicroBuilder&                   builder     = codeGen.builder();
    const Runtime::BuildCfgBackend& buildCfg    = builder.backendBuildCfg();
    const bool                      optimize    = buildCfg.optimizes();
    const bool                      allow128    = optimize && sizeInBytes >= 16;
    const bool                      needs64Zero = !allow128 || (sizeInBytes % 16) != 0;
    const uint32_t                  unrollLimit = getUnrollMemLimit(buildCfg);

    const MicroReg dstRegTmp  = codeGen.nextVirtualIntRegister();
    const MicroReg zeroReg    = needs64Zero ? codeGen.nextVirtualIntRegister() : MicroReg::invalid();
    const MicroReg zero128Reg = allow128 ? codeGen.nextVirtualFloatRegister() : MicroReg::invalid();
    builder.emitLoadRegReg(dstRegTmp, dstReg, MicroOpBits::B64);
    if (needs64Zero)
        builder.emitClearReg(zeroReg, MicroOpBits::B64);
    if (allow128)
        builder.emitClearReg(zero128Reg, MicroOpBits::B128);

    if (!optimize)
    {
        if (sizeInBytes <= unrollLimit)
        {
            emitMemZeroUnrolled(builder, dstRegTmp, sizeInBytes, false, zeroReg, zero128Reg);
            return;
        }

        const MicroReg countReg = codeGen.nextVirtualIntRegister();
        emitMemZeroLoop(builder, dstRegTmp, sizeInBytes, 8, zeroReg, zero128Reg, countReg);
        return;
    }

    if (sizeInBytes <= unrollLimit)
    {
        emitMemZeroUnrolled(builder, dstRegTmp, sizeInBytes, allow128, zeroReg, zero128Reg);
        return;
    }

    const MicroReg countReg  = codeGen.nextVirtualIntRegister();
    const uint32_t chunkSize = allow128 ? 16 : 8;
    emitMemZeroLoop(builder, dstRegTmp, sizeInBytes, chunkSize, zeroReg, zero128Reg, countReg);
}

bool CodeGenMemoryHelpers::tryEmitMemZeroElements(CodeGen& codeGen, MicroReg dstReg, MicroReg countReg, uint32_t elementSize)
{
    constexpr uint32_t VectorBytes = 16;
    if (!codeGen.buildCfgBackend().optimizes() || elementSize >= VectorBytes || !std::has_single_bit(elementSize))
        return false;

    // Count in elements so that the vector stores cover only complete groups. The destination
    // need not be aligned and a zero count reaches the scalar tail without touching it.
    MicroBuilder& builder         = codeGen.builder();
    const auto    vectorElements  = ApInt(VectorBytes / elementSize, 64);
    const auto    vectorLoopLabel = builder.createLabel();
    const auto    tailLabel       = builder.createLabel();
    const auto    cursorReg       = codeGen.nextVirtualIntRegister();
    const auto    remainingReg    = codeGen.nextVirtualIntRegister();
    const auto    vectorZeroReg   = codeGen.nextVirtualFloatRegister();

    builder.emitLoadRegReg(cursorReg, dstReg, MicroOpBits::B64);
    builder.emitLoadRegReg(remainingReg, countReg, MicroOpBits::B64);
    builder.emitCmpRegImm(remainingReg, vectorElements, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, tailLabel);
    builder.emitClearReg(vectorZeroReg, MicroOpBits::B128);
    builder.placeLabel(vectorLoopLabel);
    emitMemZeroChunk(builder, cursorReg, 0, VectorBytes, MicroReg::invalid(), vectorZeroReg);
    builder.emitOpBinaryRegImm(cursorReg, ApInt(VectorBytes, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(remainingReg, vectorElements, MicroOp::Subtract, MicroOpBits::B64);
    builder.emitCmpRegImm(remainingReg, vectorElements, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, vectorLoopLabel);
    builder.placeLabel(tailLabel);

    const auto tail = beginElementLoop(codeGen, cursorReg, remainingReg);
    emitMemZero(codeGen, tail.cursorReg, elementSize);
    endElementLoop(codeGen, tail, elementSize);
    return true;
}

bool CodeGenMemoryHelpers::emitZeroOrSparsePayloadBytes(CodeGen& codeGen, MicroReg dstAddressReg, std::span<const std::byte> rawBytes, bool allowNonZeroStores)
{
    if (rawBytes.empty())
        return true;

    if (std::ranges::all_of(rawBytes, [](const std::byte value) { return value == std::byte{}; }))
    {
        CodeGenMemoryHelpers::emitMemZero(codeGen, dstAddressReg, static_cast<uint32_t>(rawBytes.size()));
        return true;
    }
    if (!allowNonZeroStores)
        return false;

    constexpr uint32_t sparseChunkSize  = 8;
    constexpr uint32_t sparseStoreLimit = 4;
    if (rawBytes.size() >= sparseChunkSize * 2ull && (rawBytes.size() % sparseChunkSize) == 0)
    {
        std::array<uint32_t, sparseStoreLimit> nonZeroOffsets{};
        uint32_t                               nonZeroChunks = 0;
        for (uint32_t off = 0; off < rawBytes.size(); off += sparseChunkSize)
        {
            for (uint32_t i = 0; i < sparseChunkSize; ++i)
            {
                if (rawBytes[off + i] != std::byte{})
                {
                    if (nonZeroChunks < sparseStoreLimit)
                        nonZeroOffsets[nonZeroChunks] = off;
                    ++nonZeroChunks;
                    break;
                }
            }

            if (nonZeroChunks > sparseStoreLimit)
                break;
        }

        if (nonZeroChunks <= sparseStoreLimit)
        {
            MicroBuilder& builder = codeGen.builder();
            CodeGenMemoryHelpers::emitMemZero(codeGen, dstAddressReg, static_cast<uint32_t>(rawBytes.size()));
            // Classification already located every store. Read only those chunks
            // instead of scanning the mostly zero payload again.
            for (uint32_t index = 0; index < nonZeroChunks; ++index)
            {
                const uint32_t off   = nonZeroOffsets[index];
                uint64_t       value = 0;
                for (uint32_t i = 0; i < sparseChunkSize; ++i)
                    value |= static_cast<uint64_t>(static_cast<uint8_t>(rawBytes[off + i])) << (i * 8);
                builder.emitLoadMemImm(dstAddressReg, off, ApInt(value, 64), MicroOpBits::B64);
            }

            return true;
        }
    }

    return false;
}

void CodeGenMemoryHelpers::emitMemMove(CodeGen& codeGen, MicroReg dstReg, MicroReg srcAddressReg, uint32_t sizeInBytes)
{
    if (!sizeInBytes)
        return;

    MicroBuilder&                   builder     = codeGen.builder();
    const Runtime::BuildCfgBackend& buildCfg    = builder.backendBuildCfg();
    const bool                      optimize    = buildCfg.optimizes();
    const bool                      allow128    = optimize && sizeInBytes >= 16;
    const uint32_t                  unrollLimit = getUnrollMemLimit(buildCfg);

    const MicroReg dstRegTmp   = codeGen.nextVirtualIntRegister();
    const MicroReg srcReg      = codeGen.nextVirtualIntRegister();
    const MicroReg tmpIntReg   = codeGen.nextVirtualIntRegister();
    const MicroReg tmpFloatReg = allow128 ? codeGen.nextVirtualFloatRegister() : MicroReg::invalid();

    builder.emitLoadRegReg(dstRegTmp, dstReg, MicroOpBits::B64);
    builder.emitLoadRegReg(srcReg, srcAddressReg, MicroOpBits::B64);

    const MicroLabelRef forwardLabel = builder.createLabel();
    const MicroLabelRef doneLabel    = builder.createLabel();

    builder.emitCmpRegReg(dstRegTmp, srcReg, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, forwardLabel);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, doneLabel);

    const MicroReg srcEndReg = codeGen.nextVirtualIntRegister();
    builder.emitLoadRegReg(srcEndReg, srcReg, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(srcEndReg, ApInt(sizeInBytes, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitCmpRegReg(dstRegTmp, srcEndReg, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::AboveOrEqual, MicroOpBits::B32, forwardLabel);

    if (!optimize)
    {
        if (sizeInBytes <= unrollLimit)
        {
            builder.emitOpBinaryRegImm(srcReg, ApInt(sizeInBytes, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitOpBinaryRegImm(dstRegTmp, ApInt(sizeInBytes, 64), MicroOp::Add, MicroOpBits::B64);
            emitMemCopyUnrolledBackward(builder, dstRegTmp, srcReg, sizeInBytes, false, tmpIntReg, tmpFloatReg);
        }
        else
        {
            const MicroReg countReg = codeGen.nextVirtualIntRegister();
            emitMemCopyLoopBackward(builder, dstRegTmp, srcReg, sizeInBytes, 8, tmpIntReg, tmpFloatReg, countReg);
        }
    }
    else
    {
        if (sizeInBytes <= unrollLimit)
        {
            builder.emitOpBinaryRegImm(srcReg, ApInt(sizeInBytes, 64), MicroOp::Add, MicroOpBits::B64);
            builder.emitOpBinaryRegImm(dstRegTmp, ApInt(sizeInBytes, 64), MicroOp::Add, MicroOpBits::B64);
            emitMemCopyUnrolledBackward(builder, dstRegTmp, srcReg, sizeInBytes, allow128, tmpIntReg, tmpFloatReg);
        }
        else
        {
            const MicroReg countReg  = codeGen.nextVirtualIntRegister();
            const uint32_t chunkSize = allow128 ? 16 : 8;
            emitMemCopyLoopBackward(builder, dstRegTmp, srcReg, sizeInBytes, chunkSize, tmpIntReg, tmpFloatReg, countReg);
        }
    }

    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);
    builder.placeLabel(forwardLabel);

    if (!optimize)
    {
        if (sizeInBytes <= unrollLimit)
        {
            emitMemCopyUnrolled(builder, dstRegTmp, srcReg, sizeInBytes, false, tmpIntReg, tmpFloatReg);
        }
        else
        {
            const MicroReg countReg = codeGen.nextVirtualIntRegister();
            emitMemCopyLoop(builder, dstRegTmp, srcReg, sizeInBytes, 8, tmpIntReg, tmpFloatReg, countReg);
        }
    }
    else
    {
        if (sizeInBytes <= unrollLimit)
        {
            emitMemCopyUnrolled(builder, dstRegTmp, srcReg, sizeInBytes, allow128, tmpIntReg, tmpFloatReg);
        }
        else
        {
            const MicroReg countReg  = codeGen.nextVirtualIntRegister();
            const uint32_t chunkSize = allow128 ? 16 : 8;
            emitMemCopyLoop(builder, dstRegTmp, srcReg, sizeInBytes, chunkSize, tmpIntReg, tmpFloatReg, countReg);
        }
    }

    builder.placeLabel(doneLabel);
}

void CodeGenMemoryHelpers::emitMemCompare(CodeGen& codeGen, MicroReg outResultReg, MicroReg leftAddressReg, MicroReg rightAddressReg, uint32_t sizeInBytes)
{
    MicroBuilder&                   builder     = codeGen.builder();
    const Runtime::BuildCfgBackend& buildCfg    = builder.backendBuildCfg();
    const uint32_t                  unrollLimit = getUnrollMemLimit(buildCfg);
    const bool                      allow128    = buildCfg.optimizes() && sizeInBytes >= 16;

    if (!sizeInBytes)
    {
        builder.emitClearReg(outResultReg, MicroOpBits::B64);
        return;
    }

    // The scan that decides the answer restarts from the operands, so the blocks below get their
    // own cursors to advance.
    const MicroReg leftReg  = codeGen.nextVirtualIntRegister();
    const MicroReg rightReg = codeGen.nextVirtualIntRegister();
    builder.emitLoadRegReg(leftReg, leftAddressReg, MicroOpBits::B64);
    builder.emitLoadRegReg(rightReg, rightAddressReg, MicroOpBits::B64);

    const MicroLabelRef mismatchLabel = builder.createLabel();
    const MicroLabelRef doneLabel     = builder.createLabel();

    if (sizeInBytes <= unrollLimit)
    {
        emitMemCompareUnrolled(codeGen, leftReg, rightReg, sizeInBytes, allow128, mismatchLabel);
    }
    else
    {
        const MicroReg countReg  = codeGen.nextVirtualIntRegister();
        const uint32_t chunkSize = allow128 ? 16 : 8;
        emitMemCompareLoop(codeGen, leftReg, rightReg, sizeInBytes, chunkSize, countReg, mismatchLabel);
    }

    builder.emitClearReg(outResultReg, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);

    builder.placeLabel(mismatchLabel);
    emitMemCompareFirstDifference(codeGen, outResultReg, leftAddressReg, rightAddressReg);

    builder.placeLabel(doneLabel);
}

SWC_END_NAMESPACE();
