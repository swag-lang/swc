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

// Float64 values still inside the finite Float32 range must survive narrowing.
#test
{
    var source: [2] f64 = [3.401e38_f64, -3.401e38]
    var codec: CodecPcmToFloat32
    codec.configure(.Float64, .Float32, #typeof(CodecPcmToFloat32), unwrap Swag.getContext().allocator)
    let itf: ICodec = ref codec

    var output: [2] f32
    let progress = expect itf.decode(Slice.asMutableBytes(output), Slice.asMutableBytes(source))
    Swag.require(progress.bytesRead == #sizeof(source) and progress.bytesWritten == #sizeof(output))
    Swag.require(output[0] == cast(f32, source[0]) and output[1] == cast(f32, source[1]))
}
