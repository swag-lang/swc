#global private
#global #[Swag.Safety(.Overflow, true)]

#[Swag.NoInline, Swag.Optimize(true)]
func checkHigh(x: u64)
{
    var high: u64 = 7
    let low       = Swag.mulWide(x, 1, ref high)
    Swag.require(high == 0 and low == x)
    discard Swag.mulWide(0, x, ref high)
    Swag.require(high == 0)
    discard Swag.mulWide(x, 2, ref high)
    Swag.require(high == x >> 63)
}

#[Swag.NoInline, Swag.Optimize(true)]
func mask(x: s64, shift: bool)->s64
{
    if shift
    {
        return -((x >> 62) & 1)
    }

    return -((x >> 63) & 1)
}

#test
{
    for x in [Swag.S64.Min, -1_s64, 0, 1, Swag.S64.Max]
    {
        checkHigh(cast #bit(u64, x))
        Swag.require(mask(x, false) == (x < 0 ? -1 : 0))
        Swag.require(mask(x, true) == ((cast #bit(u64, x) & (1_u64 << 62)) != 0 ? -1 : 0))
    }
}

const Weights: [5] u32 = [2, 3, 5, 7, 11]

#[Swag.NoInline, Swag.Optimize(true)]
func filter(values: [5] u8, bias: u32)->u32
{
    var sum = bias
    for i in 5
    {
        sum += values[i] * Weights[i]
    }

    return sum
}

#test
{
    let values = [255_u8, 201, 111, 32, 1]
    let total  = 1903_u32
    Swag.require(filter(values, Swag.U32.Max - total) == Swag.U32.Max)
    let caught = Swag.catchPanic(func|values, total|() { discard filter(values, Swag.U32.Max - total + 1) })
    Swag.require(caught.raised)
}
