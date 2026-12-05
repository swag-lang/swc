#pragma once
#include "Backend/ABI/ABICall.h"
#include "Backend/Micro/MicroReg.h"
#include "Support/Core/RefTypes.h"
#include "Support/Core/Result.h"
#include "Support/Core/SmallVector.h"

SWC_BEGIN_NAMESPACE();

struct CallConv;
class CodeGen;
class SymbolFunction;
struct CodeGenNodePayload;
struct ResolvedCallArgument;

namespace CodeGenCallHelpers
{
    SymbolFunction* selectedCallFunction(CodeGen& codeGen, AstNodeRef callRef);
    Result          codeGenCallExprCommon(CodeGen& codeGen, AstNodeRef calleeRef, SymbolFunction* selectedFunction = nullptr);

    bool materializeTypedConstantPayload(CodeGen& codeGen, CodeGenNodePayload& outPayload, TypeRef targetTypeRef, ConstantRef constantRef);

    Result emitCallWithResolvedArgs(CodeGen& codeGen, AstNodeRef callRef, const SymbolFunction& calledFunction, std::span<const ResolvedCallArgument> args);
    Result emitCallWithResolvedArgsToReg(CodeGen& codeGen, AstNodeRef callRef, const SymbolFunction& calledFunction, std::span<const ResolvedCallArgument> args, MicroReg resultReg);

    Result emitFallibleFailureJump(CodeGen& codeGen);
    Result emitFallibleCastFailure(CodeGen& codeGen);
    Result emitFallibleFailureJumpIfHasError(CodeGen& codeGen);
    bool   isReturnedTryWithPlainFailure(CodeGen& codeGen, const SymbolFunction& calledFunction, bool resultInCallerStorage);
    bool   canReadErrorFlagInline(const CodeGen& codeGen);
    bool   canReadContextThreadSlot(const CodeGen& codeGen);
    void   emitLoadContextFromThreadSlot(CodeGen& codeGen, MicroReg contextReg, MicroLabelRef slowLabel);

    void isolatePreparedRegisterArgSources(CodeGen& codeGen, const CallConv& callConv, SmallVector<ABICall::PreparedArg>& args);
    void emitPreparedCall(CodeGen& codeGen, const SymbolFunction& function, const CallConv& callConv, SmallVector<ABICall::PreparedArg>& preparedArgs);
    void appendPreparedValueArg(SmallVector<ABICall::PreparedArg>& outArgs, CodeGen& codeGen, const CallConv& callConv, const CodeGenNodePayload& operandPayload, TypeRef argTypeRef);
    void appendDirectPreparedArg(SmallVector<ABICall::PreparedArg>& outArgs, CodeGen& codeGen, const CallConv& callConv, TypeRef argTypeRef, MicroReg srcReg);

    Result emitRuntimeCallWithDirectArgs(CodeGen& codeGen, const SymbolFunction& runtimeFunction, std::span<const MicroReg> argRegs);
    Result emitRuntimeCallWithDirectArgsToReg(CodeGen& codeGen, const SymbolFunction& runtimeFunction, std::span<const MicroReg> argRegs, MicroReg resultReg);
}

SWC_END_NAMESPACE();
