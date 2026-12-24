#global private

using Swag, Core, Core.Errors

// Bytes before the first sample, which include the room for 64-bit sizes.
const HeaderBytes = 80_u32

// Flushed mono and stereo prefixes decode exactly, including the minimum PCM value.
#test
{
    for channels in [1_u16, 2]
    {
        let path = audioTempPath(Format.toString("writer-%", channels), "wav")
        defer discard catch File.delete(path)
        var writer = expect Wav.Writer.create(path.toString(), channels, 44_100)
        Swag.require(writer.sampleFrameCount() == 0 and writer.writtenByteCount() == HeaderBytes)

        const Samples: [4] s16 = [Swag.S16.Min, -1, 0, Swag.S16.Max]
        expect writer.addFrames(Swag.makeSlice(ref Samples[0], 2))
        expect writer.flush()
        expect writer.addFrames(Swag.makeSlice(ref Samples[2], 2))
        expect writer.flush()
        Swag.require(writer.sampleFrameCount() == 4 / channels and writer.writtenByteCount() == HeaderBytes + 8)
        expect writer.end()
        expect writer.end()
        let complete = expect SoundFile.load(path.toString(), preloadData: false)
        Swag.require(complete.sampleEncoding() == .Pcm16)
        Swag.require(complete.sampleRateHz() == 44_100 and complete.numChannels() == channels)
        Swag.require(complete.sampleFrameCount() == 4 / channels)
        var decoded: Array!{s16}
        expect complete.decodePcm16(func|decoded = ref decoded|(part: [..] const s16)->bool
        {
            decoded.add(part)
            return true
        })
        Swag.require(Slice.equals(decoded.toSlice(), Swag.makeSlice(ref Samples[0], 4)))
    }
}

// Dropping a writer after flush leaves the playable prefix without requiring end().
#test
{
    let path = audioTempPath("writer-stopped", "wav")
    defer discard catch File.delete(path)
    scope
    {
        var writer = expect Wav.Writer.create(path.toString(), 1, 48_000)
    }

    let empty = expect SoundFile.load(path.toString())
    Swag.require(empty.sampleFrameCount() == 0)
    scope
    {
        var writer = expect Wav.Writer.create(path.toString(), 1, 48_000)
        const Prefix: [2] s16 = [123, -456]
        expect writer.addFrames(Swag.makeSlice(ref Prefix[0], 2))
        expect writer.flush()
    }

    let stopped = expect SoundFile.load(path.toString())
    Swag.require(stopped.sampleFrameCount() == 2 and stopped.payloadSize() == 4)
}

// Invalid input does not change the file or advance its sample-frame count.
#test
{
    let path = audioTempPath("writer-invalid", "wav")
    defer discard catch File.delete(path)
    requireError(try Wav.Writer.create(path.toString(), 0, 44_100), BadParameterError)
    Swag.require(not File.exists(path))
    requireError(try Wav.Writer.create(path.toString(), 2, 0), BadParameterError)
    Swag.require(not File.exists(path))
    requireError(try Wav.Writer.create(path.toString(), 2, 1_073_741_824), BadParameterError)
    Swag.require(not File.exists(path))
    var writer = expect Wav.Writer.create(path.toString(), 2, 48_000)
    const Partial: [3] s16 = [1, 2, 3]
    requireError(try writer.addFrames(Swag.makeSlice(ref Partial[0], 3)), BadParameterError)
    Swag.require(writer.sampleFrameCount() == 0 and writer.writtenByteCount() == HeaderBytes)
    expect writer.end()
    requireError(try writer.addFrames(Swag.makeSlice(ref Partial[0], 2)), BadParameterError)
}

// The largest stereo sample rate whose PCM16 byte rate fits the RIFF header remains valid.
#test
{
    const MaxStereoRate = 1_073_741_823_u32
    let path = audioTempPath("writer-max-rate", "wav")
    defer discard catch File.delete(path)

    var writer = expect Wav.Writer.create(path.toString(), 2, MaxStereoRate)
    expect writer.end()
    let sound = expect SoundFile.load(path.toString())
    Swag.require(sound.sampleRateHz() == MaxStereoRate and sound.numChannels() == 2)
    Swag.require(sound.sampleFrameCount() == 0)
}

// Resume discards unflushed bytes and continues the committed sample-frame count.
#test
{
    let path = audioTempPath("writer-resume", "wav")
    defer discard catch File.delete(path)
    const First: [2] s16 = [100, -100]
    const Lost:  [2] s16 = [300, -300]
    scope
    {
        var writer = expect Wav.Writer.create(path.toString(), 1, 48_000)
        expect writer.addFrames(Swag.makeSlice(ref First[0], 2))
        expect writer.flush()
        expect writer.addFrames(Swag.makeSlice(ref Lost[0], 2))
    }

    var tail = expect ByteSink.openAppendFile(path.toString())
    expect tail.writeByte(0xAA)
    expect tail.close()
    Swag.require((expect File.info(path)).size == HeaderBytes + 5)

    var resumed = expect Wav.Writer.resume(path.toString())
    Swag.require(resumed.sampleFrameCount() == 2 and resumed.writtenByteCount() == HeaderBytes + 4)
    expect resumed.addFrames(Swag.makeSlice(ref Lost[0], 1))
    expect resumed.end()
    var complete = expect Wav.Writer.resume(path.toString())
    Swag.require(complete.sampleFrameCount() == 3 and complete.writtenByteCount() == HeaderBytes + 6)
    expect complete.end()
    let sound = expect SoundFile.load(path.toString())
    Swag.require(sound.sampleFrameCount() == 3)
    var decoded: Array!{s16}
    expect sound.decodePcm16(func|decoded = ref decoded|(part: [..] const s16)->bool
    {
        decoded.add(part)
        return true
    })
    Swag.require(Slice.equals(decoded.toSlice(), [100_s16, -100, 300]))
}

// A truncated committed sample fails before resume can alter the source.
#test
{
    let path = audioTempPath("writer-truncated", "wav")
    defer discard catch File.delete(path)
    var writer = expect Wav.Writer.create(path.toString(), 1, 48_000)
    const Samples: [2] s16 = [12, 34]
    expect writer.addFrames(Swag.makeSlice(ref Samples[0], 2))
    expect writer.end()
    let complete = expect File.readAllBytes(path)
    discard expect File.writeAllBytes(path, complete.toSlice()[until complete.count - 1])
    requireError(try Wav.Writer.resume(path.toString()), InvalidFormatError)
    Swag.require((expect File.info(path)).size == complete.count - 1)
}

// Silence spans multiple fixed-size chunks and preserves the samples around the gap.
#test
{
    let path = audioTempPath("writer-silence", "wav")
    defer discard catch File.delete(path)
    var writer = expect Wav.Writer.create(path.toString(), 2, 48_000)
    requireError(try writer.addSilence(Swag.U64.Max), OverflowError)
    Swag.require(writer.sampleFrameCount() == 0 and writer.writtenByteCount() == HeaderBytes)
    const First: [2] s16 = [123, -123]
    const Last:  [2] s16 = [456, -456]
    expect writer.addFrames(Swag.makeSlice(ref First[0], 2))
    expect writer.addSilence(20_000)
    expect writer.addFrames(Swag.makeSlice(ref Last[0], 2))
    expect writer.end()
    Swag.require(writer.sampleFrameCount() == 20_002)
    let sound = expect SoundFile.load(path.toString(), preloadData: false)
    Swag.require(sound.sampleFrameCount() == 20_002 and sound.payloadSize() == 80_008)
    let start = expect sound.readPayload(0, 8)
    Swag.require(Slice.equals(start.toSlice(), [123_u8, 0, 133, 255, 0, 0, 0, 0]))
    let middle = expect sound.readPayload(32 * 1024, 16)
    for byte in middle
    {
        Swag.require(byte == 0)
    }

    let end = expect sound.readPayload(80_004, 4)
    Swag.require(Slice.equals(end.toSlice(), [200_u8, 1, 56, 254]))
    requireError(try writer.addSilence(0), BadParameterError)
}

// A stop between the two header patches rolls back to the last committed data size.
#test
{
    let path = audioTempPath("writer-header-stop", "wav")
    defer discard catch File.delete(path)
    var writer = expect Wav.Writer.create(path.toString(), 1, 48_000)
    const First: [2] s16 = [100, 200]
    expect writer.addFrames(Swag.makeSlice(ref First[0], 2))
    expect writer.end()

    var interrupted = expect ByteSink.openAppendFile(path.toString())
    expect interrupted.writeLittleEndian(300_s16)
    expect interrupted.writeLittleEndian(400_s16)
    var nextRiffSize = Math.nativeToLittleEndian(HeaderBytes)
    expect interrupted.patch(4, Swag.makeSlice(cast([*] const u8, ref nextRiffSize), 4))
    expect interrupted.close()
    Swag.require((expect File.info(path)).size == HeaderBytes + 8)

    var resumed = expect Wav.Writer.resume(path.toString())
    Swag.require(resumed.sampleFrameCount() == 2 and resumed.writtenByteCount() == HeaderBytes + 4)
    expect resumed.addFrames([500_s16])
    expect resumed.end()
    let sound = expect SoundFile.load(path.toString())
    Swag.require(sound.sampleFrameCount() == 3 and sound.payloadSize() == 6)
    var decoded: Array!{s16}
    expect sound.decodePcm16(func|decoded = ref decoded|(part: [..] const s16)->bool
    {
        decoded.add(part)
        return true
    })
    Swag.require(Slice.equals(decoded.toSlice(), [100_s16, 200, 500]))
}

// A plain file of another writer continues in its own header, which has no room for 64-bit sizes.
#test
{
    let path = audioTempPath("writer-plain", "wav")
    defer discard catch File.delete(path)
    let source = expect File.readAllBytes(audioGetTestFixturePath("pcm16-stereo.wav"))
    expect File.writeAllBytes(path, source.toSlice())
    var writer = expect Wav.Writer.resume(path.toString())
    let frames = writer.sampleFrameCount()
    Swag.require(writer.writtenByteCount() == 44 + 4 * frames)
    requireError(try writer.addSilence(0x4000_0000), OverflowError)
    expect writer.addFrames([5_s16, -5])
    expect writer.end()
    let sound = expect SoundFile.load(path.toString())
    Swag.require(sound.sampleFrameCount() == frames + 1 and not sound.isIncomplete())
    var last: [2] s16
    expect sound.decodePcm16(frames, last)
    Swag.require(Slice.equals(last, [5_s16, -5]))
}

// A 24-bit file stores exact samples of both widths, saturates loud ones, and continues after an odd size.
#test
{
    let path = audioTempPath("writer-24", "wav")
    defer discard catch File.delete(path)
    requireError(try Wav.Writer.create(path.toString(), 1, 48_000, .Float32), BadParameterError)
    const Step = 1.0_f32 / 8_388_608
    const Deep:  [6] f32 = [-1, 1 - Step, -Step, 0.5 + Step, 3.5, -3.5]
    const Plain: [1] s16 = [-2]
    let nan = cast #bit(f32, 0x7FC0_0000_u32)
    scope
    {
        var writer = expect Wav.Writer.create(path.toString(), 1, 48_000, .Pcm24)
        expect writer.addFloat32Frames(Deep)
        expect writer.addFrames(Plain)
        expect writer.addFloat32Frames([nan, 0.25])
        expect writer.end()
    }

    // The chunk of 27 bytes is filled to an even size, which its own size does not count.
    Swag.require((expect File.info(path)).size == HeaderBytes + 28)
    scope
    {
        var writer = expect Wav.Writer.resume(path.toString())
        Swag.require(writer.sampleFrameCount() == 9 and writer.writtenByteCount() == HeaderBytes + 27)
        expect writer.addSilence(1)
        expect writer.end()
    }

    Swag.require((expect File.info(path)).size == HeaderBytes + 30)
    let sound = expect SoundFile.load(path.toString())
    Swag.require(sound.sampleEncoding() == .Pcm24 and sound.sampleFrameCount() == 10)
    let decoded = expect audioDecodeSoundFloat32(sound)
    Swag.require(Slice.equals(decoded.toSlice(), [-1.0_f32, 1 - Step, -Step, 0.5 + Step, 1 - Step, -1, -2.0 / 32_768, 0, 0.25, 0]))
}

// A 16-bit file rounds Float32 samples to the nearest value.
#test
{
    let path = audioTempPath("writer-16-from-float", "wav")
    defer discard catch File.delete(path)
    let source = expect SoundFile.load(audioGetTestFixturePath("fate-24bit-stereo.ape"))
    let deep   = expect audioDecodeSoundFloat32(source)
    var writer = expect Wav.Writer.create(path.toString(), 2, source.sampleRateHz())
    expect writer.addFloat32Frames(deep.toSlice())
    expect writer.end()
    let written = expect audioDecodeSoundPcm16(expect SoundFile.load(path.toString()))
    Swag.require(written.count == deep.count)
    for sample, index in written
    {
        Swag.require(Math.abs(sample - cast(f64, deep[index]) * 32_768) <= 0.5)
    }
}
