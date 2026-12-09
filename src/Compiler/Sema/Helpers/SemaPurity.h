#pragma once

SWC_BEGIN_NAMESPACE();

class Sema;
class SymbolFunction;
class TaskContext;

namespace SemaPurity
{
    void computePurityFlag(Sema& sema, SymbolFunction& sym);
    void computeReturnStorageFlag(Sema& sema, SymbolFunction& sym);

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
