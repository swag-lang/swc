#include "pch.h"
#include "Compiler/Sema/Core/SemaJob.h"
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Symbol/Symbol.Impl.h"
#include "Compiler/Sema/Symbol/Symbol.Struct.h"
#include "Compiler/SourceFile.h"
#include "Main/CompilerInstance.h"
#include "Main/Global.h"
#include "Support/Report/Diagnostic.h"
#include "Support/Thread/JobManager.h"

SWC_BEGIN_NAMESPACE();

SemaJob::SemaJob(const TaskContext& ctx, NodePayload& nodePayloadContext, const bool declPass) :
    SemaJob(ctx, nodePayloadContext, declPass, false)
{
}

SemaJob::SemaJob(const TaskContext& ctx, NodePayload& nodePayloadContext, const bool declPass, const bool enqueueFullPassAfterDecl) :
    Job(ctx, JobKind::Sema),
    sema_(std::make_unique<Sema>(Job::ctx(), nodePayloadContext, declPass)),
    enqueueFullPassAfterDecl_(enqueueFullPassAfterDecl)
{
}

SemaJob::SemaJob(const TaskContext& ctx, Sema& parentSema, AstNodeRef root) :
    Job(ctx, JobKind::Sema),
    sema_(std::make_unique<Sema>(Job::ctx(), parentSema, root))
{
}

SemaJob::SemaJob(const TaskContext& ctx, Sema& parentSema, NodePayload& nodePayloadContext, AstNodeRef root) :
    Job(ctx, JobKind::Sema),
    sema_(std::make_unique<Sema>(Job::ctx(), parentSema, nodePayloadContext, root))
{
}

SemaJob::SemaJob(const TaskContext& ctx, NodePayload& nodePayloadContext, SymbolFunction& function) :
    Job(ctx, JobKind::Sema),
    sema_(std::make_unique<Sema>(Job::ctx(), nodePayloadContext, false)),
    lazyFunction_(&function)
{
}

#if SWC_DEV_MODE
Utf8 SemaJob::statsLabel() const
{
    return file_ ? Utf8{file_->path().filename().string()} : Utf8{};
}
#endif

void SemaJob::recordFailure()
{
    const AstVisit& visit = sema_->visit();
    if (!visit.hasCurrentNode() || visit.currentNodeRef().isInvalid())
        return;
    failureRange_ = sema_->node(visit.currentNodeRef()).codeRange(ctx());
}

void SemaJob::describeSilentFailure(Diagnostic& diag) const
{
    if (failureRange_.srcView)
        diag.last().addSpan(failureRange_);
}

void SemaJob::trackMemberDeclaration(const SymbolImpl& symImpl)
{
    SWC_ASSERT(!memberDeclarationImpl_);
    memberDeclarationImpl_ = &symImpl;
    symImpl.beginMemberDeclaration();
}

// The rest of the declaration can depend on the lookup that waits, so a registered symbol is
// enough. A declaration without a symbol, such as a condition, has queued its own by its end.
void SemaJob::releaseMemberDeclaration(const JobResult result)
{
    if (!memberDeclarationImpl_)
        return;
    if (result == JobResult::Sleep && !sema_->viewSymbol(sema_->visit().root()).hasSymbol())
        return;

    const SymbolImpl& symImpl = *memberDeclarationImpl_;
    const bool        isLast  = memberDeclarationImpl_->endMemberDeclaration();
    memberDeclarationImpl_    = nullptr;
    if (!isLast)
        return;

    CompilerInstance& compiler = sema_->compiler();
    compiler.notifyAlive();
    compiler.global().jobMgr().wake(WaitKey::name(symImpl.symStruct()->idRef(), TaskStateKind::SemaWaitImplRegistrations));
}

JobResult SemaJob::exec()
{
#if SWC_DEV_MODE
    file_ = sema_->file();
#endif

    if (lazyFunction_)
    {
        // A paused body keeps its walk on the function; the next run adopts it.
        const JobResult result = Job::toJobResult(ctx(), sema_->completeLazyFunction(*lazyFunction_));
        if (result == JobResult::Error)
            recordFailure();
        if (result != JobResult::Sleep)
            sema_.reset();
        return result;
    }

    const JobResult result = sema_->exec();
    releaseMemberDeclaration(result);
    if (result == JobResult::Sleep)
        return result;
    if (result == JobResult::Error)
        recordFailure();

    if (result == JobResult::Done && enqueueFullPassAfterDecl_ && sema_->isDeclPass())
    {
        auto* fullPassJob = sema_->compiler().makeJob<SemaJob>(ctx(), sema_->nodePayloadContext(), false);
        sema_->compiler().global().jobMgr().enqueue(*fullPassJob, JobPriority::Normal, sema_->compiler().jobClientId());
        sema_->compiler().notifyAlive();
    }

    // The compiler retains completed jobs until module teardown. Release the
    // walk state now: frames, scopes, escape maps, and the visit stack.
    sema_.reset();

    return result;
}

SWC_END_NAMESPACE();
