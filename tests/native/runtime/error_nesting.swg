#global private

// Every level holds one error stack level of the context for as long as its 'catch' runs.
func nestedCatches(levels: u32)->u32 fail
{
    if levels == 0
    {
        return 0
    }
    return (catch nestedCatches(levels - 1) orelse 0) + 1
}

// Every level fails, so each one hands an error to the level that catches it.
func nestedFailures(levels: u32)->u32 fail
{
    if levels == 0
    {
        fail Swag.BaseError{"deepest"}
    }
    let below = catch nestedFailures(levels - 1) orelse 0
    if below == 0
    {
        fail Swag.BaseError{"failed below"}
    }
    return below
}

// The error stack grows with the nesting: deep recursion through 'catch' works and leaves the
// stack where it was.
#test
{
    let depth = Swag.getContext().errorIndex
    Swag.require((catch nestedCatches(300) orelse 0) == 300)
    Swag.require(Swag.getContext().errorIndex == depth)
}

// A failure at every level of a deep stack is caught by each level in turn.
#test
{
    let depth = Swag.getContext().errorIndex
    var errorOutcome: Swag.Error
    discard catch nestedFailures(100) into errorOutcome
    let error = errorOutcome.value()
    Swag.require(error != null)
    Swag.require(Swag.getContext().errorIndex == depth)
}

// Only the first levels of the error stack live in the context, which keeps it small.
// This bound includes the test-verdict and compiler-owned diagnostic callbacks.
#assert(#sizeof(Swag.Context) <= 3056)
