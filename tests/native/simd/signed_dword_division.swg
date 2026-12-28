#global private

alias S32x8 = #simd [8] s32

const Fixed     = cast(S32x8, [-2147483648, -2147483647, -7, -1, 0, 1, 7, 2147483647])
const Quotient  = cast([8] s32, Fixed / -1)
const Remainder = cast([8] s32, Fixed % -7)
#assert(Quotient[0] == Swag.S32.Min and Quotient[1] == Swag.S32.Max)
#assert(Remainder[0] == -2 and Remainder[6] == 0)

#[Swag.NoInline]
func scalar(n, d: s64)->struct {quotient: s64, remainder: s64}
{
    return {quotient: n / d, remainder: n % d}
}

func checkDivisor!{Divisor: s32}()
{
    const Initial: [8] s32 = [-2147483648, -2147483647, -7, -1, 0, 1, 7, 2147483647]
    for index in 4096
    {
        var values = Initial
        if index
        {
            for k in 8
            {
                let bits = cast(u32, ((cast(u64, index * 8 + k) * 2_654_435_761) & 0xFFFF_FFFF_u64))
                values[k] = cast #bit(s32, bits)
            }
        }

        let input     = cast(S32x8, values)
        let small     = Swag.vecHalfLo(input)
        let lowQuot   = cast([4] s32, small / Divisor)
        let lowRem    = cast([4] s32, small % Divisor)
        let wideQuot  = cast([8] s32, input / Divisor)
        let wideRem   = cast([8] s32, input % Divisor)
        var quotient  = input
        var remainder = input
        quotient  /= Divisor
        remainder %= Divisor
        Swag.require(cast([8] s32, quotient) == wideQuot and cast([8] s32, remainder) == wideRem)
        for k in 8
        {
            let reference = scalar(cast(s64, values[k]), cast(s64, Divisor))
            let expected  = reference.quotient == 2_147_483_648 ? Swag.S32.Min : cast(s32, reference.quotient)
            let residue   = cast(s32, reference.remainder)
            Swag.require(wideQuot[k] == expected and wideRem[k] == residue)
            if k < 4
            {
                Swag.require(lowQuot[k] == expected and lowRem[k] == residue)
            }
        }
    }
}

#test
{
    checkDivisor!{1}()
    checkDivisor!{-1}()
    checkDivisor!{2}()
    checkDivisor!{-2}()
    checkDivisor!{3}()
    checkDivisor!{-7}()
    checkDivisor!{14}()
    checkDivisor!{-255}()
    checkDivisor!{-65_537}()
    checkDivisor!{-2147483648}()
    checkDivisor!{2147483647}()
}
