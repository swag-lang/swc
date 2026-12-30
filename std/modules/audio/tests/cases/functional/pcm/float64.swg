#global #[Swag.StrictSafety]

#global private

using Swag, Core

// PCM16 truncates finite fractions at double precision, saturates infinities, and silences NaN.
#test
{
    const Expected: [22] s16 = [
        0, Swag.S16.Max, Swag.S16.Min, 0, 0, 1, -1, 0, 0, 1, -1, 0,
        Swag.S16.Max, Swag.S16.Min, 0, 0, Swag.S16.Max, Swag.S16.Min, 0, 0, 0, 0]
    let path  = audioGetTestFixturePath("wav-float64-edge-values.wav")
    let sound = expect SoundFile.load(path, preloadData: false)
    var decoded: [Expected.count] s16
    expect sound.decodePcm16(0, decoded)
    Swag.require(Slice.equals(decoded, Expected))
}

// Odd Float64 sample counts exercise the final scalar lane after vector pairs.
#test
{
    var source: [9] f64 = [-2.0_f64, -1.0, -0.5, -0.000030517578125, -0.1, 0.0, 0.1, 0.5, 2.0]
    let decoded         = expect audioDecodePcmToPcm16(.Float64,
                                                       Slice.asMutableBytes(source),
                                                       source.count * #sizeof(s16))
    Swag.require(decoded.progress.bytesWritten == source.count * #sizeof(s16))
    Swag.require(decoded.progress.bytesRead == source.count * #sizeof(f64))
    audioAssertSamples(decoded.destination.toSlice(), [
        -32768_s16, -32768, -16384, -1, -3276, 0, 3276, 16384, 32767])
}
