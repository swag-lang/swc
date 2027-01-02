#global private
#global #[Swag.Safety(.Overflow, true)]

var result8:  s8
var result16: s16

#[Swag.NoInline]
func leaf8(value: s8) { result8 = -value - 1 }
#[Swag.NoInline]
func leaf16(value: s16) { result16 = -value - 1 }

#test
{
    leaf8(Swag.S8.Min + 1)
    Swag.require(result8 == Swag.S8.Max - 1)
    let bad8 = Swag.catchPanic(func() { leaf8(Swag.S8.Min) })
    Swag.require(bad8.raised and result8 == Swag.S8.Max - 1)
    leaf8(Swag.S8.Max)
    Swag.require(result8 == Swag.S8.Min)

    leaf16(Swag.S16.Min + 1)
    Swag.require(result16 == Swag.S16.Max - 1)
    let bad16 = Swag.catchPanic(func() { leaf16(Swag.S16.Min) })
    Swag.require(bad16.raised and result16 == Swag.S16.Max - 1)
    leaf16(Swag.S16.Max)
    Swag.require(result16 == Swag.S16.Min)
}
