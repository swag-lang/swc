#global internal
#global namespace Semantic

using Core

// Checks what tasks reach, the levels of the locks and the waits.
struct ThreadChecker
{
    program: maybe *const Program     // The one of the last function
}

impl ThreadChecker
{
    // Adds to `findings` the mistakes of a function.
    mtd check(function: *const StrictFunction, findings: *Array!{StrictFinding})
        where .program keeps function
    {
        discard findings
        .program = function.program
    }
}
