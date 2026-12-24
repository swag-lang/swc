#global private
using Swag

func roundedQ15Ties()->[8] s16
{
    let samples = cast(#simd [8] s16, [-32768, 32767, -12, -4, 4, 12, 0, 7])
    let factors = cast(#simd [8] s16, [-32768, 8192, 4096, 4096, 4096, 4096, 4096, 4096])
    return cast([8] s16, Swag.vecMulRoundQ15(samples, factors))
}

const Rounded = #run roundedQ15Ties()
#assert(Rounded[0] == -32768 and Rounded[1] == 8192)
#assert(Rounded[2] == -1 and Rounded[3] == 0 and Rounded[4] == 1 and Rounded[5] == 2)
#assert(Rounded[6] == 0 and Rounded[7] == 1)
