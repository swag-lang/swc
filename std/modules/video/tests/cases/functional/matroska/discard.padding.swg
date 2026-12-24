#global private

using Core, Core.Errors, Audio

// Samples one block leaves out: `first` and `count` are on the timeline of the unpadded sound.
struct Omission
{
    first: u64
    count: u64
}

// The samples an independent decoder gives for the unpadded sound, with silence where the
// container asks for samples to be left out.
func paddedReference(name: string, codecDelay: u64, omissions: [..] const Omission)->Array!{s16}
{
    let bytes = expect File.readAllBytes(videoFixturePath(name))
    var result: #returntype
    for index in codecDelay until bytes.count / 2
    {
        let bits = Math.make16(bytes[index * 2 + 1], bytes[index * 2])
        result.add(cast #bit (s16, bits))
    }

    for omission in omissions
    {
        for index in omission.first until omission.first + omission.count
        {
            result[index - codecDelay] = 0
        }
    }

    return result
}

func requireSamples(sound: *const SoundFile, expected: [..] const s16, tolerance: s32)
{
    Swag.require(sound.sampleFrameCount() == expected.count)
    for first in [0_u64, 1500, 1590, 2900, 3000, 4000, 6500, 9000]
    {
        var samples: Array!{s16}
        samples.resize(expected.count - first)
        expect sound.decodePcm16(first, samples.toSlice())
        for sample, index in samples
        {
            Swag.require(Math.abs(cast(s32, sample) - expected[first + index]) <= tolerance)
        }
    }
}

func requirePadding(name: string, expected: [..] const s16, tolerance: s32)
{
    var reader = expect Reader.open(videoFixturePath(name))
    var picture: PlanarFrame
    expect reader.decodeFramePlanesInto(ref picture, 0)
    while not reader.audioTrackCount() or not reader.frameCount()
    {
        Threading.Thread.sleep(1_ms)
    }

    let sound = unwrap reader.audioTrack(0)
    requireSamples(sound, expected, tolerance)
}

// A positive padding ends its block early and a negative one starts it late. The rest of the
// sound stays in its place, and the padding of the last block shortens the track.
#test
{
    var expected = paddedReference("ffmpeg-flac-padding.pcm", 0, [
        Omission{5 * 320 + 220, 100}, Omission{9 * 320, 120}, Omission{12 * 320, 320}, Omission{20 * 320, 200}, Omission{21 * 320 + 170, 150}])
    expected.resize(expected.count - 60)
    requirePadding("ffmpeg-flac-padding.mkv", expected.toSlice(), 0)
}

// The padding of a laced block counts from the ends of the block, over several packets when it is
// longer than one.
#test
{
    let expected = paddedReference("ffmpeg-flac-padding.pcm", 0, [
        Omission{12 * 320 - 100, 100}, Omission{15 * 320, 80}, Omission{27 * 320 - 500, 500}, Omission{30 * 320, 400}])
    requirePadding("ffmpeg-flac-padding-laced.mkv", expected.toSlice(), 0)
}

// Packets whose samples overlap decode whole before a part of them is left out.
#test
{
    let expected = paddedReference("ffmpeg-aac-padding.pcm", 1024, [
        Omission{4 * 1024 - 300, 300}, Omission{6 * 1024, 500}, Omission{8 * 1024, 1024}, Omission{10 * 1024, 100}])
    requirePadding("ffmpeg-aac-padding.mkv", expected.toSlice(), 1)
}
