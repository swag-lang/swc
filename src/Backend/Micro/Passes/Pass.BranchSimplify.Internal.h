#pragma once

SWC_BEGIN_NAMESPACE();

struct MicroPassContext;

namespace BranchSimplify
{
    bool convertFloatStoreTriangles(MicroPassContext& context);
}

SWC_END_NAMESPACE();
