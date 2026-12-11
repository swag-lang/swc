#global private

alias Dwords = #simd [8] u32
alias Qwords = #simd [4] u64

#[Swag.NoInline]
func transposePairs(value: Dwords)->Dwords
{
    const Pattern: Dwords = [0, 1, 4, 5, 2, 3, 6, 7]
    return Swag.vecShuffle(value, Pattern)
}

#[Swag.NoInline]
func duplicatePairs(value: Dwords)->Dwords
{
    const Pattern: Dwords = [12, 13, 4, 5, 8, 9, 12, 13]
    return Swag.vecShuffle(value, Pattern)
}

#[Swag.NoInline]
func splitPair(value: Dwords)->Dwords
{
    const Pattern: Dwords = [3, 4, 6, 7, 0, 1, 2, 3]
    return Swag.vecShuffle(value, Pattern)
}

#[Swag.NoInline]
func duplicateDword(value: Dwords)->Dwords
{
    const Pattern: Dwords = [0, 0, 4, 5, 2, 3, 6, 7]
    return Swag.vecShuffle(value, Pattern)
}

#[Swag.NoInline]
func transposeQwords(value: Qwords)->Qwords
{
    const Pattern: Qwords = [0, 2, 1, 3]
    return Swag.vecShuffle(value, Pattern)
}

#test
{
    let input: Dwords = [11, 23, 34, 45, 56, 67, 78, 89]
    let transposed     = cast([8] u32, transposePairs(input))
    let duplicated     = cast([8] u32, duplicatePairs(input))
    let split          = cast([8] u32, splitPair(input))
    let dword          = cast([8] u32, duplicateDword(input))
    let quadwords      = cast([8] u32, cast #bit(Dwords, transposeQwords(cast #bit(Qwords, input))))
    const Transposed = [11_u32, 23, 56, 67, 34, 45, 78, 89]
    const Duplicated = [56_u32, 67, 56, 67, 11, 23, 56, 67]
    const Split      = [45_u32, 56, 78, 89, 11, 23, 34, 45]
    const Dword      = [11_u32, 11, 56, 67, 34, 45, 78, 89]
    for index in 8
    {
        Swag.require(transposed[index] == Transposed[index])
        Swag.require(duplicated[index] == Duplicated[index])
        Swag.require(split[index] == Split[index])
        Swag.require(dword[index] == Dword[index])
        Swag.require(quadwords[index] == Transposed[index])
    }
}
