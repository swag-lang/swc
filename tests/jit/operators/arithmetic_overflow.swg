#global private
#global #[Swag.Safety(.Overflow, true)]

// The tests of the sums, the differences and the products stop exactly where the result has not the bits for its number.

#[Swag.NoInline]
func sum!{T}(a, b: T)->T => a + b

#[Swag.NoInline]
func difference!{T}(a, b: T)->T => a - b

#[Swag.NoInline]
func product!{T}(a, b: T)->T => a * b

#[Swag.NoInline]
func timesTen!{T}(a: T)->T => a * 10

#[Swag.NoInline]
func tenTimes!{T}(a: T)->T => 10 * a

#[Swag.NoInline]
func timesEight!{T}(a: T)->T => a * 8

#[Swag.NoInline]
func tenPlus!{T}(a: T)->T => 10 + a

#[Swag.NoInline]
func plusTen!{T}(a: T)->T => a + 10

#[Swag.NoInline]
func minusTen!{T}(a: T)->T => a - 10

// The product feeds a loop, where the result stays in a register.
#[Swag.NoInline]
func power!{T}(a: T, count: u32)->T
{
    var result: T = 1
    for _ in count
    {
        result *= a
    }

    return result
}

func fitsProduct!{T}(a, b, least: T)->bool
{
    if a == 0 or b == 0
    {
        return true
    }

    let whole = a * #wrap b
    let minus = (a - #wrap a) - #wrap 1
    if least != 0 and (a == minus or b == minus)
    {
        return a != least and b != least
    }

    return whole / a == b and whole % a == 0
}

func fitsSum!{T}(a, b, least, most: T)->bool        => b >= 0 ? a <= most - #wrap b : a >= least - #wrap b
func fitsDifference!{T}(a, b, least, most: T)->bool => b >= 0 ? a >= least + #wrap b : a <= most + #wrap b

func stops(body: func||())->bool => Swag.catchPanic(body).raised

func check!{T}(least, most: T)
{
    const Bits = #sizeof(T) * 8
    let values: [16] T = [
        0, 1, 2, 3, 7, 10, 11, most, most - 1, least, least + 1, most / 2, most / 2 + 1, most / 10, most / 10 + 1, most - 5]
    for a in values
    {
        for b in values
        {
            Swag.require(stops(func|a, b|() { discard sum!{T}(a, b) }) != fitsSum!{T}(a, b, least, most))
            Swag.require(stops(func|a, b|() { discard difference!{T}(a, b) }) != fitsDifference!{T}(a, b, least, most))
            Swag.require(stops(func|a, b|() { discard product!{T}(a, b) }) != fitsProduct!{T}(a, b, least))
            if fitsProduct!{T}(a, b, least)
            {
                Swag.require(product!{T}(a, b) == a * #wrap b)
            }
        }

        Swag.require(stops(func|a|() { discard timesTen!{T}(a) }) != fitsProduct!{T}(a, 10, least))
        Swag.require(stops(func|a|() { discard tenTimes!{T}(a) }) != fitsProduct!{T}(a, 10, least))
        Swag.require(stops(func|a|() { discard timesEight!{T}(a) }) != fitsProduct!{T}(a, 8, least))
        Swag.require(stops(func|a|() { discard plusTen!{T}(a) }) != fitsSum!{T}(a, 10, least, most))
        Swag.require(stops(func|a|() { discard tenPlus!{T}(a) }) != fitsSum!{T}(a, 10, least, most))
        Swag.require(stops(func|a|() { discard minusTen!{T}(a) }) != fitsDifference!{T}(a, 10, least, most))
    }

    let top = cast(u32, Bits - (least != 0 ? 1 : 0))
    Swag.require(power!{T}(2, top - 1) == cast(T, 1) << (top - 1))
    Swag.require(stops(func|top|() { discard power!{T}(2, top) }))
}

#test
{
    check!{u8}(Swag.U8.Min, Swag.U8.Max)
    check!{s8}(Swag.S8.Min, Swag.S8.Max)
    check!{u16}(Swag.U16.Min, Swag.U16.Max)
    check!{s16}(Swag.S16.Min, Swag.S16.Max)
    check!{u32}(Swag.U32.Min, Swag.U32.Max)
    check!{s32}(Swag.S32.Min, Swag.S32.Max)
    check!{u64}(Swag.U64.Min, Swag.U64.Max)
    check!{s64}(Swag.S64.Min, Swag.S64.Max)
}
