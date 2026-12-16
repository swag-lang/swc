#pragma once
#include "Compiler/Lexer/SourceCodeRange.h"
#include "Support/Core/RefTypes.h"

SWC_BEGIN_NAMESPACE();

class Symbol;
class SymbolFunction;
class SymbolMap;

enum class TaskStateKind : uint8_t
{
    None,
    RunJit,
    SemaParsing,
    CodeGenParsing,
    SemaWaitIdentifier,
    SemaWaitCompilerDefined,
    SemaWaitImplRegistrations,
    SemaWaitSymDeclared,
    SemaWaitSymTyped,
    SemaWaitSymConstraintsResolved,
    SemaWaitSymSemaCompleted,
    SemaWaitSymCodeGenPreSolved,
    SemaWaitSymCodeGenCompleted,
    SemaWaitSymJitPrepared,
    SemaWaitSymJitPatched,
    SemaWaitSymJitCompleted,
    SemaWaitTypeCompleted,
    SemaWaitTypeInfoGeneration,
    SemaWaitMainThreadRunJit,
};

struct TaskState
{
    const SymbolFunction* runJitFunction           = nullptr;
    const SymbolFunction* codeGenFunction          = nullptr;
    const SymbolFunction* weakJitRelocationBlocker = nullptr;
    const Symbol*         symbol                   = nullptr;
    const Symbol*         waiterSymbol             = nullptr;
    AstNodeRef            nodeRef                  = AstNodeRef::invalid();
    SourceCodeRef         codeRef                  = SourceCodeRef::invalid();
    IdentifierRef         idRef                    = IdentifierRef::invalid();
    TaskStateKind         kind                     = TaskStateKind::None;
    bool                  jitEmissionError         = false;

    // The wait only gates an optional optimization. The scheduler releases it at quiescence
    // instead of reporting a cycle, so the outcome never depends on which job finishes first.
    bool optionalWait = false;

    // Scope an unresolved `.member` was looked up in, when the identifier wait comes from
    // auto-scope resolution. It survives the pause so a stalled wait can still name the type
    // and list what it does offer, instead of degrading to a bare unknown-symbol report.
    TypeRef autoScopeTypeRef = TypeRef::invalid();

    // A type-info waiter observes the exact owner generation that blocked it.
    // The source lives with the compiler's metadata storage, beyond its jobs.
    std::atomic<uint64_t>* typeInfoOwner      = nullptr;
    uint64_t               typeInfoGeneration = 0;

    // Scope a qualified 'Scope.member' lookup waited on, so a stalled wait can still name that
    // scope and the closest name it offers.
    const SymbolMap* memberScope = nullptr;

    static const char* kindName(TaskStateKind kind);
    bool               hasPauseReason() const;
    bool               canPause() const;
    void               setNone();
    void               setRunJit(const SymbolFunction* function, AstNodeRef currentNodeRef, const SourceCodeRef& currentCodeRef);
    void               setSemaParsing(AstNodeRef currentNodeRef, const SourceCodeRef& currentCodeRef);
    void               setCodeGenParsing(const SymbolFunction* function, AstNodeRef currentNodeRef, const SourceCodeRef& currentCodeRef);
    void               setSemaWaitMainThreadRunJit(const SymbolFunction* function, AstNodeRef currentNodeRef, const SourceCodeRef& currentCodeRef);

private:
    // The fields every active state rewrites: its location, and no wait target.
    void resetActiveLocation(AstNodeRef currentNodeRef, const SourceCodeRef& currentCodeRef);
};

#if !SWC_HAS_REF_DEBUG_INFO
static_assert(sizeof(void*) != 8 || sizeof(TaskState) == 88);
#endif

SWC_END_NAMESPACE();
