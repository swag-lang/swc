#include "pch.h"
#include "Compiler/Sema/Symbol/Symbol.Function.h"
#include "Backend/ABI/CallConv.h"
#include "Compiler/Sema/Constant/ConstantManager.h"
#include "Compiler/Sema/Core/SemaScope.h"
#include "Compiler/Sema/Generic/GenericInstanceStorage.h"
#include "Compiler/Sema/Helpers/SemaHelpers.h"
#include "Compiler/Sema/Match/MatchContext.h"
#include "Compiler/Sema/Symbol/Symbol.Alias.h"
#include "Compiler/Sema/Symbol/Symbol.Enum.h"
#include "Compiler/Sema/Symbol/Symbol.Impl.h"
#include "Compiler/Sema/Symbol/Symbol.Interface.h"
#include "Compiler/Sema/Symbol/Symbol.Module.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/Sema/Symbol/Symbol.Variable.h"
#include "Compiler/Sema/Symbol/SymbolGenericData.h"
#include "Compiler/Sema/Symbol/SymbolOwnerFunction.h"
#include "Compiler/SourceFile.h"
#include "Main/Command/CommandLine.h"
#include "Main/CompilerInstance.h"
#include "Support/Core/Utf8Helper.h"
#include "Support/Math/Hash.h"
#include "Support/Math/Helpers.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

namespace
{
    bool isPublicApiSymbolAlphaNumeric(const char c)
    {
        return std::isalnum(static_cast<unsigned char>(c)) != 0;
    }

    // Separate source identifiers with __ and words within an identifier with _.
    // Otherwise Input.Mouse.position and Input.mousePosition both flatten to
    // input_mouse_position, causing linker collisions.
    constexpr std::string_view PUBLIC_API_IDENTIFIER_SEPARATOR = "__";

    void appendPublicApiSymbolFragment(Utf8& out, const std::string_view text)
    {
        // Normalize exported fragments to stable, linker-friendly snake_case regardless
        // of punctuation in source names.
        const size_t fragmentStart           = out.size();
        bool         fragmentStarted         = false;
        bool         lastWasUnderscore       = true;
        bool         previousWasLowerOrDigit = false;

        for (const char c : text)
        {
            const auto uc = static_cast<unsigned char>(c);
            if (isPublicApiSymbolAlphaNumeric(c))
            {
                if (!fragmentStarted)
                {
                    if (!out.empty())
                        out += PUBLIC_API_IDENTIFIER_SEPARATOR;

                    fragmentStarted = true;
                }

                const bool isUpper = std::isupper(uc) != 0;
                const bool isLower = std::islower(uc) != 0;
                const bool isDigit = std::isdigit(uc) != 0;
                if (isUpper && !lastWasUnderscore && previousWasLowerOrDigit)
                    out += '_';

                out += static_cast<char>(std::tolower(uc));

                lastWasUnderscore       = false;
                previousWasLowerOrDigit = isLower || isDigit;
                continue;
            }

            // Punctuation in a source name (the dots of a scoped path, mostly) separates
            // two identifiers, so it carries the identifier separator, not a word break.
            if (!lastWasUnderscore)
            {
                out += PUBLIC_API_IDENTIFIER_SEPARATOR;
                lastWasUnderscore = true;
            }

            previousWasLowerOrDigit = false;
        }

        while (out.size() > fragmentStart && out.back() == '_')
            out.pop_back();
    }

    void appendPublicApiTypeFragment(Utf8& out, const TaskContext& ctx, TypeRef typeRef);

    // Stop exported paths at the module namespace; higher scopes depend on the local
    // build/import context. The exporter owns this namespace directly, while imported
    // APIs place it under the import root. Both must produce the same flattened name.
    bool isPublicApiModuleRootNamespace(const TaskContext& ctx, const SymbolMap& scope)
    {
        if (!scope.isNamespace())
            return false;

        const SymbolMap* owner = scope.ownerSymMap();
        if (!owner || owner->isModule())
            return true;

        return owner == ctx.compiler().importRootNamespace();
    }

    void appendPublicApiScopedSymbolPath(Utf8& out, const TaskContext& ctx, const Symbol& symbol, bool includeSymbol)
    {
        SmallVector8<const Symbol*> scopeChain;
        if (includeSymbol)
            scopeChain.push_back(&symbol);

        const SymbolMap* scope = symbol.ownerSymMap();
        while (scope)
        {
            if (!scope->isModule() && !scope->isImpl() && !isPublicApiModuleRootNamespace(ctx, *scope))
                scopeChain.push_back(scope);

            scope = scope->ownerSymMap();
        }

        for (const Symbol* current : std::ranges::reverse_view(scopeChain))
        {
            if (!current)
                continue;

            appendPublicApiSymbolFragment(out, current->name(ctx));
        }
    }

    bool isPublicApiImplicitReceiverParam(const TaskContext& ctx, const SymbolVariable& param)
    {
        return param.idRef() == ctx.idMgr().predefined(IdentifierManager::PredefinedName::Me);
    }

    bool isFunctionNestedInFunctionScope(const SymbolFunction& symbol)
    {
        // Nested functions may capture locals or be cloned during expansion.
        // Their identities are unstable, so they cannot be exported as public API.
        const SymbolMap* scope = symbol.ownerSymMap();
        while (scope)
        {
            if (scope->isFunction())
                return true;

            scope = scope->ownerSymMap();
        }

        return false;
    }

    void appendPublicApiGenericStructArgs(Utf8& out, const TaskContext& ctx, const SymbolStruct& instance)
    {
        SmallVector<GenericInstanceKey> args;
        if (!instance.tryGetGenericInstanceArgs(args))
            return;

        // Generic instances with the same root but different arguments must mangle
        // differently, while still staying human-readable for generated C symbols.
        appendPublicApiSymbolFragment(out, "gen");
        for (const GenericInstanceKey& arg : args)
        {
            if (arg.typeRef.isValid())
            {
                appendPublicApiTypeFragment(out, ctx, arg.typeRef);
                continue;
            }

            if (arg.cstRef.isValid())
            {
                appendPublicApiSymbolFragment(out, ctx.cstMgr().get(arg.cstRef).toString(ctx).view());
                continue;
            }

            appendPublicApiSymbolFragment(out, "unknown");
        }
    }

    void appendPublicApiTypeFragment(Utf8& out, const TaskContext& ctx, TypeRef typeRef)
    {
        if (!typeRef.isValid())
        {
            appendPublicApiSymbolFragment(out, "invalid");
            return;
        }

        const TypeInfo& typeInfo = ctx.typeMgr().get(typeRef);
        if (typeInfo.isNullable())
            appendPublicApiSymbolFragment(out, "nullable");
        if (typeInfo.isConst())
            appendPublicApiSymbolFragment(out, "const");

        switch (typeInfo.kind())
        {
            case TypeInfoKind::Bool:
                appendPublicApiSymbolFragment(out, "bool");
                return;
            case TypeInfoKind::Char:
                appendPublicApiSymbolFragment(out, "char");
                return;
            case TypeInfoKind::String:
                appendPublicApiSymbolFragment(out, "string");
                return;
            case TypeInfoKind::Void:
                appendPublicApiSymbolFragment(out, "void");
                return;
            case TypeInfoKind::Null:
                appendPublicApiSymbolFragment(out, "null");
                return;
            case TypeInfoKind::Any:
                appendPublicApiSymbolFragment(out, "any");
                return;
            case TypeInfoKind::Rune:
                appendPublicApiSymbolFragment(out, "rune");
                return;
            case TypeInfoKind::CString:
                appendPublicApiSymbolFragment(out, "cstring");
                return;

            case TypeInfoKind::CodeBlock:
                appendPublicApiSymbolFragment(out, "code");
                appendPublicApiTypeFragment(out, ctx, typeInfo.payloadTypeRef());
                return;
            case TypeInfoKind::TypeInfo:
                appendPublicApiSymbolFragment(out, "typeinfo");
                return;

            case TypeInfoKind::AggregateStruct:
                appendPublicApiSymbolFragment(out, "struct_literal");
                return;
            case TypeInfoKind::AggregateArray:
                appendPublicApiSymbolFragment(out, "array_literal");
                return;

            case TypeInfoKind::Enum:
                appendPublicApiSymbolFragment(out, typeInfo.payloadSymEnum().getFullScopedName(ctx).view());
                return;
            case TypeInfoKind::Struct:
            {
                const SymbolStruct& instance = typeInfo.payloadSymStruct();
                const SymbolStruct* root     = instance.genericRootOrSelf();
                SWC_ASSERT(root != nullptr);

                appendPublicApiSymbolFragment(out, root->getFullScopedName(ctx).view());
                if (instance.isGenericInstance())
                    appendPublicApiGenericStructArgs(out, ctx, instance);

                return;
            }

            case TypeInfoKind::Interface:
                appendPublicApiSymbolFragment(out, typeInfo.payloadSymInterface().getFullScopedName(ctx).view());
                return;
            case TypeInfoKind::Alias:
                appendPublicApiSymbolFragment(out, typeInfo.payloadSymAlias().getFullScopedName(ctx).view());
                return;

            case TypeInfoKind::TypeValue:
                appendPublicApiSymbolFragment(out, "typeinfo");
                appendPublicApiTypeFragment(out, ctx, typeInfo.payloadTypeRef());
                return;
            case TypeInfoKind::ValuePointer:
                appendPublicApiSymbolFragment(out, "ptr");
                appendPublicApiTypeFragment(out, ctx, typeInfo.payloadTypeRef());
                return;
            case TypeInfoKind::BlockPointer:
                appendPublicApiSymbolFragment(out, "block_ptr");
                appendPublicApiTypeFragment(out, ctx, typeInfo.payloadTypeRef());
                return;
            case TypeInfoKind::MoveReference:
                appendPublicApiSymbolFragment(out, "move_ref");
                appendPublicApiTypeFragment(out, ctx, typeInfo.payloadTypeRef());
                return;

            case TypeInfoKind::Int:
            {
                if (typeInfo.payloadIntBits() == 0)
                {
                    appendPublicApiSymbolFragment(
                        out,
                        typeInfo.payloadIntSign() == TypeInfo::Sign::Unsigned
                            ? "uint"
                        : typeInfo.payloadIntSign() == TypeInfo::Sign::Signed
                            ? "sint"
                            : "int");
                    return;
                }

                const auto intName = std::format("{}{}", typeInfo.payloadIntSign() == TypeInfo::Sign::Unsigned ? "u" : "s", typeInfo.payloadIntBits());
                appendPublicApiSymbolFragment(out, intName);
                return;
            }

            case TypeInfoKind::Float:
            {
                if (typeInfo.payloadFloatBits() == 0)
                    appendPublicApiSymbolFragment(out, "float");
                else
                {
                    const auto floatName = std::format("f{}", typeInfo.payloadFloatBits());
                    appendPublicApiSymbolFragment(out, floatName);
                }

                return;
            }

            case TypeInfoKind::Slice:
                appendPublicApiSymbolFragment(out, "slice");
                appendPublicApiTypeFragment(out, ctx, typeInfo.payloadTypeRef());
                return;
            case TypeInfoKind::Array:
            {
                appendPublicApiSymbolFragment(out, "arr");
                if (typeInfo.payloadArrayDims().empty())
                {
                    appendPublicApiSymbolFragment(out, "unknown");
                }
                else
                {
                    for (size_t i = 0; i < typeInfo.payloadArrayDims().size(); ++i)
                    {
                        const TypeRef indexTypeRef = typeInfo.payloadArrayIndexTypeRef(i);
                        if (indexTypeRef.isValid())
                        {
                            appendPublicApiSymbolFragment(out, "enum_index");
                            appendPublicApiTypeFragment(out, ctx, indexTypeRef);
                        }
                        else
                        {
                            const auto dimText = std::to_string(typeInfo.payloadArrayDims()[i]);
                            appendPublicApiSymbolFragment(out, dimText);
                        }
                    }
                }

                appendPublicApiTypeFragment(out, ctx, typeInfo.payloadArrayElemTypeRef());
                return;
            }

            case TypeInfoKind::Variadic:
                appendPublicApiSymbolFragment(out, "variadic");
                return;
            case TypeInfoKind::TypedVariadic:
                appendPublicApiSymbolFragment(out, "typed_variadic");
                appendPublicApiTypeFragment(out, ctx, typeInfo.payloadTypeRef());
                return;
            case TypeInfoKind::Simd:
            {
                appendPublicApiSymbolFragment(out, "simd");

                const auto laneCountText = std::to_string(typeInfo.payloadSimdLaneCount());
                appendPublicApiSymbolFragment(out, laneCountText);
                appendPublicApiTypeFragment(out, ctx, typeInfo.payloadSimdLaneTypeRef());
                return;
            }

            case TypeInfoKind::Function:
            {
                const SymbolFunction& function = typeInfo.payloadSymFunction();
                appendPublicApiSymbolFragment(out, function.isMethod() ? "mtd" : "func");
                if (function.isClosure())
                    appendPublicApiSymbolFragment(out, "closure");

                if (function.parameters().empty())
                    appendPublicApiSymbolFragment(out, "void");
                else
                {
                    for (const SymbolVariable* param : function.parameters())
                    {
                        SWC_ASSERT(param != nullptr);
                        appendPublicApiTypeFragment(out, ctx, param->typeRef());
                    }
                }

                if (function.isConst())
                    appendPublicApiSymbolFragment(out, "const");
                if (function.hasVariadicParam())
                    appendPublicApiSymbolFragment(out, "variadic");
                if (function.isFallible())
                    appendPublicApiSymbolFragment(out, "fail");
                if (function.callConvKind() != CallConvKind::Swag)
                {
                    appendPublicApiSymbolFragment(out, "cc");
                    appendPublicApiSymbolFragment(out, CallConv::get(function.callConvKind()).name);
                }

                appendPublicApiSymbolFragment(out, "ret");
                appendPublicApiTypeFragment(out, ctx, function.returnTypeRef());
                return;
            }

            default:
                appendPublicApiSymbolFragment(out, typeInfo.toName(ctx).view());
        }
    }

    void appendPublicApiFunctionScope(Utf8& out, const TaskContext& ctx, const SymbolFunction& symbol)
    {
        if (const SymbolStruct* ownerStruct = symbol.ownerStruct())
        {
            appendPublicApiScopedSymbolPath(out, ctx, *ownerStruct, true);
            return;
        }

        const SymbolImpl* symImpl = symbol.declImplContext();
        if (symImpl && symImpl->isForEnum() && symImpl->symEnum())
        {
            appendPublicApiScopedSymbolPath(out, ctx, *symImpl->symEnum(), true);
            return;
        }

        appendPublicApiScopedSymbolPath(out, ctx, symbol, false);
    }

    bool isPublicApiExportedOverload(const SymbolFunction& candidate)
    {
        return candidate.isPublic() && candidate.supportsPublicApiForeignExport();
    }

    void collectPublicApiOverloads(const SymbolFunction& symbol, SmallVector<const SymbolFunction*, 4>& outOverloads)
    {
        if (const SymbolStruct* ownerStruct = symbol.ownerStruct())
        {
            const auto appendOverloads = [&](const SymbolImplList& impls) {
                for (const SymbolImpl* symImpl : impls)
                {
                    if (!symImpl)
                        continue;

                    symImpl->forEachSymbolById(symbol.idRef(), false, [&](const Symbol* candidateBase) {
                        const auto* candidate = candidateBase->safeCast<SymbolFunction>();
                        if (candidate && isPublicApiExportedOverload(*candidate))
                            outOverloads.push_back(candidate);
                    });
                }
            };

            appendOverloads(ownerStruct->impls());
            appendOverloads(ownerStruct->interfaces());

            return;
        }

        SmallVector<const SymbolMap*> ownerMaps;
        const SymbolImpl*             symImpl = symbol.declImplContext();
        if (symImpl && symImpl->isForEnum() && symImpl->symEnum())
        {
            for (const SymbolImpl* enumImpl : symImpl->symEnum()->impls())
            {
                if (enumImpl)
                    ownerMaps.push_back(enumImpl);
            }
        }
        else if (const SymbolMap* ownerMap = symbol.ownerSymMap())
        {
            ownerMaps.push_back(ownerMap);
        }

        if (ownerMaps.size() == 1)
        {
            ownerMaps.front()->forEachSymbolById(symbol.idRef(), false, [&](const Symbol* candidateBase) {
                const auto* candidate = candidateBase->safeCast<SymbolFunction>();
                if (candidate && isPublicApiExportedOverload(*candidate))
                    outOverloads.push_back(candidate);
            });

            return;
        }

        for (const SymbolMap* ownerMap : ownerMaps)
        {
            // Homonym chains already follow declaration order. Query this name directly
            // instead of collecting and sorting all declarations for each export.
            MatchContext lookup;
            lookup.beginSymMapLookup({});
            ownerMap->lookupAppend(symbol.idRef(), lookup);

            for (const Symbol* candidateBase : lookup.symbols())
            {
                const auto* candidate = candidateBase->safeCast<SymbolFunction>();
                if (candidate && isPublicApiExportedOverload(*candidate))
                    outOverloads.push_back(candidate);
            }
        }
    }

    Utf8 buildPublicApiParameterSignature(const TaskContext& ctx, const SymbolFunction& symbol)
    {
        Utf8 result;
        bool hasExplicitParam = false;

        for (const SymbolVariable* param : symbol.parameters())
        {
            SWC_ASSERT(param != nullptr);
            if (isPublicApiImplicitReceiverParam(ctx, *param))
                continue;

            hasExplicitParam = true;
            appendPublicApiTypeFragment(result, ctx, param->typeRef());
        }

        if (!hasExplicitParam)
            appendPublicApiSymbolFragment(result, "void");

        return result;
    }

    Utf8 buildPublicApiImplicitReceiverSignature(const TaskContext& ctx, const SymbolFunction& symbol)
    {
        Utf8 result;
        for (const SymbolVariable* param : symbol.parameters())
        {
            SWC_ASSERT(param != nullptr);
            if (!isPublicApiImplicitReceiverParam(ctx, *param))
                continue;

            appendPublicApiTypeFragment(result, ctx, param->typeRef());
            break;
        }

        return result;
    }

    Utf8 buildPublicApiDetailedSignature(const TaskContext& ctx, const SymbolFunction& symbol)
    {
        Utf8       result         = buildPublicApiImplicitReceiverSignature(ctx, symbol);
        const Utf8 paramSignature = buildPublicApiParameterSignature(ctx, symbol);
        if (!paramSignature.empty())
            appendPublicApiSymbolFragment(result, paramSignature.view());

        if (symbol.isConst())
            appendPublicApiSymbolFragment(result, "const");
        if (symbol.hasVariadicParam())
            appendPublicApiSymbolFragment(result, "variadic");
        if (symbol.isFallible())
            appendPublicApiSymbolFragment(result, "fail");
        if (symbol.callConvKind() != CallConvKind::Swag)
        {
            appendPublicApiSymbolFragment(result, "cc");
            appendPublicApiSymbolFragment(result, CallConv::get(symbol.callConvKind()).name);
        }

        appendPublicApiSymbolFragment(result, "ret");
        appendPublicApiTypeFragment(result, ctx, symbol.returnTypeRef());
        return result;
    }

    bool publicApiParameterSignatureCollides(const SymbolFunction& symbol, const TaskContext& ctx, const Utf8& expectedSignature, std::span<const SymbolFunction* const> overloads)
    {
        for (const SymbolFunction* candidate : overloads)
        {
            if (!candidate || candidate == &symbol)
                continue;

            const Utf8 candidateSignature = buildPublicApiParameterSignature(ctx, *candidate);
            if (candidateSignature == expectedSignature)
                return true;
        }

        return false;
    }

    void appendPublicApiOverloadSuffix(Utf8& out, const TaskContext& ctx, const SymbolFunction& symbol, std::span<const SymbolFunction* const> overloads)
    {
        Utf8 signature = buildPublicApiParameterSignature(ctx, symbol);
        if (publicApiParameterSignatureCollides(symbol, ctx, signature, overloads))
            signature = buildPublicApiDetailedSignature(ctx, symbol);

        // One level deeper than the identifier separator, so an overload signature can
        // never be mistaken for one more scope fragment.
        out += '_';
        out += PUBLIC_API_IDENTIFIER_SEPARATOR;
        out += signature;
    }

    bool isLocalLayoutReady(TaskContext& ctx, TypeRef typeRef)
    {
        if (typeRef.isInvalid())
            return false;

        const TypeInfo& typeInfo = ctx.typeMgr().get(typeRef);
        if (typeInfo.isScalarUnsized() || typeInfo.isVoid() || typeInfo.isAnyVariadic())
            return false;

        if (typeInfo.isArray())
        {
            if (typeInfo.payloadArrayDims().empty())
                return false;

            return isLocalLayoutReady(ctx, typeInfo.payloadArrayElemTypeRef());
        }

        if (typeInfo.isAggregate())
        {
            const auto& aggregateTypes = typeInfo.payloadAggregate().types;
            if (aggregateTypes.empty())
                return false;

            for (const TypeRef elemTypeRef : aggregateTypes)
            {
                if (!isLocalLayoutReady(ctx, elemTypeRef))
                    return false;
            }
        }

        if (typeInfo.isAlias())
            return isLocalLayoutReady(ctx, typeInfo.payloadSymAlias().underlyingTypeRef());

        if (typeInfo.isEnum())
            return isLocalLayoutReady(ctx, typeInfo.payloadSymEnum().underlyingTypeRef());

        if (typeInfo.isTypeValue())
            return isLocalLayoutReady(ctx, typeInfo.payloadTypeRef());

        return true;
    }
}

struct SymbolFunction::GenericData
{
    GenericInstanceOrigin  origin;
    GenericInstanceStorage instances;

    std::atomic<const TaskContext*> completionOwner = nullptr;
    mutable std::atomic<uint32_t>   completionDepth = 0;
    mutable std::atomic<bool>       nodeCompleted   = false;

    SymbolFunction*       rootSym = nullptr;
    std::shared_ptr<void> lazyBodyRun;

    mutable std::recursive_mutex                  evalRunMutex;
    mutable std::shared_mutex                     evalCacheMutex;
    std::vector<SymbolInternal::GenericEvalEntry> evalCache;

    // Guarded by evalRunMutex.
    std::vector<ErasedParamType> erasedParamTypes;

    std::atomic<bool>            erasedRoot     = false;
    std::atomic<SymbolFunction*> erasedInstance = nullptr;

    // Written by the walk that declares the root, before any lookup can reach it.
    std::vector<SemaLexicalScope> lexicalScopes;
};

const SymbolFunction::BorrowEffects SymbolFunction::K_NO_BORROW_EFFECTS{};

SymbolFunction::~SymbolFunction()
{
    releaseMicroInstrBuilder();
    auto* data = genericData();
    heapDelete(data);
    auto* effects = borrowEffects_.load(std::memory_order_acquire);
    heapDelete(effects);
    auto* caches = jitCaches_.load(std::memory_order_acquire);
    heapDelete(caches);
}

TokenId SymbolFunction::intrinsicId() const
{
    const auto* fnDecl = decl() ? decl()->safeCast<AstFunctionDecl>() : nullptr;
    return fnDecl ? fnDecl->intrinsicId : TokenId::Invalid;
}

SymbolFunction::BorrowEffects& SymbolFunction::ensureBorrowEffects() noexcept
{
    return SymbolGenericData::ensure(borrowEffects_);
}

RtAttributeFlags SymbolFunction::rtAttributeFlags() const
{
    if (rtAttributeBitIndex_ == K_INVALID_RT_ATTRIBUTE_BIT_INDEX)
        return RtAttributeFlagsE::Zero;

    return RtAttributeFlags{static_cast<RtAttributeFlagsE>(1ull << rtAttributeBitIndex_)};
}

void SymbolFunction::setRtAttributeFlags(const RtAttributeFlags attr)
{
    if (attr == RtAttributeFlagsE::Zero)
    {
        rtAttributeBitIndex_ = K_INVALID_RT_ATTRIBUTE_BIT_INDEX;
        return;
    }

    uint64_t bits = attr.get();
    SWC_ASSERT(bits != 0 && (bits & (bits - 1)) == 0);

    uint8_t bitIndex = 0;
    while ((bits & 1ull) == 0)
    {
        bits >>= 1;
        bitIndex++;
    }

    rtAttributeBitIndex_ = bitIndex;
}

Utf8 SymbolFunction::computeName(const TaskContext& ctx) const
{
    Utf8 out;
    out += hasExtraFlag(SymbolFunctionFlagsE::Method) ? "mtd" : "func";
    out += hasExtraFlag(SymbolFunctionFlagsE::Closure) ? "||" : "";
    out += "(";

    for (size_t i = 0; i < parameters_.size(); ++i)
    {
        if (i != 0)
            out += ", ";

        if (parameters_[i]->idRef().isValid())
        {
            out += parameters_[i]->name(ctx);
            out += ": ";
        }

        const TypeInfo& paramType = ctx.typeMgr().get(parameters_[i]->typeRef());
        out += paramType.toName(ctx);
    }

    out += ")";

    if (returnType_ != ctx.typeMgr().typeVoid())
    {
        out += "->";
        const TypeInfo& returnType = ctx.typeMgr().get(returnType_);
        out += returnType.toName(ctx);
    }

    out += hasExtraFlag(SymbolFunctionFlagsE::Fallible) ? " fail" : "";

    return out;
}

Utf8 SymbolFunction::computePublicApiBaseSymbolName(const TaskContext& ctx) const
{
    Utf8 apiName;
    appendPublicApiFunctionScope(apiName, ctx, *this);
    appendPublicApiSymbolFragment(apiName, name(ctx));

    if (apiName.empty())
        apiName = "fn";

    return apiName;
}

Utf8 SymbolFunction::computePublicApiSymbolName(const TaskContext& ctx) const
{
    Utf8 apiName = computePublicApiBaseSymbolName(ctx);

    SmallVector<const SymbolFunction*, 4> overloads;
    collectPublicApiOverloads(*this, overloads);
    if (overloads.size() > 1)
        appendPublicApiOverloadSuffix(apiName, ctx, *this, overloads.span());

    // Native objects and import archives share one symbol namespace across modules. Encode the
    // artifact bytes losslessly so case and punctuation cannot collapse distinct owners.
    // API publication writes this complete name into the importer's Foreign attribute.
    const Utf8 artifact = ctx.compiler().artifactName();
    const auto bytes    = std::span{reinterpret_cast<const uint8_t*>(artifact.data()), artifact.size()};
    apiName             = "__swc_api_" + Utf8Helper::toLowerHex(bytes) + "__" + apiName;

    return apiName;
}

bool SymbolFunction::supportsGeneratedModuleApiExport() const noexcept
{
    if (!decl() || decl()->isNot(AstNodeId::FunctionDecl))
        return false;
    if (isAttribute() || isClosure() || isGenericRoot() || hasUnmaterializedGenericBody())
        return false;

    // The single instance of an erased root is the function its importers call.
    if (isGenericInstance() && !isErasedGenericInstance())
        return false;
    if (hasExtraFlag(SymbolFunctionFlagsE::InlineLocalFunction))
        return false;
    if (isFunctionNestedInFunctionScope(*this))
        return false;

    const AttributeList& attrs = attributes();
    if (attrs.hasRtFlag(RtAttributeFlagsE::Compiler | RtAttributeFlagsE::Implicit))
        return false;
    if (const SymbolImpl* symImpl = declImplContext(); symImpl && !symImpl->isForStruct() && !symImpl->isForEnum())
        return false;

    if (attrs.hasMacroOrMixin())
        return true;

    if (!returnTypeRef().isValid())
        return false;

    for (const SymbolVariable* param : parameters())
    {
        if (!param || !param->typeRef().isValid())
            return false;
    }

    return true;
}

bool SymbolFunction::supportsPublicApiForeignExport() const noexcept
{
    return supportsGeneratedModuleApiExport() &&
           !attributes().hasMacroOrMixin() &&
           decl()->safeCast<AstFunctionDecl>();
}

bool SymbolFunction::usesStructuralTypeIdentity() const noexcept
{
    return decl() && decl()->is(AstNodeId::LambdaType);
}

uint32_t SymbolFunction::typeSignatureHash() const noexcept
{
    if (!usesStructuralTypeIdentity())
        return Math::hashCombine(Math::hash(0), reinterpret_cast<uintptr_t>(this));

    uint32_t h = Math::hash(returnType_.get());
    h          = Math::hashCombine(h, static_cast<uint32_t>(callConvKind_));
    h          = Math::hashCombine(h, isClosure() ? 1u : 0u);
    h          = Math::hashCombine(h, isMethod() ? 1u : 0u);
    h          = Math::hashCombine(h, isFallible() ? 1u : 0u);
    h          = Math::hashCombine(h, isConst() ? 1u : 0u);
    h          = Math::hashCombine(h, hasVariadicParam() ? 1u : 0u);
    h          = Math::hashCombine(h, static_cast<uint32_t>(parameters_.size()));

    for (const SymbolVariable* param : parameters_)
    {
        SWC_ASSERT(param != nullptr);
        h = Math::hashCombine(h, param->typeRef().get());
        h = Math::hashCombine(h, param->idRef().get());
    }

    return h;
}

bool SymbolFunction::sameTypeSignature(const SymbolFunction& otherFunc) const noexcept
{
    if (this == &otherFunc)
        return true;

    return isClosure() == otherFunc.isClosure() && sameTypeSignatureIgnoringClosure(otherFunc);
}

bool SymbolFunction::sameTypeSignatureIgnoringClosure(const SymbolFunction& otherFunc) const noexcept
{
    if (this == &otherFunc)
        return true;

    if (returnTypeRef() != otherFunc.returnTypeRef())
        return false;
    if (callConvKind() != otherFunc.callConvKind())
        return false;

    if (isMethod() != otherFunc.isMethod())
        return false;
    if (isFallible() != otherFunc.isFallible())
        return false;
    if (isConst() != otherFunc.isConst())
        return false;
    if (hasVariadicParam() != otherFunc.hasVariadicParam())
        return false;

    const auto& params1 = parameters();
    const auto& params2 = otherFunc.parameters();
    if (params1.size() != params2.size())
        return false;

    for (uint32_t i = 0; i < params1.size(); ++i)
    {
        SWC_ASSERT(params1[i] != nullptr);
        SWC_ASSERT(params2[i] != nullptr);
        if (params1[i]->typeRef() != params2[i]->typeRef())
            return false;
    }

    return true;
}

void SymbolFunction::setPurityCallees(std::vector<const SymbolFunction*>&& callees)
{
    if (!callees.empty() || borrowEffects_.load(std::memory_order_acquire))
        ensureBorrowEffects().purityCallees = std::move(callees);
}

void SymbolFunction::setPure(bool value) noexcept
{
    if (value)
        addExtraFlag(SymbolFunctionFlagsE::Pure);
    else
        removeExtraFlag(SymbolFunctionFlagsE::Pure);
}

Utf8 SymbolFunction::resolveForeignModuleName(const TaskContext& ctx) const
{
    if (!isForeign())
        return {};

    if (!foreignModuleName().empty())
        return Utf8{foreignModuleName()};

    // A 'Swag.Foreign' that names no module belongs to the module its file describes,
    // which is what a generated module API writes for every entry it exports.
    const SourceFile* sourceFile = ctx.compiler().sourceViewFile(*this);
    return sourceFile ? sourceFile->apiModuleName() : Utf8{};
}

Utf8 SymbolFunction::resolveForeignFunctionName(const TaskContext& ctx) const
{
    if (!isForeign())
        return {};

    if (!attributes().foreignFwdMoveFunctionName.empty())
    {
        const bool copyVariant = std::ranges::any_of(parameters_, [](const SymbolVariable* parameter) {
            return parameter->hasExtraFlag(SymbolVariableFlagsE::FwdCopy);
        });
        const bool moveVariant = !copyVariant && std::ranges::any_of(parameters_, [&](const SymbolVariable* parameter) {
            return ctx.typeMgr().get(parameter->typeRef()).isMoveReference();
        });
        if (moveVariant)
            return attributes().foreignFwdMoveFunctionName;
    }

    if (!foreignFunctionName().empty())
        return Utf8{foreignFunctionName()};

    // Generated module APIs use the exporter's flattened name. Native-library
    // functions keep their declared name.
    if (foreignModuleName().empty())
        return computePublicApiBaseSymbolName(ctx);

    return Utf8{name(ctx)};
}

void SymbolFunction::setExtraFlags(EnumFlags<AstFunctionFlagsE> parserFlags)
{
    if (parserFlags.has(AstFunctionFlagsE::Method))
        addExtraFlag(SymbolFunctionFlagsE::Method);
    if (parserFlags.has(AstFunctionFlagsE::Fallible))
        addExtraFlag(SymbolFunctionFlagsE::Fallible);
    if (parserFlags.has(AstFunctionFlagsE::Closure))
        addExtraFlag(SymbolFunctionFlagsE::Closure);
    if (parserFlags.has(AstFunctionFlagsE::Const))
        addExtraFlag(SymbolFunctionFlagsE::Const);
}

void SymbolFunction::addParameter(SymbolVariable* sym)
{
    SWC_ASSERT(sym != nullptr);
    sym->setParameterIndex(static_cast<uint32_t>(parameters_.size()));
    parameters_.push_back(sym);
}

uint64_t SymbolFunction::returnBorrowsParamsMask() const noexcept
{
    const AttributeList* attrs = attributesIfAny();
    return returnBorrowsParamsMask_ | (attrs ? attrs->returnBorrowsParamsMask : 0);
}

bool SymbolFunction::hasReturnFieldBorrowParam(size_t paramIndex, std::string_view fieldName) const noexcept
{
    const auto matches = [paramIndex, fieldName](const ReturnFieldBorrow& entry) {
        return entry.paramIndex == paramIndex && entry.fieldName == fieldName;
    };
    return std::ranges::any_of(returnFieldBorrows(), matches) || std::ranges::any_of(importedReturnFieldBorrows(), matches);
}

std::span<const SymbolFunction::ReturnFieldBorrow> SymbolFunction::importedReturnFieldBorrows() const noexcept
{
    const AttributeList* attrs = attributesIfAny();
    return attrs ? std::span<const ReturnFieldBorrow>(attrs->returnFieldBorrows) : std::span<const ReturnFieldBorrow>{};
}

namespace
{
    bool hasBorrowSummaryField(std::span<const SymbolFunction::ReturnFieldBorrow> fields, size_t paramIndex, std::string_view fieldName)
    {
        return std::ranges::any_of(fields, [paramIndex, fieldName](const auto& entry) {
            return entry.paramIndex == paramIndex && entry.fieldName == fieldName;
        });
    }
}

bool SymbolFunction::hasFreedParamField(size_t paramIndex, std::string_view fieldName) const noexcept
{
    const AttributeList* attrs = attributesIfAny();
    return hasBorrowSummaryField(freedParamFields(), paramIndex, fieldName) || (attrs && hasBorrowSummaryField(attrs->freesParamFields, paramIndex, fieldName));
}

bool SymbolFunction::hasResetParamField(size_t paramIndex, std::string_view fieldName) const noexcept
{
    const AttributeList* attrs = attributesIfAny();
    return hasBorrowSummaryField(resetParamFields(), paramIndex, fieldName) || (attrs && hasBorrowSummaryField(attrs->resetsParamFields, paramIndex, fieldName));
}

bool SymbolFunction::hasPossiblyWrittenParamField(size_t paramIndex, std::string_view fieldName) const noexcept
{
    const AttributeList* attrs = attributesIfAny();
    return hasBorrowSummaryField(writtenParamFields(), paramIndex, fieldName) || (attrs && hasBorrowSummaryField(attrs->writesParamFields, paramIndex, fieldName));
}

bool SymbolFunction::hasFreedGlobal(const SymbolVariable& global) const noexcept
{
    return std::ranges::contains(freedGlobals(), &global);
}

void SymbolFunction::addFreedGlobal(const SymbolVariable& global)
{
    if (!hasFreedGlobal(global))
        ensureBorrowEffects().freedGlobals.push_back(&global);
}

bool SymbolFunction::hasWrittenGlobal(const SymbolVariable& global) const noexcept
{
    return std::ranges::contains(writtenGlobals(), &global);
}

void SymbolFunction::addWrittenGlobal(const SymbolVariable& global)
{
    if (!hasWrittenGlobal(global))
        ensureBorrowEffects().writtenGlobals.push_back(&global);
}

bool SymbolFunction::hasResetGlobal(const std::string_view key) const noexcept
{
    if (std::ranges::contains(resetGlobalKeys(), key))
        return true;
    const AttributeList* attrs = attributesIfAny();
    return attrs && std::ranges::find(attrs->resetGlobalKeys, key) != attrs->resetGlobalKeys.end();
}

void SymbolFunction::addResetGlobalCandidate(const SymbolVariable& global)
{
    if (!std::ranges::contains(resetGlobalCandidates(), &global))
        ensureBorrowEffects().resetGlobalCandidates.push_back(&global);
}

void SymbolFunction::removeResetGlobalCandidate(const SymbolVariable& global)
{
    BorrowEffects* effects = borrowEffects_.load(std::memory_order_acquire);
    if (!effects)
        return;

    std::erase(effects->resetGlobalCandidates, &global);
    std::erase(effects->resetGlobals, &global);
}

void SymbolFunction::addResetGlobal(const SymbolVariable& global)
{
    if (!std::ranges::contains(resetGlobals(), &global))
        ensureBorrowEffects().resetGlobals.push_back(&global);
}

void SymbolFunction::addResetGlobalKey(const std::string_view key)
{
    if (!key.empty() && !std::ranges::contains(resetGlobalKeys(), key))
        ensureBorrowEffects().resetGlobalKeys.emplace_back(key);
}

void SymbolFunction::removeResetGlobalKey(const std::string_view key)
{
    if (BorrowEffects* effects = borrowEffects_.load(std::memory_order_acquire))
        std::erase(effects->resetGlobalKeys, key);
}

void SymbolFunction::addReturnGlobalKey(std::string_view key)
{
    if (!key.empty() && !std::ranges::contains(returnGlobalKeys(), key))
        ensureBorrowEffects().returnGlobalKeys.emplace_back(key);
}

std::span<const std::string> SymbolFunction::importedReturnGlobalKeys() const noexcept
{
    const AttributeList* attrs = attributesIfAny();
    return attrs ? std::span<const std::string>{attrs->returnGlobalKeys} : std::span<const std::string>{};
}

std::span<const std::string> SymbolFunction::importedFreeGlobalKeys() const noexcept
{
    const AttributeList* attrs = attributesIfAny();
    return attrs ? std::span<const std::string>{attrs->freeGlobalKeys} : std::span<const std::string>{};
}

std::span<const std::string> SymbolFunction::importedWriteGlobalKeys() const noexcept
{
    const AttributeList* attrs = attributesIfAny();
    return attrs ? std::span<const std::string>{attrs->writeGlobalKeys} : std::span<const std::string>{};
}

std::span<const std::string> SymbolFunction::importedResetGlobalKeys() const noexcept
{
    const AttributeList* attrs = attributesIfAny();
    return attrs ? std::span<const std::string>{attrs->resetGlobalKeys} : std::span<const std::string>{};
}

bool SymbolFunction::hasCompleteParamFieldWriteSummary() const noexcept
{
    const AttributeList* attrs = attributesIfAny();
    if (attrs && attrs->writesParamFieldsComplete)
        return true;
    if (mayWriteUnknownParamFields() || isForeignOrEmptyOrAttribute())
        return false;
    const auto* decl = declAs<AstFunctionDecl>();
    return decl && decl->nodeBodyRef.isValid();
}

void SymbolFunction::addFreedParamField(size_t paramIndex, std::string_view fieldName, const bool allowWrittenField)
{
    if (paramIndex >= 64 || fieldName.empty())
        return;
    ReturnFieldBorrow entry{static_cast<uint8_t>(paramIndex), std::string(fieldName)};
    if (unknownCallMayWriteParamFields_ || (!allowWrittenField && std::ranges::contains(writtenParamFields(), entry)))
        return;
    if (!std::ranges::contains(freedParamFields(), entry))
        ensureBorrowEffects().freedParamFields.push_back(std::move(entry));
}

void SymbolFunction::markParamFieldPossiblyWritten(size_t paramIndex, std::string_view fieldName)
{
    if (paramIndex >= 64 || fieldName.empty())
        return;

    const ReturnFieldBorrow entry{static_cast<uint8_t>(paramIndex), std::string(fieldName)};
    BorrowEffects&          effects = ensureBorrowEffects();
    if (!std::ranges::contains(effects.writtenParamFields, entry))
        effects.writtenParamFields.push_back(entry);

    std::erase(effects.freedParamFields, entry);
}

void SymbolFunction::suppressInferredFreedParamFields()
{
    unknownCallMayWriteParamFields_ = true;
    if (BorrowEffects* effects = borrowEffects_.load(std::memory_order_acquire))
        effects->freedParamFields.clear();
}

void SymbolFunction::addResetParamField(size_t paramIndex, std::string_view fieldName)
{
    if (paramIndex >= 64 || fieldName.empty())
        return;
    ReturnFieldBorrow entry{static_cast<uint8_t>(paramIndex), std::string(fieldName)};
    if (!std::ranges::contains(resetParamFields(), entry))
        ensureBorrowEffects().resetParamFields.push_back(std::move(entry));
}

std::span<const SymbolFunction::ReturnFieldBorrow> SymbolFunction::importedFreedParamFields() const noexcept
{
    const AttributeList* attrs = attributesIfAny();
    return attrs ? std::span<const ReturnFieldBorrow>(attrs->freesParamFields) : std::span<const ReturnFieldBorrow>{};
}

std::span<const SymbolFunction::ReturnFieldBorrow> SymbolFunction::importedResetParamFields() const noexcept
{
    const AttributeList* attrs = attributesIfAny();
    return attrs ? std::span<const ReturnFieldBorrow>(attrs->resetsParamFields) : std::span<const ReturnFieldBorrow>{};
}

std::span<const SymbolFunction::ReturnFieldBorrow> SymbolFunction::importedWrittenParamFields() const noexcept
{
    const AttributeList* attrs = attributesIfAny();
    return attrs ? std::span<const ReturnFieldBorrow>(attrs->writesParamFields) : std::span<const ReturnFieldBorrow>{};
}

bool SymbolFunction::observesExternalBorrows() const noexcept
{
    const AttributeList* attrs = attributesIfAny();
    if (observesExternalBorrows_ || (attrs && attrs->observesExternalBorrows.value_or(false)))
        return true;

    if (isForeign())
        return !attrs || attrs->observesExternalBorrows.value_or(true);

    return !borrowEffectsComputed_;
}

bool SymbolFunction::writesNothingVisible() const noexcept
{
    const WriteSummary state = writeSummary_.load(std::memory_order_acquire);
    if (state == WriteSummary::ReadOnly)
        return true;

    // Generated code can be emitted before the module-wide fixpoint ran. A candidate is proven when
    // every function reachable through its callees is a proven one or a candidate whose own callees
    // hold the same condition; the cycle among candidates is the fixpoint's greatest solution.
    // A callee still unknown, or one that writes, fails the walk.
    if (state == WriteSummary::Candidate && candidateClosureIsReadOnly())
        return true;

    return writesNothingVisibleByAttributes();
}

bool SymbolFunction::writesNothingVisibleByAttributes() const noexcept
{
    const AttributeList* attrs = attributesIfAny();
    if (attrs && attrs->writesNothingVisible)
        return true;

    // A function the compiler cannot inspect keeps its promise in 'Swag.ReadOnly'.
    return attrs && attrs->hasRtFlag(RtAttributeFlagsE::ReadOnly) && (isForeign() || isEmpty());
}

bool SymbolFunction::writesNothingVisibleWithDeclaredCallees() const noexcept
{
    const WriteSummary state   = writeSummary_.load(std::memory_order_acquire);
    const auto&        callees = borrowEffectsView().writeSummaryCallees;
    if ((state != WriteSummary::Candidate && state != WriteSummary::ReadOnly) || callees.empty())
        return false;

    return std::ranges::all_of(callees, [](const SymbolFunction* callee) {
        return (callee->isForeign() || callee->isEmpty()) && callee->writesNothingVisibleByAttributes();
    });
}

void SymbolFunction::setWriteSummaryCandidate(std::vector<const SymbolFunction*>&& callees)
{
    if (!callees.empty() || borrowEffects_.load(std::memory_order_acquire))
        ensureBorrowEffects().writeSummaryCallees = std::move(callees);
    writeSummary_.store(WriteSummary::Candidate, std::memory_order_release);
}

bool SymbolFunction::readsParamBeforeWrites(size_t paramIndex) const noexcept
{
    if (writesNothingVisible())
        return true;
    if (paramIndex >= 64)
        return false;

    const AttributeList* attrs = attributesIfAny();
    const uint64_t       mask  = earlyReadParams_.load(std::memory_order_acquire) | (attrs ? attrs->earlyReadParams : 0);
    return (mask >> paramIndex) & 1;
}

bool SymbolFunction::candidateClosureIsReadOnly() const noexcept
{
    std::vector<const SymbolFunction*> visited;
    std::vector<const SymbolFunction*> pending;
    visited.push_back(this);
    pending.push_back(this);
    while (!pending.empty())
    {
        const SymbolFunction* function = pending.back();
        pending.pop_back();
        for (const SymbolFunction* callee : function->borrowEffectsView().writeSummaryCallees)
        {
            if (!callee)
                return false;
            if (std::ranges::find(visited, callee) != visited.end())
                continue;

            const WriteSummary calleeState = callee->writeSummary_.load(std::memory_order_acquire);
            if (calleeState == WriteSummary::Candidate)
            {
                if (visited.size() >= 512)
                    return false;
                visited.push_back(callee);
                pending.push_back(callee);
                continue;
            }

            if (calleeState == WriteSummary::ReadOnly)
                continue;

            // A function whose summary is not a computed one may still carry an imported or declared promise.
            if (calleeState == WriteSummary::Unknown && callee->writesNothingVisibleByAttributes())
                continue;
            return false;
        }
    }

    for (const SymbolFunction* function : visited)
        const_cast<SymbolFunction*>(function)->finalizeWriteSummaryReadOnly();
    return true;
}

bool SymbolFunction::writeSummaryCalleesAreReadOnly() const noexcept
{
    for (const SymbolFunction* callee : borrowEffectsView().writeSummaryCallees)
    {
        if (callee == this || callee->isWriteSummaryCandidate() || callee->writesNothingVisible())
            continue;
        return false;
    }

    return true;
}

uint64_t SymbolFunction::storesParamsMask() const noexcept
{
    const AttributeList* attrs = attributesIfAny();
    return storesParamsMask_ | (attrs ? attrs->storesParamsMask : 0);
}

uint64_t SymbolFunction::returnsIndirectParamsMask() const noexcept
{
    const AttributeList* attrs = attributesIfAny();
    return returnsIndirectParamsMask_ | (attrs ? attrs->returnsIndirectParamsMask : 0);
}

uint64_t SymbolFunction::storesIndirectParamsMask() const noexcept
{
    const AttributeList* attrs = attributesIfAny();
    return storesIndirectParamsMask_ | (attrs ? attrs->storesIndirectParamsMask : 0);
}

uint64_t SymbolFunction::storesIndirectIntoParamPairs() const noexcept
{
    const AttributeList* attrs = attributesIfAny();
    uint64_t             pairs = storesIndirectIntoParamPairs_ | (attrs ? attrs->storesIndirectIntoParamPairs : 0);

    for (const PendingBorrowStore& store : borrowEffectsView().pendingBorrowStores)
    {
        if (store.indirect)
            pairs |= 1ULL << (store.intoIndex * 8 + store.storedIndex);
    }

    return pairs;
}

uint64_t SymbolFunction::returnsStorageParamsMask() const noexcept
{
    const AttributeList* attrs = attributesIfAny();
    return returnsStorageParamsMask_ | (attrs ? attrs->returnsStorageParamsMask : 0);
}

uint64_t SymbolFunction::storesIntoParamPairs() const noexcept
{
    const AttributeList* attrs = attributesIfAny();
    uint64_t             pairs = storesIntoParamPairs_ | (attrs ? attrs->storesIntoParamPairs : 0);

    // Bodies synthesized outside ordinary function completion still expose the
    // conservative store until their retention proof has actually run.
    for (const PendingBorrowStore& store : borrowEffectsView().pendingBorrowStores)
    {
        if (!store.indirect)
            pairs |= 1ULL << (store.intoIndex * 8 + store.storedIndex);
    }

    return pairs;
}

uint64_t SymbolFunction::freesParamsMask() const noexcept
{
    const uint64_t       inferred = freesParamsMask_.load(std::memory_order_acquire);
    const AttributeList* attrs    = attributesIfAny();
    return inferred | (attrs ? attrs->freesParamsMask : 0);
}

uint64_t SymbolFunction::freesIndirectParamsMask() const noexcept
{
    const uint64_t       inferred = freesIndirectParamsMask_.load(std::memory_order_acquire);
    const AttributeList* attrs    = attributesIfAny();
    return inferred | (attrs ? attrs->freesIndirectParamsMask : 0);
}

bool SymbolFunction::isAllocatorRelease(const TaskContext& ctx) const
{
    const auto methodName = name(ctx);
    if (methodName != "free" && methodName != "realloc")
        return false;

    // Only the language interface has this contract; an implementation method
    // receives its request but must not be mistaken for releasing that request.
    const Utf8             fullName = getFullScopedName(ctx);
    const std::string_view view{fullName};
    return view.ends_with("Swag.IAllocator.free") || view.ends_with("Swag.IAllocator.realloc");
}

uint64_t SymbolFunction::reallocatesParamsMask() const noexcept
{
    const AttributeList* attrs = attributesIfAny();
    return reallocatesParamsMask_ | (attrs ? attrs->reallocatesParamsMask : 0);
}

uint64_t SymbolFunction::returnsPayloadParamsMask() const noexcept
{
    const AttributeList* attrs = attributesIfAny();
    return returnsPayloadParamsMask_ | (attrs ? attrs->returnsPayloadParamsMask : 0);
}

bool SymbolFunction::tryGetParameterIndexByName(size_t& outIndex, const IdentifierRef name, const size_t startIndex) const noexcept
{
    for (size_t index = startIndex; index < parameters_.size(); ++index)
    {
        const SymbolVariable* param = parameters_[index];
        if (param && param->idRef() == name)
        {
            outIndex = index;
            return true;
        }
    }

    return false;
}

void SymbolFunction::setVariadicParamFlag(TaskContext& ctx)
{
    for (const SymbolVariable* param : parameters_)
    {
        const TypeRef typeRef = param->typeRef();
        SWC_ASSERT(typeRef.isValid());

        const TypeInfo& typeInfo = ctx.typeMgr().get(typeRef);
        if (!typeInfo.isAnyVariadic())
            continue;

        addExtraFlag(SymbolFunctionFlagsE::Variadic);
        return;
    }
}

void SymbolFunction::addLocalVariable(TaskContext& ctx, SymbolVariable* sym)
{
    SWC_ASSERT(sym != nullptr);
    if (sym->isFunctionLocalVariable())
        return;

    sym->addExtraFlag(SymbolVariableFlagsE::FunctionLocal);
    if (!localVariableSet_.insert(sym))
        return;

    localVariables_.push_back(sym);

    while (numComputedLocals_ < localVariables_.size())
    {
        SymbolVariable* local = localVariables_[numComputedLocals_];
        SWC_ASSERT(local != nullptr);

        const TypeRef typeRef = local->typeRef();
        if (!isLocalLayoutReady(ctx, typeRef))
            return;

        if (SemaHelpers::usesCallerReturnStorage(ctx, *this, *local))
        {
            local->setOffset(0);
            numComputedLocals_++;
            continue;
        }

        const TypeInfo& typeInfo  = ctx.typeMgr().get(typeRef);
        const uint64_t  size      = typeInfo.sizeOf(ctx);
        const uint32_t  alignment = typeInfo.alignOf(ctx);
        SWC_ASSERT(size > 0);
        SWC_ASSERT(alignment > 0);

        localStackOffset_ = Math::alignUpU32(localStackOffset_, alignment);
        local->setOffset(localStackOffset_);
        SWC_ASSERT(size <= std::numeric_limits<uint32_t>::max() - localStackOffset_);
        localStackOffset_ += static_cast<uint32_t>(size);
        numComputedLocals_++;
    }
}

void SymbolFunction::addCallDependency(const SymbolFunction* sym)
{
    if (!sym || sym == this)
        return;
    if (sym->isForeignOrEmptyOrAttribute())
        return;
    if (sym->attributes().hasMacroOrMixin())
        return;

    auto* const            mutableSym = const_cast<SymbolFunction*>(sym);
    const std::unique_lock lock(callDependenciesMutex_);
    if (!callDependencySet_.insert(mutableSym))
        return;

    // The epoch moves before the edge exists, both under the lock: a walk that read the old epoch
    // and then this list either misses the edge and is caught by the epoch, or holds it already.
    noteOwnCallGraphChanged();
    callDependencies_.push_back(mutableSym);
    noteCallGraphChanged();
}

void SymbolFunction::appendCallDependencies(SmallVector<SymbolFunction*>& out) const
{
    const std::shared_lock lock(callDependenciesMutex_);
    out.append(callDependencies_.data(), callDependencies_.size());
}

bool SymbolFunction::hasCallDependencies() const
{
    const std::shared_lock lock(callDependenciesMutex_);
    return !callDependencies_.empty() || loweringDependencies_;
}

void SymbolFunction::addLoweringDependency(const SymbolFunction* sym, const bool observesLifecycleEffects)
{
    if (!sym || sym == this)
        return;

    auto* const            mutableSym = const_cast<SymbolFunction*>(sym);
    const std::unique_lock lock(callDependenciesMutex_);
    if (!loweringDependencies_)
    {
        loweringDependencies_ = std::make_unique<std::vector<SymbolFunction*>>();
        flags_.add(SymbolFlagsE::LoweringDependencies);
    }

    if (std::ranges::find(*loweringDependencies_, mutableSym) == loweringDependencies_->end())
        loweringDependencies_->push_back(mutableSym);

    if (observesLifecycleEffects)
    {
        if (!lifecycleEffectDependencies_)
            lifecycleEffectDependencies_ = std::make_unique<std::vector<SymbolFunction*>>();

        if (std::ranges::find(*lifecycleEffectDependencies_, mutableSym) == lifecycleEffectDependencies_->end())
            lifecycleEffectDependencies_->push_back(mutableSym);
    }
}

void SymbolFunction::appendLoweringDependencies(SmallVector<SymbolFunction*>& out) const
{
    if (!hasFlag(SymbolFlagsE::LoweringDependencies))
        return;

    const std::shared_lock lock(callDependenciesMutex_);
    out.append(loweringDependencies_->data(), loweringDependencies_->size());
}

void SymbolFunction::appendLifecycleEffectDependencies(SmallVector<SymbolFunction*>& out) const
{
    const std::shared_lock lock(callDependenciesMutex_);
    if (lifecycleEffectDependencies_)
        out.append(lifecycleEffectDependencies_->data(), lifecycleEffectDependencies_->size());
}

SymbolFunction::GenericData* SymbolFunction::genericData() const noexcept
{
    return genericData_.load(std::memory_order_acquire);
}

SymbolFunction::GenericData& SymbolFunction::ensureGenericData(const TaskContext& ctx) const noexcept
{
    SWC_UNUSED(ctx);
    return SymbolGenericData::ensure(genericData_);
}

GenericInstanceStorage& SymbolFunction::genericInstanceStorage(const TaskContext& ctx) const noexcept
{
    return ensureGenericData(ctx).instances;
}

bool SymbolFunction::tryGetGenericInstanceArgs(const TaskContext& ctx, const SymbolFunction& instance, SmallVector<GenericInstanceKey>& outArgs) const
{
    return genericInstanceStorage(ctx).tryGetArgs(instance, outArgs);
}

bool SymbolFunction::tryGetGenericInstanceArgs(const TaskContext& ctx, SmallVector<GenericInstanceKey>& outArgs) const
{
    if (!isGenericInstance())
        return false;

    const SymbolFunction* root = genericRootSym();
    SWC_ASSERT(root != nullptr);
    return root && root->tryGetGenericInstanceArgs(ctx, *this, outArgs);
}

std::shared_ptr<void>* SymbolFunction::lazyBodyRunState() const noexcept
{
    auto* data = genericData();
    return data ? &data->lazyBodyRun : nullptr;
}

std::shared_ptr<void>& SymbolFunction::ensureLazyBodyRunState(const TaskContext& ctx) const noexcept
{
    return ensureGenericData(ctx).lazyBodyRun;
}

AstNodeRef SymbolFunction::findGenericEvalNode(const TaskContext& ctx, const NodePayload* payloadContext, const Ast& ownerAst, const AstNodeRef sourceRef, std::span<const SemaClone::ParamBinding> bindings) const
{
    const auto&            data = ensureGenericData(ctx);
    const std::shared_lock lock(data.evalCacheMutex);
    return SymbolInternal::findGenericEvalNode(data.evalCache, payloadContext, ownerAst, sourceRef, bindings);
}

void SymbolFunction::cacheGenericEvalNode(const TaskContext& ctx, const NodePayload* payloadContext, const Ast& ownerAst, const AstNodeRef sourceRef, std::span<const SemaClone::ParamBinding> bindings, const AstNodeRef evalRef) const
{
    if (sourceRef.isInvalid() || evalRef.isInvalid())
        return;

    auto&                  data = ensureGenericData(ctx);
    const std::unique_lock lock(data.evalCacheMutex);
    SymbolInternal::cacheGenericEvalNode(data.evalCache, payloadContext, ownerAst, sourceRef, bindings, evalRef);
}

std::recursive_mutex& SymbolFunction::genericEvalRunMutex(const TaskContext& ctx) const noexcept
{
    return ensureGenericData(ctx).evalRunMutex;
}

TypeRef SymbolFunction::findErasedParamType(const TaskContext& ctx, uint32_t paramIndex, TypeRef boundTypeRef) const
{
    for (const ErasedParamType& entry : ensureGenericData(ctx).erasedParamTypes)
    {
        if (entry.paramIndex == paramIndex && entry.boundTypeRef == boundTypeRef)
            return entry.erasedTypeRef;
    }

    return TypeRef::invalid();
}

void SymbolFunction::addErasedParamType(const TaskContext& ctx, const ErasedParamType& entry) const
{
    ensureGenericData(ctx).erasedParamTypes.push_back(entry);
}

bool SymbolFunction::isErasedGenericRoot() const noexcept
{
    const auto* data = genericData();
    return data && data->erasedRoot.load(std::memory_order_acquire);
}

void SymbolFunction::setErasedGenericRoot(const TaskContext& ctx) const noexcept
{
    ensureGenericData(ctx).erasedRoot.store(true, std::memory_order_release);
}

SymbolFunction* SymbolFunction::erasedInstance() const noexcept
{
    const auto* data = genericData();
    return data ? data->erasedInstance.load(std::memory_order_acquire) : nullptr;
}

void SymbolFunction::setErasedInstance(const TaskContext& ctx, SymbolFunction* instance) const noexcept
{
    ensureGenericData(ctx).erasedInstance.store(instance, std::memory_order_release);
}

bool SymbolFunction::isErasedGenericInstance() const noexcept
{
    const SymbolFunction* root = isGenericInstance() ? genericRootSym() : nullptr;
    return root && root->isErasedGenericRoot();
}

void SymbolFunction::setGenericCompletionOwner(const TaskContext& ctx) const noexcept
{
    SymbolGenericData::setCompletionOwner(ensureGenericData(ctx), ctx);
}

bool SymbolFunction::isGenericCompletionOwner(const TaskContext& ctx) const noexcept
{
    return SymbolGenericData::isCompletionOwner(genericData(), ctx);
}

bool SymbolFunction::isGenericCompletionActive(const TaskContext& ctx) const noexcept
{
    const auto* data = genericData();
    return SymbolGenericData::isCompletionOwner(data, ctx) &&
           data->completionDepth.load(std::memory_order_acquire) != 0;
}

bool SymbolFunction::tryStartGenericCompletion(const TaskContext& ctx) const noexcept
{
    SWC_ASSERT(isGenericCompletionOwner(ctx));

    const auto* data = genericData();
    SWC_ASSERT(data != nullptr);

    const auto previousDepth = data->completionDepth.fetch_add(1, std::memory_order_acq_rel);
    if (previousDepth != 0)
    {
        data->completionDepth.fetch_sub(1, std::memory_order_acq_rel);
        return false;
    }

    return true;
}

void SymbolFunction::finishGenericCompletion() const noexcept
{
    const auto* data = genericData();
    SWC_ASSERT(data != nullptr);

    const auto previousDepth = data->completionDepth.fetch_sub(1, std::memory_order_acq_rel);
    SWC_ASSERT(previousDepth != 0);
}

bool SymbolFunction::isGenericNodeCompleted() const noexcept
{
    const auto* data = genericData();
    return data && data->nodeCompleted.load(std::memory_order_acquire);
}

void SymbolFunction::setGenericNodeCompleted() const noexcept
{
    const auto* data = genericData();
    SWC_ASSERT(data != nullptr);
    data->nodeCompleted.store(true, std::memory_order_release);
}

void SymbolFunction::setGenericRoot(bool value) noexcept
{
    if (value)
        addExtraFlag(SymbolFunctionFlagsE::GenericRoot);
    else
        removeExtraFlag(SymbolFunctionFlagsE::GenericRoot);
}

const GenericInstanceOrigin* SymbolFunction::genericInstanceOrigin() const noexcept
{
    return SymbolGenericData::instanceOrigin(genericData());
}

std::span<const SemaLexicalScope> SymbolFunction::genericLexicalScopes() const noexcept
{
    const GenericData* data = genericData();
    return data ? std::span<const SemaLexicalScope>{data->lexicalScopes} : std::span<const SemaLexicalScope>{};
}

void SymbolFunction::setGenericLexicalScopes(const TaskContext& ctx, std::vector<SemaLexicalScope> scopes) noexcept
{
    if (!scopes.empty())
        ensureGenericData(ctx).lexicalScopes = std::move(scopes);
}

void SymbolFunction::setGenericInstance(const TaskContext& ctx, SymbolFunction* root, const GenericInstanceOrigin& origin) noexcept
{
    if (root)
    {
        addExtraFlag(SymbolFunctionFlagsE::GenericInstance);

        auto& data   = ensureGenericData(ctx);
        data.rootSym = root;
        data.origin  = origin;
    }
    else
    {
        removeExtraFlag(SymbolFunctionFlagsE::GenericInstance);

        if (auto* data = genericData())
            data->rootSym = nullptr;
    }
}

bool SymbolFunction::hasUnmaterializedGenericBody() const noexcept
{
    if (isGenericRoot() && !isGenericInstance())
        return true;

    if (isGenericInstance())
        return false;

    const SymbolStruct* owner = ownerStruct();
    if (owner && owner->isGenericRoot() && !owner->isGenericInstance())
        return true;

    const SymbolImpl* symImpl = declImplContext();
    if (!symImpl)
        return false;

    if (symImpl->isForStruct())
    {
        const SymbolStruct* implStruct = symImpl->symStruct();
        return implStruct && implStruct->isGenericRoot() && !implStruct->isGenericInstance();
    }

    return false;
}

SymbolFunction* SymbolFunction::genericRootOrSelf() noexcept
{
    return SymbolGenericData::rootOrSelf(this, genericRootSym());
}

const SymbolFunction* SymbolFunction::genericRootOrSelf() const noexcept
{
    return SymbolGenericData::rootOrSelf(this, genericRootSym());
}

SymbolFunction* SymbolFunction::genericRootSym() noexcept
{
    return SymbolGenericData::rootSym(genericData());
}

const SymbolFunction* SymbolFunction::genericRootSym() const noexcept
{
    return SymbolGenericData::rootSym(genericData());
}

const SymbolImpl* SymbolFunction::declImplContext() const noexcept
{
    const SymbolFunction* root   = genericRootSym();
    const SymbolMap*      symMap = (root ? root : this)->ownerSymMap();
    while (symMap)
    {
        if (symMap->isImpl())
            return &symMap->cast<SymbolImpl>();

        symMap = symMap->ownerSymMap();
    }

    return nullptr;
}

const SymbolInterface* SymbolFunction::declInterfaceContext() const noexcept
{
    const SymbolFunction* root   = genericRootSym();
    const SymbolMap*      symMap = (root ? root : this)->ownerSymMap();
    while (symMap)
    {
        if (symMap->isInterface())
            return &symMap->cast<SymbolInterface>();

        if (symMap->isImpl())
        {
            if (const SymbolInterface* itf = symMap->cast<SymbolImpl>().symInterface())
                return itf;
        }

        symMap = symMap->ownerSymMap();
    }

    return nullptr;
}

bool SymbolFunction::deepCompare(const SymbolFunction& otherFunc) const noexcept
{
    if (this == &otherFunc)
        return true;

    if (idRef() != otherFunc.idRef())
        return false;
    if (!sameTypeSignature(otherFunc))
        return false;
    if (semanticFlags() != otherFunc.semanticFlags())
        return false;
    if (rtAttributeFlags() != otherFunc.rtAttributeFlags())
        return false;

    return true;
}

namespace
{
    template<typename Map>
    SWC_FORCE_INLINE auto ownerStructFromMap(Map* symMap) -> decltype(&symMap->template cast<SymbolStruct>())
    {
        if (symMap)
        {
            if (symMap->isImpl())
            {
                const auto& symImpl = symMap->template cast<SymbolImpl>();
                if (symImpl.isForStruct())
                    return symImpl.symStruct();

                return nullptr;
            }

            if (symMap->isStruct())
                return &symMap->template cast<SymbolStruct>();
        }

        return nullptr;
    }
}

SymbolStruct* SymbolFunction::ownerStruct()
{
    return ownerStructFromMap(ownerSymMap());
}

const SymbolStruct* SymbolFunction::ownerStruct() const
{
    return ownerStructFromMap(ownerSymMap());
}

const SymbolFunction* SymbolFunction::parentLexicalFunction() const
{
    return SymbolOwnerFunction::nearest(ownerSymMap());
}

SWC_END_NAMESPACE();
