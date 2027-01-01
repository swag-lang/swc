#global private
#global #[Swag.Safety(.Overflow, true)]

var output: u16

#[Swag.NoInline]
func increment(value: u16)
{
    output = value + 1
}

#[Swag.NoInline]
func add(value, amount: u16)
{
    output = value + amount
}

#[Swag.NoInline]
func subtract(value, amount: u16)
{
    output = value - amount
}

#test
{
    increment(Swag.U16.Max - 1)
    Swag.require(output == Swag.U16.Max)

    let caught = Swag.catchPanic(func() { increment(Swag.U16.Max) })
    Swag.require(caught.raised)
    Swag.require(output == Swag.U16.Max)

    add(32000, 30000)
    Swag.require(output == 62000)
    let variableCaught = Swag.catchPanic(func() { add(40000, 30000) })
    Swag.require(variableCaught.raised)
    Swag.require(output == 62000)

    subtract(62000, 30000)
    Swag.require(output == 32000)
    let borrowCaught = Swag.catchPanic(func() { subtract(10000, 30000) })
    Swag.require(borrowCaught.raised)
    Swag.require(output == 32000)
}
