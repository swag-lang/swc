#global private

using Swag

// A wide product whose accumulator is reloaded from the stack right before the addition: the pair
// was contracted into the scalar fused form, which gave the first lane alone its value. Every
// operand is a small integer, so the fused and the separate roundings agree exactly.

const Lanes = 8_u64

alias Wide = #simd [8] f32

// Nine quadratics whose twenty-seven coefficients stay live across the loop, more than there are registers.
#[Swag.Optimize(true), Swag.NoInline]
func quadratics(target, source: [*] Wide, terms: [*] const f32, count: u64)
{
    let a0 = Swag.vecSplatWide(terms[0])
    let b0 = Swag.vecSplatWide(terms[1])
    let c0 = Swag.vecSplatWide(terms[2])
    let a1 = Swag.vecSplatWide(terms[3])
    let b1 = Swag.vecSplatWide(terms[4])
    let c1 = Swag.vecSplatWide(terms[5])
    let a2 = Swag.vecSplatWide(terms[6])
    let b2 = Swag.vecSplatWide(terms[7])
    let c2 = Swag.vecSplatWide(terms[8])
    let a3 = Swag.vecSplatWide(terms[9])
    let b3 = Swag.vecSplatWide(terms[10])
    let c3 = Swag.vecSplatWide(terms[11])
    let a4 = Swag.vecSplatWide(terms[12])
    let b4 = Swag.vecSplatWide(terms[13])
    let c4 = Swag.vecSplatWide(terms[14])
    let a5 = Swag.vecSplatWide(terms[15])
    let b5 = Swag.vecSplatWide(terms[16])
    let c5 = Swag.vecSplatWide(terms[17])
    let a6 = Swag.vecSplatWide(terms[18])
    let b6 = Swag.vecSplatWide(terms[19])
    let c6 = Swag.vecSplatWide(terms[20])
    let a7 = Swag.vecSplatWide(terms[21])
    let b7 = Swag.vecSplatWide(terms[22])
    let c7 = Swag.vecSplatWide(terms[23])
    let a8 = Swag.vecSplatWide(terms[24])
    let b8 = Swag.vecSplatWide(terms[25])
    let c8 = Swag.vecSplatWide(terms[26])
    for at in count
    {
        let x  = source[at]
        let y0 = (a0 * x + b0) * x + c0
        let y1 = (a1 * x + b1) * x + c1
        let y2 = (a2 * x + b2) * x + c2
        let y3 = (a3 * x + b3) * x + c3
        let y4 = (a4 * x + b4) * x + c4
        let y5 = (a5 * x + b5) * x + c5
        let y6 = (a6 * x + b6) * x + c6
        let y7 = (a7 * x + b7) * x + c7
        let y8 = (a8 * x + b8) * x + c8
        target[at] = y0 - (y1 - (y2 - (y3 - (y4 - (y5 - (y6 - (y7 - (y8))))))))
    }
}

#test
{
    const Count = 3_u64
    var source, target: [Count] Wide
    var terms: [27] f32
    for i in terms.count
    {
        terms[i] = cast(f32, i * 5 % 11) - 4
    }

    for at in Count
    {
        for lane in Lanes
        {
            source[at][lane] = cast(f32, at * Lanes + lane) - 9
        }
    }

    quadratics(ref target[0], ref source[0], ref terms[0], Count)
    for at in Count
    {
        for lane in Lanes
        {
            let x        = source[at][lane]
            var expected = 0.0_f32
            for i in reversed(9_u64)
            {
                expected = (terms[i * 3] * x + terms[i * 3 + 1]) * x + terms[i * 3 + 2] - expected
            }

            Swag.require(target[at][lane] == expected)
        }
    }
}
