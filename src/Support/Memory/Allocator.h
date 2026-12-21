#pragma once

SWC_BEGIN_NAMESPACE();

namespace Allocator
{
    void configure();

    // Returns the free pages the allocator still holds to the system. Worth a call after a
    // phase released a large working set, such as worker threads ending.
    void releaseUnused();
}

SWC_END_NAMESPACE();
