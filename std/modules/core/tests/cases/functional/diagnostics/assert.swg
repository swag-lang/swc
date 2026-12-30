#global #[Swag.StrictSafety]

private func fraction(divisor: s32)->s32
{
    return 1 / divisor
}

private func assertionMessage(divisor: s32)->string
{
    return fraction(divisor) == 1 ? "one" : "another value"
}

// This test is about the assertion itself, so its body writes 'Swag.assert' on purpose.
#[Swag.Safety(.Assert, true), Swag.Warning("sema_warn_assert_in_test", .Disable)]
#test
{
    var divisor = 0
    Swag.assert(divisor == 0, assertionMessage(divisor))
    #[Swag.Safety(.Assert, false)]
    {
        Swag.assert(fraction(divisor) == 0, assertionMessage(divisor))
        Swag.assert(false)
    }
}
