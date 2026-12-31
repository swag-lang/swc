#global #[Swag.StrictSafety]
#global #[Swag.Safety(Swag.SafetyWhat.Overflow, false)]
#global private

// Strict safety is static: the tests that the proof of a function that never panics reads do not stay in a program that
// asks for none, so that what runs is the choice of the configuration.

func calm()->s32
    where never panics => 0

// Without a clause, the body says what it does: the proof reads its tests, and the program keeps none.
func doubled(value: s32)->s32 => value + value

func asks()->bool => #safety(Swag.SafetyWhat.Overflow)

#test
{
    Swag.require(calm() == 0)
    Swag.require(doubled(Swag.S32.Max) == -2)
    Swag.require(not asks())
}
