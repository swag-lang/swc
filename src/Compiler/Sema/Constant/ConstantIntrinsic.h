#pragma once
#include "Support/Core/RefTypes.h"
#include "Support/Core/Result.h"

SWC_BEGIN_NAMESPACE();

class Sema;
class SymbolFunction;
struct ResolvedCallArgument;
struct SemaNodeView;

namespace ConstantIntrinsic
{
    void   tryConstantFoldDataOf(Sema& sema, TypeRef resultTypeRef, const SemaNodeView& view);
    Result tryConstantFoldCallBeforeParameterCasts(Sema& sema, const SymbolFunction& selectedFn, std::span<AstNodeRef> args);
    Result tryConstantFoldCall(Sema& sema, SymbolFunction& selectedFn, std::span<AstNodeRef> args, std::span<const ResolvedCallArgument> resolvedArgs);
}

SWC_END_NAMESPACE();
