#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

using Core

// Checks conditions on values, integers and effects.
struct ValueChecker
{
    private effects: EffectReader
}

impl ValueChecker
{
    // Adds to `findings` the mistakes of a function.
    mtd check(function: *const StrictFunction, findings: *Array!{StrictFinding})
        where ends findings
    {
        .effects.check(function, findings)
        checkHiddenEnds(function, findings)
    }
}
