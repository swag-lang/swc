#global private

// A zero bound to an inlined parameter is a run-time divisor, as it is for the call the body
// replaces: the body's own check runs first and the program stays well-typed.
#[Swag.Inline]
func inlineCheckedRatio(value, divisor: f32)->f32
{
    Swag.assert(divisor > 0)
    return value / divisor
}

#[Swag.Inline]
func inlineIntegerQuotient(value, divisor: s32)->s32 => value / divisor

#test
{
    Swag.require(inlineCheckedRatio(6, 3) == 2)
    let zeroDivisor = Swag.catchPanic(func||() { discard inlineCheckedRatio(1, 0) })
    Swag.require(zeroDivisor.raised)

    Swag.require(inlineIntegerQuotient(7, 2) == 3)
}
