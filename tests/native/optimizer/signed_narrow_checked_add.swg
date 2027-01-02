#global private
#global #[Swag.Safety(.Overflow, true)]

var output8:  s8
var output16: s16

#[Swag.NoInline]
func up8(value: s8) { output8 = value + 1 }
#[Swag.NoInline]
func down8(value: s8) { output8 = value + (-1_s8) }
#[Swag.NoInline]
func up16(value: s16) { output16 = value + 1 }
#[Swag.NoInline]
func down16(value: s16) { output16 = value + (-1_s16) }

#test
{
    up8(Swag.S8.Max - 1)
    Swag.require(output8 == Swag.S8.Max)
    let high8 = Swag.catchPanic(func() { up8(Swag.S8.Max) })
    Swag.require(high8.raised and output8 == Swag.S8.Max)
    down8(Swag.S8.Min + 1)
    Swag.require(output8 == Swag.S8.Min)
    let low8 = Swag.catchPanic(func() { down8(Swag.S8.Min) })
    Swag.require(low8.raised and output8 == Swag.S8.Min)

    up16(Swag.S16.Max - 1)
    Swag.require(output16 == Swag.S16.Max)
    let high16 = Swag.catchPanic(func() { up16(Swag.S16.Max) })
    Swag.require(high16.raised and output16 == Swag.S16.Max)
    down16(Swag.S16.Min + 1)
    Swag.require(output16 == Swag.S16.Min)
    let low16 = Swag.catchPanic(func() { down16(Swag.S16.Min) })
    Swag.require(low16.raised and output16 == Swag.S16.Min)
}
