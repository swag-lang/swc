#global #[Swag.StrictSafety]
#global private
using Core

struct CounterBell
{
    #[Swag.View]
    onRing: maybe func||()->u64
}

func ringsAcross(first, second: *CounterBell, value: u64)->u64
{
    let before = second.onRing!()
    first.onRing = func|value|()->u64 => value
    let after = second.onRing()
    return before * 100 + after
}

#test
{
    var first, second: CounterBell
    first.onRing  = func||()->u64 => 3
    second.onRing = func||()->u64 => 6
    let same     = ringsAcross(ref first, ref first, 9)
    let separate = ringsAcross(ref first, ref second, 2)
    Swag.require(same == 309)
    Swag.require(separate == 606)
}
