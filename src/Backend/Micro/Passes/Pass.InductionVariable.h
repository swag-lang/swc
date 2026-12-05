#pragma once
#include "Backend/Micro/MicroPass.h"
#include "Support/Core/Result.h"

SWC_BEGIN_NAMESPACE();

// Pre-RA strength reduction of the products of a loop counter.
//
// A counted loop that addresses its rows as `base + row * stride` multiplies on
// every trip: the lowering is a copy of the counter followed by the multiply.
// The product is an affine function of the counter, so it is carried instead
// of recomputed: an accumulator starts in the preheader at the product's
// value on entry and advances by `stride * step` wherever the counter
// advances, and the multiply becomes a copy of the accumulator. This is the
// operator strength reduction of Cocke and Kennedy, the part of LLVM's loop
// strength reduction that pays on x86, where a multiply is three cycles on the
// address path and an add is one.
//
// A counter is a virtual register with exactly one definition inside the loop,
// an addition or subtraction of an immediate. A stride is a register no
// instruction of the loop defines, or an immediate. Everything else keeps its
// multiply.
//
// The late instance runs once on the converged IR, after loop load forwarding
// has matched the lanes of adjacent elements through their index form. It
// carries only the addresses `&[base + i * scale + disp]` whose scale no x86
// address encodes (anything but 1, 2, 4 and 8), which legalization would
// otherwise split into a lea of the scaled index and a lea of the address on
// every trip. One pointer `base + i * scale` per base and scale stands for all
// their displacements, even when the counter stays live for its other readers.
class MicroInductionVariablePass final : public MicroPass
{
public:
    MicroInductionVariablePass() = default;

    explicit MicroInductionVariablePass(bool late) :
        late_(late)
    {
    }

    std::string_view name() const override { return late_ ? "iv-reduce-late" : "iv-reduce"; }
    Result           run(MicroPassContext& context) override;

private:
    bool late_ = false;
};

SWC_END_NAMESPACE();
