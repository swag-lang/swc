#global #[Swag.StrictSafety]

using Swag, Core

private func requireSamples(sound: *const SoundFile, first: u64, expected: [..] const s16)
{
    var samples: Array!{s16}
    samples.resize(expected.count)
    expect sound.decodePcm16(first, samples.toSlice())
    Swag.require(Slice.equals(samples.toSlice(), expected))
}

private func requireMarker(path: string, marker: string)
{
    var file = expect File.openReadLive(path)
    defer file.close()
    var bytes: [4] u8
    Swag.require(expect file.readExactAt(0, bytes))
    Swag.require(cast(string, bytes[to]) == marker)
}

// Requires a stereo recording that passes the 32-bit sizes to grow into an RF64 file: the flush before
// leaves a classic file, and the next one a long file. Both play, seek to their end, and continue after
// a stop.
//
// `silenceBytes` come first, as a hole of the file. `shortSizeLimit` is the largest 32-bit size.
func requireRf64Growth(silenceBytes, shortSizeLimit: u64)
    where ends any ConcatBuffer
{
    const HeaderBytes = 80_u64
    let silenceFrames = silenceBytes / 4
    let path = audioTempPath("rf64-growth", "wav")
    defer discard catch File.delete(path)
    scope
    {
        var writer = expect Wav.Writer.create(path.toString(), 2, 48_000)
        expect writer.end()
    }

    scope
    {
        var file = expect File.open(path, .Open, .ReadWrite, .Zero)
        expect file.resize(HeaderBytes + silenceBytes)
        for field in [4_u64, HeaderBytes - 4]
        {
            let size = Math.nativeToLittleEndian(cast(u32, field == 4 ? HeaderBytes - 8 + silenceBytes : silenceBytes))
            expect file.writeAllAt(field, Slice.asBytes(Slice.ofValue(ref size)))
        }

        file.close()
    }

    scope
    {
        var writer = expect Wav.Writer.resume(path.toString())
        writer.shortSizeLimit = shortSizeLimit
        Swag.require(writer.sampleFrameCount() == silenceFrames)
        expect writer.addFrames([1_s16, 2])
        expect writer.flush()
    }

    // Windows lets nothing else open the file while a writer holds it.
    requireMarker(path, "RIFF")

    scope
    {
        var writer = expect Wav.Writer.resume(path.toString())
        writer.shortSizeLimit = shortSizeLimit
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
    Swag.require(resumed.sampleFrameCount() == silenceFrames + 101)
    expect resumed.addFrames([-3_s16, 3])
    expect resumed.end()

    let sound = expect SoundFile.load(path, preloadData: false)
    Swag.require(sound.sampleFrameCount() == silenceFrames + 102 and not sound.isIncomplete())
    requireSamples(ref sound, 0, [0_s16, 0, 0, 0])
    requireSamples(ref sound, silenceFrames - 1, [0_s16, 0, 1, 2, 0, 0, 1, -1])
    requireSamples(ref sound, silenceFrames + 100, [99_s16, -99, -3, 3])
}
