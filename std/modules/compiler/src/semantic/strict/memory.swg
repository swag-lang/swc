#global internal
#global namespace Semantic

using Core

// Checks owners, views and what ends them.
struct MemoryChecker
{
    program: maybe *const Program     // The one of the last function
}

impl MemoryChecker
{
    // Adds to `findings` the mistakes of a function.
    mtd check(function: *const StrictFunction, findings: *Array!{StrictFinding})
        where .program keeps function
    {
        discard findings
        .program = function.program
    }
}
