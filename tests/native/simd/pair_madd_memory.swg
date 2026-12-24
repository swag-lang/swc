#global private

alias Words = #simd [8] s16
alias Sums  = #simd [4] s32

#[Swag.NoInline]
func filterRows(input: [*] const Words, weights: Words, output: [*] Sums, count: u64)
{
    for row in count
    {
        output[row] = Swag.vecMulAddPairs(input[row], weights)
    }
}

#[Swag.NoInline]
func filterBeforeStore(input: [*] const Words, destination: [*] Words, weights, next: Words)->Sums
{
    let samples = input[0]
    destination[0] = next
    return Swag.vecMulAddPairs(samples, weights)
}

#test
{
    const Pattern: Words = [11, -9, 7, -5, 3, -1, 21, -19]
    const Changed: Words = [5, -4, 3, -2, 1, -6, 8, -9]
    var input:  [2] Words = [[-32768, -3, 5, -7, 11, -13, 17, -19], [101, -68, 34, 50, -106, 19, -86, -143]]
    var output: [2] Sums
    filterRows(input.buffer, Pattern, output.buffer, 2)
    for row in 2
    {
        for lane in 4
        {
            let at       = lane * 2
            let expected = cast(s32, input[row][at]) * cast(s32, Pattern[at]) +
                           cast(s32, input[row][at + 1]) * cast(s32, Pattern[at + 1])
            Swag.require(output[row][lane] == expected)
        }
    }

    // The destination may alias the source previously loaded by the filter.
    let before = filterBeforeStore(input.buffer, input.buffer, Pattern, Changed)
    for lane in 4
    {
        Swag.require(before[lane] == output[0][lane])
        Swag.require(input[0][lane * 2] == Changed[lane * 2])
        Swag.require(input[0][lane * 2 + 1] == Changed[lane * 2 + 1])
    }
}
