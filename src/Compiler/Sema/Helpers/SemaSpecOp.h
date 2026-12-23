#pragma once
#include "Compiler/Parser/Ast/AstNode.h"
#include "Compiler/Sema/Ast/Sema.Index.h"
#include "Compiler/Sema/Helpers/SemaSpecOpKind.h"
#include "Support/Core/RefTypes.h"
#include "Support/Core/Result.h"
#include "Support/Core/SmallVector.h"

SWC_BEGIN_NAMESPACE();

class Sema;
class Diagnostic;
class Symbol;
class SymbolFunction;
class SymbolStruct;
class TaskContext;
struct SourceCodeRef;
struct AstAssignStmt;
struct AstBinaryExpr;
struct AstIndexExpr;
struct AstIndexListExpr;
struct AstRelationalExpr;
struct AstUnaryExpr;
struct AstForeachStmt;
struct SemaNodeView;

struct AssignSpecOpPayload
{
    SymbolFunction* calledFn = nullptr;
};

struct VarInitSpecOpPayload
{
    SymbolFunction* calledFn = nullptr;
};

struct CountOfSpecOpPayload
{
    SymbolFunction* calledFn = nullptr;
};

struct DataOfSpecOpPayload
{
    SymbolFunction* calledFn = nullptr;
};

struct RelationalSpecOpPayload
{
    SymbolFunction* calledFn = nullptr;
    bool            reversed = false;

    // Keep the relation node's semantic type; use the inline substitute only in codegen.
    AstNodeRef inlineSubstituteRef = AstNodeRef::invalid();
};

struct UnarySpecOpPayload
{
    SymbolFunction* calledFn = nullptr;
};

struct BinarySpecOpPayload
{
    SymbolFunction* calledFn = nullptr;
};

struct DeferredIndexAssignSpecOpPayload : IndexSpecOpPayloadBase
{
    DeferredIndexAssignSpecOpPayload()
    {
        kind = IndexSpecOpPayloadKind::DeferredAssign;
    }
};

// Mirrors 'Swag.Operator' in bin/runtime/attributes.swg. The numeric values are the contract
// between the compiler and the runtime enum: keep both lists in the same order.
enum class SpecOperator : int32_t
{
    Add,
    Sub,
    Mul,
    Div,
    Mod,

    BitAnd,
    BitOr,
    BitXor,
    Shl,
    Shr,

    Not,
    Pos,
    Neg,
    BitNot,

    AddAssign,
    SubAssign,
    MulAssign,
    DivAssign,
    ModAssign,

    BitAndAssign,
    BitOrAssign,
    BitXorAssign,
    ShlAssign,
    ShrAssign,
};

namespace SemaSpecOp
{
    std::string_view specOpFunctionName(SpecOpKind kind);
    std::string_view generatedLifecycleWrapperName(SpecOpKind kind);
    std::string_view generatedInitWrapperName();
    std::string_view generatedSelfTypeName();
    bool             isGeneratedLifecycleWrapperName(std::string_view name);

    SpecOpKind computeSymbolKind(const Sema& sema, const SymbolFunction& sym);
    void       addMissingDeclarationHelp(Sema& sema, Diagnostic& diag, const SymbolStruct& ownerStruct, SpecOpKind kind);

    bool typeHasLifecycle(TaskContext& ctx, TypeRef typeRef, SpecOpKind kind);
    // The generated wrapper that code calls instead of expanding the lifecycle of a struct in
    // place, or null when the expansion is no larger than the call it replaces.
    const SymbolFunction* sharedLifecycleWrapper(const TaskContext& ctx, const SymbolStruct& ownerStruct, SpecOpKind kind);

    Result addLifecycleCallDependencies(Sema& sema, TypeRef typeRef, SpecOpKind kind);
    Result addImplicitLifecycleCallDependencies(Sema& sema, const SymbolFunction& function);
    Result addValueTransferCallDependencies(Sema& sema, AstNodeRef sourceRef, TypeRef destinationTypeRef, AstModifierFlags modifiers, bool destinationBindsReference);
    Result addDefaultInitCallDependencies(Sema& sema, TypeRef typeRef);

    bool   isOwnerStructType(TaskContext& ctx, const SymbolStruct& owner, TypeRef typeRef);
    Result typeCompareNeedsContentHelper(Sema& sema, bool& outResult, TypeRef typeRef);

    Result ensureGeneratedOperators(Sema& sema, SymbolStruct& ownerStruct);
    Result ensureGeneratedEquality(Sema& sema, SymbolStruct& ownerStruct);
    Result ensureGeneratedLifecycleFunctions(Sema& sema, SymbolStruct& ownerStruct);

    Result validateSymbol(Sema& sema, SymbolFunction& sym);
    Result registerSymbol(Sema& sema, SymbolFunction& sym);

    Result collectSetCandidates(Sema& sema, const SymbolStruct& ownerStruct, const SourceCodeRef& codeRef, AstNodeRef valueRef, SmallVector<Symbol*>& outCandidates);
    Result resolveAssignLambdaBindingType(Sema& sema, const AstAssignStmt& node, const SemaNodeView& leftView, TypeRef& outBindingTypeRef);

    Result canResolveVisit(Sema& sema, const AstForeachStmt& node, bool& outMatched);

    Result tryResolveVarInitSet(Sema& sema, AstNodeRef receiverRef, AstNodeRef valueRef, bool& outHandled);

    Result tryResolveCountOf(Sema& sema, AstNodeRef exprRef, SymbolFunction*& outCalledFn, bool& outHandled);
    Result tryResolveDataOf(Sema& sema, AstNodeRef exprRef, SymbolFunction*& outCalledFn, bool& outHandled);

    Result tryResolveVisit(Sema& sema, const AstForeachStmt& node, SymbolFunction*& outCalledFn, bool& outHandled);

    Result tryResolveSlice(Sema& sema, const AstIndexExpr& node, const SemaNodeView& indexedView, bool& outHandled);
    Result tryResolveIndex(Sema& sema, const AstIndexExpr& node, const SemaNodeView& indexedView, bool& outHandled);
    Result tryResolveIndex(Sema& sema, const AstIndexListExpr& node, const SemaNodeView& indexedView, bool& outHandled);

    Result tryResolveIndexAssign(Sema& sema, const AstAssignStmt& node, bool& outHandled);
    Result tryResolveAssign(Sema& sema, const AstAssignStmt& node, const SemaNodeView& leftView, bool& outHandled);

    Result tryResolveBinary(Sema& sema, const AstBinaryExpr& node, const SemaNodeView& leftView, const SemaNodeView& rightView, bool& outHandled);
    Result tryResolveRelational(Sema& sema, const AstRelationalExpr& node, const SemaNodeView& leftView, const SemaNodeView& rightView, bool& outHandled);
    Result tryResolveUnary(Sema& sema, const AstUnaryExpr& node, const SemaNodeView& operandView, bool& outHandled);
}

SWC_END_NAMESPACE();
