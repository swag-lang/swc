#pragma once
#include "Compiler/Sema/Core/Sema.h"
#include "Compiler/Sema/Helpers/SemaInline.h"

SWC_BEGIN_NAMESPACE();

namespace SemaInline
{
    // Visit inline chains from the innermost frame, skipping adjacent duplicate
    // payloads, until the visitor returns true.
    template<typename F>
    bool visitFramePayloads(const Sema& sema, F&& visit)
    {
        const SemaInlinePayload* previousPayload = nullptr;

        for (size_t i = sema.frames().size(); i > 0; --i)
        {
            const SemaInlinePayload* inlinePayload = sema.frames()[i - 1].currentInlinePayload();
            if (inlinePayload == previousPayload)
                continue;

            previousPayload = inlinePayload;

            for (; inlinePayload; inlinePayload = inlinePayload->parentInlinePayload)
            {
                if (visit(*inlinePayload))
                    return true;
            }
        }

        return false;
    }
}

SWC_END_NAMESPACE();
