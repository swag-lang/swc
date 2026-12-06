#global if #command == Swag.CompilerCommand.Test

using Swag, Core

private func audioPcmReferenceSample(encoding: SoundFileEncoding, source: [*] const u8)->s16
{
    switch encoding
    {
    case .Pcm8:
        return cast(s16, ((cast(s32, source[0]) - 128) << 8))

    case .Pcm24:
        var sample = cast(u32, source[0]) | (cast(u32, source[1]) << 8) | (cast(u32, source[2]) << 16)
        if sample & 0x00800000
        {
            sample |= 0xFF000000
        }

        return cast(s16, (cast #wrap (s32, sample) >> 8))

    case .Pcm32:
        return cast(s16, (cast([*] const s32, source)[0] >> 16))

    case .Float32:
        let sample = cast([*] const f32, source)[0] * 32768.0
        return cast(s16, Math.clamp(cast #wrap (s32, sample), -32768, 32767))

    default:
        Swag.require(false)
        return 0
    }
}

private func audioCheckPcmTails(encoding: SoundFileEncoding, sampleSize: u64) fail
{
    const MaxSamples = 40_u64
    const Sentinel   = 0xA5_u8

    var source: Array!{u8}
    source.resize((MaxSamples + 4) * sampleSize)
    for index in source.count
    {
        source[index] = cast(u8, ((index * 73 + 19) & 255))
    }

    if encoding == .Float32
    {
        let values = cast([*] f32, source.storage())
        for index in MaxSamples + 4
        {
            values[index] = cast(f32, (cast(s64, (index % 23)) - 11)) / 7.0
        }
    }

    var destination: Array!{u8}
    destination.resize((MaxSamples + 2) * #sizeof(s16))

    var codec: CodecPcmToPcm16
    codec.configure(encoding, .Pcm16, #typeof(CodecPcmToPcm16), unwrap Swag.getContext().allocator)
    let decoder: ICodec = ref codec

    // Every source tail crosses every vector boundary, while every destination byte count
    // checks truncation to whole samples, including odd capacities and zero space.
    for sourceSamples in MaxSamples + 1
    {
        for destinationBytes in (MaxSamples + 1) * #sizeof(s16)
        {
            for index in destination.count
            {
                destination[index] = Sentinel
            }

            let progress = try decoder.decode(destination.storage(),
                                              destinationBytes,
                                              source.storage(),
                                              sourceSamples * sampleSize)
            let expectedCount = Math.min(sourceSamples, destinationBytes / #sizeof(s16))
            Swag.require(progress.bytesWritten == expectedCount * #sizeof(s16))
            Swag.require(progress.bytesRead == expectedCount * sampleSize)

            for index in expectedCount
            {
                let expected = audioPcmReferenceSample(encoding, source.storage() + index * sampleSize)
                Swag.require(cast([*] s16, destination.storage())[index] == expected)
            }

            for index in expectedCount * #sizeof(s16) until destination.count
            {
                Swag.require(destination[index] == Sentinel)
            }
        }
    }
}

#test
{
    var codec: CodecPcmToPcm16
    let itf:   ICodec = ref codec

    Swag.require(itf.canEncode(.Pcm16))
    Swag.require(not itf.canEncode(.Pcm8))
    Swag.require(itf.canDecode(.Pcm8))
    Swag.require(itf.canDecode(.Pcm16))
    Swag.require(itf.canDecode(.Pcm24))
    Swag.require(itf.canDecode(.Pcm32))
    Swag.require(itf.canDecode(.Float32))
    Swag.require(not itf.canDecode(.Unknown))
}

#test
{
    var src: [4] u8 = [0x34, 0x12, 0xFE, 0xFF]
    let decoded     = expect audioDecodePcmToPcm16(.Pcm16, src, 4)
    Swag.require(decoded.progress.bytesWritten == 4)
    Swag.require(decoded.progress.bytesRead == 4)
    Swag.require(Slice.equals(decoded.destination.toSlice(), [0x34, 0x12, 0xFE, 0xFF]))
}

#test
{
    var src: [4] u8 = [0x34, 0x12, 0xFE, 0xFF]
    let decoded     = expect audioDecodePcmToPcm16(.Pcm16, src, 2)
    Swag.require(decoded.progress.bytesWritten == 2)
    Swag.require(decoded.progress.bytesRead == 2)
    Swag.require(Slice.equals(decoded.destination.toSlice(), [0x34, 0x12]))
}

#test
{
    var src: [3] u8 = [0_u8, 128_u8, 255_u8]
    let decoded     = expect audioDecodePcmToPcm16(.Pcm8, src, 6)
    Swag.require(decoded.progress.bytesWritten == 6)
    Swag.require(decoded.progress.bytesRead == 3)
    audioAssertSamples(decoded.destination.toSlice(), [-32768_s16, 0_s16, 32512_s16])
}

#test
{
    var src: [9] u8 = [0x00, 0x00, 0x80, 0x00, 0x00, 0x00, 0xFF, 0xFF, 0x7F]
    let decoded     = expect audioDecodePcmToPcm16(.Pcm24, src, 6)
    Swag.require(decoded.progress.bytesWritten == 6)
    Swag.require(decoded.progress.bytesRead == 9)
    audioAssertSamples(decoded.destination.toSlice(), [-32768_s16, 0_s16, 32767_s16])
}

#test
{
    var src: [8] u8 = [0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0xFF, 0x7F]
    let decoded     = expect audioDecodePcmToPcm16(.Pcm32, src, 4)
    Swag.require(decoded.progress.bytesWritten == 4)
    Swag.require(decoded.progress.bytesRead == 8)
    audioAssertSamples(decoded.destination.toSlice(), [-32768_s16, 32767_s16])
}

#test
{
    var src: [12] f32 = [-1.0, 0.0, 0.5, 1.0, 2.0, -2.0, 0.25, -0.25, 0.9999, -0.9999, 0.0001, -0.0001]
    let decoded       = expect audioDecodePcmToPcm16(.Float32, cast([..] u8, src), src.count * #sizeof(s16))
    Swag.require(decoded.progress.bytesWritten == src.count * #sizeof(s16))
    Swag.require(decoded.progress.bytesRead == src.count * #sizeof(f32))
    audioAssertSamples(decoded.destination.toSlice(), [
        -32768_s16, 0_s16, 16384_s16, 32767_s16,
        32767_s16, -32768_s16, 8192_s16, -8192_s16,
        32764_s16, -32764_s16, 3_s16, -3_s16])
}

#test
{
    // Values beyond the s32 conversion range still saturate by sign, in SIMD blocks and the tail.
    var src: [9] f32 = [65536.0, 65536.0, 65536.0, 65536.0, 65536.0, 65536.0, 65536.0, 65536.0, 65536.0]
    let decoded      = expect audioDecodePcmToPcm16(.Float32, cast([..] u8, src), src.count * #sizeof(s16))
    Swag.require(decoded.progress.bytesWritten == src.count * #sizeof(s16))
    Swag.require(decoded.progress.bytesRead == src.count * #sizeof(f32))
    audioAssertSamples(decoded.destination.toSlice(), [
        32767_s16, 32767, 32767, 32767, 32767, 32767, 32767, 32767, 32767])
}

#test
{
    expect audioCheckPcmTails(.Pcm8, 1)
    expect audioCheckPcmTails(.Pcm24, 3)
    expect audioCheckPcmTails(.Pcm32, 4)
    expect audioCheckPcmTails(.Float32, 4)
}
