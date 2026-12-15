#pragma once
#include "Compiler/Sema/Type/TypeGen.h"

SWC_BEGIN_NAMESPACE();

class SymbolStruct;
class SymbolVariable;

namespace TypeGenInternal
{
    std::span<SymbolVariable* const> reflectedFields(SmallVector<SymbolVariable*>& filtered, const TaskContext& ctx, const SymbolStruct& owner);
    TypeRef                          pointerLayoutDepTypeRef(const TypeManager& typeMgr, const TypeInfo& type);
}

SWC_END_NAMESPACE();
