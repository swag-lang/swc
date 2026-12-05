#pragma once
#include "Backend/Micro/MicroPassManager.h"
#include "Support/Core/Result.h"

SWC_BEGIN_NAMESPACE();

struct CallConv;

class MicroPrologEpilogSanitizePass final : public MicroPass
{
public:
    std::string_view name() const override { return "prolog-epilog-sanitize"; }
    Result           run(MicroPassContext& context) override;

    // The size an entry allocation of `frameSize` bytes keeps once no instruction addresses it:
    // the shadow space of the remaining callees plus the original call alignment, or nothing
    // for a leaf. False when anything but a stack-pointer adjustment names the stack pointer,
    // or when a callee expects another stack alignment. The caller validates the shape of the
    // adjustments themselves.
    static bool unaddressedFrameRetainedSize(const MicroPassContext& context, const CallConv& conv, uint64_t frameSize, uint64_t& outRetainedSize);
};

SWC_END_NAMESPACE();
