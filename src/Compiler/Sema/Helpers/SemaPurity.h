#pragma once
#include "Compiler/Lexer/SourceCodeRange.h"
#include "Support/Core/Result.h"

SWC_BEGIN_NAMESPACE();

class Sema;
class SymbolFunction;
class TaskContext;

namespace SemaPurity
{
    void computePurityFlag(Sema& sema, SymbolFunction& sym);

    // Whether a call to 'root' is pure: its body and every function it reaches are locally pure
    // ('SymbolFunction::isPure'). The facts of a body are final once it is analyzed, so this
    // waits for the functions it reaches (an optional wait, released at quiescence, which sets
    // 'outReleased' and leaves the answer unknown) instead of reading whichever are finished.
    Result waitCallPurity(Sema& sema, SymbolFunction& root, const SourceCodeRef& codeRef, bool& outPure, bool& outReleased);
    void   computeReturnStorageFlag(Sema& sema, SymbolFunction& sym);

    // Records whether the body of a function writes memory its caller can see
    // ('SymbolFunction::writesNothingVisible'), and closes the record over callees once the
    // module has drained: a candidate stays unproven for codegen until then.
    void computeWriteSummary(Sema& sema, SymbolFunction& sym);
    void finalizeWriteSummaries(TaskContext& ctx);

    // Records the by-value parameters the body reads only before it can write memory a caller can
    // see ('SymbolFunction::readsParamBeforeWrites').
    void computeEarlyReadParams(Sema& sema, SymbolFunction& sym);
}

SWC_END_NAMESPACE();
