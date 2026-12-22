#pragma once
#include "Backend/ABI/Abi.SystemV.h"
#include "Backend/Micro/MicroReg.h"
#include "Backend/Micro/MicroTypes.h"
#include "Support/Core/RefTypes.h"
#include "Support/Core/Result.h"

SWC_BEGIN_NAMESPACE();

class CodeGen;
class SymbolFunction;
class SymbolVariable;
class Sema;
class TypeInfo;
struct AstNode;
enum class CallConvKind : uint8_t;
struct CallConv;
struct CodeGenNodePayload;

namespace ABITypeNormalize
{
    struct NormalizedType;
}

namespace SemaError
{
    enum class ReportLocation;
}

namespace CodeGenFunctionHelpers
{
    // Reports a failure sema should have ruled out, naming the function being generated.
    Result raiseInternalFailure(CodeGen& codeGen, AstNodeRef errorNodeRef, SemaError::ReportLocation location, std::string_view because);
    Result emitMoveValue(CodeGen& codeGen, TypeRef typeRef, MicroReg dstReg, MicroReg sourceReg, AstNodeRef sourceRef);

    struct FunctionParameterInfo
    {
        uint32_t slotIndex     = 0;
        uint32_t registerIndex = UINT32_MAX;
        uint64_t stackOffset   = 0;

        MicroOpBits opBits            = MicroOpBits::Zero;
        bool        isFloat           = false;
        bool        isSigned          = false;
        bool        isIndirect        = false;
        bool        needsIndirectCopy = false;
        bool        isRegisterArg     = false;
        uint8_t     numBits           = 0;
        bool        isSystemVStorage  = false;

        // Storage parameters pack their two eightbyte lane indices in registerIndex.
        SystemVAbi::ArgumentLocation systemVLocation() const
        {
            if (!isRegisterArg)
                return {{}, stackOffset - 2 * sizeof(void*), true};
            return {{static_cast<uint8_t>(registerIndex), static_cast<uint8_t>(registerIndex >> 8)}, 0, false};
        }
    };

    static_assert(sizeof(FunctionParameterInfo) == 24);

    // The parameter symbol the function itself declares for 'symVar', when 'symVar' is a
    // clone that carries the same slot or name. Null when 'symVar' already is the canonical one.
    const SymbolVariable* resolveCanonicalParameter(const SymbolFunction& symbolFunc, const SymbolVariable& symVar);

    // The size and alignment a value of this type takes on the stack. False when it takes none.
    bool tryGetSizedTypeLayout(uint32_t& outSize, uint32_t& outAlignment, CodeGen& codeGen, const TypeInfo& typeInfo);

    // Appends the variable to the frame, and grows `frameSize` past it.
    void assignLocalStackSlot(SymbolVariable& symVar, uint64_t& frameSize, uint32_t size, uint32_t alignment);

    // Appends every local of the function that needs a place of its own in the frame.
    void assignLocalStackSlots(CodeGen& codeGen, uint64_t& frameSize, uint32_t& frameAlignment);

    // Opens the local stack frame: reserves it on the stack and pins its base in a virtual
    // register constrained to a callee-saved one, so the base survives every call the body makes.
    void emitLocalStackFramePrologue(CodeGen& codeGen, CallConvKind callConvKind);
    void emitLocalStackFrameEpilogue(CodeGen& codeGen, CallConvKind callConvKind);

    bool               functionUsesIndirectReturnStorage(CodeGen& codeGen, const SymbolFunction& symbolFunc);
    bool               usesCallerReturnStorage(CodeGen& codeGen, const SymbolVariable& symVar);
    CodeGenNodePayload resolveCallerReturnStoragePayload(CodeGen& codeGen, const SymbolVariable& symVar);
    void               emitCompilerRunReturnValue(CodeGen& codeGen, CallConvKind callConvKind, TypeRef returnTypeRef, MicroReg outputStorageReg, MicroReg payloadReg, bool payloadLValue, const ABITypeNormalize::NormalizedType& normalizedRet);

    CodeGenNodePayload resolveClosureCapturePayload(CodeGen& codeGen, const SymbolVariable& symVar);
    CodeGenNodePayload resolveStoredVariablePayload(CodeGen& codeGen, const SymbolVariable& symVar);

    FunctionParameterInfo functionParameterInfo(CodeGen& codeGen, const SymbolFunction& symbolFunc, const SymbolVariable& symVar, bool hasIndirectReturnArg, bool hasClosureContextArg);
    FunctionParameterInfo functionParameterInfo(CodeGen& codeGen, const SymbolFunction& symbolFunc, const SymbolVariable& symVar);
    void                  fillFunctionParameterInfos(CodeGen& codeGen, std::span<FunctionParameterInfo> outParamInfos, const SymbolFunction& symbolFunc, bool hasIndirectReturnArg, bool hasClosureContextArg);
    void                  fillFunctionParameterInfos(CodeGen& codeGen, std::span<FunctionParameterInfo> outParamInfos, const SymbolFunction& symbolFunc);
    bool                  canUseIncomingIndirectParameterAsAddressableParameter(CodeGen& codeGen, const SymbolFunction& symbolFunc, const SymbolVariable& symVar, const FunctionParameterInfo* paramInfo = nullptr);
    bool                  isBorrowedIndirectParameter(CodeGen& codeGen, const SymbolFunction& symbolFunc, const SymbolVariable& symVar, const FunctionParameterInfo* paramInfo = nullptr);
    bool                  isByValueAggregateParameter(CodeGen& codeGen, const SymbolFunction& symbolFunc, const SymbolVariable& symVar, const FunctionParameterInfo* paramInfo = nullptr);

    // ABI-indirect value handles (strings, slices, interfaces, any) are read-only
    // for the duration of a call.
    bool isImmutableIndirectParameter(CodeGen& codeGen, const SymbolVariable& symVar, const FunctionParameterInfo& paramInfo);

    // Mark the address register immutable for optimization. Handles have no
    // lifecycle or mutable receiver, so forwarding them preserves the mark.
    void markImmutableIndirectParameter(CodeGen& codeGen, const SymbolVariable& symVar, const FunctionParameterInfo& paramInfo, MicroReg reg);

    void               materializeSystemVStorageParameters(CodeGen& codeGen, const SymbolFunction& symbolFunc, std::span<const FunctionParameterInfo> paramInfos);
    void               emitLoadFunctionParameterToReg(CodeGen& codeGen, const SymbolFunction& symbolFunc, const FunctionParameterInfo& paramInfo, MicroReg dstReg);
    CodeGenNodePayload materializeFunctionParameter(CodeGen& codeGen, const SymbolFunction& symbolFunc, const SymbolVariable& symVar, const FunctionParameterInfo* paramInfo = nullptr);

    uint32_t checkedTypeSizeInBytes(CodeGen& codeGen, const TypeInfo& typeInfo);
    bool     shouldMaterializeAddressBackedValue(CodeGen& codeGen, const TypeInfo& typeInfo, bool isIndirect, bool isFloat, uint8_t numBits);

    Result emitTypeDefaultValue(CodeGen& codeGen, TypeRef typeRef, MicroReg dstAddressReg);
    Result emitMovedFromDefaultValue(CodeGen& codeGen, TypeRef typeRef, MicroReg dstAddressReg);
    Result emitTypeDefaultValue(CodeGen& codeGen, TypeRef typeRef, MicroReg dstAddressReg, uint32_t count);
    Result emitTypeDefaultValue(CodeGen& codeGen, TypeRef typeRef, MicroReg dstAddressReg, MicroReg countReg);
    Result emitStructDefaultValue(CodeGen& codeGen, const TypeInfo& declaredType, MicroReg dstAddressReg);
    Result emitStructDefaultValue(CodeGen& codeGen, const TypeInfo& declaredType, MicroReg dstAddressReg, uint32_t count);
    Result emitStructDefaultValue(CodeGen& codeGen, const TypeInfo& declaredType, MicroReg dstAddressReg, MicroReg countReg);

    void emitStackPointerSubtract(CodeGen& codeGen, const CallConv& callConv, uint64_t sizeInBytes, MicroReg scratchReg);

    bool tryUseDirectVarInitStorage(CodeGen& codeGen, AstNodeRef nodeRef, TypeRef typeRef, MicroReg& outStorageReg, SymbolVariable*& outStorageSym);
    bool tryUseDirectReturnStorage(CodeGen& codeGen, AstNodeRef nodeRef, TypeRef typeRef, MicroReg& outStorageReg, SymbolVariable*& outStorageSym);
    bool tryUseShortBodyReturnStorage(CodeGen& codeGen, AstNodeRef nodeRef, TypeRef typeRef, MicroReg& outStorageReg);

    bool isFreshAggregateLiteral(CodeGen& codeGen, AstNodeRef nodeRef);
    bool isOwnedCallResult(CodeGen& codeGen, AstNodeRef nodeRef);

    bool needsPersistentCompilerRunReturn(const TaskContext& ctx, TypeRef typeRef);
    void emitPersistCompilerRunValue(CodeGen& codeGen, TypeRef typeRef, MicroReg dstStorageReg, MicroReg srcStorageReg, MicroReg localStackBaseReg, uint32_t localStackSize);

    Result emitFallibleWrapperPreNode(CodeGen& codeGen, AstNodeRef nodeRef);
    Result emitFallibleWrapperPostNode(CodeGen& codeGen, AstNodeRef nodeRef);
}

SWC_END_NAMESPACE();
