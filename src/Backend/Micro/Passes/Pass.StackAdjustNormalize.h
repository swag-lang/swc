#pragma once
#include "Backend/Micro/MicroPassManager.h"
#include "Support/Core/RefTypes.h"
#include "Support/Core/Result.h"

SWC_BEGIN_NAMESPACE();

class MicroStackAdjustNormalizePass final : public MicroPass
{
public:
    struct InstructionDepth
    {
        MicroInstrRef instRef;
        uint64_t      depth = 0;

        // Bytes at the stack pointer that belong to the outgoing area of a call which takes
        // the function-wide frame. They move to the bottom of that frame with the call.
        uint64_t callFrameSize = 0;
    };

    // A call below the frame depth can still take the function-wide frame when its
    // outgoing area moves with it: either the area holds only shadow space and alignment
    // padding, or every access to it sits in the straight line that reserves and
    // releases it.
    struct CallDepth
    {
        uint64_t depth   = 0;
        bool     movable = false;
    };

    struct AnalyzeResult
    {
        std::vector<InstructionDepth> instructionDepths;
        std::vector<MicroInstrRef>    stackAdjustRefs;
        std::vector<CallDepth>        callDepths;
        uint64_t                      frameSize = 0;
    };

    std::string_view name() const override { return "stack-adjust-normalize"; }
    Result           run(MicroPassContext& context) override;

private:
    AnalyzeResult analysisResult_;
};

SWC_END_NAMESPACE();
