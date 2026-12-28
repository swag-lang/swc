#global private

alias U16x8  = #simd [8] u16
alias U16x16 = #simd [16] u16

const Words = cast(U16x8, [0, 1, 254, 255, 256, 511, 65534, 65535])
const Div8  = cast([8] u16, Words / 255)
const Rem8  = cast([8] u16, Words % 255_u32)
const Wide  = Swag.vecSplatWide(65535_u16)
const Div16 = cast([16] u16, Wide / 257_u16)
const Rem16 = cast([16] u16, Wide % 257_u16)
#assert(Div8[2] == 0 and Div8[3] == 1 and Div8[7] == 257)
#assert(Rem8[2] == 254 and Rem8[4] == 1 and Rem8[7] == 0)
#assert(Div16[0] == 255 and Div16[15] == 255 and Rem16[15] == 0)

#[Swag.NoInline]
func scalarDivRem(dividend, divisor: u16)->struct {quotient: u16, remainder: u16}
{
    return {quotient: dividend / divisor, remainder: dividend % divisor}
}

func checkDivisor!{Divisor: u16}()
{
    for block in 4096
    {
        var values: [16] u16
        for i in 16
        {
            values[i] = cast(u16, block * 16 + i)
        }

        let input    = cast(U16x16, values)
        let low      = Swag.vecHalfLo(input)
        let high     = Swag.vecHalfHi(input)
        let divSmall = cast([16] u16, Swag.vecJoin(low / Divisor, high / Divisor))
        let modSmall = cast([16] u16, Swag.vecJoin(low % Divisor, high % Divisor))
        let divWide  = cast([16] u16, input / Divisor)
        let modWide  = cast([16] u16, input % Divisor)

        var divided = input
        var reduced = input
        divided /= Divisor
        reduced %= Divisor
        let assignDiv = cast([16] u16, divided)
        let assignMod = cast([16] u16, reduced)
        for i in 16
        {
            let expected = scalarDivRem(values[i], Divisor)
            Swag.require(divSmall[i] == expected.quotient)
            Swag.require(modSmall[i] == expected.remainder)
            Swag.require(divWide[i] == expected.quotient and assignDiv[i] == expected.quotient)
            Swag.require(modWide[i] == expected.remainder and assignMod[i] == expected.remainder)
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
    checkDivisor!{257}()
    checkDivisor!{32768}()
    checkDivisor!{32769}()
    checkDivisor!{65535}()
}

#test
{
    var narrow = Words
    var wide   = Swag.vecSplatWide(511_u16)
    var scalar = 511_u32
    narrow, wide, scalar /= 255_u16
    Swag.require(cast([8] u16, narrow)[7] == 257)
    Swag.require(cast([16] u16, wide)[15] == 2 and scalar == 2)

    narrow = Words
    wide   = Swag.vecSplatWide(511_u16)
    scalar = 511
    narrow, wide, scalar %= 255_u16
    Swag.require(cast([8] u16, narrow)[4] == 1)
    Swag.require(cast([16] u16, wide)[15] == 1 and scalar == 1)
}
