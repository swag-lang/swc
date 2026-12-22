#pragma once
#include "Compiler/Sema/Generic/GenericInstanceKey.h"
#include "Compiler/Sema/Helpers/SemaCloneTypes.h"
#include "Support/Core/PagedStore.h"
#include "Support/Core/RefTypes.h"
#include "Support/Core/Result.h"
#include "Support/Core/SmallVector.h"
#include "Support/Core/Utf8.h"

SWC_BEGIN_NAMESPACE();

class Ast;
class Sema;
class Symbol;
class SymbolMap;
class SymbolImpl;
class SymbolInterface;
class SymbolFunction;
class SymbolStruct;
struct SemaLexicalScope;
struct AstFunctionDecl;
struct AstNode;
struct AttributeList;
struct CastFailure;
struct SourceCodeRef;

namespace SemaGeneric
{
    enum class GenericParamKind : uint8_t
    {
        Type,
        Value,
    };

    struct GenericParamDesc
    {
        GenericParamKind kind = GenericParamKind::Type;

        AstNodeRef paramRef     = AstNodeRef::invalid();
        AstNodeRef explicitType = AstNodeRef::invalid();
        AstNodeRef defaultRef   = AstNodeRef::invalid();
        AstNodeRef erasedBound  = AstNodeRef::invalid(); // 'T is Bound'

        IdentifierRef idRef = IdentifierRef::invalid();

        bool isErased() const { return erasedBound.isValid(); }
    };

    struct GenericResolvedArg
    {
        AstNodeRef exprRef = AstNodeRef::invalid();
        AstNodeRef diagRef = AstNodeRef::invalid();
        const Ast* diagAst = nullptr; // The tree 'diagRef' indexes: the caller's, or the declaration's for a default

        TypeRef     typeRef = TypeRef::invalid();
        ConstantRef cstRef  = ConstantRef::invalid();

        uint32_t callArgIndex = UINT32_MAX;
        bool     present      = false;
    };

    struct GenericFunctionParamDesc
    {
        IdentifierRef idRef           = IdentifierRef::invalid();
        AstNodeRef    typeRef         = AstNodeRef::invalid();
        TypeRef       resolvedTypeRef = TypeRef::invalid();
        AstNodeRef    defaultRef      = AstNodeRef::invalid();

        bool isVariadic      = false;
        bool hasExplicitType = false;
    };

    struct GenericCallArgEntry
    {
        AstNodeRef argRef       = AstNodeRef::invalid();
        uint32_t   callArgIndex = 0;

        bool allowImplicitAddressBinding = false;
    };

    TypeRef unwrapGenericDeductionType(TaskContext& ctx, TypeRef typeRef);
    void    prepareGenericInstantiationContext(Sema& sema, SymbolMap* startSymMap, const SymbolImpl* impl, const SymbolInterface* itf, const AttributeList& attrs);

    std::vector<SemaLexicalScope> captureLexicalScopes(Sema& sema);
    void                          restoreLexicalScopes(Sema& sema, std::span<const SemaLexicalScope> scopes);

    void appendGenericParams(Sema& sema, SpanRef spanRef, SmallVector<GenericParamDesc>& outParams);
    void appendGenericParams(Sema& sema, const AstNode& declNode, SpanRef spanRef, SmallVector<GenericParamDesc>& outParams);
    void appendResolvedGenericBinding(const GenericParamDesc& param, const GenericResolvedArg& arg, SmallVector<SemaClone::ParamBinding>& outBindings);
    void appendResolvedGenericBindings(std::span<const GenericParamDesc> params, std::span<const GenericResolvedArg> resolvedArgs, size_t count, SmallVector<SemaClone::ParamBinding>& outBindings);

    Result resolveGenericTypeArg(Sema& sema, AstNodeRef nodeRef, GenericResolvedArg& outArg);
    Result normalizeGenericConstantArg(Sema& sema, AstNodeRef nodeRef, GenericResolvedArg& outArg);
    Result resolveExplicitGenericArg(Sema& sema, const GenericParamDesc& param, AstNodeRef nodeRef, GenericResolvedArg& outArg);

    bool hasMissingGenericArgs(std::span<const GenericResolvedArg> resolvedArgs);

    Result evalGenericFunctionParamDefault(Sema& sema, const SymbolFunction& root, std::span<const GenericParamDesc> params, std::span<const GenericResolvedArg> resolvedArgs, AstNodeRef defaultRef, AstNodeRef& outClonedRef);
    void   collectFunctionParamDescs(Sema& sema, const SymbolFunction& function, SmallVector<GenericFunctionParamDesc>& outParams);

    Result deduceGenericFunctionArgs(Sema& sema, const SymbolFunction& root, std::span<const GenericParamDesc> genericParams, SmallVector<GenericResolvedArg>& ioResolvedArgs, std::span<AstNodeRef> args, AstNodeRef ufcsArg, CastFailure* outFailure = nullptr, uint32_t* outFailureArgIndex = nullptr);
    Result resolveFunctionCallParamType(Sema& sema, const SymbolFunction& function, AstNodeRef calleeRef, std::span<AstNodeRef> args, AstNodeRef ufcsArg, AstNodeRef childRef, TypeRef& outTypeRef, bool requireCompleteGenericArgs = false);

    // An erased instance reads every 'T' through its bound, so each argument has to fit its
    // parameter typed with the 'T' the call deduced. Deduction alone skips callbacks.
    Result checkErasedCallArgs(Sema& sema, const SymbolFunction& root, std::span<const GenericParamDesc> genericParams, std::span<const GenericResolvedArg> resolvedArgs, std::span<AstNodeRef> args, AstNodeRef ufcsArg, CastFailure* outFailure, uint32_t* outFailureArgIndex, bool& outFits);

    Result evaluateFunctionWhereConstraints(Sema& sema, bool& outSatisfied, const SymbolFunction& function, CastFailure* outFailure = nullptr);

    Result instantiateFunctionExplicit(Sema& sema, SymbolFunction& genericRoot, std::span<const AstNodeRef> genericArgNodes, SymbolFunction*& outInstance, CastFailure* outWhereFailure = nullptr);
    Result instantiateFunctionFromCall(Sema& sema, SymbolFunction& genericRoot, std::span<AstNodeRef> args, AstNodeRef ufcsArg, std::span<const AstNodeRef> explicitGenericArgNodes, SymbolFunction*& outInstance, CastFailure* outFailure = nullptr, uint32_t* outFailureArgIndex = nullptr);

    // Builds the single instance of a root whose generic parameters are all erased.
    Result instantiateErasedRoot(Sema& sema, SymbolFunction& genericRoot);

    Result instantiateStructExplicit(Sema& sema, SymbolStruct& genericRoot, std::span<const AstNodeRef> genericArgNodes, SymbolStruct*& outInstance, bool reportFailure = false);
    Result instantiateStructFromContext(Sema& sema, SymbolStruct& genericRoot, SymbolStruct*& outInstance);

    namespace Internal
    {
        enum class GenericDeductionMode : uint8_t
        {
            Normal,      // Report conflicts between independent deductions.
            MissingOnly, // Let defaults fill holes without changing already fixed arguments.
        };

        struct ResolvedGenericBindingSource
        {
            std::span<const GenericParamDesc>   params;
            std::span<const GenericResolvedArg> resolvedArgs;
        };

        // Format diagnostic bindings on first use to avoid resolving unused names.
        // Capture enclosing instances up front so deferred formatting sees the same context.
        class WhereBindingText
        {
        public:
            WhereBindingText() = default;
            explicit WhereBindingText(Utf8 text);

            void        capture(const Sema& sema, const SymbolFunction& function, std::span<const GenericParamDesc> params = {}, std::span<const GenericResolvedArg> resolvedArgs = {});
            const Utf8& get(Sema& sema) const;

        private:
            const SymbolFunction*               function_ = nullptr;
            std::span<const GenericParamDesc>   params_;
            std::span<const GenericResolvedArg> resolvedArgs_;

            SmallVector<const SymbolFunction*> ambientFunctions_;

            mutable Utf8 text_;
            mutable bool formatted_ = false;
        };

        struct FunctionWhereInputs
        {
            SmallVector<SemaClone::ParamBinding> bindings;
            WhereBindingText                     bindingText;
        };

        enum class GenericEvalReadyKind : uint8_t
        {
            Constant,
            TypeOrSymbol,
        };

        const AstFunctionDecl* genericFunctionDecl(const SymbolFunction& root);
        bool                   hasFunctionWhereConstraints(const SymbolFunction& root);

        const AstNode* genericStructDeclNode(const SymbolStruct& root);
        SpanRef        genericStructParamSpan(const AstNode& declNode);
        SpanRef        genericStructParamSpan(const SymbolStruct& root);

        bool       loadStructInstanceGenericArgs(Sema& sema, const SymbolStruct& instance, SmallVector<GenericParamDesc>& outParams, SmallVector<GenericInstanceKey>& outArgs);
        AstNodeRef genericDeclNodeRef(const Symbol& root);
        bool       loadFunctionInstanceGenericArgs(Sema& sema, const SymbolFunction& function, SmallVector<GenericParamDesc>& outParams, SmallVector<GenericInstanceKey>& outArgs);
        bool       loadOwnerStructGenericArgs(Sema& sema, const SymbolFunction& function, SmallVector<GenericParamDesc>& outParams, SmallVector<GenericInstanceKey>& outArgs);
        void       collectAmbientGenericFunctions(const Sema& sema, SmallVector<const SymbolFunction*>& outFunctions);

        Utf8 formatResolvedGenericArg(Sema& sema, const GenericResolvedArg& arg);
        Utf8 formatGenericInstanceKey(Sema& sema, const GenericInstanceKey& key);

        void appendFormattedBinding(Utf8& out, std::string_view name, const Utf8& value);
        Utf8 formatResolvedGenericBindings(Sema& sema, const ResolvedGenericBindingSource& source);
        Utf8 formatGenericInstanceBindings(Sema& sema, std::span<const GenericParamDesc> params, std::span<const GenericInstanceKey> args);

        // The semantic pass positioned at the declaration of `root`, kept alive by `ownedSema`, or
        // `sema` itself when the declaration needs no pass of its own.
        Sema& semaForGenericDecl(Sema& sema, const Symbol& root, std::unique_ptr<Sema>& ownedSema);

        void buildResolvedGenericContextBindings(Sema& sema, const Symbol& root, const ResolvedGenericBindingSource& source, SmallVector<SemaClone::ParamBinding>& outBindings);
        void buildPartialGenericContextBindings(Sema& sema, const Symbol& root, const ResolvedGenericBindingSource& source, size_t count, SmallVector<SemaClone::ParamBinding>& outBindings);
        void buildFunctionWhereInputs(Sema& sema, const SymbolFunction& function, FunctionWhereInputs& outInputs);
        void buildFunctionWhereInputs(Sema& sema, const SymbolFunction& function, const ResolvedGenericBindingSource& source, FunctionWhereInputs& outInputs);

        Result runGenericInstanceNode(Sema& sema, const Symbol& root, Symbol& instance);
        Result evalGenericConstraintNode(Sema& sema, const Symbol& root, AstNodeRef constraintRef, std::span<const SemaClone::ParamBinding> bindings, AstNodeRef& outEvalRef);
        Result evalGenericClonedNode(Sema& sema, const Symbol& root, AstNodeRef sourceRef, std::span<const SemaClone::ParamBinding> bindings, GenericEvalReadyKind readyKind, AstNodeRef& outClonedRef);
        Result instantiateGenericStructImpls(Sema& sema, const SymbolStruct& root, SymbolStruct& instance, std::span<const GenericParamDesc> params, std::span<const GenericResolvedArg> resolvedArgs);

        bool bindGenericTypeParam(Sema& sema, std::span<const GenericParamDesc> params, std::span<GenericResolvedArg> resolvedArgs, IdentifierRef idRef, AstNodeRef exprRef, uint32_t callArgIndex, TypeRef typeRef, CastFailure* outFailure, GenericDeductionMode mode);
        bool bindGenericValueParam(Sema& sema, std::span<const GenericParamDesc> params, std::span<GenericResolvedArg> resolvedArgs, IdentifierRef idRef, AstNodeRef exprRef, uint32_t callArgIndex, ConstantRef cstRef, TypeRef typeRef, CastFailure* outFailure, GenericDeductionMode mode);

        Result checkFunctionWhereConstraints(Sema& sema, bool& outSatisfied, const SymbolFunction& function, std::span<const SemaClone::ParamBinding> bindings, const WhereBindingText& bindingText, CastFailure* outFailure, SourceCodeRef errorCodeRef);
        Result validateGenericStructWhereConstraints(Sema& sema, const SymbolStruct& root, std::span<const GenericParamDesc> params, std::span<const GenericResolvedArg> resolvedArgs, SourceCodeRef errorCodeRef);
    }
}

SWC_END_NAMESPACE();
