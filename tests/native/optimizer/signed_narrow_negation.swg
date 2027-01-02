#global private
#global #[Swag.Safety(.Overflow, true)]

var output8:  s8
var output16: s16

#[Swag.NoInline]
func negate8(value: s8) { output8 = -value }
#[Swag.NoInline]
func negate16(value: s16) { output16 = -value }

#test
{
    negate8(Swag.S8.Min + 1)
    Swag.require(output8 == Swag.S8.Max)
    let bad8 = Swag.catchPanic(func() { negate8(Swag.S8.Min) })
    Swag.require(bad8.raised and output8 == Swag.S8.Max)
    negate8(Swag.S8.Max)
    Swag.require(output8 == Swag.S8.Min + 1)

    negate16(Swag.S16.Min + 1)
    Swag.require(output16 == Swag.S16.Max)
    let bad16 = Swag.catchPanic(func() { negate16(Swag.S16.Min) })
    Swag.require(bad16.raised and output16 == Swag.S16.Max)
    negate16(Swag.S16.Max)
    Swag.require(output16 == Swag.S16.Min + 1)
}
