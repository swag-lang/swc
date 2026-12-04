#pragma once
#include "Compiler/Sema/Core/Sema.h"

SWC_BEGIN_NAMESPACE();

namespace SemaDeclHelpers
{
    template<typename T>
    inline Sema* tryCreateForSymbol(Sema& sema, const T& symbol, std::unique_ptr<Sema>& ownedSema)
    {
        const NodePayload* declPayloadContext = nullptr;
        if constexpr (requires { symbol.declNodePayloadContext(); })
            declPayloadContext = symbol.declNodePayloadContext();

        return sema.tryCreateDeclSema(ownedSema, symbol.srcViewRef(), symbol.decl(), symbol.declNodeRef(), declPayloadContext);
    }
}

SWC_END_NAMESPACE();
