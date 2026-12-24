#global private

alias WideWords = #simd [4] u64

#[Swag.NoInline]
func sumWide(first, second, third, fourth, fifth, sixth: WideWords)->WideWords
{
    return first + second + third + fourth + fifth + sixth
}

#test
{
    let first  = cast(WideWords, [1_u64, 2, 3, 4])
    let second = cast(WideWords, [5_u64, 6, 7, 8])
    let result = sumWide(first, second, first, second, first, second)
    Swag.require(result[0] == 18)
    Swag.require(result[1] == 24)
    Swag.require(result[2] == 30)
    Swag.require(result[3] == 36)
}
