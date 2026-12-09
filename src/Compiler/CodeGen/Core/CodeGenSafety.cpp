#include "pch.h"
#include "Compiler/CodeGen/Core/CodeGenSafety.h"
#include "Backend/ABI/ABICall.h"
#include "Backend/ABI/ABITypeNormalize.h"
#include "Backend/ABI/CallConv.h"
#include "Backend/Micro/MicroBuilder.h"
#include "Backend/Micro/MicroGuardReport.h"
#include "Backend/RuntimeContext.h"
#include "Compiler/CodeGen/Core/CodeGen.h"
#include "Compiler/CodeGen/Core/CodeGenArrayTraversal.h"
#include "Compiler/CodeGen/Core/CodeGenCallHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenCompareHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenConstantHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenExprView.h"
#include "Compiler/CodeGen/Core/CodeGenFunctionHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenMemoryHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenTaggedHelpers.h"
#include "Compiler/CodeGen/Core/CodeGenTypeHelpers.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Ast/Sema.Loop.h"
#include "Compiler/Sema/Constant/ConstantHelpers.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Constant/ConstantValue.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Helpers/SemaInline.h"
#include "Compiler/Sema/Helpers/SemaTagged.h"
#include "Compiler/Sema/Symbol/IdentifierManager.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/Sema/Type/TypeInfo.h"
#include "Main/CompilerInstance.h"
#include "Support/Math/Helpers.h"
#include "Support/Report/Assert.h"
#include "Support/Report/Diagnostic.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    // Byte pattern stored into storage abandoned by '#move'/'#relocate' or freed by a drop,
    // when 'SafetyWhat::Lifecycle' is active. Mirrors the allocator's AllocByte/FreeByte.
    constexpr uint64_t K_LIFECYCLE_POISON_BYTE = 0xDD;

    Result emitTypedLifecyclePoison(CodeGen& codeGen, MicroReg addressReg, const TypeInfo& originalType)
    {
        const TypeInfo& type = originalType.unwrapAliasEnumTypeOrSelf(codeGen.ctx());
        if (!SymbolStruct::typeHasDynamicStorage(codeGen.ctx(), type))
            return CodeGenSafety::emitLifecyclePoison(codeGen, addressReg, type.sizeOf(codeGen.ctx()));

        // Identity belongs to the storage, including when a moved-from base is later assigned
        // a new value. Poison user fields without corrupting the enclosing object's identity.
        if (type.isArray())
            return CodeGenArrayTraversal::emit(codeGen, addressReg, type, [&](const TypeInfo& elementType, MicroReg elementReg) {
                return emitTypedLifecyclePoison(codeGen, elementReg, elementType);
            });

        for (const SymbolVariable* field : type.payloadSymStruct().fields())
            SWC_RESULT(emitTypedLifecyclePoison(codeGen, codeGen.offsetAddressReg(addressReg, field->offset()), codeGen.typeMgr().get(field->typeRef())));

        return Result::Continue;
    }

    bool hasRuntimeSafety(const CodeGen& codeGen, const Runtime::SafetyWhat what)
    {
        const auto* nodePayload = codeGen.loweringPayload(codeGen.curNodeRef());
        return nodePayload && nodePayload->hasRuntimeSafety(what);
    }

    MicroOpBits nullPresenceBits(CodeGen& codeGen, const TypeInfo& type)
    {
        const uint64_t size = type.sizeOf(codeGen.ctx());
        if (size > sizeof(uint64_t))
            return MicroOpBits::B64;

        const MicroOpBits numericBits = CodeGenTypeHelpers::numericOrBoolBits(type);
        if (numericBits != MicroOpBits::Zero)
            return numericBits;

        const MicroOpBits storageBits = CodeGenTypeHelpers::bitsFromStorageSize(size);
        return storageBits != MicroOpBits::Zero ? storageBits : MicroOpBits::B64;
    }

    SymbolFunction* runtimeSafetyPanicFunction(CodeGen& codeGen, const CodeGenLoweringPayload* nodePayload = nullptr)
    {
        if (nodePayload && nodePayload->runtimeFunctionSymbol != nullptr)
            return nodePayload->runtimeFunctionSymbol;

        const auto* payload = codeGen.loweringPayload(codeGen.curNodeRef());
        if (payload && payload->runtimeFunctionSymbol != nullptr)
            return payload->runtimeFunctionSymbol;

        return codeGen.compiler().runtimeFunctionSymbol(IdentifierManager::RuntimeFunctionKind::SafetyPanic);
    }

    // Names the guard class on every call emitted after 'previous', so the guard report can
    // tell which checks reach generated code once the passes have removed the proven ones.
    void markGuardCalls(CodeGen& codeGen, const MicroInstrRef previous, const Runtime::SafetyWhat what)
    {
        auto& instructions = codeGen.builder().instructions();
        for (MicroInstrRef ref = instructions.findNextInstructionRef(previous); ref.isValid(); ref = instructions.findNextInstructionRef(ref))
        {
            auto* instruction = instructions.ptr(ref);
            if (MicroInstr::info(instruction->op).flags.has(MicroInstrFlagsE::IsCallInstruction))
                instruction->guardClass = MicroGuardReport::guardClass(what);
        }
    }

    Result emitRuntimePanicCall(CodeGen& codeGen, const Runtime::SafetyWhat what, SymbolFunction& runtimeFunction, const AstNode& node, std::span<const MicroReg> reportArgs)
    {
        codeGen.function().addCallDependency(&runtimeFunction);
        const auto& parameters = runtimeFunction.parameters();
        SWC_ASSERT(parameters.size() == reportArgs.size() + 1);

        const CallConv& callConv = CallConv::get(runtimeFunction.callConvKind());

        SmallVector<ABICall::PreparedArg> preparedArgs;
        preparedArgs.reserve(parameters.size());
        for (size_t i = 0; i < reportArgs.size(); ++i)
            CodeGenCallHelpers::appendDirectPreparedArg(preparedArgs, codeGen, callConv, parameters[i]->typeRef(), reportArgs[i]);

        ConstantRef sourceLocCstRef = ConstantRef::invalid();
        SWC_RESULT(ConstantHelpers::makeSourceCodeLocation(codeGen.sema(), sourceLocCstRef, node));
        SWC_ASSERT(sourceLocCstRef.isValid());
        const auto sourceLocArg = CodeGenConstantHelpers::makeAddressPayloadFromConstant(codeGen, sourceLocCstRef);
        CodeGenCallHelpers::appendDirectPreparedArg(preparedArgs, codeGen, callConv, parameters.back()->typeRef(), sourceLocArg.reg);

        const MicroInstrRef previous = codeGen.builder().instructions().lastInstructionRef();
        CodeGenCallHelpers::emitPreparedCall(codeGen, runtimeFunction, callConv, preparedArgs);
        markGuardCalls(codeGen, previous, what);

        // The report never comes back. Ending its path here leaves nothing live across the
        // call, so the passing path keeps its registers instead of preserving them for a
        // continuation that cannot run.
        if (runtimeFunction.attributes().hasRtFlag(RtAttributeFlagsE::NoReturn))
            codeGen.builder().emitTrap();

        return Result::Continue;
    }

    Result emitRuntimePanicCall(CodeGen& codeGen, const Runtime::SafetyWhat what, SymbolFunction& runtimeFunction, const AstNode& node, std::string_view message)
    {
        const ConstantRef messageCstRef = CodeGenConstantHelpers::materializeRuntimeStringConstant(codeGen, codeGen.typeMgr().typeString(), message);
        SWC_ASSERT(messageCstRef.isValid());
        const auto       messageArg = CodeGenConstantHelpers::makeAddressPayloadFromConstant(codeGen, messageCstRef);
        const std::array reportArgs = {messageArg.reg};
        return emitRuntimePanicCall(codeGen, what, runtimeFunction, node, reportArgs);
    }

    Result emitRuntimeDiagnosticCall(CodeGen& codeGen, const Runtime::SafetyWhat what, SymbolFunction& runtimeFunction, const AstNode& node, const DiagnosticId diagId)
    {
        SWC_ASSERT(diagId != DiagnosticId::None);
        return emitRuntimePanicCall(codeGen, what, runtimeFunction, node, Diagnostic::diagIdMessage(diagId));
    }

    MicroReg materializeIndexBoundReg(CodeGen& codeGen, const TypeInfo& indexedType, const CodeGenNodePayload& indexedPayload)
    {
        MicroBuilder&  builder  = codeGen.builder();
        const MicroReg countReg = codeGen.nextVirtualIntRegister();

        if (indexedType.isArray())
        {
            const uint64_t count = indexedType.payloadArrayDims().empty() ? 0 : indexedType.payloadArrayDims()[0];
            builder.emitLoadRegImm(countReg, ApInt(count, 64), MicroOpBits::B64);
            return countReg;
        }

        if (indexedType.isSimd())
        {
            builder.emitLoadRegImm(countReg, ApInt(indexedType.payloadSimdLaneCount(), 64), MicroOpBits::B64);
            return countReg;
        }

        if (indexedType.isString())
        {
            builder.emitLoadRegMem(countReg, indexedPayload.reg, offsetof(Runtime::String, length), MicroOpBits::B64);
            return countReg;
        }

        if (indexedType.isCString())
        {
            MicroReg cstrReg = indexedPayload.reg;
            if (indexedPayload.isAddress())
            {
                cstrReg = codeGen.nextVirtualIntRegister();
                builder.emitLoadRegMem(cstrReg, indexedPayload.reg, 0, MicroOpBits::B64);
            }

            CodeGenMemoryHelpers::emitCStringCountReg(codeGen, countReg, cstrReg);
            return countReg;
        }

        if (indexedType.isSlice() || indexedType.isAnyVariadic())
        {
            builder.emitLoadRegMem(countReg, indexedPayload.reg, offsetof(Runtime::Slice<std::byte>, count), MicroOpBits::B64);
            return countReg;
        }

        SWC_UNREACHABLE();
    }

    uint64_t maxUnsignedValue(const uint32_t bits)
    {
        if (bits >= 64)
            return std::numeric_limits<uint64_t>::max();

        return (1ull << bits) - 1;
    }

    bool isProvenArrayLoopIndex(CodeGen& codeGen, AstNodeRef indexRef, const TypeInfo& indexedType)
    {
        if (!indexedType.isArray() || indexedType.payloadArrayDims().empty())
            return false;

        const CodeGenFrame::BreakContext& breakContext = codeGen.frame().currentBreakContext();
        if (breakContext.kind != CodeGenFrame::BreakContextKind::Loop || breakContext.nodeRef.isInvalid() ||
            codeGen.node(breakContext.nodeRef).isNot(AstNodeId::ForStmt))
            return false;

        const auto* loop = codeGen.sema().semaPayload<LoopSemaPayload>(breakContext.nodeRef);
        if (!loop || loop->indexCanBeWritten)
            return false;

        const Symbol* loopIndex = codeGen.viewSymbol(breakContext.nodeRef).sym();
        const Symbol* index     = codeGen.viewSymbol(indexRef).sym();
        if (!loopIndex || !index || loopIndex != index)
            return false;

        const uint64_t       extent = indexedType.payloadArrayDims()[0];
        const ConstantValue* bound  = nullptr;
        if (loop->isRangeLoop)
        {
            if (loop->lowerBoundRef.isValid())
            {
                const SemaNodeView lower = codeGen.viewConstant(loop->lowerBoundRef);
                if (lower.cst() && lower.cst()->isInt())
                {
                    const ApsInt& value = lower.cst()->getInt();
                    if (!value.fits64() || (!value.isUnsigned() && value.isNegative()))
                        return false;
                }
                else
                {
                    const AstNodeRef lowerRef = codeGen.sema().resolvedNodeRef(loop->lowerBoundRef);
                    if (lowerRef.isInvalid() || codeGen.node(lowerRef).isNot(AstNodeId::Identifier))
                        return false;

                    const Symbol* lowerSymbol = codeGen.viewSymbol(lowerRef).sym();
                    if (!lowerSymbol || !lowerSymbol->isVariable())
                        return false;

                    const SymbolVariable& lowerVariable = lowerSymbol->cast<SymbolVariable>();
                    const TypeInfo&       lowerType     = codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), lowerVariable.typeRef());
                    if (!lowerType.isIntUnsigned())
                        return false;
                }
            }

            bound = codeGen.viewConstant(loop->upperBoundRef).cst();
            if (!bound || !bound->isInt())
            {
                // An exclusive unsigned endpoint cannot exceed its own type's maximum. If
                // that maximum fits the array extent, every index reached by the loop fits.
                if (loop->inclusive)
                    return false;

                const AstNodeRef upperRef = codeGen.sema().resolvedNodeRef(loop->upperBoundRef);
                if (upperRef.isInvalid() || codeGen.node(upperRef).isNot(AstNodeId::Identifier))
                    return false;

                const Symbol* upperSymbol = codeGen.viewSymbol(upperRef).sym();
                if (!upperSymbol || !upperSymbol->isVariable())
                    return false;

                const SymbolVariable& upperVariable = upperSymbol->cast<SymbolVariable>();
                const TypeInfo&       upperType     = codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), upperVariable.typeRef());
                if (!upperType.isIntUnsigned())
                    return false;

                const uint64_t maxUpperValue = maxUnsignedValue(upperType.payloadIntBitsOr(64));
                return loop->inclusive ? maxUpperValue < extent : maxUpperValue <= extent;
            }
        }
        else if (loop->countCstRef.isValid())
            bound = &codeGen.cstMgr().get(loop->countCstRef);

        if (!bound || !bound->isInt())
            return false;

        const ApsInt& upper = bound->getInt();
        if (!upper.fits64() || (!upper.isUnsigned() && upper.isNegative()))
            return false;

        // An inclusive endpoint is itself an index; compare it directly instead of adding one
        // and potentially overflowing the widest unsigned range.
        return loop->inclusive ? upper.as64() < extent : upper.as64() <= extent;
    }

    MicroReg emitFloatImmediateReg(CodeGen& codeGen, const MicroOpBits opBits, const uint64_t bits)
    {
        const MicroReg reg = codeGen.nextVirtualFloatRegister();
        codeGen.builder().emitLoadRegImm(reg, ApInt(bits, 64), opBits);
        return reg;
    }

    MicroReg widenIntRegTo64(CodeGen& codeGen, const MicroReg srcReg, const TypeInfo& srcType, const MicroOpBits srcBits)
    {
        if (srcBits == MicroOpBits::B64)
            return srcReg;

        MicroBuilder&  builder = codeGen.builder();
        const MicroReg dstReg  = codeGen.nextVirtualIntRegister();
        if (srcType.isIntLikeUnsigned())
            builder.emitLoadZeroExtendRegReg(dstReg, srcReg, MicroOpBits::B64, srcBits);
        else
            builder.emitLoadSignedExtendRegReg(dstReg, srcReg, MicroOpBits::B64, srcBits);

        return dstReg;
    }

    ApInt minSignedImmediate(const MicroOpBits opBits)
    {
        const uint32_t bits = getNumBits(opBits);
        SWC_ASSERT(bits > 0 && bits <= 64);
        const uint64_t value = bits == 64 ? (1ull << 63) : (1ull << (bits - 1));
        return ApInt(value, 64);
    }

    uint64_t maxSignedValue(const uint32_t bits)
    {
        SWC_ASSERT(bits > 0 && bits <= 64);
        if (bits == 64)
            return std::numeric_limits<int64_t>::max();

        return (1ull << (bits - 1)) - 1;
    }

    uint64_t minSignedValue(const uint32_t bits)
    {
        SWC_ASSERT(bits > 0 && bits <= 64);
        if (bits == 64)
            return 1ull << 63;

        const int64_t value = -(static_cast<int64_t>(1ull << (bits - 1)));
        return static_cast<uint64_t>(value);
    }

    uint64_t floatPow2Bits(const bool negative, const uint32_t exponent, const MicroOpBits floatBits)
    {
        if (floatBits == MicroOpBits::B32)
        {
            constexpr uint32_t bias = 127;
            const uint32_t     sign = negative ? (1u << 31) : 0u;
            return sign | (exponent + bias) << 23;
        }

        SWC_ASSERT(floatBits == MicroOpBits::B64);
        constexpr uint64_t bias = 1023;
        const uint64_t     sign = negative ? (1ull << 63) : 0ull;
        return sign | ((exponent + bias) << 52);
    }

    // The locals and by-value parameters of the function being lowered whose storage may be
    // reached by something else than the function's own named uses.
    //
    // A variable keeps its storage private when every use of its name is one this scan can
    // account for: passed by value, read as a scalar field in an expression, or copied whole.
    // Any other use exposes it: an address taken, a method receiver, a use inside a closure
    // or behind an inline expansion, and every form the scan does not know. A use it cannot
    // classify is an exposure, so a new construct costs a proof, never a guard.
    struct StorageExposure
    {
        struct Visit
        {
            AstNodeRef ref;
            uint32_t   parent;
            bool       nested;
        };

        std::vector<Visit>                        visits;
        RefSet<AstNodeRef>                        valueArguments;
        std::unordered_set<const SymbolVariable*> exposed;
        std::unordered_set<const SymbolVariable*> blindLocals;
        bool                                      ready = false;
    };

    constexpr uint32_t K_NO_PARENT = UINT32_MAX;

    AstNodeRef stripParens(CodeGen& codeGen, AstNodeRef ref)
    {
        ref = codeGen.resolvedNodeRef(ref);
        while (ref.isValid() && codeGen.node(ref).is(AstNodeId::ParenExpr))
            ref = codeGen.resolvedNodeRef(codeGen.node(ref).cast<AstParenExpr>().nodeExprRef);
        return ref;
    }

    const SymbolVariable* privateStorageCandidate(CodeGen& codeGen, AstNodeRef ref)
    {
        if (ref.isInvalid() || !codeGen.node(ref).is(AstNodeId::Identifier))
            return nullptr;

        const Symbol* symbol = codeGen.viewSymbol(ref).sym();
        const auto*   symVar = symbol ? symbol->safeCast<SymbolVariable>() : nullptr;
        if (!symVar || symVar->hasGlobalStorage() || symVar->isClosureCapture() || symVar->hasExtraFlag(SymbolVariableFlagsE::RetVal))
            return nullptr;
        if (!symVar->hasExtraFlag(SymbolVariableFlagsE::FunctionLocal) && !symVar->hasExtraFlag(SymbolVariableFlagsE::Parameter))
            return nullptr;

        // A parameter of an inlined callee names the caller's expression, not storage a
        // caller of this function vouched for.
        const auto& params = codeGen.function().parameters();
        if (symVar->hasExtraFlag(SymbolVariableFlagsE::Parameter) && std::ranges::find(params, symVar) == params.end())
            return nullptr;
        if (!CodeGenSafety::isBorrowedValueType(codeGen, symVar->typeRef()))
            return nullptr;
        return symVar;
    }

    bool isStructValue(CodeGen& codeGen, AstNodeRef ref)
    {
        const TypeRef typeRef = SemaNodeView(codeGen.sema(), ref, SemaNodeViewPartE::Type, SemaNodeViewResolveE::Stored).typeRef();
        return typeRef.isValid() && codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), typeRef).isStruct();
    }

    bool isScalarValue(CodeGen& codeGen, AstNodeRef ref)
    {
        const TypeRef typeRef = SemaNodeView(codeGen.sema(), ref, SemaNodeViewPartE::Type, SemaNodeViewResolveE::Stored).typeRef();
        if (typeRef.isInvalid())
            return false;
        const TypeInfo& type = codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), typeRef);
        return type.isBool() || type.isIntLike() || type.isFloat();
    }

    // The variable a field path starts from: 'value', or 'value.inner.field' through struct
    // values only, so the path stays inside the variable's own storage.
    const SymbolVariable* privateStorageRoot(CodeGen& codeGen, AstNodeRef ref)
    {
        ref = stripParens(codeGen, ref);
        while (ref.isValid() && codeGen.node(ref).is(AstNodeId::MemberAccessExpr))
        {
            const AstNodeRef leftRef = stripParens(codeGen, codeGen.node(ref).cast<AstMemberAccessExpr>().nodeLeftRef);
            if (leftRef.isInvalid() || !isStructValue(codeGen, leftRef))
                return nullptr;
            ref = leftRef;
        }

        return privateStorageCandidate(codeGen, ref);
    }

    // Whether 'ref' lays its value down without running code that receives the address of
    // the storage it is built in. A lifecycle hook and an implicit 'opSet' receive that
    // address as their instance, and a callee receives its return storage: any of them can
    // publish it. Constant data is built blind, and so is the result of a function known to
    // keep its return storage to itself; a plain copy of an existing value is too, which
    // 'allowCopy' admits where the value gets storage of its own.
    bool isAddressBlindValue(CodeGen& codeGen, AstNodeRef ref, TypeRef targetTypeRef, bool allowCopy)
    {
        ref = stripParens(codeGen, ref);
        if (ref.isInvalid() || SemaHelpers::typeHasLifecycle(codeGen.ctx(), targetTypeRef))
            return false;

        const TypeRef storedTypeRef = SemaNodeView(codeGen.sema(), ref, SemaNodeViewPartE::Type, SemaNodeViewResolveE::Stored).typeRef();
        if (storedTypeRef.isInvalid() || &codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), storedTypeRef) != &codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), targetTypeRef))
            return false;

        if (codeGen.sema().viewTypeConstant(ref).hasConstant())
            return true;

        const AstNode& node = codeGen.node(ref);
        if (allowCopy && (node.is(AstNodeId::Identifier) || node.is(AstNodeId::MemberAccessExpr) || node.is(AstNodeId::IndexExpr)))
            return true;
        if (!node.is(AstNodeId::CallExpr))
            return false;

        const SymbolFunction* function = CodeGenCallHelpers::selectedCallFunction(codeGen, ref);
        return function && !function->isForeign() && function->buildsReturnStorageBlind();
    }

    void collectValueArguments(CodeGen& codeGen, StorageExposure& exposure, AstNodeRef callRef)
    {
        if (!codeGen.sema().currentNodePayloadContext().hasResolvedCallArguments(callRef))
            return;

        const AstNode&        node     = codeGen.node(callRef);
        const SymbolFunction* function = CodeGenCallHelpers::selectedCallFunction(codeGen, callRef);
        if (!function && node.is(AstNodeId::CallExpr))
        {
            const auto callee = codeGen.viewType(node.cast<AstCallExpr>().nodeExprRef);
            if (callee.type() && callee.type()->isFunction())
                function = &callee.type()->payloadSymFunction();
        }

        if (!function || function->parameters().empty())
            return;

        SmallVector<ResolvedCallArgument> args;
        codeGen.appendResolvedCallArguments(callRef, args);

        const auto& params     = function->parameters();
        size_t      paramIndex = 0;
        for (const ResolvedCallArgument& arg : args)
        {
            if (arg.passKind == CallArgumentPassKind::InterfaceObject)
                continue;

            const auto* param = params[std::min(paramIndex++, params.size() - 1)];
            if (arg.argRef.isInvalid() || arg.movesValueToParam)
                continue;

            // The callee receives the value, or a const address it may not keep.
            const TypeInfo& paramType = codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), param->typeRef());
            if (paramType.isPointerOrReference() || paramType.isAnyVariadic() || paramType.isCodeBlock())
                continue;

            exposure.valueArguments.insert(stripParens(codeGen, arg.argRef));
        }
    }

    void exposeNames(CodeGen& codeGen, StorageExposure& exposure, AstNodeRef rootRef)
    {
        SmallVector<AstNodeRef> pending;
        SmallVector<AstNodeRef> children;
        RefSet<AstNodeRef>      visited;
        pending.push_back(rootRef);
        while (!pending.empty())
        {
            const AstNodeRef ref = codeGen.resolvedNodeRef(pending.back());
            pending.pop_back();
            if (ref.isInvalid() || !visited.insert(ref))
                continue;
            if (const SymbolVariable* symVar = privateStorageCandidate(codeGen, ref))
                exposure.exposed.insert(symVar);

            children.clear();
            codeGen.node(ref).collectChildrenFromAst(children, codeGen.ast());
            for (const AstNodeRef child : children)
                pending.push_back(child);
        }
    }

    bool isAccountedUse(CodeGen& codeGen, const StorageExposure& exposure, uint32_t index, const SymbolVariable& symVar)
    {
        const auto& visits = exposure.visits;
        if (visits[index].nested)
            return false;

        // Climb to the whole expression the name is the storage root of.
        uint32_t top = index;
        for (;;)
        {
            const uint32_t parent = visits[top].parent;
            if (parent == K_NO_PARENT)
                return false;

            const AstNode& parentNode = codeGen.node(visits[parent].ref);
            if (parentNode.is(AstNodeId::ParenExpr))
            {
                top = parent;
                continue;
            }

            if (parentNode.is(AstNodeId::MemberAccessExpr) && codeGen.resolvedNodeRef(parentNode.cast<AstMemberAccessExpr>().nodeLeftRef) == visits[top].ref && isStructValue(codeGen, visits[top].ref))
            {
                top = parent;
                continue;
            }

            break;
        }

        const AstNodeRef topRef = visits[top].ref;
        if (exposure.valueArguments.contains(stripParens(codeGen, topRef)))
            return true;

        const AstNodeRef parentRef  = visits[visits[top].parent].ref;
        const AstNode&   parentNode = codeGen.node(parentRef);
        const bool       whole      = stripParens(codeGen, topRef) == visits[index].ref;

        // The count and the elements of a slice or a string are read through its header: the
        // elements live in other storage, whatever is done with them.
        const TypeRef topTypeRef = SemaNodeView(codeGen.sema(), topRef, SemaNodeViewPartE::Type, SemaNodeViewResolveE::Stored).typeRef();
        if (topTypeRef.isValid() && codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), topTypeRef).isStringOrSlice())
        {
            if (parentNode.is(AstNodeId::CountOfExpr))
                return true;
            if (parentNode.is(AstNodeId::IndexExpr) && codeGen.resolvedNodeRef(parentNode.cast<AstIndexExpr>().nodeExprRef) == topRef)
                return true;
        }

        // A scalar field is read or written in place; a whole value without lifecycle hooks
        // is copied. Neither hands the storage to anything.
        if (whole ? SemaHelpers::typeHasLifecycle(codeGen.ctx(), symVar.typeRef()) : !isScalarValue(codeGen, topRef))
            return false;

        if (parentNode.is(AstNodeId::AssignStmt))
            return !whole || codeGen.resolvedNodeRef(parentNode.cast<AstAssignStmt>().nodeRightRef) == topRef;

        if (parentNode.is(AstNodeId::SingleVarDecl))
        {
            const Symbol* declared = codeGen.viewSymbol(parentRef).sym();
            const auto*   declVar  = declared ? declared->safeCast<SymbolVariable>() : nullptr;
            return declVar && !codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), declVar->typeRef()).isPointerOrReference();
        }

        if (whole)
            return false;
        return parentNode.is(AstNodeId::BinaryExpr) || parentNode.is(AstNodeId::RelationalExpr) || parentNode.is(AstNodeId::LogicalExpr) || parentNode.is(AstNodeId::ReturnStmt);
    }

    void buildStorageExposure(CodeGen& codeGen, StorageExposure& exposure, AstNodeRef bodyRef)
    {
        exposure.ready = true;

        RefSet<AstNodeRef>      visited;
        SmallVector<AstNodeRef> children;
        std::vector<uint32_t>   pending;
        exposure.visits.push_back({bodyRef, K_NO_PARENT, false});
        pending.push_back(0);
        while (!pending.empty())
        {
            const uint32_t index = pending.back();
            pending.pop_back();

            const AstNodeRef ref = codeGen.resolvedNodeRef(exposure.visits[index].ref);
            if (ref.isInvalid())
                continue;

            exposure.visits[index].ref = ref;
            if (!visited.insert(ref))
            {
                // Reached a second time, through a parent this record does not describe.
                exposeNames(codeGen, exposure, ref);
                continue;
            }

            const AstNode& node   = codeGen.node(ref);
            bool           nested = exposure.visits[index].nested;
            if (node.is(AstNodeId::FunctionDecl) || node.is(AstNodeId::FunctionExpr) || node.is(AstNodeId::ClosureExpr))
                nested = true;

            // An inline body names its arguments through its own parameters, which this scan
            // cannot follow back to the caller's variable.
            if (const auto* expansion = codeGen.sema().inlinePayload(ref); expansion && expansion->inlineRootRef == ref)
            {
                for (const auto& binding : expansion->argMappings)
                {
                    if (binding.exprRef.isValid())
                        exposeNames(codeGen, exposure, binding.exprRef);
                }
            }

            collectValueArguments(codeGen, exposure, ref);

            if (node.is(AstNodeId::SingleVarDecl))
            {
                const Symbol*    declared = codeGen.viewSymbol(ref).sym();
                const auto*      declVar  = declared ? declared->safeCast<SymbolVariable>() : nullptr;
                const AstNodeRef initRef  = node.cast<AstSingleVarDecl>().nodeInitRef;
                if (declVar && (initRef.isValid() ? isAddressBlindValue(codeGen, initRef, declVar->typeRef(), true) : !SemaHelpers::typeHasLifecycle(codeGen.ctx(), declVar->typeRef())))
                    exposure.blindLocals.insert(declVar);
            }

            children.clear();
            node.collectChildrenFromAst(children, codeGen.ast());
            for (const AstNodeRef child : children)
            {
                if (child.isInvalid())
                    continue;
                exposure.visits.push_back({child, index, nested});
                pending.push_back(static_cast<uint32_t>(exposure.visits.size() - 1));
            }
        }

        for (uint32_t index = 0; index < exposure.visits.size(); ++index)
        {
            const SymbolVariable* symVar = privateStorageCandidate(codeGen, exposure.visits[index].ref);
            if (symVar && !exposure.exposed.contains(symVar) && !isAccountedUse(codeGen, exposure, index, *symVar))
                exposure.exposed.insert(symVar);
        }
    }

    // The expressions a call evaluates before it runs can only write when they hold a call, an
    // assignment or another effect; a borrow opened for the call is judged by those writes too,
    // so the registration may go only when this walk finds none. Unknown nodes count as effects.
    bool evaluatesWithoutWrites(CodeGen& codeGen, AstNodeRef rootRef, bool skipRoot)
    {
        SmallVector<AstNodeRef> pendingRefs;
        SmallVector<AstNodeRef> childRefs;
        RefSet<AstNodeRef>      seen;
        pendingRefs.push_back(rootRef);
        bool first = true;
        while (!pendingRefs.empty())
        {
            const AstNodeRef raw = pendingRefs.back();
            pendingRefs.pop_back();
            AstNodeRef ref = codeGen.resolvedNodeRef(raw);
            if (ref.isInvalid())
                continue;

            // An implicit conversion replaces its operand by itself: the operand is then reached
            // under its own reference, and its resolved facts belong to the conversion.
            bool replacedOperand = false;
            if (!seen.insert(ref))
            {
                if (raw == ref || !seen.insert(raw))
                    continue;
                ref             = raw;
                replacedOperand = true;
            }

            const AstNode&           node          = codeGen.node(ref);
            const bool               isRoot        = first && skipRoot;
            const SemaInlinePayload* rootExpansion = nullptr;
            first                                  = false;
            if (replacedOperand)
            {
                // Only forms that cannot run user code are accepted for such an operand.
                const auto storedIsStruct = [&](AstNodeRef nodeRef) {
                    const SemaNodeView view(codeGen.sema(), nodeRef, SemaNodeViewPartE::Type, SemaNodeViewResolveE::Stored);
                    return !view.type() || view.type()->isStructOrAggregateStruct();
                };

                switch (node.id())
                {
                    case AstNodeId::Identifier:
                    case AstNodeId::MemberAccessExpr:
                    case AstNodeId::AutoMemberAccessExpr:
                    case AstNodeId::ParenExpr:
                    case AstNodeId::BoolLiteral:
                    case AstNodeId::CharacterLiteral:
                    case AstNodeId::FloatLiteral:
                    case AstNodeId::IntegerLiteral:
                    case AstNodeId::BinaryLiteral:
                    case AstNodeId::HexaLiteral:
                    case AstNodeId::NullLiteral:
                    case AstNodeId::StringLiteral:
                        break;
                    case AstNodeId::BinaryExpr:
                    case AstNodeId::UnaryExpr:
                    case AstNodeId::RelationalExpr:
                    case AstNodeId::LogicalExpr:
                    case AstNodeId::ConditionalExpr:
                    case AstNodeId::CastExpr:
                    case AstNodeId::IndexExpr:
                    {
                        if (storedIsStruct(ref))
                            return false;
                        childRefs.clear();
                        node.collectChildrenFromAst(childRefs, codeGen.ast());
                        for (const AstNodeRef child : childRefs)
                        {
                            if (child.isValid() && storedIsStruct(child))
                                return false;
                        }

                        break;
                    }
                    default:
                        return false;
                }

                childRefs.clear();
                node.collectChildrenFromAst(childRefs, codeGen.ast());
                for (const AstNodeRef child : childRefs)
                    pendingRefs.push_back(child);
                continue;
            }

            if (!isRoot)
            {
                // A value with copy, move or drop hooks runs them where it is built or copied: only a
                // node that merely names storage is exempt, the node that consumes it is judged itself.
                if (!node.is(AstNodeId::Identifier) && !node.is(AstNodeId::MemberAccessExpr) && !node.is(AstNodeId::AutoMemberAccessExpr) && !node.is(AstNodeId::ParenExpr))
                {
                    const TypeRef nodeTypeRef = codeGen.viewType(ref).typeRef();
                    if (nodeTypeRef.isValid() && SemaHelpers::typeHasLifecycle(codeGen.ctx(), nodeTypeRef))
                        return false;
                }

                // A call that itself writes nothing visible, with arguments that hold none, cannot write
                // either; any other call, or an expansion of one, is an effect.
                // The nodes of an expansion carry its payload; only its root stands for the call.
                bool        verifiedCall = false;
                const auto* expansion    = codeGen.sema().inlinePayload(ref);
                if (expansion && codeGen.resolvedNodeRef(expansion->inlineRootRef) == ref)
                {
                    if (!expansion->sourceFunction || !expansion->sourceFunction->writesNothingVisible())
                        return false;
                    verifiedCall  = true;
                    rootExpansion = expansion;
                }
                else if (codeGen.sema().currentNodePayloadContext().hasResolvedCallArguments(ref))
                {
                    const SymbolFunction* called = CodeGenCallHelpers::selectedCallFunction(codeGen, ref);
                    if (!called && node.is(AstNodeId::CallExpr))
                    {
                        const auto callee = codeGen.viewType(node.cast<AstCallExpr>().nodeExprRef);
                        if (callee.type() && callee.type()->isFunction())
                            called = &callee.type()->payloadSymFunction();
                    }

                    if (!called || !called->writesNothingVisible())
                        return false;
                    verifiedCall = true;
                }

                // A value known at compile time runs nothing.
                if (!verifiedCall && codeGen.sema().viewTypeConstant(ref).hasConstant())
                    continue;

                switch (node.id())
                {
                    case AstNodeId::Identifier:
                    case AstNodeId::MemberAccessExpr:
                    case AstNodeId::AutoMemberAccessExpr:
                    case AstNodeId::ParenExpr:
                    case AstNodeId::UnaryExpr:
                    case AstNodeId::BinaryExpr:
                    case AstNodeId::LogicalExpr:
                    case AstNodeId::RelationalExpr:
                    case AstNodeId::ConditionalExpr:
                    case AstNodeId::IndexExpr:
                    case AstNodeId::CountOfExpr:
                    case AstNodeId::NullCoalescingExpr:
                    case AstNodeId::RangeExpr:
                    case AstNodeId::UnnamedArgument:
                    case AstNodeId::NamedArgument:
                    case AstNodeId::UnnamedArgumentList:
                    case AstNodeId::NamedArgumentList:
                    case AstNodeId::BoolLiteral:
                    case AstNodeId::CharacterLiteral:
                    case AstNodeId::FloatLiteral:
                    case AstNodeId::IntegerLiteral:
                    case AstNodeId::BinaryLiteral:
                    case AstNodeId::HexaLiteral:
                    case AstNodeId::NullLiteral:
                    case AstNodeId::StringLiteral:
                    case AstNodeId::CompilerLiteral:
                        break;
                    case AstNodeId::GenericArgListExpr:
                        // The type arguments of an instantiation name types and run nothing.
                        continue;
                    case AstNodeId::CastExpr:
                    {
                        // A conversion that runs user code carries resolved call arguments and was judged
                        // above; any other runs nothing but its operand, and its type child names a type.
                        const AstNodeRef operandRef = node.cast<AstCastExpr>().nodeExprRef;

                        // A copy of a value that has copy or move hooks runs them.
                        const TypeRef castTypeRef = codeGen.viewType(ref).typeRef();
                        if (castTypeRef.isValid() && SemaHelpers::typeHasLifecycle(codeGen.ctx(), castTypeRef))
                            return false;
                        if (operandRef.isValid())
                            pendingRefs.push_back(operandRef);
                        continue;
                    }
                    case AstNodeId::SingleVarDecl:
                    {
                        // An argument an inline expansion materialized in a local of its own.
                        const Symbol* declared = codeGen.viewSymbol(ref).sym();
                        const auto*   declVar  = declared ? declared->safeCast<SymbolVariable>() : nullptr;
                        if (!declVar || SemaHelpers::typeHasLifecycle(codeGen.ctx(), declVar->typeRef()))
                            return false;

                        // Its type names run nothing: only the initializer is evaluated.
                        const AstNodeRef initRef = node.cast<AstSingleVarDecl>().nodeInitRef;
                        if (initRef.isValid())
                            pendingRefs.push_back(initRef);
                        continue;
                    }
                    case AstNodeId::InitializerExpr:
                        if (node.cast<AstInitializerExpr>().modifierFlags.hasAny({AstModifierFlagsE::Move, AstModifierFlagsE::Relocate}))
                            return false;
                        break;
                    case AstNodeId::CallExpr:
                        if (!verifiedCall)
                            return false;
                        break;
                    default:
                        return false;
                }
            }

            childRefs.clear();
            node.collectChildrenFromAst(childRefs, codeGen.ast());
            const AstNodeRef bodyStartRef = rootExpansion ? codeGen.resolvedNodeRef(rootExpansion->narrowFactsBodyStartRef) : AstNodeRef::invalid();
            bool             reachedBody  = false;
            for (const AstNodeRef child : childRefs)
            {
                // The body of a write-free function runs nothing visible; only its arguments count.
                if (rootExpansion && bodyStartRef.isValid() && codeGen.resolvedNodeRef(child) == bodyStartRef)
                {
                    reachedBody = true;
                    break;
                }

                pendingRefs.push_back(child);
            }

            if (rootExpansion && !reachedBody)
                return false;
        }

        return true;
    }

    // The stability of a value argument is proven, and its borrow not registered, when no code
    // can write the storage the parameter borrows while the call runs. That holds for a value
    // built blind for this argument, and for a local or a by-value parameter, or a field of
    // one, that the function exposes to nothing: a local must have been built blind as well,
    // and a by-value parameter inherits what the caller of this function proved or registered.
    bool isUnwritableArgumentStorage(CodeGen& codeGen, StorageExposure& exposure, AstNodeRef bodyRef, AstNodeRef argRef, TypeRef borrowTypeRef)
    {
        const AstNodeRef ref = stripParens(codeGen, argRef);
        if (ref.isInvalid())
            return false;

        const SymbolVariable* root = privateStorageRoot(codeGen, ref);
        if (!root)
            return isAddressBlindValue(codeGen, ref, borrowTypeRef, false);

        if (!exposure.ready)
            buildStorageExposure(codeGen, exposure, bodyRef);
        if (!root->hasExtraFlag(SymbolVariableFlagsE::Parameter) && !exposure.blindLocals.contains(root))
            return false;

        // A parameter this function registers no borrow for cannot vouch for what a callee reads.
        if (root->hasExtraFlag(SymbolVariableFlagsE::Parameter))
        {
            const auto& functionParams = codeGen.function().parameters();
            const auto  found          = std::ranges::find(functionParams, root);
            if (found != functionParams.end() && codeGen.function().readsParamBeforeWrites(static_cast<size_t>(found - functionParams.begin())))
                return false;
        }

        return !exposure.exposed.contains(root);
    }
}

void CodeGenSafety::configureValueBorrowSites(CodeGen& codeGen, AstNodeRef bodyRef, uint64_t& frameSize)
{
    codeGen.valueBorrowSites.clear();
    codeGen.returnStorageBorrowChecked = false;
    codeGen.needsValueBorrowRuntime    = hasValueBorrowSafety(codeGen);

    RefSet<AstNodeRef> visited;
    StorageExposure    exposure;

    struct PendingNode
    {
        AstNodeRef ref;
        bool       bodyEnabled;
    };

    SmallVector<PendingNode> pending;
    SmallVector<AstNodeRef>  children;
    pending.push_back({bodyRef, hasValueBorrowSafety(codeGen)});

    while (!pending.empty())
    {
        const PendingNode next = pending.back();
        pending.pop_back();

        const AstNodeRef ref = codeGen.resolvedNodeRef(next.ref);
        if (ref.isInvalid() || !visited.insert(ref))
            continue;

        const AstNode& node = codeGen.node(ref);
        if (node.is(AstNodeId::FunctionDecl) || node.is(AstNodeId::FunctionExpr) || node.is(AstNodeId::ClosureExpr))
            continue;

        const auto* expansion   = codeGen.sema().inlinePayload(ref);
        const auto* lowering    = codeGen.loweringPayload(ref);
        const bool  bodyEnabled = expansion ? (expansion->runtimeSafetyMask & static_cast<uint16_t>(Runtime::SafetyWhat::ValueBorrow)) != 0 : next.bodyEnabled;
        const bool  enabled     = lowering && lowering->valueBorrowSafetyOverride >= 0 ? lowering->valueBorrowSafetyOverride != 0 : bodyEnabled;
        codeGen.needsValueBorrowRuntime |= enabled;

        const bool callerEnabled = expansion && (expansion->callerRuntimeSafetyMask & static_cast<uint16_t>(Runtime::SafetyWhat::ValueBorrow));
        codeGen.needsValueBorrowRuntime |= callerEnabled;
        if (callerEnabled && expansion->inlineRootRef == ref)
        {
            // A borrow also covers the evaluation of the other arguments: it may go only when they hold
            // no effect, and then only for a parameter the body cannot observe a write to.
            const bool fnFree         = expansion->sourceFunction && expansion->sourceFunction->writesNothingVisible();
            const auto parameterEarly = [&](const auto& binding) {
                if (!expansion->sourceFunction || !binding.sourceParam)
                    return false;
                const auto& sourceParams = expansion->sourceFunction->parameters();
                const auto  found        = std::ranges::find(sourceParams, binding.sourceParam);
                return found != sourceParams.end() && !binding.sourceParam->type(codeGen.ctx()).isVariadic() &&
                       expansion->sourceFunction->readsParamBeforeWrites(static_cast<size_t>(found - sourceParams.begin()));
            };

            int        argsOk             = -1;
            const auto argumentsWriteFree = [&]() {
                if (argsOk >= 0)
                    return argsOk != 0;
                bool ok = true;
                for (const auto& binding : expansion->argMappings)
                {
                    ok = ok && evaluatesWithoutWrites(codeGen, binding.exprRef, false);
                }

                // The statements an expansion opens with are the caller's arguments, evaluated into
                // locals of their own, and the callee's body starts at 'narrowFactsBodyStartRef'.
                // Without that boundary nothing is known about them.
                const AstNodeRef        bodyStartRef = codeGen.resolvedNodeRef(expansion->narrowFactsBodyStartRef);
                SmallVector<AstNodeRef> rootChildren;
                codeGen.node(ref).collectChildrenFromAst(rootChildren, codeGen.ast());
                bool reachedBody = false;
                for (const AstNodeRef child : rootChildren)
                {
                    if (!ok || child.isInvalid())
                        continue;
                    if (bodyStartRef.isValid() && codeGen.resolvedNodeRef(child) == bodyStartRef)
                    {
                        reachedBody = true;
                        break;
                    }

                    ok = evaluatesWithoutWrites(codeGen, child, false);
                }

                ok     = ok && reachedBody;
                argsOk = ok ? 1 : 0;
                return ok;
            };

            for (const auto& binding : expansion->argMappings)
            {
                if (binding.valueBorrowHomeRef.isInvalid() || binding.valueBorrowFreshStorage)
                    continue;

                // The body of a function that writes nothing visible runs without a write that
                // could meet this borrow, and so does one that reads the parameter before it can write.
                if ((fnFree || parameterEarly(binding)) && argumentsWriteFree())
                    continue;

                frameSize = Math::alignUpU64(frameSize, alignof(Runtime::ValueBorrowRecord));
                SWC_ASSERT(frameSize <= std::numeric_limits<uint32_t>::max());
                codeGen.valueBorrowSites.push_back({binding.valueBorrowHomeRef, ref, binding.sourceParam->typeRef(), static_cast<uint32_t>(frameSize), true, binding.sourceParam, expansion->sourceFunction});
                frameSize += sizeof(Runtime::ValueBorrowRecord);
            }
        }

        if (enabled && codeGen.sema().currentNodePayloadContext().hasResolvedCallArguments(ref))
        {
            const SymbolFunction* function = CodeGenCallHelpers::selectedCallFunction(codeGen, ref);
            if (!function && node.is(AstNodeId::CallExpr))
            {
                const auto callee = codeGen.viewType(node.cast<AstCallExpr>().nodeExprRef);
                if (callee.type() && callee.type()->isFunction())
                    function = &callee.type()->payloadSymFunction();
            }

            // A call that writes nothing its caller can see cannot violate a borrow of its arguments:
            // a borrow is only ever judged by a write.
            bool skipsBorrows = function && function->writesNothingVisible() && evaluatesWithoutWrites(codeGen, ref, true);
            if (skipsBorrows)
            {
                // The resolved arguments are the ones that run; they may differ from the written ones.
                SmallVector<ResolvedCallArgument> resolvedArgs;
                codeGen.appendResolvedCallArguments(ref, resolvedArgs);
                for (const auto& arg : resolvedArgs)
                    skipsBorrows = skipsBorrows && evaluatesWithoutWrites(codeGen, arg.argRef, false);
            }

            if (function && !skipsBorrows)
            {
                SmallVector<ResolvedCallArgument> args;
                codeGen.appendResolvedCallArguments(ref, args);

                const auto& params                 = function->parameters();
                size_t      paramIndex             = 0;
                int         callArgumentsWriteFree = -1;

                for (size_t i = 0; i < args.size() && !params.empty(); ++i)
                {
                    // Interface dispatch prepends the receiver object, which no declared parameter describes.
                    if (args[i].passKind == CallArgumentPassKind::InterfaceObject)
                        continue;

                    const size_t argParamIndex = paramIndex++;
                    if (args[i].argRef.isInvalid() || args[i].movesValueToParam)
                        continue;

                    const auto* param      = params[std::min(argParamIndex, params.size() - 1)];
                    TypeRef     borrowType = param->typeRef();
                    if (param->type(codeGen.ctx()).isVariadic())
                    {
                        borrowType       = codeGen.viewType(args[i].argRef).typeRef();
                        const auto& type = codeGen.typeMgr().get(borrowType);

                        // Untyped varargs keep large values by address, but spill small values
                        // and copy an existing 'any' descriptor into their own pack.
                        if (type.isAny() || type.sizeOf(codeGen.ctx()) <= 8)
                            continue;
                    }

                    if (!isBorrowedValueType(codeGen, borrowType))
                        continue;

                    // The callee reads this parameter before anything it does can write: a write
                    // meets the borrow only while the other arguments are still being evaluated.
                    if (!param->type(codeGen.ctx()).isVariadic() && function->readsParamBeforeWrites(argParamIndex))
                    {
                        if (callArgumentsWriteFree < 0)
                        {
                            bool ok = evaluatesWithoutWrites(codeGen, ref, true);
                            for (const auto& other : args)
                            {
                                const bool one = evaluatesWithoutWrites(codeGen, other.argRef, false);
                                ok             = ok && one;
                            }
                            callArgumentsWriteFree = ok ? 1 : 0;
                        }

                        if (callArgumentsWriteFree)
                            continue;
                    }

                    // An array passed as a slice gets a header built for this call alone: no
                    // other code can name, let alone write, the storage the parameter borrows.
                    AstNodeRef sourceRef = codeGen.resolvedNodeRef(args[i].argRef);
                    for (uint32_t depth = 0; depth < 4 && sourceRef.isValid() && codeGen.node(sourceRef).is(AstNodeId::CastExpr); ++depth)
                        sourceRef = codeGen.node(sourceRef).cast<AstCastExpr>().nodeExprRef;
                    const TypeRef sourceTypeRef = sourceRef.isValid() ? SemaNodeView(codeGen.sema(), sourceRef, SemaNodeViewPartE::Type, SemaNodeViewResolveE::Stored).typeRef() : TypeRef::invalid();
                    if (sourceTypeRef.isValid() && codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), sourceTypeRef).isArray() &&
                        codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), borrowType).isSlice())
                        continue;

                    const auto abi = ABITypeNormalize::normalize(codeGen.ctx(), CallConv::get(function->callConvKind()), codeGen.typeMgr().get(borrowType), ABITypeNormalize::Usage::Argument);
                    if (!abi.isIndirect || abi.needsIndirectCopy)
                        continue;

                    if (isUnwritableArgumentStorage(codeGen, exposure, bodyRef, args[i].argRef, borrowType))
                        continue;

                    frameSize = Math::alignUpU64(frameSize, alignof(Runtime::ValueBorrowRecord));
                    SWC_ASSERT(frameSize <= std::numeric_limits<uint32_t>::max());
                    codeGen.valueBorrowSites.push_back({codeGen.resolvedNodeRef(args[i].argRef), ref, borrowType, static_cast<uint32_t>(frameSize), false, param, function});
                    frameSize += sizeof(Runtime::ValueBorrowRecord);
                }
            }
        }

        children.clear();
        node.collectChildrenFromAst(children, codeGen.ast());
        for (const AstNodeRef child : children)
            pending.push_back({child, bodyEnabled});
    }

    codeGen.valueBorrowValueScopeRefs = {};
    codeGen.valueBorrowExpressionRefs = {};
    for (const CodeGen::ValueBorrowSite& site : codeGen.valueBorrowSites)
    {
        if (!site.addressHome && site.scopeRef.isValid())
            codeGen.valueBorrowValueScopeRefs.insert(site.scopeRef);

        if (site.expressionRef.isValid())
            codeGen.valueBorrowExpressionRefs.insert(site.expressionRef);
    }
}

void CodeGenSafety::initializeValueBorrowSites(CodeGen& codeGen)
{
    // Conditional argument evaluation can skip registration but still reach cleanup.
    for (const auto& site : codeGen.valueBorrowSites)
        codeGen.builder().emitLoadMemImm(codeGen.localStackBaseReg(), site.stackOffset + offsetof(Runtime::ValueBorrowRecord, size), ApInt(0, 64), MicroOpBits::B64);
}

Result CodeGenSafety::emitValueBorrowSite(CodeGen& codeGen, AstNodeRef homeRef)
{
    if (!codeGen.valueBorrowExpressionRefs.contains(homeRef))
        return Result::Continue;

    for (const auto& borrow : codeGen.valueBorrowSites)
    {
        if (borrow.expressionRef != homeRef)
            continue;

        bool inScope = false;
        for (size_t up = 0;; ++up)
        {
            const AstNodeRef parent = codeGen.visit().parentNodeRef(up);
            if (parent.isInvalid())
                break;
            if (parent == borrow.scopeRef)
            {
                inScope = true;
                break;
            }
        }

        if (!inScope)
            continue;

        const AstNodeRef payloadRef = borrow.addressHome ? codeGen.node(homeRef).cast<AstSingleVarDecl>().nodeInitRef : homeRef;
        const auto*      payloadPtr = codeGen.safePayload(payloadRef);
        if (!payloadPtr || !payloadPtr->reg.isValid() || (!borrow.addressHome && !payloadPtr->isAddress()))
            continue;

        const auto& payload = *payloadPtr;
        MicroReg    address = payload.reg;
        if (borrow.addressHome && payload.isAddress())
        {
            address = codeGen.nextVirtualIntRegister();
            codeGen.builder().emitLoadRegMem(address, payload.reg, 0, MicroOpBits::B64);
        }

        const Utf8       borrower = valueBorrowerName(codeGen, borrow.param, borrow.function, borrow.addressHome ? "parameter" : "the argument for parameter");
        const AstNodeRef rangeRef = borrow.addressHome ? homeRef : borrow.expressionRef;
        SWC_RESULT(emitValueBorrowBegin(codeGen, borrow.stackOffset, address, codeGen.typeMgr().get(borrow.typeRef).sizeOf(codeGen.ctx()), codeGen.node(rangeRef).codeRangeWithChildren(codeGen.ctx(), codeGen.ast()), borrower, borrow.typeRef, borrow.addressHome));
    }

    return Result::Continue;
}

MicroGuardReport::BorrowValueKind CodeGenSafety::borrowValueKind(CodeGen& codeGen, TypeRef typeRef)
{
    const TypeInfo& type = codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), typeRef);
    if (type.isStringOrSlice())
        return MicroGuardReport::BorrowValueKind::StringOrSlice;
    if (type.isInterface() || type.isAny() || type.isLambdaClosure())
        return MicroGuardReport::BorrowValueKind::Descriptor;
    return MicroGuardReport::BorrowValueKind::Struct;
}

uint8_t CodeGenSafety::borrowWriteClassOfTarget(CodeGen& codeGen, AstNodeRef targetRef)
{
    using Kind = MicroGuardReport::BorrowWriteKind;

    bool throughPointer = false;
    for (uint32_t depth = 0; depth < 64; ++depth)
    {
        targetRef = stripParens(codeGen, targetRef);
        if (targetRef.isInvalid())
            break;

        const AstNode& node   = codeGen.node(targetRef);
        const auto     typeOf = [&](AstNodeRef ref) -> const TypeInfo* {
            const TypeRef typeRef = SemaNodeView(codeGen.sema(), ref, SemaNodeViewPartE::Type, SemaNodeViewResolveE::Stored).typeRef();
            return typeRef.isValid() ? &codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), typeRef) : nullptr;
        };
        const auto reachesThroughPointer = [&](const TypeInfo* type) {
            return type && (type->isPointerOrReference() || type->isSlice() || type->isString());
        };

        if (const auto* member = node.safeCast<AstMemberAccessExpr>())
        {
            throughPointer |= reachesThroughPointer(typeOf(member->nodeLeftRef));
            targetRef = member->nodeLeftRef;
            continue;
        }
        if (const auto* index = node.safeCast<AstIndexExpr>())
        {
            throughPointer |= reachesThroughPointer(typeOf(index->nodeExprRef));
            targetRef = index->nodeExprRef;
            continue;
        }
        if (const auto* unary = node.safeCast<AstUnaryExpr>())
        {
            throughPointer = true;
            targetRef      = unary->nodeExprRef;
            continue;
        }
        if (node.is(AstNodeId::AutoMemberAccessExpr))
            return MicroGuardReport::borrowWriteClass(Kind::ParamPointer);

        if (!node.is(AstNodeId::Identifier))
            break;

        const Symbol* symbol = codeGen.viewSymbol(targetRef).sym();
        const auto*   symVar = symbol ? symbol->safeCast<SymbolVariable>() : nullptr;
        if (!symVar)
            break;
        if (symVar->hasGlobalStorage())
            return MicroGuardReport::borrowWriteClass(Kind::Global);

        const bool pointerLike = reachesThroughPointer(&codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), symVar->typeRef()));
        if (symVar->hasExtraFlag(SymbolVariableFlagsE::Parameter))
            return MicroGuardReport::borrowWriteClass(throughPointer || pointerLike ? Kind::ParamPointer : Kind::Frame);
        if (symVar->hasExtraFlag(SymbolVariableFlagsE::FunctionLocal))
            return MicroGuardReport::borrowWriteClass(throughPointer || pointerLike ? Kind::LocalPointer : Kind::Frame);
        break;
    }

    return MicroGuardReport::borrowWriteClass(Kind::Other);
}

bool CodeGenSafety::isBorrowedValueType(CodeGen& codeGen, TypeRef typeRef)
{
    const TypeInfo& type = codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), typeRef);
    return type.isStructOrAggregateStruct() || type.isStringOrSlice() || type.isInterface() || type.isAny() || type.isLambdaClosure();
}

bool CodeGenSafety::hasValueBorrowSafety(const CodeGen& codeGen)
{
    const auto* lowering = codeGen.loweringPayload(codeGen.curNodeRef());
    if (lowering && lowering->valueBorrowSafetyOverride >= 0)
        return lowering->valueBorrowSafetyOverride != 0;

    const auto*    expansion = codeGen.frame().currentInlineContext().payload;
    const uint16_t mask      = expansion ? expansion->runtimeSafetyMask : codeGen.function().attributes().effectiveRuntimeSafetyMask(codeGen.buildCfg().safetyGuards);
    return (mask & static_cast<uint16_t>(Runtime::SafetyWhat::ValueBorrow)) != 0;
}

// A direct write to an owned local stack slot cannot overlap a caller's older
// storage; callee borrows end before returning. An inline body runs inside the
// borrows of its own arguments, which this function opened like any other: the
// write needs no guard unless one of the borrows still open could cover the local.
// Keep checks for caller return slots, which the caller can borrow.
bool CodeGenSafety::isUnborrowableLocalWrite(CodeGen& codeGen, AstNodeRef targetRef)
{
    while (codeGen.node(targetRef).is(AstNodeId::ParenExpr))
        targetRef = codeGen.node(targetRef).cast<AstParenExpr>().nodeExprRef;
    if (!codeGen.node(targetRef).is(AstNodeId::Identifier))
        return false;

    const Symbol* symbol = codeGen.viewSymbol(targetRef).sym();
    const auto*   symVar = symbol ? symbol->safeCast<SymbolVariable>() : nullptr;
    if (!symVar || !symVar->hasExtraFlag(SymbolVariableFlagsE::FunctionLocal) || symVar->hasGlobalStorage() || symVar->isClosureCapture())
        return false;
    if (symVar->hasExtraFlag(SymbolVariableFlagsE::Parameter) || symVar->hasExtraFlag(SymbolVariableFlagsE::RetVal))
        return false;
    if (codeGen.typeMgr().get(symVar->typeRef()).isReference())
        return false;
    if (!symVar->hasExtraFlag(SymbolVariableFlagsE::CodeGenLocalStack) || !codeGen.localStackBaseReg().isValid())
        return false;
    if (CodeGenFunctionHelpers::usesCallerReturnStorage(codeGen, *symVar))
        return false;

    return !codeGen.openLocalValueBorrowMayCover(*symVar);
}

Result CodeGenSafety::emitCallerReturnSlotCheck(CodeGen& codeGen, MicroReg slotReg, uint64_t size, const SymbolVariable* slotSym)
{
    if (!size || !slotReg.isValid() || !hasValueBorrowSafety(codeGen))
        return Result::Continue;

    // The slot is either storage of this frame, or the slot this function was handed, which was
    // checked against every borrow open then, the borrows of the call's own arguments included.
    // Only a borrow this function opened since can cover it. A result built in an inline
    // expansion's storage has no variable to ask about.
    const bool mayBeBorrowed = slotSym ? codeGen.openLocalValueBorrowMayCover(*slotSym) : (codeGen.frame().hasCurrentInlineContext() || codeGen.hasOpenLocalValueBorrow());
    if (!mayBeBorrowed)
        return Result::Continue;

    return emitValueBorrowWrite(codeGen, slotReg, size, MicroGuardReport::borrowWriteClass(MicroGuardReport::BorrowWriteKind::ReturnStorage));
}

// A native Swag function does not check its return slot: the caller did when it handed the slot
// over, after registering the borrows of the call's own arguments, so no borrow a caller or a
// parameter holds can cover it. A write
// inside the slot meets a borrow only if this function opens one over the slot itself, which
// 'openLocalValueBorrowMayCover' answers like it does for a plain local. The path may cross
// struct fields and array elements (when the index is bound-checked), never a pointer.
bool CodeGenSafety::isCheckedReturnStorageWrite(CodeGen& codeGen, AstNodeRef targetRef)
{
    if (!codeGen.returnStorageBorrowChecked)
        return false;

    targetRef = stripParens(codeGen, targetRef);
    while (targetRef.isValid())
    {
        const AstNode& node = codeGen.node(targetRef);
        if (const auto* member = node.safeCast<AstMemberAccessExpr>())
        {
            const AstNodeRef leftRef = stripParens(codeGen, member->nodeLeftRef);
            if (leftRef.isInvalid() || !isStructValue(codeGen, leftRef))
                return false;
            targetRef = leftRef;
            continue;
        }
        if (const auto* index = node.safeCast<AstIndexExpr>())
        {
            const AstNodeRef baseRef = stripParens(codeGen, index->nodeExprRef);
            if (baseRef.isInvalid() || !hasRuntimeSafety(codeGen, Runtime::SafetyWhat::BoundCheck))
                return false;
            const TypeRef baseTypeRef = SemaNodeView(codeGen.sema(), baseRef, SemaNodeViewPartE::Type, SemaNodeViewResolveE::Stored).typeRef();
            if (baseTypeRef.isInvalid() || !codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), baseTypeRef).isArray())
                return false;
            targetRef = baseRef;
            continue;
        }
        break;
    }

    if (targetRef.isInvalid() || !codeGen.node(targetRef).is(AstNodeId::Identifier))
        return false;

    const Symbol* symbol = codeGen.viewSymbol(targetRef).sym();
    const auto*   symVar = symbol ? symbol->safeCast<SymbolVariable>() : nullptr;
    if (!symVar || symVar->hasGlobalStorage() || symVar->isClosureCapture())
        return false;

    // The function's own return variable, or a local built in its slot (a local that an inline
    // expansion builds in the expansion's result is another storage and keeps its check).
    if (symVar->hasExtraFlag(SymbolVariableFlagsE::RetVal))
    {
        if (SemaHelpers::retValStorageOwner(codeGen.sema(), *symVar) || codeGen.isDemotedReturnStorage(*symVar))
            return false;
    }
    else if (!codeGen.isReturnStorageLocal(*symVar) || codeGen.returnStorageLocalContext(*symVar))
        return false;
    if (!CodeGenFunctionHelpers::usesCallerReturnStorage(codeGen, *symVar))
        return false;

    return !codeGen.openLocalValueBorrowMayCover(*symVar);
}

Result CodeGenSafety::prepareValueBorrowSafety(CodeGen& codeGen)
{
    if (!codeGen.needsValueBorrowRuntime)
        return Result::Continue;

    for (const auto kind : {IdentifierManager::RuntimeFunctionKind::ValueBorrowEnter, IdentifierManager::RuntimeFunctionKind::ValueBorrowLeave, IdentifierManager::RuntimeFunctionKind::ValueBorrowWrite})
    {
        SymbolFunction* fn = nullptr;
        SWC_RESULT(codeGen.sema().waitRuntimeFunction(kind, fn, codeGen.function().codeRef()));
        // Emitting a guard records its dependency. Preparing the signatures must not
        // make a leaf wait for runtime bodies it never calls.
    }

    return Result::Continue;
}

namespace
{
    Result emitValueBorrowRuntimeCall(CodeGen& codeGen, IdentifierManager::RuntimeFunctionKind kind, SmallVector<MicroReg>& args, bool withLocation, bool frameWriteGuard = false, MicroReg trailingArg = MicroReg{}, uint8_t refinedGuardClass = 0)
    {
        const auto* function = codeGen.compiler().runtimeFunctionSymbol(codeGen.idMgr().runtimeFunction(kind));
        SWC_ASSERT(function);
        if (withLocation)
        {
            ConstantRef location;
            SWC_RESULT(ConstantHelpers::makeSourceCodeLocation(codeGen.sema(), location, codeGen.curNode()));
            args.push_back(CodeGenConstantHelpers::makeAddressPayloadFromConstant(codeGen, location).reg);
        }

        if (trailingArg.isValid())
            args.push_back(trailingArg);

        auto&               instructions = codeGen.builder().instructions();
        const MicroInstrRef previous     = instructions.lastInstructionRef();
        SWC_RESULT(CodeGenCallHelpers::emitRuntimeCallWithDirectArgs(codeGen, *function, args.span()));

        for (MicroInstrRef ref = instructions.findNextInstructionRef(previous); ref.isValid(); ref = instructions.findNextInstructionRef(ref))
        {
            auto* instruction = instructions.ptr(ref);
            if (MicroInstr::info(instruction->op).flags.has(MicroInstrFlagsE::IsCallInstruction))
            {
                instruction->compilerSafetyCall = true;
                instruction->frameWriteGuard    = frameWriteGuard;
                // Leaving a borrow closes what entering it opened; only the opening and the
                // write checks are guards of their own.
                if (kind != IdentifierManager::RuntimeFunctionKind::ValueBorrowLeave)
                    instruction->guardClass = refinedGuardClass ? refinedGuardClass : MicroGuardReport::guardClass(Runtime::SafetyWhat::ValueBorrow);
            }
        }

        return Result::Continue;
    }
}

Utf8 CodeGenSafety::valueBorrowerName(CodeGen& codeGen, const SymbolVariable* param, const SymbolFunction* function, std::string_view role)
{
    Utf8 name{role};
    if (param)
    {
        name += " '";
        name += param->name(codeGen.ctx());
        name += "'";
    }
    if (function)
    {
        name += " of '";
        name += function->getFullScopedName(codeGen.ctx());
        name += "'";
    }

    return name;
}

Result CodeGenSafety::emitValueBorrowBegin(CodeGen& codeGen, uint32_t recordOffset, MicroReg address, uint64_t size, const SourceCodeRange& borrowRange, std::string_view borrower, TypeRef borrowedTypeRef, bool atEntry)
{
    if (!size)
        return Result::Continue;

    const MicroReg record = codeGen.offsetAddressReg(codeGen.localStackBaseReg(), recordOffset);
    const MicroReg count  = codeGen.nextVirtualIntRegister();
    codeGen.builder().emitLoadRegImm(count, ApInt(size, 64), MicroOpBits::B64);

    SmallVector<MicroReg> args;
    args.push_back(record);
    args.push_back(address);
    args.push_back(count);

    // The location names the borrower and where it starts: the report of a write that trips the
    // borrow points at both the write and the value it hits.
    ConstantRef location;
    SWC_RESULT(ConstantHelpers::makeSourceCodeLocation(codeGen.sema(), location, borrowRange, borrower));
    args.push_back(CodeGenConstantHelpers::makeAddressPayloadFromConstant(codeGen, location).reg);
    const uint8_t refinedClass = MicroGuardReport::borrowRegistrationClass(atEntry, borrowValueKind(codeGen, borrowedTypeRef));
    SWC_RESULT(emitValueBorrowRuntimeCall(codeGen, IdentifierManager::RuntimeFunctionKind::ValueBorrowEnter, args, false, false, MicroReg{}, refinedClass));
    codeGen.registerValueBorrowEnd(recordOffset);
    return Result::Continue;
}

Result CodeGenSafety::emitValueBorrowEnd(CodeGen& codeGen, uint32_t recordOffset)
{
    // Recompute the address after a branch: the argument may never have been evaluated.
    const MicroReg        record = codeGen.offsetAddressReg(codeGen.localStackBaseReg(), recordOffset);
    SmallVector<MicroReg> args;
    args.push_back(record);
    return emitValueBorrowRuntimeCall(codeGen, IdentifierManager::RuntimeFunctionKind::ValueBorrowLeave, args, false);
}

Result CodeGenSafety::emitValueBorrowWrite(CodeGen& codeGen, MicroReg address, MicroReg size, uint8_t refinedClass)
{
    if (!hasValueBorrowSafety(codeGen))
        return Result::Continue;

    // Cache the module's borrow-extent address. The backend tests it before the
    // runtime call; the runtime fills it on first use.
    const MicroReg cacheReg = codeGen.nextVirtualIntRegister();
    codeGen.builder().emitLoadRegDataSegmentReloc(cacheReg, DataSegmentKind::GlobalZero, codeGen.compiler().valueBorrowExtentCacheOffset());

    SmallVector<MicroReg> args;
    args.push_back(address);
    args.push_back(size);

    // Only borrows opened by this function can cover its frame: caller storage
    // predates it and callee borrows end before return. With none open, the backend
    // can discard checks for writes it proves target this frame.
    return emitValueBorrowRuntimeCall(codeGen, IdentifierManager::RuntimeFunctionKind::ValueBorrowWrite, args, true, !codeGen.hasOpenLocalValueBorrow(), cacheReg, refinedClass);
}

Result CodeGenSafety::emitValueBorrowWrite(CodeGen& codeGen, MicroReg address, uint64_t size, uint8_t refinedClass)
{
    if (!size || !hasValueBorrowSafety(codeGen))
        return Result::Continue;

    const MicroReg count = codeGen.nextVirtualIntRegister();
    codeGen.builder().emitLoadRegImm(count, ApInt(size, 64), MicroOpBits::B64);
    return emitValueBorrowWrite(codeGen, address, count, refinedClass);
}

bool CodeGenSafety::hasMathRuntimeSafety(const CodeGen& codeGen)
{
    return hasRuntimeSafety(codeGen, Runtime::SafetyWhat::Math);
}

bool CodeGenSafety::hasLifecycleRuntimeSafety(const CodeGen& codeGen)
{
    // Lifecycle stores have no dedicated AST payload. An inline expansion retains the
    // effective guards of its lexical body, including the caller's explicit disables.
    const SemaInlinePayload* inlinePayload = codeGen.frame().currentInlineContext().payload;
    const uint16_t           mask          = inlinePayload ? inlinePayload->runtimeSafetyMask : codeGen.function().attributes().effectiveRuntimeSafetyMask(codeGen.buildCfg().safetyGuards);
    return (mask & static_cast<uint16_t>(Runtime::SafetyWhat::Lifecycle)) != 0;
}

bool CodeGenSafety::hasLifecycleSanity(const CodeGen& codeGen)
{
    // Swag.Sanity controls static use-after-move markers independently of runtime guards.
    const uint16_t mask = codeGen.effectiveSanityMask();
    return (mask & static_cast<uint16_t>(Runtime::SafetyWhat::Lifecycle)) != 0;
}

Result CodeGenSafety::emitValueBorrowWriteElements(CodeGen& codeGen, MicroReg address, MicroReg count, uint64_t elementSize, uint8_t refinedClass)
{
    if (!elementSize || !hasValueBorrowSafety(codeGen))
        return Result::Continue;
    if (elementSize == 1)
        return emitValueBorrowWrite(codeGen, address, count, refinedClass);

    auto&               builder  = codeGen.builder();
    const MicroReg      bytes    = codeGen.nextVirtualIntRegister();
    const MicroLabelRef multiply = builder.createLabel();
    const MicroLabelRef ready    = builder.createLabel();
    builder.emitLoadRegReg(bytes, count, MicroOpBits::B64);
    builder.emitCmpRegImm(count, ApInt(UINT64_MAX / elementSize, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::BelowOrEqual, MicroOpBits::B32, multiply);

    // An invalid extent must not wrap to zero and bypass the overlap check.
    builder.emitLoadRegImm(bytes, ApInt(UINT64_MAX, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, ready);

    builder.placeLabel(multiply);
    builder.emitOpBinaryRegImm(bytes, ApInt(elementSize, 64), MicroOp::MultiplySigned, MicroOpBits::B64);

    builder.placeLabel(ready);
    return emitValueBorrowWrite(codeGen, address, bytes, refinedClass);
}

bool CodeGenSafety::hasLifecycleInvalidate(const CodeGen& codeGen)
{
    // Invalidation also checks active value borrows. Runtime poisoning and static
    // moved-from markers are enabled independently inside the emitter.
    return hasLifecycleRuntimeSafety(codeGen) || hasLifecycleSanity(codeGen) || hasValueBorrowSafety(codeGen);
}

Result CodeGenSafety::emitLifecyclePoison(CodeGen& codeGen, const MicroReg addrReg, const uint64_t sizeInBytes)
{
    if (sizeInBytes == 0 || sizeInBytes > UINT32_MAX || !addrReg.isValid())
        return Result::Continue;

    MicroBuilder&  builder = codeGen.builder();
    const MicroReg fillReg = codeGen.nextVirtualIntRegister();
    builder.emitLoadRegImm(fillReg, ApInt(K_LIFECYCLE_POISON_BYTE, 64), MicroOpBits::B64);
    CodeGenMemoryHelpers::emitMemSet(codeGen, addrReg, fillReg, static_cast<uint32_t>(sizeInBytes));
    return Result::Continue;
}

Result CodeGenSafety::emitLifecyclePoisonLoop(CodeGen& codeGen, const MicroReg addrReg, const MicroReg countReg, const uint64_t elementSizeInBytes)
{
    if (elementSizeInBytes == 0 || elementSizeInBytes > UINT32_MAX || !addrReg.isValid() || !countReg.isValid())
        return Result::Continue;

    MicroBuilder&  builder = codeGen.builder();
    const MicroReg fillReg = codeGen.nextVirtualIntRegister();
    const MicroReg ptrReg  = codeGen.nextVirtualIntRegister();
    const MicroReg cntReg  = codeGen.nextVirtualIntRegister();
    builder.emitLoadRegImm(fillReg, ApInt(K_LIFECYCLE_POISON_BYTE, 64), MicroOpBits::B64);
    builder.emitLoadRegReg(ptrReg, addrReg, MicroOpBits::B64);
    builder.emitLoadRegReg(cntReg, countReg, MicroOpBits::B64);

    const MicroLabelRef loopLabel = builder.createLabel();
    const MicroLabelRef doneLabel = builder.createLabel();
    builder.placeLabel(loopLabel);
    builder.emitCmpRegImm(cntReg, ApInt(0, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Equal, MicroOpBits::B32, doneLabel);

    CodeGenMemoryHelpers::emitMemSet(codeGen, ptrReg, fillReg, static_cast<uint32_t>(elementSizeInBytes));

    builder.emitOpBinaryRegImm(ptrReg, ApInt(elementSizeInBytes, 64), MicroOp::Add, MicroOpBits::B64);
    builder.emitOpBinaryRegImm(cntReg, ApInt(1, 64), MicroOp::Subtract, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, loopLabel);

    builder.placeLabel(doneLabel);
    return Result::Continue;
}

Result CodeGenSafety::emitLifecycleInvalidate(CodeGen& codeGen, const MicroReg addrReg, const TypeRef typeRef, const AstNodeRef sourceRef)
{
    const TypeInfo& type        = codeGen.typeMgr().get(typeRef);
    const uint64_t  sizeInBytes = type.sizeOf(codeGen.ctx());

    SWC_RESULT(emitValueBorrowWrite(codeGen, addrReg, sizeInBytes, MicroGuardReport::borrowWriteClass(MicroGuardReport::BorrowWriteKind::Lifecycle)));

    // Runtime poisoning follows Swag.Safety(.Lifecycle).
    if (hasLifecycleRuntimeSafety(codeGen))
        SWC_RESULT(emitTypedLifecyclePoison(codeGen, addrReg, type));

    // Static moved-from markers follow Swag.Sanity(.Lifecycle).
    if (!hasLifecycleSanity(codeGen))
        return Result::Continue;

    // Static analysis tracks plain local frame slots. Recompute the address here:
    // a lifecycle call in between clears the analyzer's address state.
    if (sourceRef.isInvalid() || !codeGen.localStackBaseReg().isValid())
        return Result::Continue;

    AstNodeRef resolvedRef = codeGen.resolvedNodeRef(sourceRef);
    if (resolvedRef.isValid())
    {
        if (const auto* initExpr = codeGen.node(resolvedRef).safeCast<AstInitializerExpr>())
            resolvedRef = codeGen.resolvedNodeRef(initExpr->nodeExprRef);
    }

    if (resolvedRef.isInvalid())
        return Result::Continue;

    const SemaNodeView storedView = codeGen.sema().viewStored(resolvedRef, SemaNodeViewPartE::Symbol);
    const Symbol*      sym        = storedView.sym();
    if (!sym || !sym->isVariable())
        return Result::Continue;

    const auto& symVar = sym->cast<SymbolVariable>();
    if (symVar.hasGlobalStorage() || !symVar.hasExtraFlag(SymbolVariableFlagsE::FunctionLocal))
        return Result::Continue;
    if (CodeGenFunctionHelpers::usesCallerReturnStorage(codeGen, symVar))
        return Result::Continue;

    // Mark struct storage itself. A reference slot only holds a pointer; marking
    // it would reject valid reads on the way to the already poisoned pointee.
    const TypeInfo& varType = codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), symVar.typeRef());
    if (!varType.isStruct())
        return Result::Continue;

    const CodeGenNodePayload localPayload = codeGen.resolveLocalStackPayload(symVar, false);
    const ScopedDebugSource  debugSource(codeGen.builder(), codeGen.node(resolvedRef).codeRef());
    codeGen.builder().emitSanityInvalidate(localPayload.reg, sizeInBytes);
    return Result::Continue;
}

bool CodeGenSafety::hasOverflowRuntimeSafety(const CodeGen& codeGen)
{
    return hasRuntimeSafety(codeGen, Runtime::SafetyWhat::Overflow);
}

Result CodeGenSafety::emitBoundCheck(CodeGen& codeGen, AstNodeRef indexRef, const TypeInfo& indexedType, const CodeGenNodePayload& indexedPayload, MicroReg indexReg, bool indexSigned)
{
    if (!indexedType.isIndexable() && !indexedType.isSimd())
        return Result::Continue;

    const auto* nodePayload = codeGen.loweringPayload(codeGen.curNodeRef());
    if (!nodePayload || !nodePayload->hasRuntimeSafety(Runtime::SafetyWhat::BoundCheck))
        return Result::Continue;

    if (isProvenArrayLoopIndex(codeGen, indexRef, indexedType))
        return Result::Continue;

    // The same expression can also feed a loop guard, which still uses the
    // two-argument panic entry point stored on the node.
    SymbolFunction* panicFunction = codeGen.compiler().runtimeFunctionSymbol(IdentifierManager::RuntimeFunctionKind::IndexPanic);
    SWC_ASSERT(panicFunction != nullptr);

    MicroBuilder&       builder     = codeGen.builder();
    const MicroReg      countReg    = materializeIndexBoundReg(codeGen, indexedType, indexedPayload);
    const MicroLabelRef inBoundsRef = builder.createLabel();
    builder.emitCmpRegReg(indexReg, countReg, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, inBoundsRef);
    const MicroReg signedReg = codeGen.nextVirtualIntRegister();
    builder.emitLoadRegImm(signedReg, ApInt(indexSigned ? 1 : 0, 8), MicroOpBits::B8);
    const std::array reportArgs = {indexReg, countReg, signedReg};
    SWC_RESULT(emitRuntimePanicCall(codeGen, Runtime::SafetyWhat::BoundCheck, *panicFunction, codeGen.node(indexRef), reportArgs));
    builder.placeLabel(inBoundsRef);
    return Result::Continue;
}

Result CodeGenSafety::emitFixedArraySliceStorageCheck(CodeGen& codeGen, SymbolFunction& panicFunction, MicroReg indexReg, MicroReg countReg, uint64_t arrayCount)
{
    MicroBuilder&       builder      = codeGen.builder();
    const MicroLabelRef indexInRange = builder.createLabel();
    builder.emitCmpRegImm(indexReg, ApInt(arrayCount, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, indexInRange);

    SWC_RESULT(emitRuntimePanicCall(codeGen, Runtime::SafetyWhat::BoundCheck, panicFunction, codeGen.curNode(), "array view must start before the end of its storage"));
    builder.placeLabel(indexInRange);

    const MicroReg      availableReg = codeGen.nextVirtualIntRegister();
    const MicroLabelRef countInRange = builder.createLabel();
    builder.emitLoadRegImm(availableReg, ApInt(arrayCount, 64), MicroOpBits::B64);
    builder.emitOpBinaryRegReg(availableReg, indexReg, MicroOp::Subtract, MicroOpBits::B64);
    builder.emitCmpRegReg(countReg, availableReg, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::BelowOrEqual, MicroOpBits::B32, countInRange);
    SWC_RESULT(emitRuntimePanicCall(codeGen, Runtime::SafetyWhat::BoundCheck, panicFunction, codeGen.curNode(), "view length exceeds the remaining elements in its array"));
    builder.placeLabel(countInRange);
    return Result::Continue;
}

Result CodeGenSafety::emitFixedArrayByteCountCheck(CodeGen& codeGen, SymbolFunction& panicFunction, MicroReg byteCountReg, uint64_t availableBytes, bool rejectAll)
{
    MicroBuilder& builder = codeGen.builder();
    if (!rejectAll)
    {
        const MicroLabelRef inBounds = builder.createLabel();
        builder.emitCmpRegImm(byteCountReg, ApInt(availableBytes, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::BelowOrEqual, MicroOpBits::B32, inBounds);

        SWC_RESULT(emitRuntimePanicCall(codeGen, Runtime::SafetyWhat::BoundCheck, panicFunction, codeGen.curNode(), "memory operation exceeds the remaining bytes in its array"));
        builder.placeLabel(inBounds);
        return Result::Continue;
    }

    SWC_RESULT(emitRuntimePanicCall(codeGen, Runtime::SafetyWhat::BoundCheck, panicFunction, codeGen.curNode(), "memory operation starts beyond the end of its array"));
    return Result::Continue;
}

Result CodeGenSafety::emitDynamicFixedArrayByteCountCheck(CodeGen& codeGen, SymbolFunction& panicFunction, MicroReg indexReg, MicroReg byteCountReg, uint64_t arrayCount, uint64_t arrayBytes, uint64_t elementSize)
{
    MicroBuilder&       builder      = codeGen.builder();
    const MicroLabelRef indexInRange = builder.createLabel();
    builder.emitCmpRegImm(indexReg, ApInt(arrayCount, 64), MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, indexInRange);

    SWC_RESULT(emitRuntimePanicCall(codeGen, Runtime::SafetyWhat::BoundCheck, panicFunction, codeGen.curNode(), "memory operation starts beyond the end of its array"));
    builder.placeLabel(indexInRange);

    const MicroReg availableReg = codeGen.nextVirtualIntRegister();
    builder.emitLoadRegImm(availableReg, ApInt(arrayBytes, 64), MicroOpBits::B64);
    if (elementSize)
    {
        const MicroReg byteOffsetReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegReg(byteOffsetReg, indexReg, MicroOpBits::B64);
        builder.emitOpBinaryRegImm(byteOffsetReg, ApInt(elementSize, 64), MicroOp::MultiplyUnsigned, MicroOpBits::B64);
        builder.emitOpBinaryRegReg(availableReg, byteOffsetReg, MicroOp::Subtract, MicroOpBits::B64);
    }

    const MicroLabelRef countInRange = builder.createLabel();
    builder.emitCmpRegReg(byteCountReg, availableReg, MicroOpBits::B64);
    builder.emitJumpToLabel(MicroCond::BelowOrEqual, MicroOpBits::B32, countInRange);
    SWC_RESULT(emitRuntimePanicCall(codeGen, Runtime::SafetyWhat::BoundCheck, panicFunction, codeGen.curNode(), "memory operation exceeds the remaining bytes in its array"));
    builder.placeLabel(countInRange);
    return Result::Continue;
}

Result CodeGenSafety::emitLoopBoundCheck(CodeGen& codeGen, AstNodeRef nodeRef, MicroReg lowerReg, MicroReg upperReg, const TypeInfo& indexType, bool dynamicCount)
{
    // The loop initializer passes the index type after resolving its aliases.
    SWC_ASSERT(!indexType.isAlias());
    if (!indexType.isInt())
        return Result::Continue;

    nodeRef = codeGen.resolvedNodeRef(nodeRef);
    if (nodeRef.isInvalid())
        return Result::Continue;

    const auto* nodePayload = codeGen.loweringPayload(nodeRef);
    if (!nodePayload || !nodePayload->hasRuntimeSafety(Runtime::SafetyWhat::BoundCheck))
        return Result::Continue;

    MicroBuilder&       builder     = codeGen.builder();
    const MicroLabelRef inBoundsRef = builder.createLabel();
    builder.emitCmpRegReg(lowerReg, upperReg, MicroOpBits::B64);
    builder.emitJumpToLabel(CodeGenCompareHelpers::lessEqualCond(indexType.isIntUnsigned()), MicroOpBits::B32, inBoundsRef);

    if (dynamicCount && indexType.isIntSigned())
    {
        SymbolFunction* panicFunction = codeGen.compiler().runtimeFunctionSymbol(IdentifierManager::RuntimeFunctionKind::LoopCountPanic);
        SWC_ASSERT(panicFunction != nullptr);
        const std::array reportArgs = {upperReg};
        SWC_RESULT(emitRuntimePanicCall(codeGen, Runtime::SafetyWhat::BoundCheck, *panicFunction, codeGen.node(nodeRef), reportArgs));
    }
    else
    {
        SymbolFunction* panicFunction = runtimeSafetyPanicFunction(codeGen, nodePayload);
        SWC_ASSERT(panicFunction != nullptr);
        SWC_RESULT(emitRuntimePanicCall(codeGen, Runtime::SafetyWhat::BoundCheck, *panicFunction, codeGen.node(nodeRef), "loop range starts after its end"));
    }
    builder.placeLabel(inBoundsRef);
    return Result::Continue;
}

Result CodeGenSafety::normalizeAndCheckSliceBounds(CodeGen& codeGen, AstNodeRef nodeRef, const SliceBounds& bounds)
{
    nodeRef                 = codeGen.resolvedNodeRef(nodeRef);
    const auto* nodePayload = nodeRef.isValid() ? codeGen.loweringPayload(nodeRef) : nullptr;
    const bool  checkBounds = nodePayload && nodePayload->hasRuntimeSafety(Runtime::SafetyWhat::BoundCheck);

    MicroBuilder&       builder  = codeGen.builder();
    const MicroLabelRef panicRef = checkBounds ? builder.createLabel() : MicroLabelRef::invalid();
    if (bounds.inclusive)
    {
        builder.emitOpBinaryRegImm(bounds.endReg, ApInt(1, 64), MicroOp::Add, MicroOpBits::B64);
        // The carry records a wrap to zero before ordering and containment can accept it.
        if (checkBounds)
            builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, panicRef);
    }

    if (!checkBounds)
        return Result::Continue;

    SymbolFunction* panicFunction = codeGen.compiler().runtimeFunctionSymbol(IdentifierManager::RuntimeFunctionKind::SliceBoundsPanic);
    SWC_ASSERT(panicFunction != nullptr);

    // Check unsigned ordering and containment within the source. Pointer sources
    // have no count, so only ordering can be checked.
    const MicroLabelRef inRangeRef = builder.createLabel();
    builder.emitCmpRegReg(bounds.startReg, bounds.endReg, MicroOpBits::B64);
    if (!bounds.lengthReg.isValid())
    {
        builder.emitJumpToLabel(CodeGenCompareHelpers::lessEqualCond(true), MicroOpBits::B32, inRangeRef);
    }
    else
    {
        builder.emitJumpToLabel(CodeGenCompareHelpers::greaterCond(true), MicroOpBits::B32, panicRef);
        builder.emitCmpRegReg(bounds.endReg, bounds.lengthReg, MicroOpBits::B64);
        builder.emitJumpToLabel(CodeGenCompareHelpers::lessEqualCond(true), MicroOpBits::B32, inRangeRef);
    }

    builder.placeLabel(panicRef);
    MicroReg lengthReg = bounds.lengthReg;
    if (!lengthReg.isValid())
    {
        lengthReg = codeGen.nextVirtualIntRegister();
        builder.emitLoadRegImm(lengthReg, ApInt(0, 64), MicroOpBits::B64);
    }

    // Keep these bits in sync with SlicePanicFlags in the runtime.
    const uint64_t flags = (bounds.startSigned ? 1 : 0) |
                           (bounds.endSigned ? 2 : 0) |
                           (bounds.inclusive ? 4 : 0) |
                           (bounds.lengthReg.isValid() ? 8 : 0);
    const MicroReg flagsReg = codeGen.nextVirtualIntRegister();
    builder.emitLoadRegImm(flagsReg, ApInt(flags, 8), MicroOpBits::B8);

    const std::array reportArgs = {bounds.startReg, bounds.endReg, lengthReg, flagsReg};
    SWC_RESULT(emitRuntimePanicCall(codeGen, Runtime::SafetyWhat::BoundCheck, *panicFunction, codeGen.node(nodeRef), reportArgs));
    builder.placeLabel(inRangeRef);
    return Result::Continue;
}

Result CodeGenSafety::emitSwitchCheck(CodeGen& codeGen, const AstNode& node, SymbolFunction* panicFunction)
{
    SymbolFunction* resolvedPanicFunction = panicFunction ? panicFunction : runtimeSafetyPanicFunction(codeGen);
    SWC_ASSERT(resolvedPanicFunction != nullptr);
    return emitRuntimePanicCall(codeGen, Runtime::SafetyWhat::Switch, *resolvedPanicFunction, node, "complete switch received a value not covered by its cases");
}

Result CodeGenSafety::emitMathCheck(CodeGen& codeGen, const AstNode& node)
{
    const auto* nodePayload = codeGen.loweringPayload(codeGen.curNodeRef());
    if (!nodePayload || !nodePayload->hasRuntimeSafety(Runtime::SafetyWhat::Math))
        return Result::Continue;

    SymbolFunction* panicFunction = runtimeSafetyPanicFunction(codeGen);
    SWC_ASSERT(panicFunction != nullptr);
    return emitRuntimeDiagnosticCall(codeGen, Runtime::SafetyWhat::Math, *panicFunction, node, DiagnosticId::safety_err_invalid_argument);
}

Result CodeGenSafety::emitNotNullCheck(CodeGen& codeGen, const AstNode& node)
{
    const auto* nodePayload = codeGen.loweringPayload(codeGen.curNodeRef());
    if (!nodePayload || !nodePayload->hasRuntimeSafety(Runtime::SafetyWhat::Expect))
        return Result::Continue;

    SymbolFunction* panicFunction = runtimeSafetyPanicFunction(codeGen, nodePayload);
    SWC_ASSERT(panicFunction != nullptr);
    return emitRuntimePanicCall(codeGen, Runtime::SafetyWhat::Expect, *panicFunction, node, "notnull on null value");
}

// Guard nullable values for 'notnull' and '!.'; valueRef needs a live payload.
// A null value panics; a present value continues to the access.
Result CodeGenSafety::emitNotNullGuard(CodeGen& codeGen, AstNodeRef ownerRef, AstNodeRef valueRef, std::string_view what)
{
    const auto* ownerPayload = codeGen.loweringPayload(ownerRef);
    if (!ownerPayload || !ownerPayload->hasRuntimeSafety(Runtime::SafetyWhat::Expect))
        return Result::Continue;

    const SemaNodeView valueView    = codeGen.viewType(valueRef);
    TypeRef            valueTypeRef = valueView.typeRef();
    if (!valueTypeRef.isValid())
        return Result::Continue;

    const TypeInfo& originalType  = *valueView.type();
    const TypeInfo* unwrappedType = originalType.unwrapAliasEnumType(codeGen.ctx());
    if (unwrappedType)
        valueTypeRef = unwrappedType->typeRef();

    const CodeGenNodePayload& valuePayload = codeGen.payload(valueRef);
    const TypeInfo&           valueType    = unwrappedType ? *unwrappedType : originalType;
    const MicroOpBits         presenceBits = nullPresenceBits(codeGen, valueType);
    SWC_ASSERT(presenceBits != MicroOpBits::Zero);

    MicroBuilder&  builder     = codeGen.builder();
    const MicroReg presenceReg = CodeGenCompareHelpers::materializeConditionOperand(codeGen, valuePayload, valueTypeRef, valueType, presenceBits);

    // Resolve directly from the runtime: each node has one helper slot, which
    // either payload may already use for an unrelated function.
    const IdentifierRef panicIdRef    = codeGen.idMgr().runtimeFunction(IdentifierManager::RuntimeFunctionKind::SafetyPanic);
    SymbolFunction*     panicFunction = panicIdRef.isValid() ? codeGen.compiler().runtimeFunctionSymbol(panicIdRef) : nullptr;
    SWC_ASSERT(panicFunction != nullptr);
    if (!panicFunction)
        return Result::Continue;

    const MicroLabelRef presentLabel = builder.createLabel();
    builder.emitCmpRegImm(presenceReg, ApInt(0, 64), presenceBits);
    builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, presentLabel);
    SWC_RESULT(emitRuntimePanicCall(codeGen, Runtime::SafetyWhat::Expect, *panicFunction, codeGen.node(ownerRef), what));
    builder.placeLabel(presentLabel);
    return Result::Continue;
}

// A dynamic extraction (from 'any') can carry a null payload into a bare, non-null
// destination type: guard the produced value like an implicit 'notnull'.
Result CodeGenSafety::emitNullExtractCheck(CodeGen& codeGen, const AstNode& node, MicroReg valueReg, bool valueIsAddress, TypeRef resultTypeRef)
{
    const auto* nodePayload = codeGen.loweringPayload(codeGen.curNodeRef());
    if (!nodePayload || (!nodePayload->fallibleDynamicCast && !nodePayload->hasRuntimeSafety(Runtime::SafetyWhat::Null) && !nodePayload->hasRuntimeSafety(Runtime::SafetyWhat::Assume)))
        return Result::Continue;

    const TypeInfo& originalType    = codeGen.typeMgr().get(resultTypeRef);
    const TypeInfo* unwrappedType   = originalType.unwrapAliasEnumType(codeGen.ctx());
    const TypeRef   resolvedTypeRef = unwrappedType ? unwrappedType->typeRef() : resultTypeRef;
    const TypeInfo& typeInfo        = unwrappedType ? *unwrappedType : originalType;
    if (!typeInfo.isNonNullable())
        return Result::Continue;

    const MicroOpBits bits = nullPresenceBits(codeGen, typeInfo);
    SWC_ASSERT(bits != MicroOpBits::Zero);

    MicroBuilder&      builder = codeGen.builder();
    CodeGenNodePayload valuePayload;
    valuePayload.reg = valueReg;
    if (valueIsAddress)
        valuePayload.setIsAddress();
    else
        valuePayload.setIsValue();

    const MicroReg presenceReg = CodeGenCompareHelpers::materializeConditionOperand(codeGen, valuePayload, resolvedTypeRef, typeInfo, bits);

    const MicroLabelRef presentLabel = builder.createLabel();
    builder.emitCmpRegImm(presenceReg, ApInt(0, 64), bits);
    builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, presentLabel);

    if (nodePayload->fallibleDynamicCast)
        SWC_RESULT(CodeGenCallHelpers::emitFallibleCastFailure(codeGen));
    else
    {
        const IdentifierRef panicIdRef = codeGen.idMgr().runtimeFunction(IdentifierManager::RuntimeFunctionKind::SafetyPanic);
        SWC_ASSERT(panicIdRef.isValid());
        SymbolFunction* panicFunction = codeGen.compiler().runtimeFunctionSymbol(panicIdRef);
        SWC_ASSERT(panicFunction != nullptr);
        SWC_RESULT(emitRuntimePanicCall(codeGen, Runtime::SafetyWhat::Null, *panicFunction, node, "null value cast into a non-null type"));
    }

    builder.placeLabel(presentLabel);
    return Result::Continue;
}

// Late fields/globals expose a non-null type but stay null until assigned.
// Read their storage and panic if initialization has not occurred.
Result CodeGenSafety::emitLateReadCheck(CodeGen& codeGen, const AstNode& node, MicroReg addrReg, TypeRef lateTypeRef, AstNodeRef ownerRef, bool force)
{
    if (ownerRef.isInvalid())
        ownerRef = codeGen.curNodeRef();

    const auto* nodePayload = codeGen.loweringPayload(ownerRef);
    if (!nodePayload || !nodePayload->hasRuntimeSafety(Runtime::SafetyWhat::Null) || (!force && nodePayload->lateReadGuardHoisted))
        return Result::Continue;

    const TypeInfo& typeInfo = codeGen.typeMgr().unwrapAliasEnumTypeOrSelf(codeGen.ctx(), lateTypeRef);
    if (!typeInfo.isNonNullable())
        return Result::Continue;

    const MicroOpBits bits = nullPresenceBits(codeGen, typeInfo);
    SWC_ASSERT(bits != MicroOpBits::Zero);

    MicroBuilder&  builder     = codeGen.builder();
    const MicroReg presenceReg = codeGen.nextVirtualIntRegister();
    builder.emitLoadRegMem(presenceReg, addrReg, 0, bits);

    const MicroLabelRef presentLabel = builder.createLabel();
    builder.emitCmpRegImm(presenceReg, ApInt(0, 64), bits);
    builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, presentLabel);

    const IdentifierRef panicIdRef = codeGen.idMgr().runtimeFunction(IdentifierManager::RuntimeFunctionKind::SafetyPanic);
    SWC_ASSERT(panicIdRef.isValid());
    SymbolFunction* panicFunction = codeGen.compiler().runtimeFunctionSymbol(panicIdRef);
    SWC_ASSERT(panicFunction != nullptr);
    SWC_RESULT(emitRuntimePanicCall(codeGen, Runtime::SafetyWhat::Null, *panicFunction, node, "read of a 'late' value before initialization"));
    builder.placeLabel(presentLabel);
    return Result::Continue;
}

Result CodeGenSafety::emitTaggedCaseCheck(CodeGen& codeGen, const AstNode& node, MicroReg unionAddressReg, const SymbolVariable& member)
{
    const auto* nodePayload = codeGen.loweringPayload(codeGen.curNodeRef());
    if (!nodePayload || !nodePayload->hasRuntimeSafety(Runtime::SafetyWhat::Switch))
        return Result::Continue;

    const SymbolStruct* tagged = SemaTagged::ownerUnion(member);
    SWC_ASSERT(tagged != nullptr);

    MicroBuilder&       builder     = codeGen.builder();
    const MicroLabelRef activeLabel = builder.createLabel();
    const MicroReg      tagReg      = CodeGenTaggedHelpers::loadTagAt(codeGen, unionAddressReg, *tagged);
    CodeGenTaggedHelpers::emitJumpIfCase(codeGen, tagReg, *tagged, tagged->taggedCaseValues(member), activeLabel);

    SymbolFunction* panicFunction = runtimeSafetyPanicFunction(codeGen);
    SWC_ASSERT(panicFunction != nullptr);
    SWC_RESULT(emitRuntimeDiagnosticCall(codeGen, Runtime::SafetyWhat::Switch, *panicFunction, node, DiagnosticId::safety_err_tagged_case));
    builder.placeLabel(activeLabel);
    return Result::Continue;
}

Result CodeGenSafety::emitOverflowCheck(CodeGen& codeGen, const AstNode& node)
{
    if (!hasOverflowRuntimeSafety(codeGen))
        return Result::Continue;

    SymbolFunction* panicFunction = runtimeSafetyPanicFunction(codeGen);
    SWC_ASSERT(panicFunction != nullptr);
    return emitRuntimeDiagnosticCall(codeGen, Runtime::SafetyWhat::Overflow, *panicFunction, node, DiagnosticId::safety_err_integer_overflow);
}

Result CodeGenSafety::emitOverflowTrapOnFailure(CodeGen& codeGen, const AstNode& node, const MicroCond successCond)
{
    if (!hasOverflowRuntimeSafety(codeGen))
        return Result::Continue;

    MicroBuilder&       builder      = codeGen.builder();
    const MicroLabelRef successLabel = builder.createLabel();
    builder.emitJumpToLabel(successCond, MicroOpBits::B32, successLabel);
    SWC_RESULT(emitOverflowCheck(codeGen, node));
    builder.placeLabel(successLabel);
    return Result::Continue;
}

Result CodeGenSafety::emitIntArithmeticOverflowCheck(CodeGen& codeGen, const AstNode& node, const TokenId binaryTokId, const bool isSigned)
{
    switch (binaryTokId)
    {
        case TokenId::SymPlus:
        case TokenId::SymMinus:
            return emitOverflowTrapOnFailure(codeGen, node, isSigned ? MicroCond::NotOverflow : MicroCond::AboveOrEqual);

        case TokenId::SymAsterisk:
            return emitOverflowTrapOnFailure(codeGen, node, MicroCond::NotOverflow);

        default:
            return Result::Continue;
    }
}

Result CodeGenSafety::emitShiftIntLike(CodeGen& codeGen, const AstNode& node, const ShiftIntLikeContext& shiftCtx)
{
    SWC_ASSERT(shiftCtx.op == TokenId::SymLowerLower || shiftCtx.op == TokenId::SymGreaterGreater);
    SWC_ASSERT(shiftCtx.valueType && shiftCtx.countType);
    SWC_ASSERT(shiftCtx.valueBits != MicroOpBits::Zero && shiftCtx.countBits != MicroOpBits::Zero);

    const bool     isLeftShift = shiftCtx.op == TokenId::SymLowerLower;
    const bool     valueSigned = shiftCtx.valueType->isIntLike() && !shiftCtx.valueType->isIntLikeUnsigned();
    MicroBuilder&  builder     = codeGen.builder();
    const MicroOp  shiftOp     = isLeftShift ? MicroOp::ShiftLeft : (valueSigned ? MicroOp::ShiftArithmeticRight : MicroOp::ShiftRight);
    const uint64_t bitWidth    = getNumBits(shiftCtx.valueBits);

    // Constant counts were checked during folding. Overflow safety rejects runtime
    // counts outside [0, value width). Without that guard, out-of-range results are
    // unspecified and the processor may mask the count. Emit the bare shift.
    bool constantBelowWidth = false;
    if (shiftCtx.countOperandRef.isValid())
    {
        const SemaNodeView rightConstView = codeGen.viewConstant(shiftCtx.countOperandRef);
        if (rightConstView.hasConstant())
        {
            const ConstantValue& rightConst = *rightConstView.cst();
            if (rightConst.isInt())
            {
                const ApsInt& amount = rightConst.getInt();
                constantBelowWidth   = !amount.isNegative() && amount.fits64() && amount.as64() < bitWidth;
            }
        }
    }

    if (!constantBelowWidth && hasOverflowRuntimeSafety(codeGen))
    {
        // An unsigned comparison also rejects negative signed counts after widening.
        const MicroReg      amount64 = widenIntRegTo64(codeGen, shiftCtx.countReg, *shiftCtx.countType, shiftCtx.countBits);
        const MicroLabelRef inRange  = builder.createLabel();
        builder.emitCmpRegImm(amount64, ApInt(bitWidth, 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Below, MicroOpBits::B32, inRange);
        SWC_RESULT(emitShiftAmountCheck(codeGen, node));
        builder.placeLabel(inRange);
    }

    builder.emitOpBinaryRegReg(shiftCtx.valueReg, shiftCtx.countReg, shiftOp, shiftCtx.valueBits);
    return Result::Continue;
}

// Guard zero divisors and signed MIN/-1. Panic hooks can return (for example
// in #test), so a reported fault must jump past the hardware operation;
// the reporting call may already have clobbered its operands.
Result CodeGenSafety::emitDivOrModIntLike(CodeGen& codeGen, const AstNode& node, const MicroReg leftReg, const MicroReg rightReg, const MicroOp op, const MicroOpBits opBits, const bool isSigned, const bool zeroOnOverflow)
{
    // The guard bypasses the hardware operation on MIN/-1, even without runtime safety.
    // Keep its source-level overflow visible to sanity before pruning guarded branches.
    const uint16_t sanityMask = codeGen.effectiveSanityMask();
    if (isSigned && (sanityMask & static_cast<uint16_t>(Runtime::SafetyWhat::Overflow)))
        codeGen.builder().emitSanityIntDivision(leftReg, rightReg, opBits);

    const auto* nodePayload   = codeGen.loweringPayload(codeGen.curNodeRef());
    const bool  guardZero     = nodePayload && nodePayload->hasRuntimeSafety(Runtime::SafetyWhat::Math);
    const bool  guardOverflow = isSigned;
    if (!guardZero && !guardOverflow)
    {
        codeGen.builder().emitOpBinaryRegReg(leftReg, rightReg, op, opBits);
        return Result::Continue;
    }

    MicroBuilder&       builder   = codeGen.builder();
    const MicroLabelRef doOpLabel = builder.createLabel();
    const MicroLabelRef doneLabel = builder.createLabel();

    if (guardZero)
    {
        SymbolFunction* panicFunction = runtimeSafetyPanicFunction(codeGen, nodePayload);
        SWC_ASSERT(panicFunction != nullptr);

        const MicroLabelRef nonZeroLabel = builder.createLabel();
        builder.emitCmpRegImm(rightReg, ApInt(0, 64), opBits);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, nonZeroLabel);
        SWC_RESULT(emitRuntimeDiagnosticCall(codeGen, Runtime::SafetyWhat::Math, *panicFunction, node, DiagnosticId::safety_err_division_zero));
        builder.emitClearReg(leftReg, opBits);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);
        builder.placeLabel(nonZeroLabel);
    }

    if (guardOverflow)
    {
        builder.emitCmpRegImm(rightReg, ApInt(std::numeric_limits<uint64_t>::max(), 64), opBits);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, doOpLabel);
        builder.emitCmpRegImm(leftReg, minSignedImmediate(opBits), opBits);
        builder.emitJumpToLabel(MicroCond::NotEqual, MicroOpBits::B32, doOpLabel);

        if (hasOverflowRuntimeSafety(codeGen))
            SWC_RESULT(emitOverflowCheck(codeGen, node));

        if (zeroOnOverflow)
            builder.emitClearReg(leftReg, opBits);
        builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);
    }

    builder.placeLabel(doOpLabel);
    builder.emitOpBinaryRegReg(leftReg, rightReg, op, opBits);
    builder.placeLabel(doneLabel);
    return Result::Continue;
}

Result CodeGenSafety::emitShiftAmountCheck(CodeGen& codeGen, const AstNode& node)
{
    if (!hasOverflowRuntimeSafety(codeGen))
        return Result::Continue;

    SymbolFunction* panicFunction = runtimeSafetyPanicFunction(codeGen);
    SWC_ASSERT(panicFunction != nullptr);
    return emitRuntimeDiagnosticCall(codeGen, Runtime::SafetyWhat::Overflow, *panicFunction, node, DiagnosticId::safety_err_shift_amount);
}

Result CodeGenSafety::emitUnaryMathDomainCheck(CodeGen& codeGen, const MicroReg valueReg, const TypeInfo& floatType, Math::FoldIntrinsicUnaryFloatOp op, const MicroLabelRef failLabel)
{
    if (!hasMathRuntimeSafety(codeGen))
        return Result::Continue;

    const auto opBits = CodeGenTypeHelpers::numericBits(floatType);
    SWC_ASSERT(floatType.isFloat());
    SWC_ASSERT(opBits == MicroOpBits::B32 || opBits == MicroOpBits::B64);

    MicroBuilder&  builder = codeGen.builder();
    const MicroReg zeroReg = emitFloatImmediateReg(codeGen, opBits, 0);
    if (op == Math::FoldIntrinsicUnaryFloatOp::Sqrt ||
        op == Math::FoldIntrinsicUnaryFloatOp::Log ||
        op == Math::FoldIntrinsicUnaryFloatOp::Log2 ||
        op == Math::FoldIntrinsicUnaryFloatOp::Log10)
    {
        builder.emitCmpRegReg(valueReg, zeroReg, opBits);
        CodeGenCompareHelpers::emitConditionJump(codeGen, floatType, {.primaryCond = MicroCond::Below, .floatUnorderedMode = CodeGenCompareHelpers::FloatUnorderedMode::AcceptUnordered}, failLabel);
    }
    else
    {
        SWC_ASSERT(op == Math::FoldIntrinsicUnaryFloatOp::ASin || op == Math::FoldIntrinsicUnaryFloatOp::ACos);

        const uint64_t minusOneBits = opBits == MicroOpBits::B32 ? 0xBF800000ull : 0xBFF0000000000000ull;
        const uint64_t oneBits      = opBits == MicroOpBits::B32 ? 0x3F800000ull : 0x3FF0000000000000ull;
        const MicroReg minusOneReg  = emitFloatImmediateReg(codeGen, opBits, minusOneBits);
        const MicroReg oneReg       = emitFloatImmediateReg(codeGen, opBits, oneBits);

        builder.emitCmpRegReg(valueReg, minusOneReg, opBits);
        CodeGenCompareHelpers::emitConditionJump(codeGen, floatType, {.primaryCond = MicroCond::Below, .floatUnorderedMode = CodeGenCompareHelpers::FloatUnorderedMode::AcceptUnordered}, failLabel);

        builder.emitCmpRegReg(valueReg, oneReg, opBits);
        CodeGenCompareHelpers::emitConditionJump(codeGen, floatType, {.primaryCond = MicroCond::Above, .floatUnorderedMode = CodeGenCompareHelpers::FloatUnorderedMode::AcceptUnordered}, failLabel);
    }

    return Result::Continue;
}

Result CodeGenSafety::emitFloatNanCheck(CodeGen& codeGen, const AstNode& node, const MicroReg valueReg, const TypeInfo& floatType)
{
    if (!hasMathRuntimeSafety(codeGen))
        return Result::Continue;

    const auto opBits = CodeGenTypeHelpers::numericBits(floatType);
    SWC_ASSERT(floatType.isFloat());
    SWC_ASSERT(opBits == MicroOpBits::B32 || opBits == MicroOpBits::B64);

    MicroBuilder&       builder   = codeGen.builder();
    const MicroLabelRef failLabel = builder.createLabel();
    const MicroLabelRef doneLabel = builder.createLabel();
    builder.emitCmpRegReg(valueReg, valueReg, opBits);
    builder.emitJumpToLabel(MicroCond::Parity, MicroOpBits::B32, failLabel);
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);
    builder.placeLabel(failLabel);
    SWC_RESULT(emitMathCheck(codeGen, node));
    builder.placeLabel(doneLabel);
    return Result::Continue;
}

Result CodeGenSafety::emitIntLikeCastOverflowCheck(CodeGen& codeGen, const AstNode& node, const MicroReg srcReg, const TypeInfo& srcType, const TypeInfo& dstType)
{
    if (!hasOverflowRuntimeSafety(codeGen))
        return Result::Continue;
    if (srcType.isBool() || dstType.isBool())
        return Result::Continue;

    const MicroOpBits srcBits     = CodeGenTypeHelpers::numericOrBoolBits(srcType);
    const MicroReg    srcReg64    = widenIntRegTo64(codeGen, srcReg, srcType, srcBits);
    const bool        srcUnsigned = srcType.isIntLikeUnsigned();
    const bool        dstUnsigned = dstType.isIntLikeUnsigned();
    const uint32_t    dstBits     = dstType.payloadIntLikeBits();
    if (!dstBits)
        return Result::Continue;

    MicroBuilder&       builder   = codeGen.builder();
    const MicroLabelRef failLabel = builder.createLabel();
    const MicroLabelRef doneLabel = builder.createLabel();

    if (dstUnsigned)
    {
        if (!srcUnsigned)
        {
            builder.emitCmpRegImm(srcReg64, ApInt(0, 64), MicroOpBits::B64);
            builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B32, failLabel);
        }

        if (dstBits < 64)
        {
            builder.emitCmpRegImm(srcReg64, ApInt(maxUnsignedValue(dstBits), 64), MicroOpBits::B64);
            builder.emitJumpToLabel(srcUnsigned ? MicroCond::Above : MicroCond::Greater, MicroOpBits::B32, failLabel);
        }
    }
    else if (srcUnsigned)
    {
        builder.emitCmpRegImm(srcReg64, ApInt(maxSignedValue(dstBits), 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Above, MicroOpBits::B32, failLabel);
    }
    else if (dstBits < 64)
    {
        builder.emitCmpRegImm(srcReg64, ApInt(minSignedValue(dstBits), 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Less, MicroOpBits::B32, failLabel);

        builder.emitCmpRegImm(srcReg64, ApInt(maxSignedValue(dstBits), 64), MicroOpBits::B64);
        builder.emitJumpToLabel(MicroCond::Greater, MicroOpBits::B32, failLabel);
    }

    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);

    builder.placeLabel(failLabel);
    SWC_RESULT(emitOverflowCheck(codeGen, node));

    builder.placeLabel(doneLabel);
    return Result::Continue;
}

Result CodeGenSafety::emitFloatToIntCastOverflowCheck(CodeGen& codeGen, const AstNode& node, const MicroReg srcReg, const TypeInfo& srcType, const TypeInfo& dstType)
{
    if (!hasOverflowRuntimeSafety(codeGen))
        return Result::Continue;
    if (dstType.isBool())
        return Result::Continue;

    const MicroOpBits srcBits = CodeGenTypeHelpers::numericOrBoolBits(srcType);
    const uint32_t    dstBits = dstType.payloadIntLikeBits();
    if (!dstBits)
        return Result::Continue;

    const bool          dstUnsigned = dstType.isIntLikeUnsigned();
    MicroBuilder&       builder     = codeGen.builder();
    const MicroLabelRef failLabel   = builder.createLabel();
    const MicroLabelRef doneLabel   = builder.createLabel();

    if (dstUnsigned)
    {
        const MicroReg zeroReg = codeGen.nextVirtualFloatRegister();
        builder.emitClearReg(zeroReg, srcBits);
        builder.emitCmpRegReg(srcReg, zeroReg, srcBits);
        CodeGenCompareHelpers::emitConditionJump(codeGen, srcType, {.primaryCond = MicroCond::Below, .floatUnorderedMode = CodeGenCompareHelpers::FloatUnorderedMode::AcceptUnordered}, failLabel);

        const MicroReg maxReg = codeGen.nextVirtualFloatRegister();
        builder.emitLoadRegImm(maxReg, ApInt(floatPow2Bits(false, dstBits, srcBits), 64), srcBits);
        builder.emitCmpRegReg(srcReg, maxReg, srcBits);
        CodeGenCompareHelpers::emitConditionJump(codeGen, srcType, {.primaryCond = MicroCond::AboveOrEqual, .floatUnorderedMode = CodeGenCompareHelpers::FloatUnorderedMode::AcceptUnordered}, failLabel);
    }
    else
    {
        const MicroReg minReg = codeGen.nextVirtualFloatRegister();
        builder.emitLoadRegImm(minReg, ApInt(floatPow2Bits(true, dstBits - 1, srcBits), 64), srcBits);
        builder.emitCmpRegReg(srcReg, minReg, srcBits);
        CodeGenCompareHelpers::emitConditionJump(codeGen, srcType, {.primaryCond = MicroCond::Below, .floatUnorderedMode = CodeGenCompareHelpers::FloatUnorderedMode::AcceptUnordered}, failLabel);

        const MicroReg maxReg = codeGen.nextVirtualFloatRegister();
        builder.emitLoadRegImm(maxReg, ApInt(floatPow2Bits(false, dstBits - 1, srcBits), 64), srcBits);
        builder.emitCmpRegReg(srcReg, maxReg, srcBits);
        CodeGenCompareHelpers::emitConditionJump(codeGen, srcType, {.primaryCond = MicroCond::AboveOrEqual, .floatUnorderedMode = CodeGenCompareHelpers::FloatUnorderedMode::AcceptUnordered}, failLabel);
    }

    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);

    builder.placeLabel(failLabel);
    SWC_RESULT(emitOverflowCheck(codeGen, node));

    builder.placeLabel(doneLabel);
    return Result::Continue;
}

Result CodeGenSafety::emitUnaryMathIntrinsicCall(CodeGen& codeGen, const AstIntrinsicCallExpr& node, Math::FoldIntrinsicUnaryFloatOp op, MaterializeNumericOperandFn materializeOperandFn)
{
    SWC_ASSERT(materializeOperandFn != nullptr);
    if (!hasMathRuntimeSafety(codeGen))
        return CodeGenCallHelpers::codeGenCallExprCommon(codeGen, node.nodeExprRef);

    const AstNodeRef          valueRef      = codeGen.ast().oneNode(node.spanChildrenRef);
    const CodeGenNodePayload& valuePayload  = codeGen.payload(valueRef);
    const TypeRef             valueTypeRef  = CodeGenExprView::payloadTypeRef(codeGen, valuePayload, valueRef);
    const TypeRef             resultTypeRef = codeGen.curViewType().typeRef();
    MicroReg                  valueReg      = MicroReg::invalid();
    MicroBuilder&             builder       = codeGen.builder();
    const MicroLabelRef       failLabel     = builder.createLabel();
    const MicroLabelRef       doneLabel     = builder.createLabel();

    materializeOperandFn(valueReg, codeGen, valuePayload, valueTypeRef, resultTypeRef);
    SWC_RESULT(emitUnaryMathDomainCheck(codeGen, valueReg, codeGen.typeMgr().get(resultTypeRef), op, failLabel));
    SWC_RESULT(CodeGenCallHelpers::codeGenCallExprCommon(codeGen, node.nodeExprRef));
    builder.emitJumpToLabel(MicroCond::Unconditional, MicroOpBits::B32, doneLabel);

    builder.placeLabel(failLabel);
    SWC_RESULT(emitMathCheck(codeGen, node));

    builder.placeLabel(doneLabel);
    return Result::Continue;
}

Result CodeGenSafety::emitPowIntrinsicCall(CodeGen& codeGen, const AstIntrinsicCallExpr& node, LoadNumericOperandFn loadOperandFn)
{
    SWC_ASSERT(loadOperandFn != nullptr);
    SWC_RESULT(CodeGenCallHelpers::codeGenCallExprCommon(codeGen, node.nodeExprRef));
    if (!hasMathRuntimeSafety(codeGen))
        return Result::Continue;

    const TypeRef             resultTypeRef = codeGen.curViewType().typeRef();
    const TypeInfo&           resultType    = codeGen.typeMgr().get(resultTypeRef);
    const CodeGenNodePayload& resultPayload = codeGen.payload(codeGen.curNodeRef());
    MicroReg                  resultReg     = MicroReg::invalid();
    loadOperandFn(resultReg, codeGen, resultPayload, resultTypeRef);
    return emitFloatNanCheck(codeGen, node, resultReg, resultType);
}

Result CodeGenSafety::emitDynCastCheck(CodeGen& codeGen, SymbolFunction& panicFunction, const AstNode& node)
{
    return emitRuntimeDiagnosticCall(codeGen, Runtime::SafetyWhat::DynCast, panicFunction, node, DiagnosticId::safety_err_dyn_cast);
}

Result CodeGenSafety::emitUnreachableCheck(CodeGen& codeGen, const AstNode& node)
{
    const auto* nodePayload = codeGen.loweringPayload(codeGen.curNodeRef());
    if (!nodePayload || !nodePayload->hasRuntimeSafety(Runtime::SafetyWhat::Unreachable))
        return Result::Continue;

    SymbolFunction* panicFunction = runtimeSafetyPanicFunction(codeGen);
    SWC_ASSERT(panicFunction != nullptr);
    return emitRuntimePanicCall(codeGen, Runtime::SafetyWhat::Unreachable, *panicFunction, node, "reached unreachable statement");
}

SWC_END_NAMESPACE();
