#pragma once
#include "Backend/Micro/MicroReg.h"
#include "Backend/Micro/MicroTypes.h"
#include "Compiler/Lexer/SourceCodeRange.h"
#include "Support/Core/RefTypes.h"
#include "Support/Core/Result.h"

SWC_BEGIN_NAMESPACE();

class CodeGen;
class MicroBuilder;
class SymbolVariable;
class TypeInfo;
struct CodeGenNodePayload;
class WarningPolicy;

namespace CodeGenMemoryHelpers
{
    // Emit each element body between beginElementLoop and endElementLoop;
    // cursorReg addresses the current element among count consecutive elements.
    struct ElementLoop
    {
        MicroLabelRef loopLabel;
        MicroLabelRef doneLabel;
        MicroReg      cursorReg;
        MicroReg      iterReg;
    };

    // Ends a loop that counts 'countReg' down to zero.
    void emitCountdownJump(MicroBuilder& builder, MicroReg countReg, MicroLabelRef loopLabel);

    ElementLoop beginElementLoop(CodeGen& codeGen, MicroReg addressReg, MicroReg countReg);
    void        endElementLoop(CodeGen& codeGen, const ElementLoop& loop, uint64_t elementSize);

    void emitGlobalVariableAddress(CodeGen& codeGen, MicroReg reg, const SymbolVariable& symVar);

    void emitConvertFloatToInt(CodeGen& codeGen, MicroReg dstReg, MicroReg srcReg, const TypeInfo& srcType, const TypeInfo& dstType);
    void emitConvertIntToFloat(CodeGen& codeGen, MicroReg dstReg, MicroReg srcReg, MicroOpBits srcOpBits, MicroOpBits dstOpBits, bool unsignedSource);

    void     loadOperandToRegister(MicroReg& outReg, CodeGen& codeGen, const CodeGenNodePayload& payload, TypeRef regTypeRef, MicroOpBits opBits);
    MicroReg materializeScalarPayloadForStore(CodeGen& codeGen, const CodeGenNodePayload& srcPayload, TypeRef srcTypeRef, TypeRef targetTypeRef);
    void     storePayloadToAddress(CodeGen& codeGen, MicroReg dstReg, const CodeGenNodePayload& srcPayload, uint32_t copySize);

    Result emitDynamicIdentity(CodeGen& codeGen, TypeRef typeRef, MicroReg dstReg);
    void   emitCopyPreservingDynamicIdentity(CodeGen& codeGen, const TypeInfo& originalType, MicroReg dstReg, MicroReg srcReg);

    void emitMemCopy(CodeGen& codeGen, MicroReg dstReg, MicroReg srcAddressReg, uint32_t sizeInBytes, const SourceCodeRef& sourceCodeRef = SourceCodeRef::invalid(), const SourceCodeRef& destinationCodeRef = SourceCodeRef::invalid(), std::optional<const WarningPolicy*> sourcePolicy = std::nullopt);
    void emitMemFill(CodeGen& codeGen, MicroReg dstReg, MicroReg fillValueReg, uint32_t elementSizeInBytes, uint32_t elementCount);
    void emitMemRepeatCopy(CodeGen& codeGen, MicroReg dstReg, MicroReg srcAddressReg, uint32_t elementSizeInBytes, uint32_t elementCount);
    void emitMemSet(CodeGen& codeGen, MicroReg dstReg, MicroReg fillValueReg, uint32_t sizeInBytes);
    void emitMemZero(CodeGen& codeGen, MicroReg dstReg, uint32_t sizeInBytes);
    bool tryEmitMemZeroElements(CodeGen& codeGen, MicroReg dstReg, MicroReg countReg, uint32_t elementSize);
    bool emitZeroOrSparsePayloadBytes(CodeGen& codeGen, MicroReg dstAddressReg, std::span<const std::byte> rawBytes, bool allowNonZeroStores);
    void emitMemMove(CodeGen& codeGen, MicroReg dstReg, MicroReg srcAddressReg, uint32_t sizeInBytes);
    void emitMemCompare(CodeGen& codeGen, MicroReg outResultReg, MicroReg leftAddressReg, MicroReg rightAddressReg, uint32_t sizeInBytes);

    void emitCStringCountReg(CodeGen& codeGen, MicroReg countReg, MicroReg cstrReg);
}

SWC_END_NAMESPACE();
