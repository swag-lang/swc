#global private
#global #[Swag.Safety(.Overflow, true)]

var output: u16

#[Swag.NoInline]
func increment(value: u16)
{
    output = value + 1
}

#test
{
    increment(Swag.U16.Max - 1)
    Swag.require(output == Swag.U16.Max)

    let caught = Swag.catchPanic(func() { increment(Swag.U16.Max) })
    Swag.require(caught.raised)
    Swag.require(output == Swag.U16.Max)
}
