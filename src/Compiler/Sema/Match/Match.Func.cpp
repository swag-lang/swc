#include "pch.h"
#include "Compiler/Sema/Match/Match.h"
#include "Backend/ABI/CallConv.h"
#include "Compiler/Parser/Ast/AstNodes.h"
#include "Compiler/Sema/Cast/Cast.h"
#include "Compiler/Sema/Constant/ConstantHelpers.h"
#include "Compiler/Sema/Constant/ConstantIntrinsic.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Core/CodeGenLoweringPayload.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Core/SemaNodeView.h"
#include "Compiler/Sema/Generic/SemaGeneric.ArgNodes.h"
#include "Compiler/Sema/Generic/SemaGeneric.h"
#include "Compiler/Sema/Helpers/SemaCallArgument.h"
#include "Compiler/Sema/Helpers/SemaCheck.h"
#include "Compiler/Sema/Helpers/SemaDeclHelpers.h"
#include "Compiler/Sema/Helpers/SemaError.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Helpers/SemaRuntime.h"
#include "Compiler/Sema/Helpers/SemaSpecOp.h"
#include "Compiler/Sema/Helpers/SemaSymbolLookup.h"
#include "Compiler/Sema/Match/MatchContext.h"
#include "Compiler/Sema/Match/NamedArgumentLookup.h"
#include "Compiler/Sema/Symbol/Symbol.Alias.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/Sema/Symbol/Symbols.h"
#include "Compiler/Sema/Type/TypeGen.h"
#include "Compiler/Sema/Type/TypeInfo.h"
#include "Main/CompilerInstance.h"
#include "Support/Report/Assert.h"
#include "Support/Report/DiagnosticBuilder.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    void refreshNamedArgumentPayload(Sema& sema, AstNodeRef rawArgRef, AstNodeRef valueNodeRef)
    {
        if (rawArgRef.isInvalid() || valueNodeRef.isInvalid())
            return;
        AstNode& argNode = sema.node(rawArgRef);
        if (!argNode.is(AstNodeId::NamedArgument))
            return;

        sema.inheritPayload(argNode, valueNodeRef);
    }

    TypeRef implicitConstReferenceBindingValueTypeRef(Sema& sema, TypeRef paramTypeRef, TypeRef sourceTypeRef)
    {
        if (!paramTypeRef.isValid())
            return TypeRef::invalid();

        const TypeInfo& paramType = sema.typeMgr().get(paramTypeRef);
        if (!paramType.isReference())
            return TypeRef::invalid();

        const bool isMoveRefParam = paramType.isMoveReference();
        if (!isMoveRefParam && !paramType.isConst())
            return TypeRef::invalid();

        const TypeRef pointeeTypeRef = paramType.payloadTypeRef();
        if (!pointeeTypeRef.isValid())
            return TypeRef::invalid();

        if (!sourceTypeRef.isValid())
            return pointeeTypeRef;

        const TypeInfo& sourceType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), sourceTypeRef);

        // A '#move' parameter accepts an UNSIZED literal or an aggregate literal: the argument
        // is cast to the pointee value and materialized into the call-site temporary, which
        // the callee then takes over. Typed sources keep going through the copy-to-move path.
        if (isMoveRefParam)
            return sourceType.isScalarUnsized() || sourceType.isAggregateStruct() ? pointeeTypeRef : TypeRef::invalid();

        if (sourceType.isPointerOrReference())
            return TypeRef::invalid();
        if (sourceType.isStruct())
            return TypeRef::invalid();

        return pointeeTypeRef;
    }

    const SymbolFunction* attributeFunctionFromView(const SemaNodeView& view)
    {
        const Symbol* sym = view.singleSymbol();
        if (sym && sym->isFunction())
        {
            const auto& function = sym->cast<SymbolFunction>();
            if (function.isAttribute())
                return &function;
        }

        if (!view.typeRef().isValid())
            return nullptr;

        const TypeInfo& type = *view.type();
        if (!type.isFunction())
            return nullptr;

        const auto& function = type.payloadSymFunction();
        return function.isAttribute() ? &function : nullptr;
    }

    Result makeAttributeTypeInfoCallArgument(Sema& sema, AstNodeRef argValueRef, SemaNodeView& argView)
    {
        SemaNodeView          attributeView(sema, argValueRef, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant | SemaNodeViewPartE::Symbol);
        const SymbolFunction* attribute = attributeFunctionFromView(attributeView);
        if (!attribute)
            return Result::Continue;

        const TypeRef attributeTypeRef = attributeView.typeRef().isValid() ? attributeView.typeRef() : attribute->typeRef();
        if (!attributeTypeRef.isValid())
            return Result::Continue;

        ConstantRef cstRef;
        SWC_RESULT(sema.makeRuntimeTypeInfo(cstRef, attributeTypeRef, attributeView.nodeRef()));
        sema.setConstant(attributeView.nodeRef(), cstRef);
        argView.recompute(sema, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
        return Result::Continue;
    }

    bool isAttributeTypeInfoCallArgument(Sema& sema, AstNodeRef argRef, TypeRef paramTypeRef)
    {
        if (!argRef.isValid() || !paramTypeRef.isValid())
            return false;

        const TypeInfo& paramType = sema.typeMgr().get(paramTypeRef);
        if (!paramType.isAnyTypeInfo(sema.ctx()))
            return false;

        const AstNodeRef argValueRef = Match::resolveCallArgumentValueRef(sema, argRef);
        if (argValueRef.isInvalid())
            return false;

        const SemaNodeView attributeView(sema, argValueRef, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant | SemaNodeViewPartE::Symbol);
        return attributeFunctionFromView(attributeView) != nullptr;
    }

    Result normalizeTypeInfoCallArgument(Sema& sema, AstNodeRef argValueRef, TypeRef paramTypeRef, SemaNodeView& argView)
    {
        if (!argValueRef.isValid() || !paramTypeRef.isValid())
            return Result::Continue;

        const TypeInfo& paramType = sema.typeMgr().get(paramTypeRef);
        if (!paramType.isAnyTypeInfo(sema.ctx()))
            return Result::Continue;
        if (sema.isValue(argValueRef))
        {
            // The argument was already lowered to a typeinfo value (e.g. by a previous overload
            // probe, or passed directly). There is nothing left to normalize: skip the attribute
            // function probe, which would otherwise re-resolve symbols (getSymbols) on every
            // candidate during collection.
            if (argView.type() && argView.type()->isAnyTypeInfo(sema.ctx()))
                return Result::Continue;
            return makeAttributeTypeInfoCallArgument(sema, argValueRef, argView);
        }

        // A type argument becomes a runtime 'typeinfo' only when the selected overload really
        // needs the payload. Materializing it here, while candidates are still being collected,
        // pulls in the pointed-to type of every field of the whole graph, and a compile-time
        // query that is about to fold the answer never gets its turn. The type value carries
        // everything matching needs; 'Cast::castFromTypeValue' materializes the payload later,
        // and only when it is asked for a result.
        SemaHelpers::normalizeTypeOperandToConstant(sema, argView);
        if (argView.cst() && argView.cst()->isTypeValue())
        {
            sema.setIsValue(argValueRef);
            return Result::Continue;
        }

        return SemaCheck::isValueOrTypeInfo(sema, argView);
    }

    using SemaHelpers::callableTypeFunction;

    bool isCallableForMode(const Symbol& sym, Match::ResolveCallMode mode)
    {
        if (mode == Match::ResolveCallMode::AttributeOnly)
            return sym.isFunction() && sym.isAttribute();

        if (sym.isFunction())
            return !sym.isAttribute();
        if (sym.isVariable())
            return true;
        if (sym.isAlias())
        {
            const auto* aliased = sym.cast<SymbolAlias>().aliasedSymbol();
            return aliased && aliased->isFunction();
        }

        return false;
    }

    std::span<Symbol* const> callableSymbolsForMode(std::span<Symbol* const> symbols, Match::ResolveCallMode mode, SmallVector<Symbol*>& storage)
    {
        for (size_t i = 0; i < symbols.size(); ++i)
        {
            if (symbols[i] && isCallableForMode(*symbols[i], mode))
                continue;

            // Borrow the original list until a rejected entry actually makes a copy necessary.
            storage.reserve(symbols.size());
            storage.append(symbols.data(), i);
            for (++i; i < symbols.size(); ++i)
            {
                if (symbols[i] && isCallableForMode(*symbols[i], mode))
                    storage.push_back(symbols[i]);
            }
            return storage.span();
        }

        return symbols;
    }

    bool isIntrinsicAliasStorageMatch(Sema& sema, Match::ResolveCallMode mode, const SymbolFunction& fn, TypeRef argTypeRef, TypeRef paramTypeRef)
    {
        if (mode != Match::ResolveCallMode::Intrinsic || !argTypeRef.isValid() || !paramTypeRef.isValid())
            return false;
        if (!SemaHelpers::isAliasPreservingNumericIntrinsic(fn.intrinsicId()))
            return false;

        const TypeInfo& argType = sema.typeMgr().get(argTypeRef);
        if (!argType.isAlias())
            return false;

        const TypeRef storageTypeRef = argType.unwrap(sema.ctx(), argTypeRef, TypeExpandE::Alias);
        return storageTypeRef.isValid() && storageTypeRef == paramTypeRef;
    }

    using ConvRank = Match::FunctionConversionRank;

    enum class MatchFailKind
    {
        TooManyArguments,
        TooFewArguments,
        InvalidArgumentType,
    };

    struct MatchFailure
    {
        MatchFailKind kind          = MatchFailKind::InvalidArgumentType;
        CastFailure   castFailure   = {};
        uint32_t      argIndex      = 0; // where it failed (argument index)
        uint32_t      paramIndex    = 0; // where it failed (parameter index)
        uint32_t      expectedCount = 0; // for too many/few
        uint32_t      providedCount = 0; // for too many/few
        bool          hasLocation   = false;
        bool          active        = false;
    };

    struct Candidate
    {
        // Conversion ranks are kept per supplied argument, including an injected UFCS
        // receiver when one is used. Later comparison functions can then decide whether
        // to include or ignore that receiver for tie-breaking.
        SmallVector<ConvRank> perArg;
        SymbolFunction*       fn           = nullptr;
        uint32_t              usedDefaults = 0;
        bool                  viable       = false;
        bool                  ufcsUsed     = false;
    };

    struct Attempt
    {
        Candidate    candidate = {};
        MatchFailure fail      = {};
    };

    struct SortedAttempt
    {
        const Attempt* a     = nullptr;
        uint32_t       rank  = 0;
        uint32_t       order = 0;
    };

    struct SortedAttemptByRankDesc
    {
        bool operator()(const SortedAttempt& a, const SortedAttempt& b) const
        {
            if (a.rank != b.rank)
                return a.rank > b.rank;
            return a.order < b.order;
        }
    };

    struct VariadicInfo
    {
        bool isVariadic      = false;
        bool isTypedVariadic = false;

        bool any() const { return isVariadic || isTypedVariadic; }
    };

    struct AutoEnumArgProbe
    {
        bool    matched = false;
        TypeRef typeRef = TypeRef::invalid();
    };

    AstNodeRef autoEnumArgRef(Sema& sema, AstNodeRef argRef)
    {
        if (argRef.isInvalid())
            return AstNodeRef::invalid();

        AstNodeRef valueRef = argRef;
        if (const auto* named = sema.node(valueRef).safeCast<AstNamedArgument>())
            valueRef = named->nodeArgRef;

        if (valueRef.isInvalid())
            return AstNodeRef::invalid();
        if (sema.node(valueRef).is(AstNodeId::AutoMemberAccessExpr))
            return valueRef;

        const AstNodeRef substitutedRef = sema.resolvedNodeRef(valueRef);
        if (substitutedRef.isValid() && sema.node(substitutedRef).is(AstNodeId::AutoMemberAccessExpr))
            return substitutedRef;

        return AstNodeRef::invalid();
    }

    struct CallArgEntry
    {
        AstNodeRef argRef       = AstNodeRef::invalid();
        AstNodeRef valueRef     = AstNodeRef::invalid();
        uint32_t   callArgIndex = 0;
        // Position between the parentheses, from 1, as the user reads it. Zero for the receiver
        // bound by the dot and for a parameter left to its default.
        uint32_t argNumber = 0;
    };

    struct CallArgMapping
    {
        SmallVector<CallArgEntry> paramArgs;
        SmallVector<CallArgEntry> variadicArgs;
        bool                      hasNamed = false;
    };

    AstNodeRef resolvedCallArgValueRef(Sema& sema, const CallArgEntry& entry)
    {
        if (entry.valueRef.isValid())
            return entry.valueRef;
        if (entry.argRef.isInvalid())
            return AstNodeRef::invalid();
        return Match::resolveCallArgumentValueRef(sema, entry.argRef);
    }

    struct GenericRootCallParam
    {
        IdentifierRef idRef      = IdentifierRef::invalid();
        bool          hasDefault = false;
        bool          isVariadic = false;
        bool          isReceiver = false;
    };

    struct CandidateAttempts
    {
        SmallVector<Attempt>         attempts;
        SmallVector<SymbolFunction*> functions;
        SmallVector<const Attempt*>  viable;
    };

    AstNodeRef getCallArg(uint32_t callArgIndex, std::span<AstNodeRef> args, AstNodeRef ufcsArg)
    {
        if (ufcsArg.isValid())
        {
            if (callArgIndex == 0)
                return ufcsArg;
            return args[callArgIndex - 1];
        }
        return args[callArgIndex];
    }

    uint32_t countCallArgs(std::span<AstNodeRef> args, AstNodeRef ufcsArg)
    {
        auto n = static_cast<uint32_t>(args.size());
        if (ufcsArg.isValid())
            ++n;
        return n;
    }

    // The inverse of 'SemaGeneric::callArgIndexFromUserIndex', counted from 1: the number a diagnostic shows.
    // The receiver written before the dot is not an argument between the parentheses; it has
    // no number, and zero says so.
    uint32_t writtenArgNumber(uint32_t callArgIndex, AstNodeRef ufcsArg)
    {
        return ufcsArg.isValid() ? callArgIndex : callArgIndex + 1;
    }

    // The argument count a diagnostic shows, which leaves the receiver out as well.
    uint32_t writtenArgCount(uint32_t callArgCount, AstNodeRef ufcsArg)
    {
        return ufcsArg.isValid() && callArgCount ? callArgCount - 1 : callArgCount;
    }

    bool allowsImplicitAddressBinding(const SymbolFunction& fn, uint32_t paramIndex, AstNodeRef ufcsArg)
    {
        if (ufcsArg.isValid() && paramIndex == 0)
            return true;

        // Binary operator overloads conceptually consume two operands. Keep the right operand
        // addressable as well so signatures with removed reference syntax still
        // behave consistently with operator syntax while remaining reported to the user.
        const SpecOpKind kind = fn.specOpKind();
        return (kind == SpecOpKind::OpBinary || kind == SpecOpKind::OpBinaryRight) && paramIndex == 1;
    }

    // The 'me' parameter is the receiver whatever the call syntax: an explicit qualified
    // call ('Vec2.length(v)') binds it by address exactly as the dotted form does, which
    // is how the reference world's binds-reference-to-value rule behaved - it never looked
    // at the call syntax either. Kept apart from allowsImplicitAddressBinding so overload
    // RANKING is untouched: this only routes the selected binding.
    bool bindsExplicitMeAddress(Sema& sema, const SymbolFunction& fn, uint32_t paramIndex, AstNodeRef ufcsArg)
    {
        if (ufcsArg.isValid() || paramIndex != 0 || fn.parameters().empty())
            return false;

        const SymbolVariable* firstParam = fn.parameters().front();
        return firstParam && firstParam->idRef() == sema.idMgr().predefined(IdentifierManager::PredefinedName::Me);
    }

    // True when the argument expression is an explicit '#move expr' (or the move variant of
    // '#fwd expr'), i.e. a freshly formed move reference, as opposed to reading a variable
    // whose type happens to be a move reference (a documented copy).
    bool isExplicitMoveArgumentNode(Sema& sema, AstNodeRef argRef)
    {
        AstNodeRef valueRef = argRef;
        if (const auto* named = sema.node(valueRef).safeCast<AstNamedArgument>())
            valueRef = named->nodeArgRef;

        const auto* unary = sema.node(valueRef).safeCast<AstUnaryExpr>();
        if (!unary)
            return false;

        const TokenId tokId = sema.token(unary->codeRef()).id;
        return tokId == TokenId::ModifierMove || tokId == TokenId::ModifierFwd;
    }

    // True when the argument is a value nobody else owns: an aggregate literal, or the result
    // of a call returning by value. Passing it on hands it over; copying it would only make a
    // second owner that the call site then destroys.
    bool isFreshTemporaryArgument(Sema& sema, AstNodeRef argRef)
    {
        AstNodeRef valueRef = Match::resolveCallArgumentValueRef(sema, argRef);
        while (valueRef.isValid())
        {
            const AstNode& node = sema.node(valueRef);
            if (node.is(AstNodeId::ParenExpr))
                valueRef = node.cast<AstParenExpr>().nodeExprRef;
            else if (node.is(AstNodeId::ErrorManagementExpr))
                valueRef = node.cast<AstErrorManagementExpr>().nodeExprRef;
            else if (node.is(AstNodeId::CastExpr))
                valueRef = node.cast<AstCastExpr>().nodeExprRef;
            else
                break;
        }

        if (valueRef.isInvalid())
            return false;

        const AstNode& node = sema.node(valueRef);
        if (node.is(AstNodeId::StructLiteral) || node.is(AstNodeId::StructInitializerList))
            return true;
        if (node.isNot(AstNodeId::CallExpr))
            return false;

        const SymbolFunction* calledFn = sema.viewStored(valueRef, SemaNodeViewPartE::Symbol).singleFunction();
        if (!calledFn || !calledFn->returnTypeRef().isValid())
            return false;

        return !sema.typeMgr().get(calledFn->returnTypeRef()).isReference();
    }

    VariadicInfo getVariadicInfo(Sema& sema, const SymbolFunction& fn)
    {
        VariadicInfo vi;
        const auto&  params = fn.parameters();
        if (params.empty())
            return vi;

        const TypeInfo& declaredType  = params.back()->type(sema.ctx());
        const TypeInfo& lastParamType = declaredType.unwrapAliasEnumTypeOrSelf(sema.ctx());
        vi.isVariadic                 = lastParamType.isVariadic();
        vi.isTypedVariadic            = lastParamType.isTypedVariadic();
        return vi;
    }

    void failTooMany(MatchFailure& f, uint32_t expected, uint32_t provided)
    {
        f.kind          = MatchFailKind::TooManyArguments;
        f.expectedCount = expected;
        f.providedCount = provided;
        f.argIndex      = expected; // first extra
        f.paramIndex    = expected;
        f.hasLocation   = true;
        f.active        = true;
    }

    void failTooFew(MatchFailure& f, uint32_t expectedMin, uint32_t provided, uint32_t missingParamIndex)
    {
        f.kind          = MatchFailKind::TooFewArguments;
        f.expectedCount = expectedMin;
        f.providedCount = provided;
        f.argIndex      = provided; // first missing
        f.paramIndex    = missingParamIndex;
        f.hasLocation   = false;
        f.active        = true;
    }

    void failBadType(MatchFailure& f, uint32_t argIndex, uint32_t paramIndex, const CastFailure& cf, bool hasLocation = true)
    {
        f.kind        = MatchFailKind::InvalidArgumentType;
        f.argIndex    = argIndex;
        f.paramIndex  = paramIndex;
        f.castFailure = cf;
        f.hasLocation = hasLocation;
        f.active      = true;
    }

    DiagnosticElement& primaryDiagnosticElement(const Diagnostic& diag)
    {
        SWC_ASSERT(!diag.elements().empty());
        return *diag.elements().front();
    }

    bool hasPrimaryCastFailureLocation(const MatchFailure& fail)
    {
        return fail.kind == MatchFailKind::InvalidArgumentType && (fail.castFailure.codeRef.isValid() || fail.castFailure.nodeRef.isValid());
    }

    void setCastFailureNodeIfMissing(CastFailure& failure, AstNodeRef nodeRef)
    {
        if (failure.nodeRef.isInvalid())
            failure.nodeRef = nodeRef;
    }

    // A named argument is reported at its own token; any other argument at its node.
    void setCastFailureLocation(Sema& sema, SourceCodeRef& outCodeRef, AstNodeRef& outNodeRef, AstNodeRef nodeRef)
    {
        if (nodeRef.isInvalid())
            return;

        const AstNode& node = sema.node(nodeRef);
        if (node.is(AstNodeId::NamedArgument))
        {
            outCodeRef = node.codeRef();
            return;
        }

        outNodeRef = nodeRef;
    }

    void recordCallArgFailure(Sema& sema, const SymbolFunction& fn, MatchFailure& outFail, AstNodeRef ufcsArg, uint32_t userArgIndex, AstNodeRef argRef, DiagnosticId diagId, IdentifierRef idRef = IdentifierRef::invalid(), uint32_t paramIndex = UINT32_MAX, DiagnosticId noteId = DiagnosticId::None, AstNodeRef noteNodeRef = AstNodeRef::invalid(), Utf8 noteValues = {})
    {
        CastFailure cf{};
        cf.diagId = diagId;
        if (idRef.isValid())
            cf.valueStr = Utf8{sema.idMgr().get(idRef).name};
        cf.noteId = noteId;
        setCastFailureLocation(sema, cf.codeRef, cf.nodeRef, argRef);
        setCastFailureLocation(sema, cf.noteCodeRef, cf.noteNodeRef, noteNodeRef);
        if (!noteValues.empty())
            cf.addArgument(Diagnostic::ARG_VALUES, std::move(noteValues));
        cf.addArgument(Diagnostic::ARG_SYM, fn.name(sema.ctx()));
        const uint32_t callArgIndex = SemaGeneric::callArgIndexFromUserIndex(userArgIndex, ufcsArg);
        failBadType(outFail, callArgIndex, paramIndex == UINT32_MAX ? callArgIndex : paramIndex, cf);
    }

    Utf8 formatNamedParameters(const Sema& sema, std::span<const IdentifierRef> params)
    {
        Utf8 result;
        bool first = true;
        for (const IdentifierRef idRef : params)
        {
            // A compiler-made name, such as the one behind a '?' parameter, is no argument name.
            if (!idRef.isValid() || sema.idMgr().get(idRef).name.starts_with("__"))
                continue;

            if (!first)
                result += ", ";
            first = false;
            result += '\'';
            result += sema.idMgr().get(idRef).name;
            result += '\'';
        }

        return result;
    }

    bool buildCallArgMapping(Sema& sema, const SymbolFunction& fn, std::span<AstNodeRef> args, AstNodeRef ufcsArg, CallArgMapping& outMapping, MatchFailure& outFail)
    {
        outMapping.paramArgs.clear();
        outMapping.variadicArgs.clear();
        outMapping.hasNamed = false;

        const auto&    params     = fn.parameters();
        const auto     numParams  = static_cast<uint32_t>(params.size());
        const uint32_t paramStart = ufcsArg.isValid() ? 1u : 0u;

        outMapping.paramArgs.resize(numParams);

        if (ufcsArg.isValid() && numParams > 0)
        {
            outMapping.paramArgs[0].argRef = ufcsArg;
        }

        bool     seenNamed = false;
        uint32_t nextPos   = paramStart;

        // Build a parameter-indexed view first. That lets type probing stay uniform for
        // positional, named, defaulted, UFCS, and variadic arguments.
        for (uint32_t userIndex = 0; userIndex < args.size(); ++userIndex)
        {
            const AstNodeRef argRef  = args[userIndex];
            const AstNode&   argNode = sema.node(argRef);

            if (argNode.is(AstNodeId::NamedArgument))
            {
                seenNamed           = true;
                outMapping.hasNamed = true;

                const IdentifierRef idRef = sema.idMgr().addIdentifier(sema.ctx(), argNode.codeRef());

                size_t found = 0;
                if (!fn.tryGetParameterIndexByName(found, idRef, paramStart))
                {
                    SmallVector<IdentifierRef> namedIds;
                    for (uint32_t i = paramStart; i < numParams; ++i)
                    {
                        if (params[i])
                            namedIds.push_back(params[i]->idRef());
                    }
                    const Utf8 namedParams = formatNamedParameters(sema, namedIds.span());
                    recordCallArgFailure(sema, fn, outFail, ufcsArg, userIndex, argRef, DiagnosticId::sema_err_named_argument_unknown, idRef, UINT32_MAX, namedParams.empty() ? DiagnosticId::sema_note_call_has_no_named_arguments : DiagnosticId::sema_note_available_named_arguments, AstNodeRef::invalid(), namedParams);
                    return false;
                }

                if (outMapping.paramArgs[found].argRef.isValid())
                {
                    recordCallArgFailure(sema, fn, outFail, ufcsArg, userIndex, argRef, DiagnosticId::sema_err_named_argument_duplicate, idRef, static_cast<uint32_t>(found), DiagnosticId::sema_note_previous_named_argument, outMapping.paramArgs[found].argRef);
                    return false;
                }

                outMapping.paramArgs[found].argRef       = argRef;
                outMapping.paramArgs[found].callArgIndex = SemaGeneric::callArgIndexFromUserIndex(userIndex, ufcsArg);
                outMapping.paramArgs[found].argNumber    = userIndex + 1;
                continue;
            }

            if (SemaCallArgument::isImplicitTrailingCodeBlockArg(sema, argNode) &&
                numParams > 0 &&
                params.back()->type(sema.ctx()).isCodeBlock() &&
                !outMapping.paramArgs.back().argRef.isValid())
            {
                outMapping.paramArgs.back().argRef       = argRef;
                outMapping.paramArgs.back().callArgIndex = SemaGeneric::callArgIndexFromUserIndex(userIndex, ufcsArg);
                outMapping.paramArgs.back().argNumber    = userIndex + 1;
                continue;
            }

            if (seenNamed)
            {
                recordCallArgFailure(sema, fn, outFail, ufcsArg, userIndex, argRef, DiagnosticId::sema_err_unnamed_parameter);
                return false;
            }

            while (nextPos < numParams && outMapping.paramArgs[nextPos].argRef.isValid())
                ++nextPos;

            if (nextPos < numParams && params[nextPos] && params[nextPos]->attributes().hasRtFlag(RtAttributeFlagsE::Named))
            {
                recordCallArgFailure(sema, fn, outFail, ufcsArg, userIndex, argRef, DiagnosticId::sema_err_argument_needs_name, params[nextPos]->idRef(), nextPos);
                return false;
            }

            if (nextPos < numParams)
            {
                outMapping.paramArgs[nextPos].argRef       = argRef;
                outMapping.paramArgs[nextPos].callArgIndex = SemaGeneric::callArgIndexFromUserIndex(userIndex, ufcsArg);
                outMapping.paramArgs[nextPos].argNumber    = userIndex + 1;
                ++nextPos;
                continue;
            }

            CallArgEntry entry;
            entry.argRef       = argRef;
            entry.callArgIndex = SemaGeneric::callArgIndexFromUserIndex(userIndex, ufcsArg);
            entry.argNumber    = userIndex + 1;
            outMapping.variadicArgs.push_back(entry);
        }

        return true;
    }

    DiagnosticId addCastFailureArgs(DiagnosticElement& e, const CastFailure& cf)
    {
        cf.applyArguments(e);
        return cf.noteId;
    }

    void addCastFailureNote(Sema& sema, Diagnostic& diag, const CastFailure& cf)
    {
        if (cf.noteId == DiagnosticId::None)
            return;

        TaskContext& ctx = sema.ctx();
        diag.addNote(cf.noteId);
        cf.applyArguments(diag.last());

        if (cf.noteNodeRef.isValid())
        {
            diag.last().addSpan(sema.node(cf.noteNodeRef).codeRangeWithChildren(ctx, sema.ast()));
            return;
        }

        if (cf.noteCodeRef.isValid())
        {
            const SourceView& srcView = ctx.compiler().srcView(cf.noteCodeRef.srcViewRef);
            const Token&      tok     = srcView.token(cf.noteCodeRef.tokRef);
            diag.last().addSpan(tok.codeRange(ctx, srcView));
        }
    }

    const SymbolVariable* failedParameter(const SymbolFunction& fn, const MatchFailure& fail)
    {
        if (fail.paramIndex >= fn.parameters().size())
            return nullptr;

        return fn.parameters()[fail.paramIndex];
    }

    // The parameter a message can name. An unnamed one ('func(s32)', '_') has nothing
    // to show; the implicit 'me' of a method has no declaration and still has its name.
    const SymbolVariable* namedFailedParameter(const SymbolFunction& fn, const MatchFailure& fail, const TaskContext& ctx)
    {
        const SymbolVariable* param = failedParameter(fn, fail);
        if (!param || param->isUnnamed() || param->name(ctx).empty())
            return nullptr;

        return param;
    }

    bool hasFunctionCallConvMismatch(const MatchFailure& fail, const TaskContext& ctx)
    {
        if (fail.castFailure.srcTypeRef.isInvalid() || fail.castFailure.dstTypeRef.isInvalid())
            return false;

        const TypeInfo& srcType = ctx.typeMgr().get(ctx.typeMgr().unwrapAlias(ctx, fail.castFailure.srcTypeRef));
        const TypeInfo& dstType = ctx.typeMgr().get(ctx.typeMgr().unwrapAlias(ctx, fail.castFailure.dstTypeRef));
        return srcType.isFunction() && dstType.isFunction() && srcType.payloadSymFunction().callConvKind() != dstType.payloadSymFunction().callConvKind();
    }

    Utf8 makeCannotCastArgumentText(const SymbolFunction& fn, const MatchFailure& fail, const TaskContext& ctx)
    {
        SWC_ASSERT(fail.castFailure.srcTypeRef.isValid());
        SWC_ASSERT(fail.castFailure.dstTypeRef.isValid());

        const Utf8 srcTypeName = ctx.typeMgr().get(fail.castFailure.srcTypeRef).toName(ctx);
        const Utf8 dstTypeName = ctx.typeMgr().get(fail.castFailure.dstTypeRef).toName(ctx);
        if (hasFunctionCallConvMismatch(fail, ctx))
        {
            const SymbolFunction& srcFunc  = ctx.typeMgr().get(ctx.typeMgr().unwrapAlias(ctx, fail.castFailure.srcTypeRef)).payloadSymFunction();
            const SymbolFunction& dstFunc  = ctx.typeMgr().get(ctx.typeMgr().unwrapAlias(ctx, fail.castFailure.dstTypeRef)).payloadSymFunction();
            const Utf8            actual   = std::format("has type '{}' with the {} calling convention", srcTypeName, CallConv::get(srcFunc.callConvKind()).displayName);
            const Utf8            required = std::format("'{}' with the {} calling convention", dstTypeName, CallConv::get(dstFunc.callConvKind()).displayName);
            if (const SymbolVariable* param = namedFailedParameter(fn, fail, ctx))
                return std::format("{}, but parameter '{}' needs {}", actual, param->name(ctx), required);
            return std::format("{}, but the parameter needs {}", actual, required);
        }
        if (const SymbolVariable* param = namedFailedParameter(fn, fail, ctx))
            return std::format("has type '{}', but parameter '{}' needs '{}'", srcTypeName, param->name(ctx), dstTypeName);

        return std::format("has type '{}', but the parameter needs '{}'", srcTypeName, dstTypeName);
    }

    bool isFunctionWhereFailure(DiagnosticId diagId)
    {
        return diagId == DiagnosticId::sema_err_function_where_not_bool ||
               diagId == DiagnosticId::sema_err_function_where_not_const ||
               diagId == DiagnosticId::sema_err_function_where_failed;
    }

    bool isGenericInstantiationFailure(DiagnosticId diagId)
    {
        return diagId == DiagnosticId::sema_err_generic_type_deduction_conflict ||
               diagId == DiagnosticId::sema_err_generic_value_deduction_conflict ||
               diagId == DiagnosticId::sema_err_generic_parameter_not_deduced ||
               isFunctionWhereFailure(diagId);
    }

    template<typename T>
    const T* castFailureArgument(const CastFailure& failure, std::string_view name)
    {
        for (const auto& arg : failure.arguments)
        {
            if (arg.name != name)
                continue;

            if (const auto* value = std::get_if<T>(&arg.val))
                return value;
        }

        return nullptr;
    }

    Utf8 formatFunctionWhereFailureBindings(const CastFailure& failure)
    {
        const Utf8* values = castFailureArgument<Utf8>(failure, Diagnostic::ARG_VALUES);
        if (!values || values->empty())
            return {};

        Utf8 result = " for generic arguments '";
        result += *values;
        result += "'";
        return result;
    }

    void addFunctionWhereFailureNotes(Sema& sema, Diagnostic& diag, const CastFailure& failure)
    {
        if (!isFunctionWhereFailure(failure.diagId))
            return;

        if (const Utf8* values = castFailureArgument<Utf8>(failure, Diagnostic::ARG_VALUES))
        {
            if (!values->empty())
            {
                diag.addNote(DiagnosticId::sema_note_generic_instantiated_with);
                diag.last().addArgument(Diagnostic::ARG_VALUES, *values);
            }
        }

        if (failure.noteNodeRef.isValid())
        {
            diag.addNote(DiagnosticId::sema_note_generic_where_declared_here);
            diag.last().addArgument(Diagnostic::ARG_VALUE, failure.valueStr);
            SemaError::addSpan(sema, diag.last(), failure.noteNodeRef);
        }
        else if (failure.noteCodeRef.isValid())
        {
            diag.addNote(DiagnosticId::sema_note_generic_where_declared_here);
            diag.last().addArgument(Diagnostic::ARG_VALUE, failure.valueStr);
            const SourceView& srcView = sema.ctx().compiler().srcView(failure.noteCodeRef.srcViewRef);
            diag.last().addSpan(srcView.tokenCodeRange(sema.ctx(), failure.noteCodeRef.tokRef));
        }
    }

    Utf8 makeCandidateFailureText(const SymbolFunction& fn, const MatchFailure& fail, AstNodeRef ufcsArg, const TaskContext& ctx)
    {
        if (fail.kind == MatchFailKind::InvalidArgumentType)
        {
            if (fail.castFailure.diagId != DiagnosticId::None)
            {
                if (isFunctionWhereFailure(fail.castFailure.diagId))
                {
                    const Utf8 bindingText = formatFunctionWhereFailureBindings(fail.castFailure);
                    switch (fail.castFailure.diagId)
                    {
                        case DiagnosticId::sema_err_function_where_not_bool:
                        {
                            const Utf8 typeName = fail.castFailure.srcTypeRef.isValid() ? ctx.typeMgr().get(fail.castFailure.srcTypeRef).toName(ctx) : Utf8{"<type unavailable>"};
                            return std::format("its 'where' constraint has type '{}' instead of 'bool'{}", typeName, bindingText);
                        }

                        case DiagnosticId::sema_err_function_where_not_const:
                            return std::format("its 'where' constraint is not a compile-time constant{}", bindingText);

                        case DiagnosticId::sema_err_function_where_failed:
                            return std::format("its constraint '{}' evaluated to false{}", fail.castFailure.valueStr, bindingText);

                        default:
                            break;
                    }
                }

                if (fail.castFailure.diagId == DiagnosticId::sema_err_fwd_not_copyable)
                {
                    const Utf8 typeName = fail.castFailure.srcTypeRef.isValid() ? ctx.typeMgr().get(fail.castFailure.srcTypeRef).toName(ctx) : Utf8{"<type unavailable>"};
                    if (const SymbolVariable* param = namedFailedParameter(fn, fail, ctx))
                        return std::format("its '#fwd' parameter '{}' cannot take a copy of non-copyable type '{}' unless the value is passed with '#move'", param->name(ctx), typeName);
                    return std::format("its '#fwd' parameter cannot take a copy of non-copyable type '{}' unless the value is passed with '#move'", typeName);
                }

                if (fail.castFailure.diagId == DiagnosticId::sema_err_move_arg_not_copyable)
                {
                    const Utf8 typeName = fail.castFailure.srcTypeRef.isValid() ? ctx.typeMgr().get(fail.castFailure.srcTypeRef).toName(ctx) : Utf8{"<type unavailable>"};
                    if (const SymbolVariable* param = namedFailedParameter(fn, fail, ctx))
                        return std::format("its '#move' parameter '{}' cannot take a copy of non-copyable type '{}' unless the value is passed with '#move'", param->name(ctx), typeName);
                    return std::format("its '#move' parameter cannot take a copy of non-copyable type '{}' unless the value is passed with '#move'", typeName);
                }

                if (fail.castFailure.diagId == DiagnosticId::sema_err_move_arg_param_not_move)
                {
                    if (const SymbolVariable* param = namedFailedParameter(fn, fail, ctx))
                        return std::format("its reference parameter '{}' cannot take a '#move' argument", param->name(ctx));
                    return Utf8{"its reference parameter cannot take a '#move' argument"};
                }

                Diagnostic reason = Diagnostic::get(fail.castFailure.diagId);
                fail.castFailure.applyArguments(reason);
                // The surrounding candidate already identifies the call and argument.
                reason.removeArgument(Diagnostic::ARG_INDEX);
                reason.removeArgument(Diagnostic::ARG_SYM);
                reason.removeArgument(Diagnostic::ARG_RECEIVER_FN);
                const Utf8 reasonText = DiagnosticBuilder(ctx, reason).formatReasonMessage(reason.last());
                if (const SymbolVariable* param = fail.castFailure.dstTypeRef.isValid() ? namedFailedParameter(fn, fail, ctx) : nullptr)
                {
                    const uint32_t argNumber = writtenArgNumber(fail.argIndex, ufcsArg);
                    if (!argNumber)
                        return std::format("parameter '{}' cannot accept the receiver: {}", param->name(ctx), reasonText);
                    return std::format("parameter '{}' cannot accept argument {}: {}", param->name(ctx), argNumber, reasonText);
                }
                return reasonText;
            }

            if (const SymbolVariable* param = namedFailedParameter(fn, fail, ctx))
            {
                const uint32_t argNumber = writtenArgNumber(fail.argIndex, ufcsArg);
                if (!argNumber)
                    return std::format("the receiver does not match parameter '{}'", param->name(ctx));
                return std::format("argument {} does not match parameter '{}'", argNumber, param->name(ctx));
            }
            return Utf8{Diagnostic::diagIdMessage(DiagnosticId::sema_note_invalid_argument_type)};
        }

        return Utf8{Diagnostic::diagIdMessage(DiagnosticId::sema_note_not_viable)};
    }

    Utf8 makeGenericInstantiationFailureText(const SymbolFunction& fn, const MatchFailure& fail, AstNodeRef ufcsArg, const TaskContext& ctx)
    {
        const CastFailure& failure       = fail.castFailure;
        const Utf8*        param         = castFailureArgument<Utf8>(failure, Diagnostic::ARG_VALUE);
        const Utf8         paramName     = param ? *param : Utf8{"<unknown>"};
        const uint32_t*    previousIndex = castFailureArgument<uint32_t>(failure, SemaGeneric::K_ARG_PREV_INDEX);

        if (failure.diagId == DiagnosticId::sema_err_generic_type_deduction_conflict &&
            failure.srcTypeRef.isValid() &&
            failure.dstTypeRef.isValid())
        {
            const Utf8 previousType = ctx.typeMgr().get(failure.srcTypeRef).toName(ctx);
            const Utf8 currentType  = ctx.typeMgr().get(failure.dstTypeRef).toName(ctx);
            if (previousIndex)
                return std::format("generic parameter '{}' is deduced as '{}' by argument {}, but as '{}' by argument {}", paramName, previousType, *previousIndex, currentType, fail.argIndex + 1);
            return std::format("generic parameter '{}' is deduced as both '{}' and '{}'", paramName, previousType, currentType);
        }

        if (failure.diagId == DiagnosticId::sema_err_generic_value_deduction_conflict)
        {
            const Utf8* previousValue = castFailureArgument<Utf8>(failure, Diagnostic::ARG_LEFT);
            const Utf8* currentValue  = castFailureArgument<Utf8>(failure, Diagnostic::ARG_RIGHT);
            if (previousValue && currentValue && previousIndex)
                return std::format("generic parameter '{}' is deduced as {} by argument {}, but as {} by argument {}", paramName, *previousValue, *previousIndex, *currentValue, fail.argIndex + 1);
            if (previousValue && currentValue)
                return std::format("generic parameter '{}' is deduced as both {} and {}", paramName, *previousValue, *currentValue);
        }

        if (failure.diagId == DiagnosticId::sema_err_generic_parameter_not_deduced)
            return std::format("generic parameter '{}' cannot be deduced from this call and needs to be specified explicitly", paramName);

        return makeCandidateFailureText(fn, fail, ufcsArg, ctx);
    }

    DiagnosticId overloadCandidateDiagnosticId(const MatchFailure& fail, AstNodeRef ufcsArg)
    {
        switch (fail.kind)
        {
            case MatchFailKind::TooManyArguments:
                return DiagnosticId::sema_note_overload_candidate_too_many_arguments;

            case MatchFailKind::TooFewArguments:
                return DiagnosticId::sema_note_overload_candidate_too_few_arguments;

            case MatchFailKind::InvalidArgumentType:
                if (writtenArgNumber(fail.argIndex, ufcsArg) && fail.castFailure.diagId == DiagnosticId::sema_err_cannot_cast && fail.castFailure.srcTypeRef.isValid() && fail.castFailure.dstTypeRef.isValid())
                    return DiagnosticId::sema_note_overload_candidate_argument_type;
                return DiagnosticId::sema_note_overload_candidate_failed;

            default:
                return DiagnosticId::sema_note_overload_candidate_failed;
        }
    }

    void setCallArgumentFailureArgs(DiagnosticElement& diagElement, const SymbolFunction& fn, const MatchFailure& fail, AstNodeRef ufcsArg, const TaskContext& ctx)
    {
        if (fail.kind != MatchFailKind::InvalidArgumentType)
            return;
        if (fail.castFailure.diagId == DiagnosticId::None)
            return;
        const uint32_t argNumber = writtenArgNumber(fail.argIndex, ufcsArg);
        if (!argNumber)
        {
            // The receiver of 'value.method()' has no position between the parentheses: the
            // message names the function it is the receiver of instead.
            if (!fn.name(ctx).empty() && !fn.name(ctx).starts_with("__"))
                diagElement.addArgument(Diagnostic::ARG_RECEIVER_FN, fn.name(ctx));
            return;
        }

        diagElement.addArgument(Diagnostic::ARG_INDEX, argNumber);
        if (!fn.name(ctx).empty())
            diagElement.addArgument(Diagnostic::ARG_SYM, fn.name(ctx));

        if (fail.castFailure.diagId != DiagnosticId::sema_err_cannot_cast)
            return;
        if (fail.castFailure.srcTypeRef.isInvalid() || fail.castFailure.dstTypeRef.isInvalid())
            return;

        if (!hasFunctionCallConvMismatch(fail, ctx))
        {
            if (const SymbolVariable* param = namedFailedParameter(fn, fail, ctx))
            {
                diagElement.addArgument(Diagnostic::ARG_PARAM, Utf8{param->name(ctx)});
                return;
            }
        }

        diagElement.addArgument(Diagnostic::ARG_WHAT, makeCannotCastArgumentText(fn, fail, ctx));
    }

    void attachCallCastFailureArgs(CastFailure& failure, const SymbolFunction& fn, const CallArgEntry& entry, const TaskContext& ctx)
    {
        failure.mergeArguments(Cast::callSiteErrorArguments(ctx, {.function = &fn, .argNumber = entry.argNumber}));
    }

    Diagnostic reportMatchFailure(Sema& sema, DiagnosticId id, const SemaNodeView& nodeCallee, const MatchFailure& fail, std::span<AstNodeRef> args, AstNodeRef ufcsArg)
    {
        if (fail.kind == MatchFailKind::TooManyArguments && fail.hasLocation && fail.argIndex < countCallArgs(args, ufcsArg))
            return SemaError::report(sema, id, getCallArg(fail.argIndex, args, ufcsArg));

        if (fail.kind == MatchFailKind::InvalidArgumentType)
        {
            if (fail.castFailure.codeRef.isValid())
                return SemaError::report(sema, id, fail.castFailure.codeRef);
            if (fail.castFailure.nodeRef.isValid())
                return SemaError::report(sema, id, fail.castFailure.nodeRef);
        }

        return SemaError::report(sema, id, nodeCallee.nodeRef());
    }

    Result errorNotCallable(Sema& sema, const SemaNodeView& nodeCallee)
    {
        const Diagnostic diag = SemaError::report(sema, DiagnosticId::sema_err_not_callable, nodeCallee.nodeRef());
        diag.report(sema.ctx());
        return Result::Error;
    }

    void fillMatchDiagnostic(Sema& sema, DiagnosticElement& diagElement, Diagnostic& diag, const SymbolFunction& fn, const MatchFailure& fail, std::span<AstNodeRef> args, AstNodeRef ufcsArg, bool isNote)
    {
        const TaskContext& ctx     = sema.ctx();
        const uint32_t     numArgs = countCallArgs(args, ufcsArg);

        switch (fail.kind)
        {
            case MatchFailKind::TooManyArguments:
            case MatchFailKind::TooFewArguments:
            {
                const uint32_t expectedCount = writtenArgCount(fail.expectedCount, ufcsArg);
                if (!isNote)
                    diagElement.addArgument(Diagnostic::ARG_SYM, fn.name(ctx));
                diagElement.addArgument(Diagnostic::ARG_COUNT, expectedCount);
                diagElement.addArgument(Diagnostic::ARG_WHAT, std::format("{} argument{}", expectedCount, expectedCount == 1 ? "" : "s"));
                diagElement.addArgument(Diagnostic::ARG_VALUE, writtenArgCount(fail.providedCount, ufcsArg));
                if (fail.kind == MatchFailKind::TooFewArguments)
                {
                    if (const SymbolVariable* param = namedFailedParameter(fn, fail, ctx))
                        diagElement.addArgument(Diagnostic::ARG_PARAM, Utf8{param->name(ctx)});
                }
                break;
            }

            case MatchFailKind::InvalidArgumentType:
                if (fail.castFailure.diagId != DiagnosticId::None)
                {
                    if (isNote || !hasFunctionCallConvMismatch(fail, ctx))
                        (void) addCastFailureArgs(diagElement, fail.castFailure);
                    if (isNote)
                    {
                        if (diagElement.id() == DiagnosticId::sema_note_overload_candidate_argument_type)
                        {
                            diagElement.addArgument(Diagnostic::ARG_INDEX, writtenArgNumber(fail.argIndex, ufcsArg));
                        }
                        else
                        {
                            diagElement.addArgument(Diagnostic::ARG_WHAT, makeCandidateFailureText(fn, fail, ufcsArg, ctx));
                        }
                    }
                    if (isNote && diagElement.id() == DiagnosticId::sema_note_overload_candidate_argument_type)
                    {
                        if (const SymbolVariable* param = namedFailedParameter(fn, fail, ctx))
                            diagElement.addArgument(Diagnostic::ARG_PARAM, Utf8{param->name(ctx)});
                    }
                    addCastFailureNote(sema, diag, fail.castFailure);
                    addFunctionWhereFailureNotes(sema, diag, fail.castFailure);
                    if (!isNote)
                        setCallArgumentFailureArgs(diagElement, fn, fail, ufcsArg, ctx);
                }
                else
                {
                    if (isNote)
                        diagElement.addArgument(Diagnostic::ARG_WHAT, makeCandidateFailureText(fn, fail, ufcsArg, ctx));
                    else
                        diagElement.addArgument(Diagnostic::ARG_SYM, fn.name(ctx));
                }
                break;

            default:
                if (isNote)
                    diagElement.addArgument(Diagnostic::ARG_WHAT, Diagnostic::diagIdMessage(DiagnosticId::sema_note_not_viable));
                else
                    diagElement.addArgument(Diagnostic::ARG_SYM, fn.name(ctx));
                break;
        }

        const bool primaryAlreadyPointsAtArgument = hasPrimaryCastFailureLocation(fail) || fail.kind == MatchFailKind::TooManyArguments;
        if (fail.hasLocation && fail.argIndex < numArgs && (isNote || !primaryAlreadyPointsAtArgument))
        {
            const AstNodeRef argRef = getCallArg(fail.argIndex, args, ufcsArg);
            diagElement.addSpan(sema.node(argRef).codeRangeWithChildren(ctx, sema.ast()));
        }
    }

    Result errorBadMatch(Sema& sema, const SemaNodeView& nodeCallee, const SymbolFunction& fn, const MatchFailure& fail, std::span<AstNodeRef> args, AstNodeRef ufcsArg)
    {
        DiagnosticId id;
        switch (fail.kind)
        {
            case MatchFailKind::TooManyArguments:
                id = DiagnosticId::sema_err_too_many_arguments;
                break;
            case MatchFailKind::TooFewArguments:
                id = DiagnosticId::sema_err_too_few_arguments;
                break;
            case MatchFailKind::InvalidArgumentType:
                id = fail.castFailure.diagId != DiagnosticId::None ? fail.castFailure.diagId : DiagnosticId::sema_err_bad_function_match;
                break;
            default:
                id = DiagnosticId::sema_err_bad_function_match;
                break;
        }

        Diagnostic diag = reportMatchFailure(sema, id, nodeCallee, fail, args, ufcsArg);
        fillMatchDiagnostic(sema, primaryDiagnosticElement(diag), diag, fn, fail, args, ufcsArg, false);

        if (id == DiagnosticId::sema_err_too_few_arguments || id == DiagnosticId::sema_err_cannot_cast)
        {
            const SymbolVariable* param = namedFailedParameter(fn, fail, sema.ctx());
            SourceCodeRange       range;
            if (param && param->decl() && !fn.name(sema.ctx()).empty() && sema.compiler().tryTokenCodeRange(sema.ctx(), range, param->codeRef()))
            {
                diag.addNote(DiagnosticId::sema_note_parameter_declared_here);
                diag.last().addArgument(Diagnostic::ARG_SYM, fn.name(sema.ctx()));
                diag.last().addArgument(Diagnostic::ARG_PARAM, param->name(sema.ctx()));
                diag.last().addSpan(range);
            }
        }

        // A function type has no name of its own: a call through a function value names
        // that value, never the symbol at the report site, which is an argument.
        if (fn.name(sema.ctx()).empty() && nodeCallee.sym())
            primaryDiagnosticElement(diag).addArgument(Diagnostic::ARG_SYM, nodeCallee.sym()->name(sema.ctx()));
        diag.report(sema.ctx());
        return Result::Error;
    }

    template<typename ADD_NOTE_FN>
    void addOverloadFailureNotes(Sema& sema, Diagnostic& diag, const SmallVector<SortedAttempt>& sorted, std::span<AstNodeRef> args, AstNodeRef ufcsArg, const ADD_NOTE_FN& shouldSkip)
    {
        TaskContext& ctx = sema.ctx();

        int count = 0;
        for (const auto& sa : sorted)
        {
            const Attempt& a = *(sa.a);
            if (shouldSkip(a))
                continue;

            if (count >= 5)
            {
                int remaining = 0;
                for (const auto& sb : sorted)
                {
                    if (!shouldSkip(*sb.a))
                        remaining++;
                }

                diag.addNote(DiagnosticId::sema_note_too_many_overloads);
                diag.last().addArgument(Diagnostic::ARG_VALUE, static_cast<uint32_t>(remaining - count));
                break;
            }

            count++;
            diag.addNote(overloadCandidateDiagnosticId(a.fail, ufcsArg));
            diag.last().addArgument(Diagnostic::ARG_SYM, a.candidate.fn->isTyped() ? a.candidate.fn->type(ctx).toName(ctx) : Utf8{a.candidate.fn->name(ctx)});
            fillMatchDiagnostic(sema, diag.last(), diag, *a.candidate.fn, a.fail, args, ufcsArg, true);
        }
    }

    Result errorGenericInstantiationFailure(Sema& sema, const SemaNodeView& nodeCallee, const Attempt& primary, std::span<AstNodeRef> args, AstNodeRef ufcsArg)
    {
        const TaskContext& ctx = sema.ctx();

        Diagnostic         diag         = reportMatchFailure(sema, DiagnosticId::sema_err_generic_function_instantiation_failed, nodeCallee, primary.fail, args, ufcsArg);
        DiagnosticElement& errorElement = primaryDiagnosticElement(diag);
        errorElement.addArgument(Diagnostic::ARG_SYM, primary.candidate.fn->name(ctx));
        errorElement.addArgument(Diagnostic::ARG_WHAT, makeGenericInstantiationFailureText(*primary.candidate.fn, primary.fail, ufcsArg, ctx));
        fillMatchDiagnostic(sema, errorElement, diag, *primary.candidate.fn, primary.fail, args, ufcsArg, false);
        diag.report(sema.ctx());
        return Result::Error;
    }

    Result errorNoOverloadMatch(Sema& sema, const SemaNodeView& nodeCallee, const SmallVector<Attempt>& attempts, std::span<AstNodeRef> args, AstNodeRef ufcsArg)
    {
        const TaskContext& ctx = sema.ctx();

        SmallVector<SortedAttempt> sorted;
        uint32_t                   order = 0;
        for (const Attempt& a : attempts)
        {
            if (!a.candidate.fn || a.candidate.viable)
            {
                order++;
                continue;
            }

            uint32_t rank = 0;
            switch (a.fail.kind)
            {
                case MatchFailKind::InvalidArgumentType:
                    rank = 2000 + a.fail.argIndex;
                    break;
                case MatchFailKind::TooFewArguments:
                    rank = 1000 + a.fail.providedCount;
                    break;
                case MatchFailKind::TooManyArguments:
                    rank = 500 + a.fail.expectedCount;
                    break;
                default:
                    rank = 0;
                    break;
            }

            sorted.push_back({.a = &a, .rank = rank, .order = order});
            order++;
        }

        std::ranges::sort(sorted, SortedAttemptByRankDesc{});

        if (!sorted.empty())
        {
            const uint32_t bestRank = sorted.front().rank;
            for (const auto& sa : sorted)
            {
                if (sa.rank != bestRank)
                    break;

                const Attempt& a = *sa.a;
                if (a.fail.kind == MatchFailKind::InvalidArgumentType && isGenericInstantiationFailure(a.fail.castFailure.diagId))
                    return errorGenericInstantiationFailure(sema, nodeCallee, a, args, ufcsArg);
            }
        }

        Diagnostic diag = SemaError::report(sema, DiagnosticId::sema_err_no_overload_match, nodeCallee.nodeRef());
        if (!attempts.empty())
            primaryDiagnosticElement(diag).addArgument(Diagnostic::ARG_SYM, attempts.front().candidate.fn->name(ctx));

        addOverloadFailureNotes(sema, diag, sorted, args, ufcsArg, [](const Attempt&) { return false; });

        diag.report(sema.ctx());
        return Result::Error;
    }

    // Probes if an implicit conversion from 'from' to 'to' is possible and returns its rank.
    // How one argument reaches its parameter, beyond the two types.
    struct ArgConversion
    {
        CastFlags flags              = CastFlagsE::Zero;
        TypeRef   signalOwnerTypeRef = TypeRef::invalid();
    };

    // '#[Swag.Signal]': a method of a signal called on 'owner.field' hands its callbacks that owner.
    TypeRef signalOwnerForCall(Sema& sema, const SymbolFunction& fn, AstNodeRef ufcsArg)
    {
        const SymbolStruct* signalStruct = fn.ownerStruct();
        if (!signalStruct || !signalStruct->attributes().hasRtFlag(RtAttributeFlagsE::Signal))
            return TypeRef::invalid();
        return SemaHelpers::signalOwnerTypeRef(sema, ufcsArg);
    }

    Result probeImplicitConversion(Sema& sema, ConvRank& outRank, AstNodeRef argRef, TypeRef from, TypeRef to, CastFailure& outCastFailure, const ArgConversion& conversion)
    {
        const bool isUfcsArgument                = conversion.flags.has(CastFlagsE::UfcsArgument);
        const bool allowUserDefinedLiteralSuffix = conversion.flags.has(CastFlagsE::LiteralSuffixConsume);

        outRank = ConvRank::Bad;
        if (from == to)
        {
            // Only an exact type asks whether the argument carries a literal suffix.
            UserDefinedLiteralSuffixInfo suffixInfo;
            if (allowUserDefinedLiteralSuffix || !Cast::resolveUserDefinedLiteralSuffix(sema, argRef, suffixInfo))
            {
                outRank = ConvRank::Exact;
                return Result::Continue;
            }
        }

        if (isUfcsArgument && from.isValid() && to.isValid())
        {
            const TypeRef fromCheckRef = sema.typeMgr().unwrapAliasEnumOrSelf(sema.ctx(), from);
            const TypeRef toCheckRef   = sema.typeMgr().unwrapAliasEnumOrSelf(sema.ctx(), to);
            if (fromCheckRef == toCheckRef && sema.typeMgr().get(fromCheckRef).isPointerOrReference())
            {
                outRank = ConvRank::Exact;
                return Result::Continue;
            }
        }

        const AstNodeRef  argValueRef = Match::resolveCallArgumentValueRef(sema, argRef);
        SemaNodeView      argNodeView(sema, argValueRef, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant | SemaNodeViewPartE::Symbol);
        CastFlags         castFlags        = CastFlagsE::Zero;
        const ConstantRef castSourceCstRef = argNodeView.cstRef();
        if (argNodeView.cstRef().isValid() && sema.isFoldedTypedConst(argRef))
            castFlags.add(CastFlagsE::FoldedTypedConst);
        const bool readOnlyParamPath         = SemaCheck::isReadOnlyParameterPath(sema, argNodeView.nodeRef());
        const bool targetBindsMutableStorage = to.isValid() && sema.typeMgr().get(to).isPointerOrReference();
        if ((argNodeView.sym() && argNodeView.sym()->isConstant()) ||
            SemaCheck::isConstAssignmentTarget(sema, argNodeView.nodeRef(), argNodeView) ||
            (readOnlyParamPath && (isUfcsArgument || targetBindsMutableStorage)) ||
            (argNodeView.cstRef().isValid() && !argNodeView.hasSymbol()))
            castFlags.add(CastFlagsE::ConstSource);

        const TypeRef bindValueTypeRef = implicitConstReferenceBindingValueTypeRef(sema, to, from);
        const TypeRef castToTypeRef    = bindValueTypeRef.isValid() ? bindValueTypeRef : to;
        SWC_RESULT(normalizeTypeInfoCallArgument(sema, argValueRef, castToTypeRef, argNodeView));
        if (argNodeView.typeRef().isValid())
            from = argNodeView.typeRef();

        CastRequest castRequest(CastKind::Parameter);
        castRequest.flags        = castFlags | CastFlagsE::AllowCopyToMoveRef;
        castRequest.errorNodeRef = argValueRef;
        if (isFreshTemporaryArgument(sema, argRef))
            castRequest.flags.add(CastFlagsE::FreshTemporary);
        // Overload probing only needs the allow/deny + rank decision; the selected overload
        // re-runs the real cast (with folding) in applyParameterCasts. Skip throwaway
        // fold-result materialization (whole-value lowering, aggregate/array fold interning).
        castRequest.probing = true;
        castRequest.setConstantFoldingSrc(castSourceCstRef);
        castRequest.flags.add(conversion.flags);
        castRequest.signalOwnerTypeRef = conversion.signalOwnerTypeRef;
        const Result castResult        = Cast::castAllowed(sema, castRequest, from, castToTypeRef);
        if (castResult == Result::Pause)
            return Result::Pause;
        if (castResult == Result::Continue)
        {
            // An untyped literal binding a '#move' parameter through its pointee value is a
            // copy-to-move as well: a dedicated copy overload ('#fwd') must stay preferred.
            const bool bindsValueToMoveRef = bindValueTypeRef.isValid() && sema.typeMgr().get(to).isMoveReference();

            if (castRequest.usedCopyToMoveRef || bindsValueToMoveRef)
                outRank = ConvRank::CopyToMove;
            else if (castRequest.usedFallibleWidening)
                outRank = ConvRank::FallibleWidening;
            else
                outRank = ConvRank::Standard;
            return Result::Continue;
        }

        outCastFailure = castRequest.failure;
        if (bindValueTypeRef.isValid())
            outCastFailure.dstTypeRef = to;
        return Result::Continue;
    }

    // Prepares the lookup of the value a leading-dot argument names, in the enum of its parameter.
    IdentifierRef setupAutoEnumLookup(MatchContext& outContext, Sema& sema, const AstAutoMemberAccessExpr& autoMember, const SymbolEnum& enumSym)
    {
        const SemaNodeView nodeRightView(sema, autoMember.nodeIdentRef, SemaNodeViewPartE::Node);
        outContext.codeRef    = SourceCodeRef{autoMember.srcViewRef(), nodeRightView.node()->tokRef()};
        outContext.symMapHint = &enumSym;
        return sema.idMgr().addIdentifier(sema.ctx(), nodeRightView.node()->codeRef());
    }

    Result probeAutoEnumArg(Sema& sema, AstNodeRef argRef, TypeRef paramTy, AutoEnumArgProbe& out, CastFailure& cf)
    {
        out = {};

        // Only handle `.EnumValue` (auto-member) using the overload's parameter enum scope.
        const AstNodeRef finalArgRef = autoEnumArgRef(sema, argRef);
        if (finalArgRef.isInvalid())
            return Result::Continue;
        const AstNode& argNode = sema.node(finalArgRef);
        const auto&    autoMem = argNode.cast<AstAutoMemberAccessExpr>();

        const SymbolEnum* enumSym = SemaHelpers::enumSymbolFromTypeRef(sema, paramTy);
        if (!enumSym)
        {
            // A deferred leading-dot argument has no source type yet. Report the
            // missing scope instead of a cast failure with an empty type name.
            if (sema.viewType(argRef).typeRef().isInvalid())
            {
                const IdentifierRef idRef = sema.idMgr().addIdentifier(sema.ctx(), sema.node(autoMem.nodeIdentRef).codeRef());
                cf.diagId                 = DiagnosticId::sema_err_cannot_compute_auto_scope;
                cf.valueStr               = Utf8{sema.idMgr().get(idRef).name};
            }
            return Result::Continue;
        }

        SWC_RESULT(sema.waitSemaCompleted(enumSym, argNode.codeRef()));

        MatchContext        lookUpCxt;
        const IdentifierRef idRef = setupAutoEnumLookup(lookUpCxt, sema, autoMem, *enumSym);
        lookUpCxt.noWaitOnEmpty   = true;

        SWC_RESULT(Match::match(sema, lookUpCxt, idRef));
        if (!lookUpCxt.empty())
        {
            out.matched = true;
            out.typeRef = paramTy;
        }
        else
        {
            cf.diagId                  = DiagnosticId::sema_err_auto_scope_missing_enum_value;
            cf.srcTypeRef              = TypeRef::invalid();
            cf.dstTypeRef              = paramTy;
            cf.valueStr                = Utf8{sema.idMgr().get(idRef).name};
            const Utf8 availableValues = SemaError::formatEnumValueList(sema.ctx(), *enumSym);
            if (!availableValues.empty())
            {
                cf.noteId = DiagnosticId::sema_note_available_enum_values;
                cf.addArgument(Diagnostic::ARG_VALUES, availableValues);
            }
        }

        return Result::Continue;
    }

    // '.Value' can already name a value of an enum scope around the call. An overload taking that
    // enum is the better match, and one naming a value of another enum stays available after it.
    ConvRank contextualAutoEnumRank(Sema& sema, AstNodeRef argRef, const AutoEnumArgProbe& probe, ConvRank rank)
    {
        if (!probe.matched || rank != ConvRank::Exact)
            return rank;

        const TypeRef scopeTypeRef = sema.viewType(Match::resolveCallArgumentValueRef(sema, argRef)).typeRef();
        if (scopeTypeRef.isInvalid())
            return rank;

        const bool sameEnum = SemaHelpers::enumSymbolFromTypeRef(sema, scopeTypeRef) == SemaHelpers::enumSymbolFromTypeRef(sema, probe.typeRef);
        return sameEnum ? rank : ConvRank::Standard;
    }

    Result resolveAutoEnumArgFinal(Sema& sema, AstNodeRef argRef, TypeRef paramTy)
    {
        const AstNodeRef finalArgRef = autoEnumArgRef(sema, argRef);
        if (finalArgRef.isInvalid())
            return Result::Continue;
        const AstNode& argNode = sema.node(finalArgRef);
        const auto&    autoMem = argNode.cast<AstAutoMemberAccessExpr>();

        const SymbolEnum* enumSym = SemaHelpers::enumSymbolFromTypeRef(sema, paramTy);
        if (!enumSym)
            return Result::Continue;

        SWC_RESULT(sema.waitSemaCompleted(enumSym, argNode.codeRef()));

        MatchContext        lookUpCxt;
        const IdentifierRef idRef = setupAutoEnumLookup(lookUpCxt, sema, autoMem, *enumSym);

        // Keep normal wait semantics here (noWaitOnEmpty = false) to behave like `Enum.Value`.
        SWC_RESULT(Match::match(sema, lookUpCxt, idRef));
        if (lookUpCxt.empty())
        {
            auto diag = SemaError::report(sema, DiagnosticId::sema_err_auto_scope_missing_enum_value, argRef);
            diag.addArgument(Diagnostic::ARG_VALUE, sema.idMgr().get(idRef).name);
            diag.addArgument(Diagnostic::ARG_REQUESTED_TYPE, paramTy);
            SemaError::addAvailableEnumValuesNote(diag, sema.ctx(), *enumSym);
            diag.report(sema.ctx());
            return Result::Error;
        }

        // Substitute `.Value` -> `Enum.Value` for downstream codegen / semantic checks.
        auto [memberRef, memberPtr] = sema.ast().makeNode<AstNodeId::MemberAccessExpr>(argNode.tokRef());
        auto [leftRef, leftPtr]     = sema.ast().makeNode<AstNodeId::Identifier>(argNode.tokRef());
        sema.setSymbol(leftRef, enumSym);
        sema.setIsValue(*leftPtr);

        memberPtr->nodeLeftRef  = leftRef;
        memberPtr->nodeRightRef = autoMem.nodeIdentRef;

        sema.setSymbolList(memberRef, lookUpCxt.symbols());
        sema.setSymbolList(autoMem.nodeIdentRef, lookUpCxt.symbols());
        AstNodeRef substituteRef = memberRef;
        if (paramTy != enumSym->typeRef())
            substituteRef = Cast::createCastNode(sema, paramTy, memberRef);
        sema.setSubstitute(argRef, substituteRef);
        sema.setIsValue(*memberPtr);

        return Result::Continue;
    }

    bool applyContextualAutoEnumAliasCast(Sema& sema, AstNodeRef argRef, SemaNodeView& argView, TypeRef paramTypeRef)
    {
        if (autoEnumArgRef(sema, argRef).isInvalid())
            return false;

        const SymbolEnum* enumSym = SemaHelpers::enumSymbolFromTypeRef(sema, paramTypeRef);
        if (!enumSym || paramTypeRef == enumSym->typeRef())
            return false;
        if (argView.typeRef() != enumSym->typeRef())
            return false;

        argView.nodeRef() = Cast::createCast(sema, paramTypeRef, argView.nodeRef());
        argView.recompute(sema, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
        return true;
    }

    bool isMatchingTypedVariadicForwardingArg(Sema& sema, AstNodeRef argRef, TypeRef variadicTypeRef)
    {
        if (argRef.isInvalid() || !variadicTypeRef.isValid())
            return false;

        const AstNodeRef argValueRef = Match::resolveCallArgumentValueRef(sema, argRef);
        const TypeRef    argTypeRef  = sema.viewType(argValueRef).typeRef();
        if (!argTypeRef.isValid())
            return false;

        const TypeInfo& argType = sema.typeMgr().get(argTypeRef);
        return argType.isTypedVariadic() && argType.payloadTypeRef() == variadicTypeRef;
    }

    Result probeTypedVariadicArgument(Sema& sema, const SymbolFunction& fn, const CallArgEntry& entry, TypeRef variadicTy, uint32_t variadicParamIndex, bool allowForwarding, Candidate& outCandidate, MatchFailure& outFail)
    {
        if (entry.argRef.isInvalid())
            return Result::Continue;

        const AstNodeRef argValueRef = Match::resolveCallArgumentValueRef(sema, entry.argRef);
        TypeRef          argTy       = sema.viewType(argValueRef).typeRef();
        CastFailure      cf{};

        // A typed variadic tail gives every argument the same parameter type, so '.Value'
        // resolves against it exactly like a fixed parameter would.
        AutoEnumArgProbe probe;
        SWC_RESULT(probeAutoEnumArg(sema, entry.argRef, variadicTy, probe, cf));
        if (probe.matched)
            argTy = probe.typeRef;

        if (argTy.isInvalid())
        {
            // The auto-enum probe reports the precise reason (an unknown member, with the
            // available values); only fall back to the generic cast failure when it stayed silent.
            if (cf.diagId == DiagnosticId::None)
            {
                cf.diagId     = DiagnosticId::sema_err_cannot_cast;
                cf.srcTypeRef = argTy;
                cf.dstTypeRef = variadicTy;
                attachCallCastFailureArgs(cf, fn, entry, sema.ctx());
            }

            cf.nodeRef = argValueRef;
            failBadType(outFail, entry.callArgIndex, variadicParamIndex, cf);
            return Result::Continue;
        }

        const TypeInfo& argType = sema.typeMgr().get(argTy);
        if (argType.isTypedVariadic())
        {
            if (allowForwarding && argType.payloadTypeRef() == variadicTy)
            {
                outCandidate.perArg.push_back(ConvRank::Exact);
                return Result::Continue;
            }

            cf.diagId     = DiagnosticId::sema_err_cannot_cast;
            cf.nodeRef    = argValueRef;
            cf.srcTypeRef = argTy;
            cf.dstTypeRef = variadicTy;
            attachCallCastFailureArgs(cf, fn, entry, sema.ctx());
            failBadType(outFail, entry.callArgIndex, variadicParamIndex, cf);
            return Result::Continue;
        }

        auto r = ConvRank::Bad;
        SWC_RESULT(probeImplicitConversion(sema, r, entry.argRef, argTy, variadicTy, cf, {}));
        if (r == ConvRank::Bad)
        {
            if (cf.diagId == DiagnosticId::None)
            {
                cf.diagId     = DiagnosticId::sema_err_cannot_cast;
                cf.srcTypeRef = argTy;
                cf.dstTypeRef = variadicTy;
            }

            setCastFailureNodeIfMissing(cf, argValueRef);
            attachCallCastFailureArgs(cf, fn, entry, sema.ctx());
            failBadType(outFail, entry.callArgIndex, variadicParamIndex, cf);
            return Result::Continue;
        }

        r = contextualAutoEnumRank(sema, entry.argRef, probe, r);
        outCandidate.perArg.push_back(r);
        return Result::Continue;
    }

    uint32_t minRequiredArgs(const SymbolFunction& fn, bool ignoreVariadicTail)
    {
        const auto&    params = fn.parameters();
        const auto     n      = static_cast<uint32_t>(params.size());
        const uint32_t end    = (ignoreVariadicTail && n > 0) ? (n - 1) : n;

        uint32_t required = 0;
        for (uint32_t i = 0; i < end; ++i)
        {
            if (params[i]->hasExtraFlag(SymbolVariableFlagsE::Initialized))
                break; // the first default => remaining are optional
            ++required;
        }

        return required;
    }

    TypeRef safeNamedTypeRef(Sema& sema, const AstNamedType& namedType)
    {
        const SemaNodeView identView = sema.viewStored(namedType.nodeIdentRef, SemaNodeViewPartE::Type | SemaNodeViewPartE::Symbol);
        if (identView.typeRef().isValid())
            return identView.typeRef();
        if (identView.sym() && identView.sym()->isType())
            return identView.sym()->typeRef();

        const auto* ident = sema.node(namedType.nodeIdentRef).safeCast<AstIdentifier>();
        if (!ident)
            return TypeRef::invalid();

        MatchContext lookUpCxt;
        lookUpCxt.codeRef       = ident->codeRef();
        lookUpCxt.noWaitOnEmpty = true;

        const IdentifierRef idRef = SemaHelpers::resolveIdentifier(sema, ident->codeRef());
        if (Match::match(sema, lookUpCxt, idRef) != Result::Continue)
            return TypeRef::invalid();

        for (const Symbol* sym : lookUpCxt.symbols())
        {
            if (sym && sym->isType() && sym->typeRef().isValid())
                return sym->typeRef();
        }

        return TypeRef::invalid();
    }

    // Unlike SemaHelpers::isVariadicTypeNode, accepts a name nothing has resolved yet.
    bool isDeclaredVariadicTypeNode(Sema& sema, AstNodeRef typeNodeRef)
    {
        if (typeNodeRef.isInvalid())
            return false;

        const AstNode& typeNode = sema.node(typeNodeRef);
        if (typeNode.is(AstNodeId::VariadicType) || typeNode.is(AstNodeId::TypedVariadicType))
            return true;
        if (const auto* namedType = typeNode.safeCast<AstNamedType>())
            return SemaHelpers::isVariadicTypeRefOrAlias(sema, safeNamedTypeRef(sema, *namedType));
        return false;
    }

    void appendGenericRootCallParams(Sema& sema, AstNodeRef paramRef, SmallVector<GenericRootCallParam>& outParams, bool captureNames)
    {
        if (paramRef.isInvalid())
            return;

        const AstNode* paramNode = &sema.node(SemaHelpers::skipAttributeLists(sema.ast(), paramRef));

        if (paramNode->is(AstNodeId::VarDeclList))
        {
            const auto vars = sema.ast().nodeRefs(paramNode->cast<AstVarDeclList>().spanChildrenRef);
            for (const AstNodeRef varRef : vars)
                appendGenericRootCallParams(sema, varRef, outParams, captureNames);
            return;
        }

        if (const auto* varDecl = paramNode->safeCast<AstSingleVarDecl>())
        {
            const AstNodeRef    typeRef = varDecl->typeOrInitRef();
            const IdentifierRef idRef   = captureNames ? SemaHelpers::resolveIdentifier(sema, {varDecl->srcViewRef(), varDecl->tokNameRef}) : IdentifierRef::invalid();
            outParams.push_back({.idRef = idRef, .hasDefault = varDecl->nodeInitRef.isValid(), .isVariadic = isDeclaredVariadicTypeNode(sema, typeRef)});
            return;
        }

        if (const auto* multiVar = paramNode->safeCast<AstMultiVarDecl>())
        {
            SmallVector<TokenRef> tokNames;
            sema.ast().appendTokens(tokNames, multiVar->spanNamesRef);
            const AstNodeRef typeRef    = multiVar->typeOrInitRef();
            const bool       hasDefault = multiVar->nodeInitRef.isValid();
            const bool       isVariadic = isDeclaredVariadicTypeNode(sema, typeRef);
            for (const TokenRef tokNameRef : tokNames)
            {
                const IdentifierRef idRef = captureNames ? SemaHelpers::resolveIdentifier(sema, {multiVar->srcViewRef(), tokNameRef}) : IdentifierRef::invalid();
                outParams.push_back({.idRef = idRef, .hasDefault = hasDefault, .isVariadic = isVariadic});
            }
            return;
        }

        if (paramNode->is(AstNodeId::FunctionParamMe))
            outParams.push_back({.idRef = captureNames ? sema.idMgr().predefined(IdentifierManager::PredefinedName::Me) : IdentifierRef::invalid(), .isReceiver = true});
    }

    bool genericRootParamsExposeReceiver(std::span<const GenericRootCallParam> params)
    {
        return !params.empty() && params.front().isReceiver;
    }

    uint32_t minRequiredGenericRootArgs(std::span<const GenericRootCallParam> params)
    {
        const uint32_t n   = static_cast<uint32_t>(params.size());
        const uint32_t end = !params.empty() && params.back().isVariadic ? (n - 1) : n;

        uint32_t required = 0;
        for (uint32_t i = 0; i < end; ++i)
        {
            if (params[i].hasDefault)
                break;
            ++required;
        }

        return required;
    }

    bool checkGenericNamedCallArguments(Sema& sema, MatchFailure& outFail, const SymbolFunction& fn, std::span<const GenericRootCallParam> params, std::span<AstNodeRef> args, AstNodeRef ufcsArg, SmallVector<AstNodeRef>& assignedArgs)
    {
        const uint32_t paramStart = ufcsArg.isValid() ? 1u : 0u;
        assignedArgs.clear();
        assignedArgs.resize(params.size(), AstNodeRef::invalid());
        if (paramStart && !params.empty())
            assignedArgs[0] = ufcsArg;

        bool                       seenNamed = false;
        uint32_t                   nextPos   = paramStart;
        Match::NamedArgumentLookup namedParamLookup;
        for (uint32_t userIndex = 0; userIndex < args.size(); ++userIndex)
        {
            const AstNodeRef argRef  = args[userIndex];
            const AstNode&   argNode = sema.node(argRef);
            if (argNode.is(AstNodeId::NamedArgument))
            {
                seenNamed                 = true;
                const IdentifierRef idRef = sema.idMgr().addIdentifier(sema.ctx(), argNode.codeRef());
                uint32_t            found = 0;
                if (!namedParamLookup.tryFind(found, params, idRef, paramStart))
                {
                    SmallVector<IdentifierRef> namedIds;
                    for (uint32_t i = paramStart; i < params.size(); ++i)
                        namedIds.push_back(params[i].idRef);
                    const Utf8 namedParams = formatNamedParameters(sema, namedIds.span());
                    recordCallArgFailure(sema, fn, outFail, ufcsArg, userIndex, argRef, DiagnosticId::sema_err_named_argument_unknown, idRef, UINT32_MAX, namedParams.empty() ? DiagnosticId::sema_note_call_has_no_named_arguments : DiagnosticId::sema_note_available_named_arguments, AstNodeRef::invalid(), namedParams);
                    return false;
                }
                if (assignedArgs[found].isValid())
                {
                    recordCallArgFailure(sema, fn, outFail, ufcsArg, userIndex, argRef, DiagnosticId::sema_err_named_argument_duplicate, idRef, found, DiagnosticId::sema_note_previous_named_argument, assignedArgs[found]);
                    return false;
                }
                assignedArgs[found] = argRef;
                continue;
            }

            // The concrete signature validates a trailing implicit code block, including aliases.
            if (SemaCallArgument::isImplicitTrailingCodeBlockArg(sema, argNode))
                continue;
            if (seenNamed)
            {
                recordCallArgFailure(sema, fn, outFail, ufcsArg, userIndex, argRef, DiagnosticId::sema_err_unnamed_parameter);
                return false;
            }
            if (nextPos < params.size())
                assignedArgs[nextPos++] = argRef;
        }

        return true;
    }

    struct GenericCallShapeContext
    {
        bool                    hasNamedArgsChecked = false;
        bool                    hasNamedArgs        = false;
        CallArgMapping          mapping;
        SmallVector<AstNodeRef> scratchArgs;
    };

    void clearCallShapeScratch(GenericCallShapeContext& shapeContext)
    {
        shapeContext.mapping.paramArgs.clear();
        shapeContext.mapping.variadicArgs.clear();
        shapeContext.mapping.hasNamed = false;
        shapeContext.scratchArgs.clear();
    }

    Result tryBuildCandidate(Sema& sema, SymbolFunction& fn, std::span<AstNodeRef> args, AstNodeRef ufcsArg, Match::ResolveCallMode mode, Candidate& outCandidate, MatchFailure& outFail, CallArgMapping& mapping);

    Result precheckGenericCallShape(Sema& sema, const SymbolFunction& fn, std::span<AstNodeRef> args, AstNodeRef ufcsArg, GenericCallShapeContext& shapeContext, MatchFailure& outFail)
    {
        outFail = {};

        if (fn.parameters().empty())
        {
            std::unique_ptr<Sema> declSemaHolder;
            Sema*                 declSema = SemaDeclHelpers::tryCreateForSymbol(sema, fn, declSemaHolder);
            if (!declSema)
                declSema = &sema;
            const auto* decl = fn.declAs<AstFunctionDecl>();
            if (!decl || decl->nodeParamsRef.isInvalid())
                return Result::Continue;

            SmallVector<AstNodeRef>& paramNodes = shapeContext.scratchArgs;
            paramNodes.clear();
            const AstNode& paramsNode = declSema->node(decl->nodeParamsRef);
            if (paramsNode.is(AstNodeId::FunctionParamList))
                declSema->ast().appendNodes(paramNodes, paramsNode.cast<AstFunctionParamList>().spanChildrenRef);
            else
                paramsNode.collectChildrenFromAst(paramNodes, declSema->ast());

            if (!shapeContext.hasNamedArgsChecked)
            {
                shapeContext.hasNamedArgsChecked = true;
                shapeContext.hasNamedArgs        = std::ranges::any_of(args, [&](AstNodeRef argRef) { return sema.node(argRef).is(AstNodeId::NamedArgument); });
            }

            SmallVector<GenericRootCallParam> params;
            for (const AstNodeRef paramRef : paramNodes)
                appendGenericRootCallParams(*declSema, paramRef, params, shapeContext.hasNamedArgs);

            const uint32_t numParams      = static_cast<uint32_t>(params.size());
            const bool     prependUfcsArg = ufcsArg.isValid() && (!fn.isMethod() || genericRootParamsExposeReceiver(params.span()));
            const uint32_t numArgs        = static_cast<uint32_t>(args.size()) + (prependUfcsArg ? 1u : 0u);
            const bool     variadic       = !params.empty() && params.back().isVariadic;

            // Parameter names are available before their dependent types. Reject a malformed
            // mapping here so deduction cannot replace it with a missing generic parameter.
            const AstNodeRef mappedUfcsArg = prependUfcsArg ? ufcsArg : AstNodeRef::invalid();
            if (shapeContext.hasNamedArgs && !checkGenericNamedCallArguments(sema, outFail, fn, params.span(), args, mappedUfcsArg, shapeContext.scratchArgs))
                return Result::Continue;

            if (!variadic && numArgs > numParams)
            {
                failTooMany(outFail, numParams, numArgs);
                return Result::Continue;
            }

            const uint32_t minExpected = minRequiredGenericRootArgs(params);
            if (numArgs < minExpected)
            {
                failTooFew(outFail, minExpected, numArgs, numArgs);
                return Result::Continue;
            }

            return Result::Continue;
        }

        if (!buildCallArgMapping(sema, fn, args, ufcsArg, shapeContext.mapping, outFail))
            return Result::Continue;

        const auto&        params    = fn.parameters();
        const auto         numParams = static_cast<uint32_t>(params.size());
        const uint32_t     numArgs   = countCallArgs(args, ufcsArg);
        const VariadicInfo vi        = getVariadicInfo(sema, fn);

        if (!vi.any() && !shapeContext.mapping.variadicArgs.empty())
        {
            failTooMany(outFail, numParams, numArgs);
            return Result::Continue;
        }

        const uint32_t numCommon = (vi.any() && numParams > 0) ? (numParams - 1) : numParams;
        for (uint32_t i = 0; i < numCommon; ++i)
        {
            if (shapeContext.mapping.paramArgs[i].argRef.isValid())
                continue;
            if (params[i]->hasExtraFlag(SymbolVariableFlagsE::Initialized))
                continue;

            const uint32_t minExpected = minRequiredArgs(fn, vi.any());
            failTooFew(outFail, minExpected, numArgs, i);
            return Result::Continue;
        }

        return Result::Continue;
    }

    Result tryInstantiateGenericCandidate(Sema& sema, SymbolFunction& fn, std::span<AstNodeRef> args, AstNodeRef ufcsArg, std::span<const AstNodeRef> explicitGenericArgNodes, Match::ResolveCallMode mode, bool suppressInstantiationErrors, Candidate& outCandidate, MatchFailure& outFail, GenericCallShapeContext& shapeContext, const MatchFailure* precheckedShapeFailure = nullptr)
    {
        outCandidate.viable = false;
        outFail             = {};

        // Shape precheck is deliberately cheap and runs before generic instantiation:
        // it avoids producing speculative instances for arities that cannot possibly
        // match this call.
        if (precheckedShapeFailure)
        {
            if (precheckedShapeFailure->active)
                outFail = *precheckedShapeFailure;
        }
        else
            SWC_RESULT(precheckGenericCallShape(sema, fn, args, ufcsArg, shapeContext, outFail));
        if (outFail.active)
            return Result::Continue;

        SymbolFunction* concreteFn          = nullptr;
        CastFailure     genericFailure      = {};
        uint32_t        genericFailureIndex = UINT32_MAX;
        auto            instantiateResult   = Result::Continue;
        if (suppressInstantiationErrors)
        {
            const bool savedSilent = sema.ctx().silentDiagnostic();
            sema.ctx().setSilentDiagnostic(true);
            instantiateResult = SemaGeneric::instantiateFunctionFromCall(sema, fn, args, ufcsArg, explicitGenericArgNodes, concreteFn, &genericFailure, &genericFailureIndex);
            sema.ctx().setSilentDiagnostic(savedSilent);
        }
        else
        {
            instantiateResult = SemaGeneric::instantiateFunctionFromCall(sema, fn, args, ufcsArg, explicitGenericArgNodes, concreteFn, &genericFailure, &genericFailureIndex);
        }
        if (instantiateResult == Result::Pause)
            return Result::Pause;
        if (instantiateResult != Result::Continue)
            return suppressInstantiationErrors ? Result::Continue : instantiateResult;
        if (!concreteFn)
        {
            if (genericFailure.diagId != DiagnosticId::None)
                failBadType(outFail, genericFailureIndex == UINT32_MAX ? 0 : genericFailureIndex, 0, genericFailure, genericFailureIndex != UINT32_MAX);
            return Result::Continue;
        }

        return tryBuildCandidate(sema, *concreteFn, args, ufcsArg, mode, outCandidate, outFail, shapeContext.mapping);
    }

    bool canDeferWhereConstraintFailure(const SymbolFunction& fn, const CastFailure& failure)
    {
        return failure.diagId == DiagnosticId::sema_err_function_where_not_const && fn.hasUnmaterializedGenericBody();
    }

    // Probe one concrete function against one call shape. This pass records viability
    // and ranks only; the selected overload will later perform the real casts and
    // substitutions so failed candidates do not mutate the AST.
    Result tryBuildCandidate(Sema& sema, SymbolFunction& fn, std::span<AstNodeRef> args, AstNodeRef ufcsArg, Match::ResolveCallMode mode, Candidate& outCandidate, MatchFailure& outFail, CallArgMapping& mapping)
    {
        const auto&    params    = fn.parameters();
        const auto     numParams = static_cast<uint32_t>(params.size());
        const uint32_t numArgs   = countCallArgs(args, ufcsArg);

        outCandidate.perArg.clear();
        outCandidate.usedDefaults = 0;
        outCandidate.viable       = false;

        TaskContext&       ctx = sema.ctx();
        const VariadicInfo vi  = getVariadicInfo(sema, fn);

        if (!buildCallArgMapping(sema, fn, args, ufcsArg, mapping, outFail))
            return Result::Continue;

        // Too many args (non-variadic only)
        if (!vi.any() && !mapping.variadicArgs.empty())
        {
            failTooMany(outFail, numParams, numArgs);
            return Result::Continue;
        }

        bool        whereSatisfied = true;
        CastFailure whereFailure;
        SWC_RESULT(SemaGeneric::evaluateFunctionWhereConstraints(sema, whereSatisfied, fn, &whereFailure));
        if (!whereSatisfied)
        {
            if (!canDeferWhereConstraintFailure(fn, whereFailure))
            {
                failBadType(outFail, 0, 0, whereFailure, false);
                return Result::Continue;
            }
        }

        // Rank each provided argument (excluding the variadic parameter itself when variadic)
        const uint32_t numCommon = (vi.any() && numParams > 0) ? (numParams - 1) : numParams;
        for (uint32_t i = 0; i < numCommon; ++i)
        {
            const AstNodeRef argRef  = mapping.paramArgs[i].argRef;
            const TypeRef    paramTy = params[i]->typeRef();
            const TypeInfo&  param   = sema.typeMgr().get(paramTy);

            if (argRef.isInvalid())
            {
                if (!params[i]->hasExtraFlag(SymbolVariableFlagsE::Initialized))
                {
                    const uint32_t minExpected = minRequiredArgs(fn, vi.any());
                    failTooFew(outFail, minExpected, numArgs, i);
                    return Result::Continue;
                }

                outCandidate.usedDefaults++;
                continue;
            }

            if (param.isCodeBlock())
            {
                outCandidate.perArg.push_back(ConvRank::Exact);
                continue;
            }

            // The copy variant of a '#fwd' parameter only accepts copyable types: for a
            // non-copyable type the candidate is discarded (like an implicit 'where'
            // constraint), leaving only the move variant.
            if (params[i]->hasExtraFlag(SymbolVariableFlagsE::FwdCopy))
            {
                const TypeInfo& fwdType    = param.unwrapAliasEnumTypeOrSelf(sema.ctx());
                const TypeRef   fwdTypeRef = fwdType.typeRef();
                if (fwdType.isStruct())
                {
                    SWC_RESULT(sema.waitSemaCompleted(&fwdType, argRef));
                    SWC_RESULT(sema.waitPostCopyDecided(fwdTypeRef, sema.node(argRef).codeRef()));
                    if (!TypeGen::lifecycleFlagsOfTypeRef(ctx, fwdTypeRef).canCopy)
                    {
                        CastFailure cf{};
                        cf.diagId     = DiagnosticId::sema_err_fwd_not_copyable;
                        cf.nodeRef    = Match::resolveCallArgumentValueRef(sema, argRef);
                        cf.srcTypeRef = fwdTypeRef;
                        failBadType(outFail, mapping.paramArgs[i].callArgIndex, i, cf);
                        return Result::Continue;
                    }
                }
            }

            // An explicit '#move' argument binds a '#move' parameter, or a by-value
            // parameter (the source is then consumed into a call-site temporary). A
            // reference/pointer parameter would silently ignore the transfer: rejected.
            bool argMovesToValue = false;
            if (isExplicitMoveArgumentNode(sema, argRef))
            {
                const TypeInfo& paramCheck = param.unwrapAliasEnumTypeOrSelf(sema.ctx());
                argMovesToValue            = !paramCheck.isMoveReference();
                if (argMovesToValue && paramCheck.isPointerOrReference())
                {
                    CastFailure cf{};
                    cf.diagId     = DiagnosticId::sema_err_move_arg_param_not_move;
                    cf.nodeRef    = argRef;
                    cf.dstTypeRef = paramTy;
                    failBadType(outFail, mapping.paramArgs[i].callArgIndex, i, cf);
                    return Result::Continue;
                }
            }

            CastFailure        cf{};
            const SemaNodeView argNodeView(sema, argRef, SemaNodeViewPartE::Type);
            TypeRef            argTy = argNodeView.typeRef();

            AutoEnumArgProbe probe;
            SWC_RESULT(probeAutoEnumArg(sema, argRef, paramTy, probe, cf));
            if (probe.matched)
                argTy = probe.typeRef;

            if (isAttributeTypeInfoCallArgument(sema, argRef, paramTy))
                argTy = paramTy;

            const auto refuseArgument = [&] {
                if (cf.diagId == DiagnosticId::None)
                {
                    cf.diagId     = DiagnosticId::sema_err_cannot_cast;
                    cf.srcTypeRef = argTy;
                    cf.dstTypeRef = paramTy;
                }
                setCastFailureNodeIfMissing(cf, argNodeView.nodeRef());
                attachCallCastFailureArgs(cf, fn, mapping.paramArgs[i], ctx);
                failBadType(outFail, mapping.paramArgs[i].callArgIndex, i, cf);
            };

            if (argTy.isInvalid())
            {
                // Likely an unresolved auto-member (`.Value`) without a type hint.
                // Consider it not viable for this overload.
                refuseArgument();
                return Result::Continue;
            }

            ArgConversion conversion;
            conversion.signalOwnerTypeRef = signalOwnerForCall(sema, fn, ufcsArg);
            if (allowsImplicitAddressBinding(fn, i, ufcsArg))
                conversion.flags.add(CastFlagsE::UfcsArgument);
            if (fn.idRef() == sema.idMgr().predefined(IdentifierManager::PredefinedName::OpSetLiteral))
                conversion.flags.add(CastFlagsE::LiteralSuffixConsume);
            if (fn.isErasedGenericInstance())
                conversion.flags.add(CastFlagsE::ErasedArgument);
            auto r = ConvRank::Bad;
            if (isIntrinsicAliasStorageMatch(sema, mode, fn, argTy, paramTy))
                r = ConvRank::Standard;
            else
                SWC_RESULT(probeImplicitConversion(sema, r, argRef, argTy, paramTy, cf, conversion));
            if (r == ConvRank::Bad)
            {
                refuseArgument();
                return Result::Continue;
            }

            r = contextualAutoEnumRank(sema, argRef, probe, r);

            // An explicit '#move' argument consumed by a by-value parameter ranks below
            // copy-to-move: an overload with a real '#move' parameter stays preferred.
            if (argMovesToValue)
                r = ConvRank::MoveToValue;

            // A temporary passed to a '#fwd' parameter is handed over, as '#move' would be: the
            // copy variant ranks below the move variant, which takes the temporary as it is.
            else if (params[i]->hasExtraFlag(SymbolVariableFlagsE::FwdCopy) && isFreshTemporaryArgument(sema, argRef))
                r = ConvRank::MoveToValue;

            outCandidate.perArg.push_back(r);
        }

        // Variadic tails are ranked after fixed parameters. Untyped variadics are always
        // the weakest fallback; typed variadics still probe each supplied tail argument.
        if (vi.any() && numParams > 0)
        {
            const uint32_t     startVariadic    = numParams - 1;
            const CallArgEntry fixedVariadicArg = mapping.paramArgs[startVariadic];
            if (vi.isVariadic)
            {
                if (fixedVariadicArg.argRef.isValid())
                    outCandidate.perArg.push_back(ConvRank::Ellipsis);
                for ([[maybe_unused]] const CallArgEntry& entry : mapping.variadicArgs)
                    outCandidate.perArg.push_back(ConvRank::Ellipsis);
            }
            else
            {
                const TypeInfo& declaredType = params.back()->type(sema.ctx());
                const TypeInfo& variadicType = declaredType.unwrapAliasEnumTypeOrSelf(sema.ctx());
                const TypeRef   variadicTy   = variadicType.payloadTypeRef();
                if (fixedVariadicArg.argRef.isValid())
                    SWC_RESULT(probeTypedVariadicArgument(sema, fn, fixedVariadicArg, variadicTy, startVariadic, mapping.variadicArgs.empty(), outCandidate, outFail));
                if (outFail.active)
                    return Result::Continue;
                for (const CallArgEntry& entry : mapping.variadicArgs)
                {
                    SWC_RESULT(probeTypedVariadicArgument(sema, fn, entry, variadicTy, startVariadic, false, outCandidate, outFail));
                    if (outFail.active)
                        return Result::Continue;
                }
            }
        }

        outCandidate.fn       = &fn;
        outCandidate.ufcsUsed = ufcsArg.isValid();
        outCandidate.viable   = true;
        return Result::Continue;
    }

    bool candidateUsesGenericInstance(const Candidate& candidate)
    {
        return candidate.fn && candidate.fn->isGenericInstance();
    }

    // Compare full call shapes. `ConvRank` is ordered from best to worst, so lower enum
    // values win; later tie-breakers prefer fewer defaults and non-generic overloads.
    int compareCandidates(const Candidate& a, const Candidate& b)
    {
        const Match::FunctionCandidateRanking aRanking = {a.perArg.span(), a.usedDefaults, candidateUsesGenericInstance(a)};
        const Match::FunctionCandidateRanking bRanking = {b.perArg.span(), b.usedDefaults, candidateUsesGenericInstance(b)};
        return Match::compareFunctionCandidateRankings(aRanking, bRanking);
    }

    int compareCandidatesIgnoringReceiver(const Candidate& a, const Candidate& b)
    {
        const uint32_t                        aStart        = a.ufcsUsed ? 1 : 0;
        const uint32_t                        bStart        = b.ufcsUsed ? 1 : 0;
        const auto                            na            = static_cast<uint32_t>(a.perArg.size());
        const auto                            nb            = static_cast<uint32_t>(b.perArg.size());
        const uint32_t                        aExplicitArgs = na > aStart ? na - aStart : 0;
        const uint32_t                        bExplicitArgs = nb > bStart ? nb - bStart : 0;
        const Match::FunctionCandidateRanking aRanking      = {a.perArg.span().subspan(aStart, aExplicitArgs), a.usedDefaults, candidateUsesGenericInstance(a)};
        const Match::FunctionCandidateRanking bRanking      = {b.perArg.span().subspan(bStart, bExplicitArgs), b.usedDefaults, candidateUsesGenericInstance(b)};
        return Match::compareFunctionCandidateRankings(aRanking, bRanking);
    }

    enum class ReceiverConstness
    {
        Unknown,
        Mutable,
        Const,
    };

    struct ReceiverConstnessCache
    {
        bool computed = false;
        bool isConst  = false;
    };

    ReceiverConstness candidateReceiverConstness(Sema& sema, const Candidate& candidate)
    {
        if (!candidate.fn || candidate.fn->parameters().empty())
            return ReceiverConstness::Unknown;

        const SymbolVariable* receiver = candidate.fn->parameters().front();
        if (!receiver || !receiver->typeRef().isValid())
            return ReceiverConstness::Unknown;

        return sema.typeMgr().get(receiver->typeRef()).isConst() ? ReceiverConstness::Const : ReceiverConstness::Mutable;
    }

    bool receiverArgIsConst(Sema& sema, AstNodeRef ufcsArg)
    {
        if (ufcsArg.isInvalid())
            return false;

        const AstNodeRef receiverRef = Match::resolveCallArgumentValueRef(sema, ufcsArg);
        if (receiverRef.isInvalid())
            return false;

        const SemaNodeView receiverView(sema, receiverRef, SemaNodeViewPartE::Type | SemaNodeViewPartE::Symbol);
        if (SemaCheck::isReadOnlyParameterPath(sema, receiverRef))
            return true;
        if (SemaCheck::isImmutableBinding(sema, receiverRef))
            return true;
        if (receiverView.sym() && receiverView.sym()->isConstant())
            return true;

        return !sema.isLValue(receiverRef);
    }

    int compareReceiverConstness(Sema& sema, const Candidate& a, const Candidate& b, AstNodeRef ufcsArg, ReceiverConstnessCache& receiverConstness)
    {
        if (ufcsArg.isInvalid())
            return 0;

        const ReceiverConstness aConstness = candidateReceiverConstness(sema, a);
        const ReceiverConstness bConstness = candidateReceiverConstness(sema, b);
        if (aConstness == bConstness || aConstness == ReceiverConstness::Unknown || bConstness == ReceiverConstness::Unknown)
            return 0;

        // UFCS/member calls should favor the overload whose receiver mutability matches the
        // call-site receiver. This keeps mutable methods preferred from mutable contexts while
        // still selecting const overloads for const receivers and temporaries.
        if (!receiverConstness.computed)
        {
            receiverConstness.isConst  = receiverArgIsConst(sema, ufcsArg);
            receiverConstness.computed = true;
        }

        if (receiverConstness.isConst)
            return aConstness == ReceiverConstness::Const ? -1 : 1;

        return aConstness == ReceiverConstness::Mutable ? -1 : 1;
    }

    int compareReceiverKind(const Candidate& a, const Candidate& b, AstNodeRef ufcsArg)
    {
        if (ufcsArg.isInvalid() || !a.fn || !b.fn || a.fn->isMethod() == b.fn->isMethod())
            return 0;

        return a.fn->isMethod() ? -1 : 1;
    }

    int compareCallCandidates(Sema& sema, const Candidate& a, const Candidate& b, AstNodeRef ufcsArg, ReceiverConstnessCache& receiverConstness)
    {
        if (ufcsArg.isValid())
        {
            const int explicitArgCmp = compareCandidatesIgnoringReceiver(a, b);
            if (explicitArgCmp != 0)
                return explicitArgCmp;

            const int receiverKindCmp = compareReceiverKind(a, b, ufcsArg);
            if (receiverKindCmp != 0)
                return receiverKindCmp;

            // When both candidates used the same call shape, the comparison above already
            // compared every explicit-argument rank and the default/generic tie-breakers.
            // Only a bound UFCS receiver rank remains to be compared in the full call shape.
            if (a.ufcsUsed == b.ufcsUsed)
            {
                if (a.ufcsUsed)
                {
                    SWC_ASSERT(!a.perArg.empty() && !b.perArg.empty());
                    if (a.perArg.front() != b.perArg.front())
                        return a.perArg.front() < b.perArg.front() ? -1 : 1;
                }

                return compareReceiverConstness(sema, a, b, ufcsArg, receiverConstness);
            }
        }

        const int cmp = compareCandidates(a, b);
        if (cmp != 0)
            return cmp;

        return compareReceiverConstness(sema, a, b, ufcsArg, receiverConstness);
    }

    bool canKeepFirstSpecialOpTie(const Candidate& a, const Candidate& b)
    {
        if (!a.fn || !b.fn)
            return false;

        const SpecOpKind kind = a.fn->specOpKind();
        return kind == SpecOpKind::OpAssign && b.fn->specOpKind() == kind;
    }

    // Evaluate every reachable function symbol in source order. Generic roots are probed
    // through speculative instantiation; concrete functions are probed first as regular
    // calls and then, if relevant, as UFCS/member-style calls with an injected receiver.
    // Every caller supplies a fresh CandidateAttempts object, so its scratch vectors are empty.
    Result collectAttempts(Sema& sema, SmallVector<Attempt>& outAttempts, SmallVector<SymbolFunction*>& outFunctionSymbols, SmallVector<const Attempt*>& outViable, std::span<Symbol* const> symbols, std::span<AstNodeRef> args, AstNodeRef ufcsArg, std::span<const AstNodeRef> explicitGenericArgNodes, Match::ResolveCallMode mode)
    {
        bool                       hasGenericRoot = false;
        PointerSet<SymbolFunction> seenFunctions;
        for (Symbol* s : symbols)
        {
            if (!s)
                continue;

            SymbolFunction* fn = nullptr;
            if (s->isFunction())
            {
                fn = &s->cast<SymbolFunction>();
            }
            else if (s->isAlias())
            {
                const auto* aliased = s->cast<SymbolAlias>().aliasedSymbol();
                if (aliased && aliased->isFunction())
                    fn = &const_cast<Symbol*>(aliased)->cast<SymbolFunction>();
            }
            else if (s->isVariable())
            {
                fn = callableTypeFunction(sema.ctx(), s->typeRef());
            }

            if (!fn)
                continue;

            if (!explicitGenericArgNodes.empty() && !fn->isGenericRoot() && !fn->isGenericInstance())
                continue;

            // A single input symbol cannot resolve to the same function twice, so avoid
            // initializing the membership table for the common single-candidate lookup.
            if (symbols.size() > 1 && !seenFunctions.insert(fn))
                continue;

            outFunctionSymbols.push_back(fn);
            const bool genericRoot = fn->isGenericRoot();
            hasGenericRoot |= genericRoot;
        }

        // Only overloads that accept the call shape can make instantiation speculative.
        // An unrelated arity must not hide an error inside the only possible generic body.
        // Concrete overload sets never instantiate a root, so they need no shape prepass.
        struct GenericShapePrecheck
        {
            MatchFailure primaryFailure;
            MatchFailure ufcsFailure;
            bool         primaryChecked = false;
            bool         ufcsChecked    = false;
        };

        SmallVector<GenericShapePrecheck, 4> shapeChecks;
        uint32_t                             matchingShapes = 0;
        GenericCallShapeContext              shapeContext;
        if (hasGenericRoot && outFunctionSymbols.size() > 1)
        {
            for (const SymbolFunction* fn : outFunctionSymbols)
            {
                MatchFailure          localFailure;
                GenericShapePrecheck* check = nullptr;
                if (fn->isGenericRoot())
                {
                    check                 = &shapeChecks.emplace_back();
                    check->primaryChecked = true;
                    SWC_RESULT(precheckGenericCallShape(sema, *fn, args, AstNodeRef::invalid(), shapeContext, check->primaryFailure));
                    if (check->primaryFailure.active && ufcsArg.isValid())
                    {
                        check->ufcsChecked = true;
                        SWC_RESULT(precheckGenericCallShape(sema, *fn, args, ufcsArg, shapeContext, check->ufcsFailure));
                    }
                }
                else
                {
                    SWC_RESULT(precheckGenericCallShape(sema, *fn, args, AstNodeRef::invalid(), shapeContext, localFailure));
                    if (localFailure.active && ufcsArg.isValid())
                        SWC_RESULT(precheckGenericCallShape(sema, *fn, args, ufcsArg, shapeContext, localFailure));
                }

                const bool shapeFailed = check ? (check->ufcsChecked ? check->ufcsFailure.active : check->primaryFailure.active) : localFailure.active;
                clearCallShapeScratch(shapeContext);
                if (!shapeFailed && ++matchingShapes > 1)
                    break;
            }
        }
        const bool suppressGenericInstantiationErrors = matchingShapes > 1;

        outAttempts.reserve(outFunctionSymbols.size());
        outViable.reserve(outFunctionSymbols.size());

        size_t genericRootIndex = 0;
        for (SymbolFunction* fn : outFunctionSymbols)
        {
            SWC_ASSERT(fn != nullptr);

            Attempt& a     = outAttempts.emplace_back();
            a.candidate.fn = fn;

            if (fn->isGenericRoot())
            {
                const GenericShapePrecheck* shapeCheck = genericRootIndex < shapeChecks.size() ? &shapeChecks[genericRootIndex] : nullptr;
                ++genericRootIndex;
                MatchFailure        fail;
                const MatchFailure* primaryShapeFailure = shapeCheck && shapeCheck->primaryChecked ? &shapeCheck->primaryFailure : nullptr;
                SWC_RESULT(tryInstantiateGenericCandidate(sema, *fn, args, AstNodeRef::invalid(), explicitGenericArgNodes, mode, suppressGenericInstantiationErrors, a.candidate, fail, shapeContext, primaryShapeFailure));

                if (!a.candidate.viable && ufcsArg.isValid())
                {
                    const MatchFailure* ufcsShapeFailure = shapeCheck && shapeCheck->ufcsChecked ? &shapeCheck->ufcsFailure : nullptr;
                    SWC_RESULT(tryInstantiateGenericCandidate(sema, *fn, args, ufcsArg, explicitGenericArgNodes, mode, suppressGenericInstantiationErrors, a.candidate, fail, shapeContext, ufcsShapeFailure));
                }

                if (!a.candidate.viable)
                {
                    a.candidate.perArg.clear();
                    a.candidate.perArg.shrink_to_fit();
                    a.candidate.usedDefaults = 0;
                    a.fail                   = std::move(fail);
                }

                clearCallShapeScratch(shapeContext);
                if (a.candidate.viable)
                    outViable.push_back(&a);
                continue;
            }

            MatchFailure fail;

            // First: non-UFCS call shape.
            SWC_RESULT(tryBuildCandidate(sema, *fn, args, AstNodeRef::invalid(), mode, a.candidate, fail, shapeContext.mapping));
            if (!a.candidate.viable && ufcsArg.isValid())
            {
                // Second: UFCS call shape (implicit arg0).
                fail = {};
                SWC_RESULT(tryBuildCandidate(sema, *fn, args, ufcsArg, mode, a.candidate, fail, shapeContext.mapping));
            }
            if (!a.candidate.viable)
            {
                a.candidate.perArg.clear();
                a.candidate.perArg.shrink_to_fit();
                a.candidate.usedDefaults = 0;
                a.fail                   = std::move(fail);
            }

            clearCallShapeScratch(shapeContext);
            if (a.candidate.viable)
                outViable.push_back(&a);
        }

        return Result::Continue;
    }
}

namespace
{
    bool bindsReferenceToValue(Sema& sema, TypeRef paramTypeRef, AstNodeRef argRef);
    bool movesValueToParam(Sema& sema, TypeRef paramTypeRef, AstNodeRef argRef);

    void gatherViableAttempts(const SmallVector<Attempt>& attempts, SmallVector<const Attempt*>& outViable)
    {
        outViable.clear();
        outViable.reserve(attempts.size());
        for (const Attempt& a : attempts)
        {
            if (a.candidate.viable)
                outViable.push_back(&a);
        }
    }

    Result collectCandidateAttempts(Sema& sema, CandidateAttempts& out, std::span<Symbol* const> symbols, std::span<AstNodeRef> args, AstNodeRef ufcsArg, std::span<const AstNodeRef> explicitGenericArgNodes, Match::ResolveCallMode mode)
    {
        SWC_RESULT(collectAttempts(sema, out.attempts, out.functions, out.viable, symbols, args, ufcsArg, explicitGenericArgNodes, mode));
        return Result::Continue;
    }

    const Attempt* bestAttemptNoDiagnostics(Sema& sema, const SmallVector<const Attempt*>& viable, AstNodeRef ufcsArg, ReceiverConstnessCache& receiverConstness)
    {
        if (viable.empty())
            return nullptr;

        const Attempt* best = viable[0];
        for (size_t i = 1; i < viable.size(); ++i)
        {
            if (compareCallCandidates(sema, viable[i]->candidate, best->candidate, ufcsArg, receiverConstness) < 0)
                best = viable[i];
        }

        return best;
    }

    bool fallbackHasBetterCandidate(Sema& sema, const SmallVector<const Attempt*>& currentViable, const SmallVector<const Attempt*>& fallbackViable, AstNodeRef ufcsArg)
    {
        ReceiverConstnessCache receiverConstness;
        const Attempt*         currentBest  = bestAttemptNoDiagnostics(sema, currentViable, ufcsArg, receiverConstness);
        const Attempt*         fallbackBest = bestAttemptNoDiagnostics(sema, fallbackViable, ufcsArg, receiverConstness);
        if (!currentBest || !fallbackBest)
            return false;
        if (!currentBest->candidate.fn || !fallbackBest->candidate.fn)
            return false;

        // The current best was selected from the highest-priority scope tier only, so a
        // genuinely better-matching overload living in a lower-priority tier (for example an
        // imported `cos(f32)` shadowed by a same-name `cos(f64)` instance closer in scope) can
        // be missing from it. The fallback set gathers every visible same-name overload, so
        // prefer it whenever it yields a strictly better conversion ranking. Never let the
        // fallback promote a *method*: that path stays reserved for the UFCS disambiguation
        // below, where a non-method free function should win over a higher-priority method.
        if (fallbackBest->candidate.fn->isMethod())
            return false;

        return compareCallCandidates(sema, fallbackBest->candidate, currentBest->candidate, ufcsArg, receiverConstness) < 0;
    }

    // Without a receiver, viable candidates rank every written argument and nothing else, so an
    // exact match that needs neither a default nor a generic instance cannot be outranked.
    bool hasUnbeatableCandidate(const SmallVector<const Attempt*>& viable, AstNodeRef ufcsArg)
    {
        if (ufcsArg.isValid())
            return false;

        return std::ranges::any_of(viable, [](const Attempt* attempt) {
            const Candidate& candidate = attempt->candidate;
            return !candidate.usedDefaults && !candidateUsesGenericInstance(candidate) &&
                   std::ranges::all_of(candidate.perArg, [](const ConvRank rank) { return rank == ConvRank::Exact; });
        });
    }

    Result maybeReplaceWithBetterCallFallback(Sema& sema, const SemaNodeView& nodeCallee, CandidateAttempts& current, std::span<AstNodeRef> args, AstNodeRef ufcsArg, Match::ResolveCallMode mode)
    {
        if (mode != Match::ResolveCallMode::Normal || current.functions.empty())
            return Result::Continue;
        if (hasUnbeatableCandidate(current.viable, ufcsArg))
            return Result::Continue;

        // The primary lookup tier can stop once it finds same-name symbols, but overload
        // quality is call-site dependent. Re-check the broader fallback set so a strictly
        // better visible overload is not hidden by a worse closer one.
        SmallVector<Symbol*> fallbackSymbols;
        SWC_RESULT(Match::matchCallFallbackSymbols(sema, nodeCallee, fallbackSymbols));
        if (fallbackSymbols.empty())
            return Result::Continue;

        SmallVector<Symbol*> fallbackRuntimeStorage;
        std::span<Symbol*>   fallbackRuntimeSymbols;
        SWC_RESULT(SemaRuntime::filterRuntimeAccessibleSymbols(sema, nodeCallee.nodeRef(), fallbackSymbols.span(), fallbackRuntimeSymbols, fallbackRuntimeStorage));
        fallbackRuntimeSymbols = SemaSymbolLookup::filterEmptyFunctionDeclarations(fallbackRuntimeSymbols, fallbackRuntimeStorage);

        CandidateAttempts fallback;
        SWC_RESULT(collectCandidateAttempts(sema, fallback, fallbackRuntimeSymbols, args, ufcsArg, {}, mode));
        if (fallback.viable.empty())
            return Result::Continue;

        if (!current.viable.empty() && !fallbackHasBetterCandidate(sema, current.viable, fallback.viable, ufcsArg))
            return Result::Continue;

        const bool attemptsRetainAddress = !fallback.attempts.isInline();
        current                          = std::move(fallback);
        if (!attemptsRetainAddress)
            gatherViableAttempts(current.attempts, current.viable);
        return Result::Continue;
    }

    // Collect the function candidates of a call and evaluate their match quality.
    Result collectCallCandidates(Sema& sema, CandidateAttempts& outCandidates, const SemaNodeView& nodeCallee, std::span<Symbol* const> symbols, std::span<AstNodeRef> args, AstNodeRef ufcsArg, Match::ResolveCallMode mode)
    {
        SmallVector<Symbol*> filteredStorage;
        const auto           filteredSymbols = callableSymbolsForMode(symbols, mode, filteredStorage);

        SmallVector<Symbol*>     runtimeStorage;
        std::span<Symbol* const> runtimeSymbols;
        SWC_RESULT(SemaRuntime::filterRuntimeAccessibleSymbols(sema, nodeCallee.nodeRef(), filteredSymbols, runtimeSymbols, runtimeStorage));
        runtimeSymbols = SemaSymbolLookup::filterEmptyFunctionDeclarations(runtimeSymbols, runtimeStorage);

        if (mode == Match::ResolveCallMode::AttributeOnly && !symbols.empty() && filteredSymbols.empty())
            return SemaError::raise(sema, DiagnosticId::sema_err_not_attribute, nodeCallee.nodeRef());

        SmallVector<AstNodeRef> explicitGenericArgNodes;
        SemaGeneric::appendExplicitGenericArgs(*nodeCallee.node(), sema.ast(), explicitGenericArgNodes);
        SWC_RESULT(collectCandidateAttempts(sema, outCandidates, runtimeSymbols, args, ufcsArg, explicitGenericArgNodes.span(), mode));
        SWC_RESULT(maybeReplaceWithBetterCallFallback(sema, nodeCallee, outCandidates, args, ufcsArg, mode));
        return Result::Continue;
    }

    uint32_t numCommonParamsForFinalize(const TypeInfo& fnType, uint32_t numParams)
    {
        if (!fnType.isAnyVariadic())
            return numParams;
        if (numParams == 0)
            return 0;
        return numParams - 1;
    }

    Result finalizeAutoEnumArgs(Sema& sema, const SymbolFunction& selectedFn, const CallArgMapping& mapping)
    {
        const TypeInfo& selectedFnType = selectedFn.type(sema.ctx());
        const auto&     params         = selectedFn.parameters();
        const auto      numParams      = static_cast<uint32_t>(params.size());
        const uint32_t  commonParams   = numCommonParamsForFinalize(selectedFnType, numParams);

        for (uint32_t i = 0; i < commonParams; ++i)
        {
            const AstNodeRef argRef  = mapping.paramArgs[i].argRef;
            const TypeRef    paramTy = params[i]->typeRef();
            if (!paramTy.isValid())
                continue;
            if (argRef.isValid() && !sema.typeMgr().get(paramTy).isCodeBlock())
                SWC_RESULT(resolveAutoEnumArgFinal(sema, argRef, paramTy));
        }

        // Arguments in a typed variadic tail all share the element type of the last parameter.
        // The first one sits in the slot of that parameter.
        if (numParams > 0)
        {
            const TypeInfo& declaredType      = params.back()->type(sema.ctx());
            const TypeInfo& variadicParamType = declaredType.unwrapAliasEnumTypeOrSelf(sema.ctx());
            if (variadicParamType.isTypedVariadic())
            {
                const TypeRef    variadicTy  = variadicParamType.payloadTypeRef();
                const AstNodeRef firstArgRef = mapping.paramArgs[numParams - 1].argRef;
                if (firstArgRef.isValid())
                    SWC_RESULT(resolveAutoEnumArgFinal(sema, firstArgRef, variadicTy));

                for (const CallArgEntry& entry : mapping.variadicArgs)
                {
                    if (entry.argRef.isValid())
                        SWC_RESULT(resolveAutoEnumArgFinal(sema, entry.argRef, variadicTy));
                }
            }
        }

        return Result::Continue;
    }

    Result raiseAmbiguousBest(Sema& sema, AstNodeRef calleeRef, const SmallVector<const Attempt*>& viable, const Candidate& best, AstNodeRef ufcsArg)
    {
        ReceiverConstnessCache     receiverConstness;
        SmallVector<const Symbol*> ambiguousSymbols;
        for (const Attempt* a : viable)
        {
            if (compareCallCandidates(sema, a->candidate, best, ufcsArg, receiverConstness) == 0)
                ambiguousSymbols.push_back(a->candidate.fn);
        }

        return SemaError::raiseAmbiguousSymbol(sema, calleeRef, ambiguousSymbols);
    }

    Result raiseNoSelection(Sema& sema, const SemaNodeView& nodeCallee, const SmallVector<SymbolFunction*>& functions, const SmallVector<Attempt>& attempts, std::span<AstNodeRef> args, AstNodeRef ufcsArg)
    {
        if (functions.empty())
            return errorNotCallable(sema, nodeCallee);
        if (functions.size() == 1)
            return errorBadMatch(sema, nodeCallee, *attempts.front().candidate.fn, attempts.front().fail, args, ufcsArg);
        return errorNoOverloadMatch(sema, nodeCallee, attempts, args, ufcsArg);
    }

    void fillFunctionCandidateProbe(Match::FunctionCandidateProbe& outProbe, const Attempt& selectedAttempt)
    {
        outProbe.perArgRanks.append(selectedAttempt.candidate.perArg.data(), selectedAttempt.candidate.perArg.size());

        outProbe.fn              = selectedAttempt.candidate.fn;
        outProbe.usedDefaults    = selectedAttempt.candidate.usedDefaults;
        outProbe.genericInstance = candidateUsesGenericInstance(selectedAttempt.candidate);
        outProbe.matched         = true;
    }

    // Select exactly one viable candidate. Ambiguity is computed after all tie-breakers,
    // except for special assignment operators where keeping declaration order is part of
    // the language rule.
    Result selectBestAttempt(Sema& sema, const SemaNodeView& nodeCallee, const SmallVector<const Attempt*>& viable, const SmallVector<SymbolFunction*>& functions, const SmallVector<Attempt>& attempts, std::span<AstNodeRef> args, AstNodeRef ufcsArg, const Attempt*& outSelected)
    {
        if (viable.empty())
            return raiseNoSelection(sema, nodeCallee, functions, attempts, args, ufcsArg);

        outSelected                      = viable[0];
        bool                   ambiguous = false;
        ReceiverConstnessCache receiverConstness;

        for (size_t i = 1; i < viable.size(); ++i)
        {
            const int cmp = compareCallCandidates(sema, viable[i]->candidate, outSelected->candidate, ufcsArg, receiverConstness);
            if (cmp < 0)
            {
                outSelected = viable[i];
                ambiguous   = false;
            }
            else if (cmp == 0)
            {
                if (!canKeepFirstSpecialOpTie(outSelected->candidate, viable[i]->candidate))
                    ambiguous = true;
            }
        }

        if (ambiguous)
            return raiseAmbiguousBest(sema, nodeCallee.nodeRef(), viable, outSelected->candidate, ufcsArg);

        return Result::Continue;
    }

    // Finalization pass for the selected overload. Unlike candidate probing, this is
    // allowed to mutate the AST: auto-enum substitutions, cast nodes, and argument
    // payloads become the canonical form consumed by codegen.
    Result applyParameterCasts(Sema& sema, const SymbolFunction& selectedFn, CallArgMapping& mapping, AstNodeRef appliedUfcsArg, Match::ResolveCallMode mode)
    {
        const auto& params    = selectedFn.parameters();
        const auto  numParams = static_cast<uint32_t>(params.size());
        uint32_t    numCommon = numParams;
        if (numParams > 0)
        {
            const SymbolVariable* lastParam = params.back();
            SWC_ASSERT(lastParam != nullptr);
            if (lastParam->type(sema.ctx()).isAnyVariadic())
                numCommon = numParams - 1;
        }

        for (uint32_t i = 0; i < numCommon; ++i)
        {
            CallArgEntry&    entry  = mapping.paramArgs[i];
            const AstNodeRef argRef = entry.argRef;
            if (argRef.isInvalid())
                continue;

            const TypeInfo& paramType = params[i]->type(sema.ctx());
            if (paramType.isCodeBlock())
                continue;

            const AstNodeRef argValueRef = Match::resolveCallArgumentValueRef(sema, argRef);
            SemaNodeView     argView(sema, argValueRef, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
            const TypeRef    paramTypeRef     = params[i]->typeRef();
            TypeRef          castTypeRef      = paramTypeRef;
            const TypeRef    bindValueTypeRef = implicitConstReferenceBindingValueTypeRef(sema, paramTypeRef, argView.typeRef());
            if (bindValueTypeRef.isValid())
                castTypeRef = bindValueTypeRef;
            SWC_RESULT(normalizeTypeInfoCallArgument(sema, argValueRef, castTypeRef, argView));
            SWC_RESULT(SemaCheck::isValue(sema, argValueRef));
            if (isIntrinsicAliasStorageMatch(sema, mode, selectedFn, argView.typeRef(), castTypeRef))
                continue;

            // Backstop for call paths that skip candidate probing (e.g. calls through a
            // function value): an explicit '#move' argument binds a '#move' or a by-value
            // parameter, never a reference/pointer one (the transfer would be ignored).
            if (isExplicitMoveArgumentNode(sema, argRef))
            {
                const TypeInfo& paramCheck = paramType.unwrapAliasEnumTypeOrSelf(sema.ctx());
                if (!paramCheck.isMoveReference() && paramCheck.isPointerOrReference())
                    return SemaError::raise(sema, DiagnosticId::sema_err_move_arg_param_not_move, argValueRef);
            }

            // Copy-to-move binding: a plain value bound to a '#move' parameter stays a plain
            // value (no cast node); the call site materializes the temporary copy and passes
            // its address as the move reference. When a value conversion is pending (an
            // untyped literal binding the pointee), the cast below must still run.
            if (castTypeRef == paramTypeRef &&
                paramType.isMoveReference() &&
                argView.type() && !argView.type()->isMoveReference() &&
                bindsReferenceToValue(sema, paramTypeRef, argValueRef))
                continue;

            // Move-to-value binding: an explicit '#move' argument bound to a by-value
            // struct parameter also keeps its raw form (a read-through cast node would
            // detour the payload); the call site moves the source into a temporary and
            // passes its address as the borrowed argument.
            if (movesValueToParam(sema, paramTypeRef, argRef))
                continue;

            CastFlags flags = CastFlagsE::AllowCopyToMoveRef;
            if (isFreshTemporaryArgument(sema, argRef))
                flags.add(CastFlagsE::FreshTemporary);
            if (castTypeRef == paramTypeRef &&
                (allowsImplicitAddressBinding(selectedFn, i, appliedUfcsArg) || bindsExplicitMeAddress(sema, selectedFn, i, appliedUfcsArg)))
                flags.add(CastFlagsE::UfcsArgument);
            if (selectedFn.idRef() == sema.idMgr().predefined(IdentifierManager::PredefinedName::OpSetLiteral))
                flags.add(CastFlagsE::LiteralSuffixConsume);
            if (selectedFn.isErasedGenericInstance())
                flags.add(CastFlagsE::ErasedArgument);
            // A UFCS receiver binding a value to a pointer parameter needs no cast node: the
            // call passes the receiver's address (passUfcsAddressAsPointer), and a cast
            // substitute would survive a pause and re-type the receiver expression. An
            // rvalue receiver gets a call-site home the address can point into. The castless
            // route only holds when the receiver IS the pointee: a 'using' field receiver
            // needs the cast node carrying the using-path so the call reaches the subobject
            // (and codegen's address-pass check, which compares the same types, stays in
            // agreement - a skipped cast it refuses would dereference the receiver).
            const TypeRef preCastSrcTypeRef = argView.typeRef();
            if (flags.has(CastFlagsE::UfcsArgument) && paramType.isAnyPointer() && preCastSrcTypeRef.isValid())
            {
                const TypeInfo& preCastSrcType         = SemaHelpers::aliasEnumType(sema, argView);
                const TypeRef   preCastSrcCheckRef     = preCastSrcType.typeRef();
                const TypeRef   castPointeeTypeRef     = paramType.payloadTypeRef();
                const TypeRef   resolvedPointeeTypeRef = sema.typeMgr().unwrapAliasEnum(sema.ctx(), castPointeeTypeRef);
                const TypeRef   pointeeCheckRef        = resolvedPointeeTypeRef.isValid() ? resolvedPointeeTypeRef : castPointeeTypeRef;

                // A pointer receiver that IS the parameter's type through an alias needs
                // no cast either: strictness governs value conversions, not the method
                // dispatch the alias inherits from its pointee's impl.
                if (preCastSrcType.isPointerOrReference() && preCastSrcCheckRef == castTypeRef && preCastSrcTypeRef != castTypeRef)
                {
                    entry.valueRef = argView.nodeRef();
                    refreshNamedArgumentPayload(sema, argRef, argView.nodeRef());
                    continue;
                }

                if (!preCastSrcType.isPointerOrReference() && !preCastSrcType.isNull() && preCastSrcCheckRef == pointeeCheckRef)
                {
                    if (!sema.isLValue(argView.nodeRef()) && !sema.isGlobalScope())
                        SWC_RESULT(SemaHelpers::attachRuntimeStorageIfNeeded(sema, argView.nodeRef(), sema.node(argView.nodeRef()), preCastSrcTypeRef, "__call_arg_ptr_storage"));
                    entry.valueRef = argView.nodeRef();
                    refreshNamedArgumentPayload(sema, argRef, argView.nodeRef());
                    continue;
                }
            }

            const CastCallSite callSite{.function = &selectedFn, .argNumber = entry.argNumber, .signalOwnerTypeRef = signalOwnerForCall(sema, selectedFn, appliedUfcsArg)};
            if (!applyContextualAutoEnumAliasCast(sema, argRef, argView, castTypeRef))
                SWC_RESULT(Cast::cast(sema, argView, castTypeRef, CastKind::Parameter, flags, &callSite));

            entry.valueRef = argView.nodeRef();
            refreshNamedArgumentPayload(sema, argRef, argView.nodeRef());
        }

        return Result::Continue;
    }

    // For typed variadic functions (e.g., `func(x: ...int)`), each extra argument
    // must be cast to the underlying variadic type.
    Result applyTypedVariadicCasts(Sema& sema, const SymbolFunction& selectedFn, CallArgMapping& mapping)
    {
        const auto numParams = static_cast<uint32_t>(selectedFn.parameters().size());
        if (numParams == 0)
            return Result::Continue;

        const SymbolVariable* variadicParam = selectedFn.parameters().back();
        SWC_ASSERT(variadicParam != nullptr);
        const TypeInfo& variadicType = variadicParam->type(sema.ctx());
        if (!variadicType.isTypedVariadic())
            return Result::Continue;

        const TypeRef variadicTy       = variadicType.payloadTypeRef();
        CallArgEntry& fixedVariadicArg = mapping.paramArgs[numParams - 1];
        if (fixedVariadicArg.argRef.isValid())
        {
            if (mapping.variadicArgs.empty() && isMatchingTypedVariadicForwardingArg(sema, fixedVariadicArg.argRef, variadicTy))
                return Result::Continue;

            const AstNodeRef argValueRef = resolvedCallArgValueRef(sema, fixedVariadicArg);
            SemaNodeView     argView(sema, argValueRef, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
            SWC_RESULT(normalizeTypeInfoCallArgument(sema, argValueRef, variadicTy, argView));
            const CastCallSite callSite{.function = &selectedFn, .argNumber = fixedVariadicArg.argNumber};
            SWC_RESULT(Cast::cast(sema, argView, variadicTy, CastKind::Implicit, CastFlagsE::Zero, &callSite));
            fixedVariadicArg.valueRef = argView.nodeRef();
            refreshNamedArgumentPayload(sema, fixedVariadicArg.argRef, argView.nodeRef());
        }

        for (CallArgEntry& entry : mapping.variadicArgs)
        {
            const AstNodeRef argValueRef = resolvedCallArgValueRef(sema, entry);
            SemaNodeView     argView(sema, argValueRef, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
            SWC_RESULT(normalizeTypeInfoCallArgument(sema, argValueRef, variadicTy, argView));
            const CastCallSite callSite{.function = &selectedFn, .argNumber = entry.argNumber};
            SWC_RESULT(Cast::cast(sema, argView, variadicTy, CastKind::Implicit, CastFlagsE::Zero, &callSite));
            entry.valueRef = argView.nodeRef();
            refreshNamedArgumentPayload(sema, entry.argRef, argView.nodeRef());
        }

        return Result::Continue;
    }

    Result concretizeUntypedVariadicArg(Sema& sema, CallArgEntry& entry, const bool cVariadic)
    {
        const AstNodeRef argRef = resolvedCallArgValueRef(sema, entry);
        if (argRef.isInvalid())
            return Result::Continue;

        SemaNodeView argView(sema, argRef, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
        if (!argView.type())
            return Result::Continue;

        if (argView.cst())
        {
            ConstantRef newCstRef = ConstantRef::invalid();
            SWC_RESULT(Cast::concretizeConstant(sema, newCstRef, argView.nodeRef(), argView.cstRef(), TypeInfo::Sign::Unknown));
            sema.setConstant(argView.nodeRef(), newCstRef);
            argView = SemaNodeView(sema, argRef, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
        }

        if (cVariadic)
        {
            const TypeInfo& type         = argView.type()->unwrapAliasEnumTypeOrSelf(sema.ctx());
            TypeRef         promotedType = TypeRef::invalid();
            if (type.isFloat() && type.sizeOf(sema.ctx()) == 4)
                promotedType = sema.typeMgr().typeF64();
            else if (type.isBool() || (type.isIntLike() && type.sizeOf(sema.ctx()) < 4))
                promotedType = sema.typeMgr().typeS32();
            if (promotedType.isValid())
            {
                // C default argument promotions include bool and narrow enum values,
                // even when Swag would require an explicit conversion at an ordinary call.
                SWC_RESULT(Cast::cast(sema, argView, promotedType, CastKind::Explicit));
                entry.valueRef = argView.nodeRef();
                refreshNamedArgumentPayload(sema, entry.argRef, argView.nodeRef());
                return Result::Continue;
            }
        }

        if (!argView.type()->isAggregateArray())
            return Result::Continue;

        const TypeRef concreteArrayTypeRef = SemaHelpers::deduceConcretizedAggregateArrayType(sema, argView.typeRef(), argView.cstRef());
        if (concreteArrayTypeRef == argView.typeRef())
            return Result::Continue;

        SemaNodeView castView(sema, argRef, SemaNodeViewPartE::Node | SemaNodeViewPartE::Type | SemaNodeViewPartE::Constant);
        SWC_RESULT(Cast::cast(sema, castView, concreteArrayTypeRef, CastKind::Implicit));
        entry.valueRef = castView.nodeRef();
        return Result::Continue;
    }

    Result concretizeUntypedVariadicArgs(Sema& sema, const SymbolFunction& selectedFn, CallArgMapping& mapping)
    {
        const auto numParams = static_cast<uint32_t>(selectedFn.parameters().size());
        if (numParams == 0)
            return Result::Continue;

        const SymbolVariable* variadicParam = selectedFn.parameters().back();
        SWC_ASSERT(variadicParam != nullptr);
        const TypeInfo& variadicType = variadicParam->type(sema.ctx());
        if (!variadicType.isVariadic())
            return Result::Continue;

        CallArgEntry& fixedVariadicArg = mapping.paramArgs[numParams - 1];
        SWC_RESULT(concretizeUntypedVariadicArg(sema, fixedVariadicArg, selectedFn.callConvKind() != CallConvKind::Swag));

        for (CallArgEntry& entry : mapping.variadicArgs)
            SWC_RESULT(concretizeUntypedVariadicArg(sema, entry, selectedFn.callConvKind() != CallConvKind::Swag));

        return Result::Continue;
    }

    AstNodeRef findInterfaceReceiverArg(Sema& sema, const SemaNodeView& nodeCallee)
    {
        if (!nodeCallee.node())
            return AstNodeRef::invalid();

        const AstNodeRef resolvedCalleeRef = SemaHelpers::unwrapCallCalleeRef(sema, nodeCallee.nodeRef());
        if (resolvedCalleeRef.isInvalid())
            return AstNodeRef::invalid();

        const AstNode& resolvedCalleeNode = sema.node(resolvedCalleeRef);
        if (!resolvedCalleeNode.is(AstNodeId::MemberAccessExpr))
            return AstNodeRef::invalid();
        const auto& memberAccess = resolvedCalleeNode.cast<AstMemberAccessExpr>();

        const SemaNodeView receiverView = sema.viewNodeTypeSymbol(memberAccess.nodeLeftRef);
        if (receiverView.sym() && receiverView.sym()->isImpl())
            return AstNodeRef::invalid();
        if (receiverView.type() && receiverView.type()->isInterface() && sema.isValue(*receiverView.node()))
            return receiverView.nodeRef();

        return AstNodeRef::invalid();
    }

    bool mappedReceiverAsFirstArg(Sema& sema, AstNodeRef receiverArgRef, const CallArgMapping& mapping)
    {
        if (receiverArgRef.isInvalid())
            return false;
        if (mapping.paramArgs.empty())
            return false;

        const AstNodeRef firstArgRef = resolvedCallArgValueRef(sema, mapping.paramArgs[0]);
        if (firstArgRef.isInvalid())
            return false;

        return firstArgRef == Match::resolveCallArgumentValueRef(sema, receiverArgRef);
    }

    bool appendImplicitInterfaceReceiverArg(Sema& sema, SmallVector<ResolvedCallArgument>& outResolvedArgs, const SemaNodeView& nodeCallee, const SymbolFunction& selectedFn, const CallArgMapping& mapping)
    {
        if (!selectedFn.hasInterfaceMethodSlot())
            return false;

        // Interface member calls may need an implicit receiver argument carrying the concrete object.
        const AstNodeRef interfaceReceiverArg = findInterfaceReceiverArg(sema, nodeCallee);
        if (interfaceReceiverArg.isInvalid())
            return false;

        // When overload mapping already placed that same receiver as the first argument, do not duplicate it.
        if (mappedReceiverAsFirstArg(sema, interfaceReceiverArg, mapping))
            return false;

        outResolvedArgs.push_back({.argRef = interfaceReceiverArg, .passKind = CallArgumentPassKind::InterfaceObject});
        return true;
    }

    Result assignUntypedVariadicTypeInfo(Sema& sema, ResolvedCallArgument& outResolvedArg)
    {
        if (outResolvedArg.argRef.isInvalid())
            return Result::Continue;

        const SemaNodeView argView = sema.viewType(outResolvedArg.argRef);
        SWC_ASSERT(argView.typeRef().isValid());

        // A const non-null value pointer boxes as its pointee (the codegen packer hands over
        // the pointee's address), except the implicit receiver, which keeps address identity.
        TypeRef         boxTypeRef  = argView.typeRef();
        const TypeInfo& unwrappedTy = SemaHelpers::aliasEnumType(sema, argView);
        if (unwrappedTy.isNonNullValuePointer() && unwrappedTy.isConst())
        {
            const AstNodeRef   sourceRef  = SemaHelpers::resolveTransparentExprSourceRef(sema, outResolvedArg.argRef);
            const SemaNodeView sourceView = sema.viewSymbol(sourceRef);
            const bool         isReceiver = sourceView.sym() && sourceView.sym()->idRef() == sema.idMgr().predefined(IdentifierManager::PredefinedName::Me);
            if (!isReceiver)
                boxTypeRef = unwrappedTy.payloadTypeRef();
        }

        ConstantRef typeInfoCstRef = ConstantRef::invalid();
        SWC_RESULT(sema.makeRuntimeTypeInfo(typeInfoCstRef, boxTypeRef, outResolvedArg.argRef));
        outResolvedArg.typeInfoCstRef = typeInfoCstRef;
        return Result::Continue;
    }

    bool bindsReferenceToValue(Sema& sema, TypeRef paramTypeRef, AstNodeRef argRef)
    {
        if (argRef.isInvalid())
            return false;

        const TypeInfo& paramType = sema.typeMgr().get(paramTypeRef);
        if (!paramType.isReference())
            return false;

        const AstNodeRef   sourceRef  = SemaHelpers::resolveTransparentExprSourceRef(sema, argRef);
        const SemaNodeView sourceView = sema.viewStored(sourceRef, SemaNodeViewPartE::Type);
        if (sourceView.typeRef().isInvalid())
            return true;

        const TypeInfo& sourceType = SemaHelpers::aliasEnumType(sema, sourceView);
        return !sourceType.isPointerOrReference();
    }

    bool passUfcsAddressAsPointer(Sema& sema, const SymbolFunction& fn, uint32_t paramIndex, AstNodeRef argRef, AstNodeRef appliedUfcsArg)
    {
        if (argRef.isInvalid() || paramIndex != 0)
            return false;

        if (appliedUfcsArg.isInvalid() && !bindsExplicitMeAddress(sema, fn, paramIndex, appliedUfcsArg))
        {
            return false;
        }

        const TypeRef   paramTypeRef = fn.parameters()[paramIndex]->typeRef();
        const TypeInfo& paramType    = sema.typeMgr().get(paramTypeRef);
        if (!paramType.isAnyPointer())
            return false;

        // The finalized argument can be an implicit pointer cast while the applied UFCS
        // receiver still names the value whose address must be passed. Inspect that
        // receiver directly; a genuine using-path conversion remains excluded by the
        // pointee/source type comparison below.
        const AstNodeRef   receiverRef = appliedUfcsArg.isValid() ? appliedUfcsArg : argRef;
        const AstNodeRef   sourceRef   = SemaHelpers::resolveTransparentExprSourceRef(sema, receiverRef);
        const SemaNodeView sourceView  = sema.viewStored(sourceRef, SemaNodeViewPartE::Type);
        if (!sourceView.typeRef().isValid())
            return false;

        const TypeInfo& sourceType             = SemaHelpers::aliasEnumType(sema, sourceView);
        const TypeRef   resolvedPointeeTypeRef = sema.typeMgr().unwrapAliasEnum(sema.ctx(), paramType.payloadTypeRef());
        const TypeRef   sourceTypeToCheck      = sourceType.typeRef();
        const TypeRef   pointeeTypeToCheck     = resolvedPointeeTypeRef.isValid() ? resolvedPointeeTypeRef : paramType.payloadTypeRef();
        if (sourceType.isPointerOrReference())
            return false;

        // A contextual aggregate literal keeps its provisional aggregate type on the
        // source node even after the UFCS cast has concretized it to the receiver type.
        // The literal owns runtime storage, so its address is the pointer argument.
        if (sourceType.isAggregate())
            return true;

        return pointeeTypeToCheck == sourceTypeToCheck;
    }

    TypeRef referenceBindingStorageTypeRef(Sema& sema, TypeRef paramTypeRef, AstNodeRef argRef)
    {
        if (argRef.isInvalid() || paramTypeRef.isInvalid())
            return TypeRef::invalid();

        const TypeInfo& paramType = sema.typeMgr().get(paramTypeRef);
        if (!paramType.isReference())
            return TypeRef::invalid();

        // A copy bound to '#move' materializes the converted value. In particular,
        // an opSet cast from a view to an owner can change the storage size.
        if (paramType.isMoveReference())
            return paramType.payloadTypeRef();

        const AstNodeRef   sourceRef  = SemaHelpers::resolveTransparentExprSourceRef(sema, argRef);
        const SemaNodeView sourceView = sema.viewStored(sourceRef, SemaNodeViewPartE::Type);
        if (!sourceView.typeRef().isValid())
            return paramType.payloadTypeRef();

        // An aggregate literal is converted to the referenced type before it is stored: its
        // provisional aggregate type does not have that type's layout.
        const TypeInfo& sourceType = SemaHelpers::aliasEnumType(sema, sourceView);
        if (sourceType.isAggregate())
            return paramType.payloadTypeRef();

        return sourceType.typeRef();
    }

    Result attachReferenceBindingRuntimeStorageIfNeeded(Sema& sema, TypeRef paramTypeRef, AstNodeRef argRef)
    {
        if (argRef.isInvalid() || sema.isGlobalScope())
            return Result::Continue;

        const TypeRef storageTypeRef = referenceBindingStorageTypeRef(sema, paramTypeRef, argRef);
        return SemaHelpers::attachRuntimeStorageIfNeeded(sema, argRef, sema.node(argRef), storageTypeRef, "__call_arg_ref_storage");
    }

    // An explicit '#move' argument bound to a by-value aggregate parameter: the source is
    // consumed into a call-site temporary that the callee borrows.
    bool movesValueToParam(Sema& sema, TypeRef paramTypeRef, AstNodeRef argRef)
    {
        if (argRef.isInvalid() || !isExplicitMoveArgumentNode(sema, argRef))
            return false;

        const TypeInfo& paramType = sema.typeMgr().unwrapAliasEnumTypeOrSelf(sema.ctx(), paramTypeRef);
        return !paramType.isMoveReference() && paramType.isStructOrArray();
    }

    Result attachMovedValueRuntimeStorageIfNeeded(Sema& sema, TypeRef paramTypeRef, AstNodeRef argRef)
    {
        if (argRef.isInvalid() || sema.isGlobalScope())
            return Result::Continue;

        const TypeRef storageTypeRef = sema.typeMgr().unwrapAliasEnumOrSelf(sema.ctx(), paramTypeRef);
        return SemaHelpers::attachRuntimeStorageIfNeeded(sema, argRef, sema.node(argRef), storageTypeRef, "__call_arg_move_storage");
    }

    Result buildResolvedCallArgs(Sema& sema, SmallVector<ResolvedCallArgument>& outResolvedArgs, const SemaNodeView& nodeCallee, const SymbolFunction& selectedFn, const CallArgMapping& mapping, AstNodeRef appliedUfcsArg)
    {
        outResolvedArgs.clear();
        appendImplicitInterfaceReceiverArg(sema, outResolvedArgs, nodeCallee, selectedFn, mapping);

        const auto numParams          = static_cast<uint32_t>(selectedFn.parameters().size());
        bool       hasAnyVariadic     = false;
        bool       hasUntypedVariadic = false;
        uint32_t   variadicParamIdx   = 0;
        if (numParams)
        {
            const SymbolVariable* variadicParam = selectedFn.parameters().back();
            SWC_ASSERT(variadicParam != nullptr);
            const TypeInfo& variadicType = variadicParam->type(sema.ctx());
            hasAnyVariadic               = variadicType.isAnyVariadic();
            hasUntypedVariadic           = variadicType.isVariadic();
            variadicParamIdx             = numParams - 1;
        }

        for (uint32_t i = 0; i < mapping.paramArgs.size(); ++i)
        {
            const CallArgEntry& entry          = mapping.paramArgs[i];
            const bool          isVariadicSlot = hasAnyVariadic && numParams && i == numParams - 1;
            if (entry.argRef.isInvalid())
            {
                if (isVariadicSlot)
                    continue;

                ResolvedCallArgument resolvedArg;
                resolvedArg.argRef   = AstNodeRef::invalid();
                resolvedArg.passKind = CallArgumentPassKind::Direct;
                if (i < numParams)
                {
                    const SymbolVariable* param = selectedFn.parameters()[i];
                    SWC_ASSERT(param != nullptr);
                    if (param->hasExtraFlag(SymbolVariableFlagsE::Initialized))
                    {
                        if (param->defaultValueRef().isValid())
                        {
                            resolvedArg.defaultKind   = CallArgumentDefaultKind::Constant;
                            resolvedArg.defaultCstRef = param->defaultValueRef();
                        }
                        else if (SemaHelpers::isDirectCallerLocationDefault(sema, *param))
                        {
                            resolvedArg.defaultKind = CallArgumentDefaultKind::Constant;
                            SWC_RESULT(ConstantHelpers::makeSourceCodeLocation(sema, resolvedArg.defaultCstRef, sema.node(sema.curNodeRef()), SemaHelpers::currentLocationFunction(sema)));
                        }
                    }
                }
                outResolvedArgs.push_back(resolvedArg);
                continue;
            }

            const AstNodeRef finalArgRef = resolvedCallArgValueRef(sema, entry);

            auto passKind = CallArgumentPassKind::Direct;
            if (i == 0 && appliedUfcsArg.isValid() && selectedFn.hasInterfaceMethodSlot())
            {
                const SemaNodeView argView = sema.viewType(finalArgRef);
                if (argView.type() && argView.type()->isInterface())
                    passKind = CallArgumentPassKind::InterfaceObject;
            }

            ResolvedCallArgument resolvedArg{
                .argRef                   = finalArgRef,
                .passKind                 = passKind,
                .bindsReferenceToValue    = i < numParams && bindsReferenceToValue(sema, selectedFn.parameters()[i]->typeRef(), finalArgRef),
                .movesValueToParam        = i < numParams && movesValueToParam(sema, selectedFn.parameters()[i]->typeRef(), entry.argRef),
                .passUfcsAddressAsPointer = i < numParams && passUfcsAddressAsPointer(sema, selectedFn, i, finalArgRef, appliedUfcsArg),
                .isUfcsReceiver           = i == 0 && appliedUfcsArg.isValid(),
            };

            if (resolvedArg.bindsReferenceToValue)
            {
                SWC_RESULT(attachReferenceBindingRuntimeStorageIfNeeded(sema, selectedFn.parameters()[i]->typeRef(), finalArgRef));
                const TypeInfo& declaredType  = selectedFn.parameters()[i]->type(sema.ctx());
                const TypeInfo& parameterType = declaredType.unwrapAliasEnumTypeOrSelf(sema.ctx());
                if (parameterType.isMoveReference())
                {
                    // Binding an ordinary value to a move reference creates an owned
                    // call-site copy, repaired before the call and dropped afterward.
                    SWC_RESULT(SemaSpecOp::addLifecycleCallDependencies(sema, parameterType.payloadTypeRef(), SpecOpKind::OpPostCopy));
                    SWC_RESULT(SemaSpecOp::addLifecycleCallDependencies(sema, parameterType.payloadTypeRef(), SpecOpKind::OpDrop));
                }
            }
            if (resolvedArg.passUfcsAddressAsPointer)
            {
                // The receiver's address escapes into the pointer parameter, so a
                // register-allocated scalar or enum source must land in memory first.
                const SemaNodeView sourceView = sema.viewNodeTypeSymbol(SemaHelpers::resolveTransparentExprSourceRef(sema, finalArgRef));
                if (sourceView.sym() && sourceView.sym()->isVariable())
                {
                    auto& symVar = sourceView.sym()->cast<SymbolVariable>();
                    symVar.markAddressableIfLocalOrParameter();
                }
                else if (sourceView.typeRef().isValid())
                {
                    SWC_RESULT(SemaHelpers::attachRuntimeStorageIfNeeded(sema, finalArgRef, sema.node(sourceView.nodeRef()), sourceView.typeRef(), "__call_arg_ptr_storage"));
                }
            }
            if (resolvedArg.movesValueToParam)
            {
                SWC_RESULT(SemaCheck::checkMoveSourceCanReset(sema, entry.argRef, selectedFn.parameters()[i]->typeRef(), AstModifierFlagsE::Move));
                SWC_RESULT(attachMovedValueRuntimeStorageIfNeeded(sema, selectedFn.parameters()[i]->typeRef(), finalArgRef));
            }
            if (i < numParams)
                SWC_RESULT(SemaHelpers::attachBorrowedAggregateArgumentRuntimeStorageIfNeeded(sema, selectedFn, selectedFn.parameters()[i]->typeRef(), finalArgRef));

            if (hasUntypedVariadic && i == variadicParamIdx)
                SWC_RESULT(assignUntypedVariadicTypeInfo(sema, resolvedArg));

            outResolvedArgs.push_back(resolvedArg);
        }

        for (const CallArgEntry& entry : mapping.variadicArgs)
        {
            if (entry.argRef.isInvalid())
                continue;
            const AstNodeRef     finalArgRef = resolvedCallArgValueRef(sema, entry);
            ResolvedCallArgument resolvedArg{
                .argRef   = finalArgRef,
                .passKind = CallArgumentPassKind::Direct,
            };

            if (hasUntypedVariadic)
                SWC_RESULT(assignUntypedVariadicTypeInfo(sema, resolvedArg));

            outResolvedArgs.push_back(resolvedArg);
        }

        return Result::Continue;
    }

    void collectMappedCallValueArgs(Sema& sema, SmallVector<AstNodeRef>& outArgs, const CallArgMapping& mapping)
    {
        outArgs.clear();
        outArgs.reserve(mapping.paramArgs.size() + mapping.variadicArgs.size());

        for (const CallArgEntry& entry : mapping.paramArgs)
        {
            if (entry.argRef.isInvalid())
                outArgs.push_back(AstNodeRef::invalid());
            else
                outArgs.push_back(resolvedCallArgValueRef(sema, entry));
        }

        for (const CallArgEntry& entry : mapping.variadicArgs)
        {
            if (entry.argRef.isInvalid())
                outArgs.push_back(AstNodeRef::invalid());
            else
                outArgs.push_back(resolvedCallArgValueRef(sema, entry));
        }
    }
}

AstNodeRef Match::resolveCallArgumentRef(Sema& sema, AstNodeRef argRef)
{
    if (argRef.isInvalid())
        return AstNodeRef::invalid();

    const AstNode& argNode = sema.node(argRef);
    if (argNode.is(AstNodeId::CastExpr))
        return argRef;

    AstNodeRef finalRef = sema.resolvedNodeRef(argRef);
    if (finalRef.isInvalid())
        finalRef = argRef;
    return finalRef;
}

// Returns the form of an argument that overload matching reads.
//
// An enum scope around the call, such as the subject of a switch, gives '.Value' a meaning before
// the overload is known. The parameters have the last word, so the source form is kept: they can
// then name a value of their own enum. Any other argument is matched as it was resolved.
AstNodeRef Match::resolveCandidateArgumentRef(Sema& sema, AstNodeRef argRef)
{
    if (argRef.isValid() && sema.node(argRef).is(AstNodeId::AutoMemberAccessExpr))
    {
        const Symbol* symbol = sema.viewSymbol(argRef).sym();
        if (symbol && symbol->isEnumValue())
            return argRef;
    }

    return resolveCallArgumentRef(sema, argRef);
}

AstNodeRef Match::resolveCallArgumentValueRef(Sema& sema, AstNodeRef argRef)
{
    const AstNodeRef finalRef = resolveCallArgumentRef(sema, argRef);

    const AstNode& finalNode = sema.node(finalRef);
    if (finalNode.is(AstNodeId::NamedArgument))
        return resolveCallArgumentRef(sema, finalNode.cast<AstNamedArgument>().nodeArgRef);

    return finalRef;
}

void Match::resolveCallArgumentValues(Sema& sema, SmallVector<AstNodeRef>& outArgs, std::span<const AstNodeRef> args)
{
    outArgs.clear();
    outArgs.reserve(args.size());
    for (const AstNodeRef argRef : args)
        outArgs.push_back(resolveCallArgumentValueRef(sema, argRef));
}

int Match::compareFunctionCandidateRankings(const FunctionCandidateRanking& a, const FunctionCandidateRanking& b)
{
    const auto     na = static_cast<uint32_t>(a.perArgRanks.size());
    const auto     nb = static_cast<uint32_t>(b.perArgRanks.size());
    const uint32_t n  = std::min(na, nb);

    for (uint32_t i = 0; i < n; ++i)
    {
        if (a.perArgRanks[i] != b.perArgRanks[i])
            return (a.perArgRanks[i] < b.perArgRanks[i]) ? -1 : 1;
    }

    if (na != nb)
        return (na < nb) ? -1 : 1;

    if (a.usedDefaults != b.usedDefaults)
        return (a.usedDefaults < b.usedDefaults) ? -1 : 1;

    if (a.genericInstance != b.genericInstance)
        return a.genericInstance ? 1 : -1;

    return 0;
}

int Match::compareFunctionCandidateProbes(const FunctionCandidateProbe& a, const FunctionCandidateProbe& b)
{
    return compareFunctionCandidateRankings({a.perArgRanks.span(), a.usedDefaults, a.genericInstance}, {b.perArgRanks.span(), b.usedDefaults, b.genericInstance});
}

Result Match::probeFunctionCandidates(Sema& sema, const SemaNodeView& nodeCallee, std::span<Symbol* const> symbols, std::span<AstNodeRef> args, AstNodeRef ufcsArg, FunctionCandidateProbe& outProbe, bool allowNoMatch, ResolveCallMode mode)
{
    outProbe = {};

    CandidateAttempts candidates;
    SWC_RESULT(collectCallCandidates(sema, candidates, nodeCallee, symbols, args, ufcsArg, mode));

    if (candidates.viable.empty())
    {
        if (allowNoMatch)
            return Result::Continue;
        return raiseNoSelection(sema, nodeCallee, candidates.functions, candidates.attempts, args, ufcsArg);
    }

    const Attempt* selectedAttempt = nullptr;
    SWC_RESULT(selectBestAttempt(sema, nodeCallee, candidates.viable, candidates.functions, candidates.attempts, args, ufcsArg, selectedAttempt));
    SWC_ASSERT(selectedAttempt != nullptr);
    fillFunctionCandidateProbe(outProbe, *selectedAttempt);
    return Result::Continue;
}

Result Match::resolveFunctionCandidates(Sema& sema, const SemaNodeView& nodeCallee, std::span<Symbol* const> symbols, std::span<AstNodeRef> args, AstNodeRef ufcsArg, SmallVector<ResolvedCallArgument>* outResolvedArgs, ResolveCallMode mode)
{
    CandidateAttempts candidates;
    SWC_RESULT(collectCallCandidates(sema, candidates, nodeCallee, symbols, args, ufcsArg, mode));

    // From the viable ones, find the single best candidate.
    // This will raise an error if there are no viable candidates or if the best choice is ambiguous.
    const Attempt* selectedAttempt = nullptr;
    SWC_RESULT(selectBestAttempt(sema, nodeCallee, candidates.viable, candidates.functions, candidates.attempts, args, ufcsArg, selectedAttempt));

    // Finalize the selection by applying required casts and conversions to the arguments
    const AstNodeRef      appliedUfcsArg = selectedAttempt->candidate.ufcsUsed ? ufcsArg : AstNodeRef::invalid();
    const SymbolFunction* selectedFn     = selectedAttempt->candidate.fn;

    // A candidate becomes matchable through its published parameters before its own signature
    // type is published, and everything below reads that type. Park until the winner carries it.
    SWC_RESULT(sema.waitTyped(selectedFn, sema.node(nodeCallee.nodeRef()).codeRef()));

    CallArgMapping mapping;
    MatchFailure   mappingFail;
    if (!buildCallArgMapping(sema, *selectedFn, args, appliedUfcsArg, mapping, mappingFail))
        return errorBadMatch(sema, nodeCallee, *selectedFn, mappingFail, args, appliedUfcsArg);

    // This fold only ever reads a call mapped to exactly one argument; any other call would
    // resolve every argument's value for a list nothing looks at.
    if (mapping.paramArgs.size() + mapping.variadicArgs.size() == 1)
    {
        SmallVector<AstNodeRef> mappedValueArgs;
        collectMappedCallValueArgs(sema, mappedValueArgs, mapping);
        SWC_RESULT(ConstantIntrinsic::tryConstantFoldCallBeforeParameterCasts(sema, *selectedFn, mappedValueArgs.span()));
    }
    const ConstantRef preCastFoldedConst = sema.viewConstant(sema.curNodeRef()).cstRef();

    if (!preCastFoldedConst.isValid())
    {
        SWC_RESULT(finalizeAutoEnumArgs(sema, *selectedFn, mapping));
        SWC_RESULT(applyParameterCasts(sema, *selectedFn, mapping, appliedUfcsArg, mode));
        SWC_RESULT(applyTypedVariadicCasts(sema, *selectedFn, mapping));
        SWC_RESULT(concretizeUntypedVariadicArgs(sema, *selectedFn, mapping));
        if (outResolvedArgs)
            SWC_RESULT(buildResolvedCallArgs(sema, *outResolvedArgs, nodeCallee, *selectedFn, mapping, appliedUfcsArg));
    }

    sema.setSymbol(sema.curNodeRef(), selectedFn);
    if (preCastFoldedConst.isValid())
    {
        sema.setConstant(sema.curNodeRef(), preCastFoldedConst);
        sema.setFoldedTypedConst(sema.curNodeRef());
    }
    sema.setIsValue(sema.curNode());
    sema.unsetIsLValue(sema.curNodeRef());
    return Result::Continue;
}

SWC_END_NAMESPACE();
