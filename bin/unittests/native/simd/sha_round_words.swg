#global private

alias Quad = #simd [4] u32

#[Swag.NoInline]
func two(first, second, left, right: Quad, output: *[2] Quad)
{
    let firstRound  = Swag.vecSha256Rounds2(first, second, left)
    let secondRound = Swag.vecSha256Rounds2(first, second, right)
    deref output = [firstRound, secondRound]
}

#test
{
    if not Swag.hasCpuFeature(.Sha)
    {
        return
    }

    let first:  Quad = [14, 53, 89, 193]
    let second: Quad = [17, 91, 123, 521]
    let left:   Quad = [23, 55, 187, 299]
    let right:  Quad = [29, 86, 903, 1337]
    var found:  [2] Quad
    two(first, second, left, right, ref found)
    const FirstExpected:  Quad = [0x67602E34, 0xA70677CC, 0xB7A052A6, 0x609DACAB]
    const SecondExpected: Quad = [0x67602E3A, 0x9EC672F5, 0xB7A052AC, 0xD88D8FD4]
    for lane in 4
    {
        Swag.require(found[0][lane] == FirstExpected[lane])
        Swag.require(found[1][lane] == SecondExpected[lane])
    }
}
