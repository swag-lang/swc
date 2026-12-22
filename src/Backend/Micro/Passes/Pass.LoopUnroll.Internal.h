#pragma once

SWC_BEGIN_NAMESPACE();

struct MicroPassContext;

namespace LoopUnroll
{
    // The smallest or largest 32-bit element and its index, eight lanes at a time. `start` is what
    // the counter holds on entry; no instruction of the loop carries a relocation.
    bool vectorizeExtremumIndex(MicroPassContext& context, const std::vector<MicroInstrRef>& order, uint32_t header, uint32_t jump, uint64_t start);
}

SWC_END_NAMESPACE();
