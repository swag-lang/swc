#global private

var LogicalProbe: s64 = 0

func logicalProbeTrue()->bool
{
    LogicalProbe += 1
    return true
}

// A constant left operand that decides the result never evaluates the right operand, so the
// expression is constant whatever the right operand is.
const AlwaysFalse = false and logicalProbeTrue()
const AlwaysTrue  = true or logicalProbeTrue()

#assert(not AlwaysFalse)
#assert(AlwaysTrue)

#test
{
    LogicalProbe = 0
    Swag.require(not (false and logicalProbeTrue()))
    Swag.require(true or logicalProbeTrue())
    Swag.require(LogicalProbe == 0)

    // A constant left operand that does not decide the result still evaluates the right one.
    Swag.require(true and logicalProbeTrue())
    Swag.require(false or logicalProbeTrue())
    Swag.require(LogicalProbe == 2)

    var runtime = true
    Swag.require(not (false and runtime))
    Swag.require(true or runtime)
    Swag.require(not (runtime and false))
}
