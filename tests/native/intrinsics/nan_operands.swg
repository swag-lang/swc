// What is computed while compiling gives the first of two NaN, whatever the build of the compiler.
#global private
#global #[Swag.Safety(.Math | .NaN, false)]

const First       = 0x7FF8_0000_0000_0001_u64
const Second      = 0xFFF8_0000_0000_0002_u64
const Third       = 0x7FF8_0000_0000_0003_u64
const FirstShort  = 0x7FC0_0001_u32
const SecondShort = 0xFFC0_0002_u32
const ThirdShort  = 0x7FC0_0003_u32

#[Swag.ConstExpr]
{
    func sum(a, b: u64)->u64        => cast #bit(u64, cast #bit(f64, a) + cast #bit(f64, b))
    func sum(a, b: u32)->u32        => cast #bit(u32, cast #bit(f32, a) + cast #bit(f32, b))
    func difference(a, b: u64)->u64 => cast #bit(u64, cast #bit(f64, a) - cast #bit(f64, b))
    func difference(a, b: u32)->u32 => cast #bit(u32, cast #bit(f32, a) - cast #bit(f32, b))
    func product(a, b: u64)->u64    => cast #bit(u64, cast #bit(f64, a) * cast #bit(f64, b))
    func product(a, b: u32)->u32    => cast #bit(u32, cast #bit(f32, a) * cast #bit(f32, b))
    func quotient(a, b: u64)->u64   => cast #bit(u64, cast #bit(f64, a) / cast #bit(f64, b))
    func quotient(a, b: u32)->u32   => cast #bit(u32, cast #bit(f32, a) / cast #bit(f32, b))
    func rounded(a, b, c: u64)->u64 => cast #bit(u64, Swag.mulAdd(cast #bit(f64, a), cast #bit(f64, b), cast #bit(f64, c)))
    func rounded(a, b, c: u32)->u32 => cast #bit(u32, Swag.mulAdd(cast #bit(f32, a), cast #bit(f32, b), cast #bit(f32, c)))
    func fused(a, b, c: u64)->u64   => cast #bit(u64, Swag.fusedMulAdd(cast #bit(f64, a), cast #bit(f64, b), cast #bit(f64, c)))
    func fused(a, b, c: u32)->u32   => cast #bit(u32, Swag.fusedMulAdd(cast #bit(f32, a), cast #bit(f32, b), cast #bit(f32, c)))
    func power(a, b: u64)->u64      => cast #bit(u64, Swag.pow(cast #bit(f64, a), cast #bit(f64, b)))
    func power(a, b: u32)->u32      => cast #bit(u32, Swag.pow(cast #bit(f32, a), cast #bit(f32, b)))
    func angle(a, b: u64)->u64      => cast #bit(u64, Swag.atan2(cast #bit(f64, a), cast #bit(f64, b)))
    func angle(a, b: u32)->u32      => cast #bit(u32, Swag.atan2(cast #bit(f32, a), cast #bit(f32, b)))
}

#assert(sum(First, Second) == First)
#assert(sum(Second, First) == Second)
#assert(difference(First, Second) == First)
#assert(product(First, Second) == First)
#assert(product(Second, First) == Second)
#assert(quotient(First, Second) == First)
#assert(rounded(First, Second, Third) == First)
#assert(fused(First, Second, Third) == First)
#assert(fused(cast #bit(u64, 1.0_f64), Second, Third) == Second)
#assert(power(First, Second) == First)
#assert(angle(First, Second) == Second)

#assert(sum(FirstShort, SecondShort) == FirstShort)
#assert(sum(SecondShort, FirstShort) == SecondShort)
#assert(difference(FirstShort, SecondShort) == FirstShort)
#assert(product(FirstShort, SecondShort) == FirstShort)
#assert(product(SecondShort, FirstShort) == SecondShort)
#assert(quotient(FirstShort, SecondShort) == FirstShort)
#assert(rounded(FirstShort, SecondShort, ThirdShort) == FirstShort)
#assert(fused(FirstShort, SecondShort, ThirdShort) == FirstShort)
#assert(fused(cast #bit(u32, 1.0_f32), SecondShort, ThirdShort) == SecondShort)
#assert(power(FirstShort, SecondShort) == FirstShort)
#assert(angle(FirstShort, SecondShort) == SecondShort)

#test
{
    // The program gives a NaN too, but which one is not stated.
    var first  = First
    var second = Second
    let result = cast #bit(f64, sum(first, second))
    Swag.require(result != result)
}
