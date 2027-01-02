#global private
#global #[Swag.Safety(.Overflow, true)]

var output: u8

#[Swag.NoInline]
func increment(value: u8)
{
    output = value + 1
}

#[Swag.NoInline]
func add(value, amount: u8)
{
    output = value + amount
}

#[Swag.NoInline]
func subtract(value, amount: u8)
{
    output = value - amount
}

#test
{
    increment(Swag.U8.Max - 1)
    Swag.require(output == Swag.U8.Max)
    let caught = Swag.catchPanic(func() { increment(Swag.U8.Max) })
    Swag.require(caught.raised and output == Swag.U8.Max)

    add(120, 100)
    Swag.require(output == 220)
    let variableCaught = Swag.catchPanic(func() { add(200, 100) })
    Swag.require(variableCaught.raised and output == 220)

    subtract(220, 100)
    Swag.require(output == 120)
    let borrowCaught = Swag.catchPanic(func() { subtract(50, 100) })
    Swag.require(borrowCaught.raised and output == 120)
}
