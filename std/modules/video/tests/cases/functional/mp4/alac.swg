#global #[Swag.StrictSafety]

using Swag, Core, Audio

// Apple Lossless sound comes out exactly, from an ISO file and from the `wave` box of a QuickTime one
// whose description has the first or the second version. The last
// packet states that it is shorter than the others.
#test
{
    const Frames = 9_000_u64
    let reference = expect File.readAllBytes(videoFixturePath("audio-only-alac.pcm"))
    for name in ["audio-only-alac.m4a", "audio-only-alac.mov", "audio-only-alac-v2.mov"]
    {
        let path   = videoFixturePath(name)
        var reader = expect Reader.open(path.toString())
        Swag.require(reader.frameCount() == 0 and reader.audioTrackCount() == 1)
        let sound = unwrap reader.audioTrack(0)
        Swag.require(sound.sampleEncoding() == .Alac and
                     sound.sampleRateHz() == 48_000 and
                     sound.numChannels() == 2)
        Swag.require(sound.sampleFrameCount() == Frames)
        var samples: Array!{s16}
        samples.resize(Frames * 2)
        expect sound.decodePcm16(0, samples.toSlice())
        Swag.require(reference.count == samples.count * #sizeof(s16))
        Swag.require(Slice.equals(Slice.asBytes(samples.toSlice()), reference.toSlice()))

        const First = 8_100_u64
        var part: [200] s16
        expect sound.decodePcm16(First, part)
        Swag.require(Slice.equals(part, samples.toSlice()[First * 2 until First * 2 + 200]))
    }
}

// A configuration that ends early is refused before any packet is read.
#test
{
    var bytes = expect File.readAllBytes(videoFixturePath("audio-only-alac.m4a"))
    let entry = mp4FindTag(bytes.toSlice(), "alac")
    let box   = entry + 4 + mp4FindTag(bytes.toSlice()[entry + 4 until], "alac")
    bytes[box - 1] = 30
    let path = videoTempPath("alac-config", "m4a")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, bytes.toSlice())
    requireError(try Reader.open(path), Errors.InvalidFormatError)
}
