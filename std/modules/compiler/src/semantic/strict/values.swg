#global internal
#global namespace Semantic

using Core

// Checks conditions on values, integers and effects.
struct ValueChecker
{
    program: maybe *const Program     // The one of the last function
}

impl ValueChecker
{
    // Adds to `findings` the mistakes of a function.
    mtd check(function: *const StrictFunction, findings: *Array!{StrictFinding})
        where .program keeps function
    {
        discard findings
        .program = function.program
    }
}
