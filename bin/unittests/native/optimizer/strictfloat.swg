// 'Swag.StrictFloat' withdraws what the build configuration lets the optimizer assume: the results are those of
// 'devmode' in 'release' too.
#global private

#[Swag.StrictFloat, Swag.NoInline]
func isNan(value: f64)->bool => value != value

#[Swag.StrictFloat, Swag.NoInline]
func residue(a, b, c: f64)->f64
{
    let product = a * b
    return product + c
}

#[Swag.StrictFloat, Swag.NoInline]
func addZero(value: f64)->f64 => value + 0.0

// The policy covers the bodies inlined in the function.
#[Swag.Inline]
func timesZero(value: f64)->f64 => value * 0.0

#[Swag.StrictFloat, Swag.NoInline]
func strictTimesZero(value: f64)->f64 => timesZero(value)

#[Swag.StrictFloat]
{
    #[Swag.NoInline]
    func scoped(value: f64)->bool => value - value == 0
}

var noBits = 0_u64

#test
{
    let nan      = cast #bit (f64, 0x7FF8_0000_0000_0000_u64 | noBits)
    let infinity = cast #bit (f64, 0x7FF0_0000_0000_0000_u64 | noBits)
    let negative = cast #bit (f64, 0x8000_0000_0000_0000_u64 | noBits)
    Swag.require(isNan(nan) and not isNan(infinity))

    // 1 - 2^-54 rounds to 1 before the addition.
    let small = cast #bit (f64, cast #bit (u64, 1.000000007450580596923828125_f64) | noBits)
    Swag.require(residue(small, 0.999999992549419403076171875, -1) == 0)

    Swag.require(cast #bit (u64, addZero(negative)) == 0)
    Swag.require(cast #bit (u64, strictTimesZero(-1.0 + negative)) == 0x8000_0000_0000_0000)
    Swag.require(isNan(strictTimesZero(infinity)))
    Swag.require(scoped(1.0 + negative) and not scoped(infinity))
}
