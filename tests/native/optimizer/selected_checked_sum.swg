#global private
#global #[Swag.Safety(.Overflow, true)]

var result8:  s8
var result16: s16

#[Swag.NoInline]
func toward8(value: s8) { result8 = value + (value < 0 ? 1_s8 : -1_s8) }
#[Swag.NoInline]
func toward16(value: s16) { result16 = (value < 0 ? 1_s16 : -1_s16) + value }
#[Swag.NoInline]
func away8(value: s8) { result8 = value + (value < 0 ? -1_s8 : 1_s8) }
#[Swag.NoInline]
func unrelated16(value, other: s16) { result16 = value + (other < 0 ? 1_s16 : -1_s16) }

#test
{
    toward8(Swag.S8.Min)
    Swag.require(result8 == Swag.S8.Min + 1)
    toward8(Swag.S8.Max)
    Swag.require(result8 == Swag.S8.Max - 1)
    toward16(Swag.S16.Min)
    Swag.require(result16 == Swag.S16.Min + 1)
    toward16(Swag.S16.Max)
    Swag.require(result16 == Swag.S16.Max - 1)

    let bad8 = Swag.catchPanic(func() { away8(Swag.S8.Max) })
    Swag.require(bad8.raised and result8 == Swag.S8.Max - 1)
    let bad16 = Swag.catchPanic(func() { unrelated16(Swag.S16.Max, -1) })
    Swag.require(bad16.raised and result16 == Swag.S16.Max - 1)
}
