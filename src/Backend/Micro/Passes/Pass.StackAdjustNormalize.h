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
    };

    // A call below the frame depth can still take the function-wide frame when its
    // own reservation is only shadow space and alignment padding: the callee then
    // reads nothing at its entry stack pointer, and the move keeps the alignment.
    struct CallDepth
    {
        uint64_t depth            = 0;
        bool     paddingOnlyFrame = false;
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
