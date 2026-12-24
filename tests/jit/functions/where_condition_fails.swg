#global private

// The call stops the program when the condition of a function does not hold, whatever its checks are.

func ratio(value, by: u32)->u32
    where by != 0 => value / by

func onlySmall(value: u32)->u32
    where value < 8 and value != 3 => value

#[Swag.Safety(.All, false)]
func callsWithZero()->u32
{
    var by = 0_u32
    return ratio(1, by)
}

#[Swag.NoInline]
func callsWith(value: u32)
{
    discard onlySmall(value)
}

#[Swag.NoInline]
func proves(value: u32)
{
    Swag.prove(value < 3)
}

#test
{
    let byZero = Swag.catchPanic(func() { discard callsWithZero() })
    Swag.require(byZero.raised and byZero.message() == "'ratio' needs 'by != 0'")

    let bySecond = Swag.catchPanic(func() { callsWith(3) })
    Swag.require(bySecond.raised and bySecond.message() == "'onlySmall' needs 'value < 8 and value != 3'")
    Swag.require(Swag.catchPanic(func() { callsWith(8) }).raised)
    Swag.require(not Swag.catchPanic(func() { callsWith(2) }).raised)

    let step = Swag.catchPanic(func() { proves(3) })
    Swag.require(step.raised and step.message() == "value < 3")
    Swag.require(not Swag.catchPanic(func() { proves(2) }).raised)
}
