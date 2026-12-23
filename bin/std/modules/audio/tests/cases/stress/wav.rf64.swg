#global private

using Swag, Core

func requireSamples(sound: *const SoundFile, first: u64, expected: [..] const s16)
{
    var samples: Array!{s16}
    samples.resize(expected.count)
    expect sound.decodePcm16(first, samples.toSlice())
    Swag.require(Slice.equals(samples.toSlice(), expected))
}

func requireMarker(path: string, marker: string)
{
    var file = expect File.openReadLive(path)
    defer file.close()
    var bytes: [4] u8
    Swag.require(expect file.readExactAt(0, bytes))
    Swag.require(cast(string, bytes[to]) == marker)
}

// A recording passes 4 GiB: the flush before leaves a classic file, and the next one an RF64 file. Both
// play, seek to their end, and continue after a stop. The silence in front is a hole of the file.
#[Swag.TestTag("stress")]
#test
{
    const HeaderBytes = 80_u64
    const Hole        = 0xFFFF_FF00_u64
    const HoleFrames  = Hole / 4
    let path = audioTempPath("rf64-long", "wav")
    defer discard catch File.delete(path)
    scope
    {
        var writer = expect Wav.Writer.create(path.toString(), 2, 48_000)
        expect writer.end()
    }

    scope
    {
        var file = expect File.open(path, .Open, .ReadWrite, .Zero)
        expect file.resize(HeaderBytes + Hole)
        for field in [4_u64, HeaderBytes - 4]
        {
            var size = Math.nativeToLittleEndian(cast(u32, field == 4 ? HeaderBytes - 8 + Hole : Hole))
            expect file.writeAllAt(field, Swag.makeSlice(cast([*] const u8, ref size), 4))
        }

        file.close()
    }

    scope
    {
        var writer = expect Wav.Writer.resume(path.toString())
        Swag.require(writer.sampleFrameCount() == HoleFrames)
        expect writer.addFrames([1_s16, 2])
        expect writer.flush()
    }

    // Windows lets nothing else open the file while a writer holds it.
    requireMarker(path, "RIFF")

    scope
    {
        var writer = expect Wav.Writer.resume(path.toString())
        expect writer.flush()
        for index in 100_s16
        {
            expect writer.addFrames([index, -index])
        }

        expect writer.flush()
        expect writer.addFrames([7_s16, 7])
    }

    requireMarker(path, "RF64")
    var resumed = expect Wav.Writer.resume(path.toString())
    Swag.require(resumed.sampleFrameCount() == HoleFrames + 101)
    expect resumed.addFrames([-3_s16, 3])
    expect resumed.end()

    let sound = expect SoundFile.load(path, preloadData: false)
    Swag.require(sound.sampleFrameCount() == HoleFrames + 102 and not sound.isIncomplete())
    requireSamples(ref sound, 0, [0_s16, 0, 0, 0])
    requireSamples(ref sound, HoleFrames - 1, [0_s16, 0, 1, 2, 0, 0, 1, -1])
    requireSamples(ref sound, HoleFrames + 100, [99_s16, -99, -3, 3])
}
