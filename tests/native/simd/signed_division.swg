#global private

alias S16x8  = #simd [8] s16
alias S16x16 = #simd [16] s16

const Words = cast(S16x8, [-32768, -257, -256, -1, 0, 1, 256, 32767])
const Div8  = cast([8] s16, Words / -7)
const Rem8  = cast([8] s16, Words % -7)
const Wide  = Swag.vecSplatWide(Swag.S16.Min)
const Div16 = cast([16] s16, Wide / -1_s16)
const Rem16 = cast([16] s16, Wide % -1_s16)
#assert(Div8[0] == 4681 and Div8[2] == 36 and Div8[7] == -4681)
#assert(Rem8[0] == -1 and Rem8[2] == -4 and Rem8[7] == 0)
#assert(Div16[0] == Swag.S16.Min and Div16[15] == Swag.S16.Min and Rem16[15] == 0)

#[Swag.NoInline]
func scalarDivRem(dividend, divisor: s32)->struct {quotient: s32, remainder: s32}
{
    return {quotient: dividend / divisor, remainder: dividend % divisor}
}

func checkDivisor!{Divisor: s16}()
{
    for block in 4096
    {
        var values: [16] s16
        for i in 16
        {
            values[i] = cast(s16, cast(s32, block * 16 + i) - 32_768)
        }

        let input    = cast(S16x16, values)
        let low      = Swag.vecHalfLo(input)
        let high     = Swag.vecHalfHi(input)
        let divSmall = cast([16] s16, Swag.vecJoin(low / Divisor, high / Divisor))
        let modSmall = cast([16] s16, Swag.vecJoin(low % Divisor, high % Divisor))
        let divWide  = cast([16] s16, input / Divisor)
        let modWide  = cast([16] s16, input % Divisor)

        var divided = input
        var reduced = input
        divided /= Divisor
        reduced %= Divisor
        let assignDiv = cast([16] s16, divided)
        let assignMod = cast([16] s16, reduced)
        for i in 16
        {
            let expected = scalarDivRem(cast(s32, values[i]), cast(s32, Divisor))
            let quotient = expected.quotient == 32_768 ? Swag.S16.Min : cast(s16, expected.quotient)
            Swag.require(divSmall[i] == quotient)
            Swag.require(modSmall[i] == cast(s16, expected.remainder))
            Swag.require(divWide[i] == quotient and assignDiv[i] == quotient)
            Swag.require(modWide[i] == cast(s16, expected.remainder) and assignMod[i] == cast(s16, expected.remainder))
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
    checkDivisor!{257}()
    checkDivisor!{16384}()
    checkDivisor!{-32767}()
    checkDivisor!{-32768}()
}

#test
{
    var narrow = Words
    var wide   = Swag.vecSplatWide(-511_s16)
    var scalar = -511_s32
    narrow, wide, scalar /= -255_s16
    Swag.require(cast([8] s16, narrow)[7] == -128)
    Swag.require(cast([16] s16, wide)[15] == 2 and scalar == 2)

    narrow = Words
    wide   = Swag.vecSplatWide(-511_s16)
    scalar = -511
    narrow, wide, scalar %= -255_s16
    Swag.require(cast([8] s16, narrow)[2] == -1)
    Swag.require(cast([16] s16, wide)[15] == -1 and scalar == -1)
}
