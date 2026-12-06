#pragma once
#include "Backend/Micro/MicroPass.h"
#include "Support/Core/Result.h"
#include <set>

SWC_BEGIN_NAMESPACE();

// Pre-RA full unrolling of small counted loops.
// A bottom-tested loop whose counter starts at a constant, steps by a
// constant, and exits on a compare against a constant runs a knowable number
// of times; when that number and the body are both small, the copies replace
// the loop and the counter becomes a per-copy constant. The pre-RA
// optimization loop then folds the constant through address modes and
// extensions, which is where the real win lives: a four-element intersection
// kernel turns into straight-line code with direct displacements.
class MicroLoopUnrollPass final : public MicroPass
{
public:
    MicroLoopUnrollPass() = default;
    // The vectorize-phase instance only looks for loops to vectorize, on the converged body.
    explicit MicroLoopUnrollPass(const bool vectorizeOnly) :
        vectorizeOnly_(vectorizeOnly)
    {
    }

    std::string_view name() const override { return vectorizeOnly_ ? "loop-vectorize" : "loop-unroll"; }
    Result           run(MicroPassContext& context) override;

private:
    bool vectorizeOnly_ = false;
    // Headers of the loops this pass vectorized in the function at hand.
    std::set<uint64_t> vectorizedHeaders_;
};

SWC_END_NAMESPACE();
