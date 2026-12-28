#global private

alias U32x8 = #simd [8] u32

const Fixed     = cast(U32x8, [0, 1, 7, 0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFF, 255, 257])
const Quotient  = cast([8] u32, Fixed / 7)
const Remainder = cast([8] u32, Fixed % 7)
#assert(Quotient[2] == 1 and Quotient[5] == 613_566_756)
#assert(Remainder[4] == 2 and Remainder[5] == 3)

#[Swag.NoInline]
func scalar(n, d: u64)->struct {quotient: u64, remainder: u64}
{
    return {quotient: n / d, remainder: n % d}
}

func checkDivisor!{Divisor: u32}()
{
    const Initial: [8] u32 = [0, 1, 7, 0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFF, 255, 257]
    for index in 4096
    {
        var values = Initial
        if index
        {
            for k in 8
            {
                let bits = cast(u32, ((cast(u64, index * 8 + k) * 2_654_435_761) & 0xFFFF_FFFF_u64))
                values[k] = bits
            }
        }

        let input     = cast(U32x8, values)
        let small     = Swag.vecHalfLo(input)
        let lowQuot   = cast([4] u32, small / Divisor)
        let lowRem    = cast([4] u32, small % Divisor)
        let wideQuot  = cast([8] u32, input / Divisor)
        let wideRem   = cast([8] u32, input % Divisor)
        var quotient  = input
        var remainder = input
        quotient  /= Divisor
        remainder %= Divisor
        Swag.require(cast([8] u32, quotient) == wideQuot and cast([8] u32, remainder) == wideRem)
        for k in 8
        {
            let reference = scalar(cast(u64, values[k]), cast(u64, Divisor))
            let expected  = cast(u32, reference.quotient)
            let residue   = cast(u32, reference.remainder)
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
    checkDivisor!{2}()
    checkDivisor!{3}()
    checkDivisor!{7}()
    checkDivisor!{14}()
    checkDivisor!{255}()
    checkDivisor!{65_537}()
    checkDivisor!{0x8000_0000}()
    checkDivisor!{0x8000_0001}()
    checkDivisor!{0xFFFF_FFFF}()
}
