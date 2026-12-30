#global #[Swag.StrictSafety]

using Swag, Core

// Mono pan maintains equal power and stereo pan attenuates only the opposite side.
#test
{
    let monoCenter = expect voicePanMatrix(1, 0)
    audioAssertFloat(monoCenter[0], Math.sqrt(0.5_f32))
    audioAssertFloat(monoCenter[1], Math.sqrt(0.5_f32))
    let monoLeft = expect voicePanMatrix(1, -1)
    audioAssertFloat(monoLeft[0], 1)
    audioAssertFloat(monoLeft[1], 0)
    let monoRight = expect voicePanMatrix(1, 1)
    audioAssertFloat(monoRight[0], 0)
    audioAssertFloat(monoRight[1], 1)
    let monoHalfRight = expect voicePanMatrix(1, 0.5)
    audioAssertFloat(monoHalfRight[0], 0.5)
    audioAssertFloat(monoHalfRight[1], Math.sqrt(0.75_f32))
    let stereoCenter = expect voicePanMatrix(2, 0)
    audioAssertFloat(stereoCenter[0], 1)
    audioAssertFloat(stereoCenter[1], 0)
    audioAssertFloat(stereoCenter[2], 0)
    audioAssertFloat(stereoCenter[3], 1)
    let stereoLeft = expect voicePanMatrix(2, -1)
    audioAssertFloat(stereoLeft[0], 1)
    audioAssertFloat(stereoLeft[3], 0)
    let stereoRight = expect voicePanMatrix(2, 1)
    audioAssertFloat(stereoRight[0], 0)
    audioAssertFloat(stereoRight[3], 1)
    let stereoHalfRight = expect voicePanMatrix(2, 0.5)
    audioAssertFloat(stereoHalfRight[0], 0.5)
    audioAssertFloat(stereoHalfRight[3], 1)
}
