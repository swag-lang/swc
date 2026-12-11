#pragma once

#include "Main/TaskContext.h"
#include "Support/Core/KindCast.h"
#include "Support/Core/Result.h"
#include "Support/Report/Assert.h"

SWC_BEGIN_NAMESPACE();

class JobManager;
class Diagnostic;
class Job;
class CompilerContext;

using JobClientId = uint32_t;

enum class JobKind
{
    Invalid,
    Format,
    Parser,
    Sema,
    CodeGen,
    JitPatch,
    JitExec,
    CompilerMessage,
    NativeArtifact,
    NativeObj,
    NativeLinkPrepare,
    NativeLink,
    ModuleApiExport,
};

enum class JobPriority : std::uint8_t
{
    High   = 0,
    Normal = 1,
    Low    = 2
};

enum class JobResult : std::uint8_t
{
    Done,
    Error,
    Sleep
};

// Identifies the exact dependency a sleeping job is waiting on, so that the producer
// satisfying that dependency can wake only the relevant jobs (instead of waking all).
// A null target means "not keyable": the producer uses its completion alias or the barrier wakeAll.
struct WaitKey
{
    const void*   target = nullptr;
    TaskStateKind kind   = TaskStateKind::None;

    bool operator==(const WaitKey&) const = default;
    bool valid() const { return target != nullptr; }

    // Name dependencies use the identifier index plus one as a non-null target.
    // Indices are local to a compiler, so shared pools can wake a job for another
    // module; it must recheck the dependency before sleeping again.
    static WaitKey name(IdentifierRef idRef, TaskStateKind kind) { return {reinterpret_cast<const void*>(static_cast<uintptr_t>(idRef.get()) + 1), kind}; }
};

struct WaitKeyHash
{
    std::size_t operator()(const WaitKey& k) const noexcept
    {
        const std::size_t h1 = std::hash<const void*>{}(k.target);
        const std::size_t h2 = static_cast<std::size_t>(k.kind);
        return h1 ^ (h2 * 0x9E3779B97F4A7C15ull);
    }
};

struct JobRecord
{
    Job*        job      = nullptr;
    uint32_t    index    = 0;
    JobClientId clientId = 0;

    enum class State : uint8_t
    {
        Ready,   // queued to run
        Running, // currently executing
        Waiting, // sleeping / not runnable
        Done     // completed
    };

    JobPriority priority = JobPriority::Normal;
    State       state{State::Ready};
    bool        registered = false;
#if SWC_DEV_MODE
    // Moved back by a barrier wakeAll and not parked since; scheduler statistics only.
    bool wokenByBarrier = false;
    // The wait the barrier moved it out of, so a re-park can be charged to that wait.
    TaskStateKind barrierWakeKind = TaskStateKind::None;
#endif

    // Dependency registration while Waiting (only set when registered in the wait registry).
    WaitKey waitKey{};

    // Intrusive wait indexes, mutated only under the owning manager's mutex.
    JobRecord* clientWaitPrevious = nullptr;
    JobRecord* clientWaitNext     = nullptr;
    JobRecord* keyWaitPrevious    = nullptr;
    JobRecord* keyWaitNext        = nullptr;
};

class Job
{
public:
    explicit Job(const TaskContext& ctx, JobKind kind) :
        ctx_(ctx),
        kind_(kind)
    {
    }

    virtual ~Job() = default;

    virtual JobResult exec() = 0;
    // Adds where the job stopped to the report of an error it returned without a diagnostic.
    virtual void describeSilentFailure(Diagnostic&) const {}
#if SWC_DEV_MODE
    // Names what a long-running job worked on in scheduler statistics.
    virtual Utf8 statsLabel() const { return {}; }
#endif

    TaskContext&       ctx() { return ctx_; }
    const TaskContext& ctx() const { return ctx_; }
    JobManager*        owner() const { return owner_; }
    JobKind            kind() const { return kind_; }
    void               setOwner(JobManager* owner) { owner_ = owner; }
    JobRecord*         rec() const { return rec_; }
    void               setRec(JobRecord* rec) { rec_ = rec; }
    JobPriority        priority() const { return rec_ ? rec_->priority : JobPriority::Normal; }
    JobClientId        clientId() const { return rec_ ? rec_->clientId : 0; }

    static JobResult   toJobResult(const TaskContext& ctx, Result result);
    static const char* kindName(JobKind kind);

    template<typename T>
    const T* cast() const
    {
        SWC_ASSERT(kind_ == T::K);
        return static_cast<const T*>(this);
    }

    template<typename T>
    T* cast()
    {
        SWC_ASSERT(kind_ == T::K);
        return static_cast<T*>(this);
    }

    template<typename T>
    const T* safeCast() const
    {
        return KindCast::safeCast<T>(this, kind_);
    }

    template<typename T>
    T* safeCast()
    {
        return KindCast::safeCast<T>(this, kind_);
    }

private:
    TaskContext ctx_;
    JobKind     kind_ = JobKind::Invalid;

    JobManager* owner_ = nullptr; // Manager currently owning this job, if any.
    JobRecord*  rec_   = nullptr; // Pooled scheduler state for the current manager run.
};

SWC_END_NAMESPACE();
