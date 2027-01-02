#global private
#global #[Swag.Safety(.Overflow, true)]

var output8:  s8
var output16: s16

#[Swag.NoInline]
func add8(a, b: s8) { output8 = a + b }
#[Swag.NoInline]
func subtract8(a, b: s8) { output8 = a - b }
#[Swag.NoInline]
func add16(a, b: s16) { output16 = a + b }
#[Swag.NoInline]
func subtract16(a, b: s16) { output16 = a - b }

#test
{
    add8(Swag.S8.Max - 1, 1)
    Swag.require(output8 == Swag.S8.Max)
    let high8 = Swag.catchPanic(func() { add8(Swag.S8.Max, 1) })
    Swag.require(high8.raised and output8 == Swag.S8.Max)
    subtract8(Swag.S8.Min + 1, 1)
    Swag.require(output8 == Swag.S8.Min)
    let low8 = Swag.catchPanic(func() { subtract8(Swag.S8.Min, 1) })
    Swag.require(low8.raised and output8 == Swag.S8.Min)

    add16(Swag.S16.Max - 1, 1)
    Swag.require(output16 == Swag.S16.Max)
    let high16 = Swag.catchPanic(func() { add16(Swag.S16.Max, 1) })
    Swag.require(high16.raised and output16 == Swag.S16.Max)
    subtract16(Swag.S16.Min + 1, 1)
    Swag.require(output16 == Swag.S16.Min)
    let low16 = Swag.catchPanic(func() { subtract16(Swag.S16.Min, 1) })
    Swag.require(low16.raised and output16 == Swag.S16.Min)
}
