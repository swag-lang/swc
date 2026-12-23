#pragma once
#include "Support/Core/RefTypes.h"
#include "Support/Core/SmallVector.h"
#include "Support/Thread/Job.h"

SWC_BEGIN_NAMESPACE();

class CodeGen;
class NodePayload;
class Sema;

class CodeGenJob : public Job
{
public:
    static constexpr auto K = JobKind::CodeGen;

    CodeGenJob(const TaskContext& ctx, Sema& sema, SymbolFunction& symbolFunc, AstNodeRef root);
    ~CodeGenJob() override;
    JobResult exec() override;

#if SWC_DEV_MODE
    Utf8 statsLabel() const override;
#endif

    Sema&       sema() { return *ownedSema_; }
    const Sema& sema() const { return *ownedSema_; }

    // Diagnostics walking the parked jobs need a Sema that a sleeping job gave back:
    // it is built again on demand. A finished job has none.
    Sema* trySema();

private:
    JobResult execImpl();
    void      initSema();

    JobResult waitLeafCalleesLowered(std::span<SymbolFunction* const> callees);

    std::unique_ptr<Sema>    ownedSema_;
    std::unique_ptr<CodeGen> codeGen_;

    SymbolFunction* symbolFunc_          = nullptr;
    NodePayload*    nodePayloadCtx_      = nullptr;
    AstNodeRef      root_                = AstNodeRef::invalid();
    bool            readsCalleeClobbers_ = false;
    bool            loweringStarted_     = false;
    bool            bodyEmitted_         = false;
    bool            finished_            = false;

    // The functions the lowered body calls directly, read while the job still owned it. An
    // optimized body is emitted once the leaf candidates among them are lowered (see
    // SymbolFunction::resolveCallClobbers).
    SmallVector<SymbolFunction*> directCallees_;
};

SWC_END_NAMESPACE();
