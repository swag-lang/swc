#pragma once
#include "Compiler/Lexer/SourceCodeRange.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Support/Core/RefTypes.h"
#include "Support/Thread/Job.h"

SWC_BEGIN_NAMESPACE();

class SymbolImpl;
class SymbolNamespace;

class SemaJob : public Job
{
    // Separate ownership lets completed jobs release their semantic state
    // while the compiler retains the job until module teardown.
    std::unique_ptr<Sema> sema_;
    SymbolNamespace*      moduleNamespace_          = nullptr;
    SymbolFunction*       lazyFunction_             = nullptr;
    const SymbolImpl*     memberDeclarationImpl_    = nullptr;
    bool                  enqueueFullPassAfterDecl_ = false;
    // Where the walk stood when it returned an error, kept after the Sema is released.
    SourceCodeRange failureRange_;

#if SWC_DEV_MODE
    // Survives the release of the Sema, for scheduler statistics.
    const SourceFile* file_ = nullptr;
#endif

    void recordFailure();
    void releaseMemberDeclaration(JobResult result);

public:
    static constexpr auto K = JobKind::Sema;

    SemaJob(const TaskContext& ctx, NodePayload& nodePayloadContext, bool declPass);
    SemaJob(const TaskContext& ctx, NodePayload& nodePayloadContext, bool declPass, bool enqueueFullPassAfterDecl);
    SemaJob(const TaskContext& ctx, Sema& parentSema, AstNodeRef root);
    SemaJob(const TaskContext& ctx, Sema& parentSema, NodePayload& nodePayloadContext, AstNodeRef root);

    // Analyzes the deferred body of 'function' for a consumer that reached it without a caller
    // analysis to complete it, such as native code generation.
    SemaJob(const TaskContext& ctx, NodePayload& nodePayloadContext, SymbolFunction& function);

    // Keeps the members of 'symImpl' pending until this job has registered its declaration.
    void trackMemberDeclaration(const SymbolImpl& symImpl);

    JobResult exec() override;
    void      describeSilentFailure(Diagnostic& diag) const override;

#if SWC_DEV_MODE
    Utf8 statsLabel() const override;
#endif

    Sema&       sema() { return *sema_; }
    const Sema& sema() const { return *sema_; }

    // Null once the job has finished and released its Sema.
    Sema*       trySema() { return sema_.get(); }
    const Sema* trySema() const { return sema_.get(); }
};

SWC_END_NAMESPACE();
