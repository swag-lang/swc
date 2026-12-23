#pragma once
#include "Backend/Micro/MicroPass.h"
#include "Support/Core/Result.h"

SWC_BEGIN_NAMESPACE();

// One copy of the code that several paths run before they meet.
//
// Every failure exit of a function drops the locals alive at that point, and the
// exits of one scope end with the same calls on the same objects. Lowering writes
// them out at each exit. This keeps one of those runs and sends the other paths to
// the first instruction they share with it.
//
// A path that already left its run through a jump pays nothing for the merge. The
// only cases that execute one more jump - a run closed by a return, and a run whose
// shared part is itself shared further on - are limited to runs that hold a call
// and, for the second one, to code outside loops.
//
// The pass compares final machine operations, so it runs after the prologue and
// epilogue have settled. Code compiled with debug records keeps every copy, because
// each one has source lines of its own.
class MicroTailMergePass final : public MicroPass
{
public:
    std::string_view name() const override { return "tail-merge"; }
    Result           run(MicroPassContext& context) override;
};

SWC_END_NAMESPACE();
