#global private

using Swag, Core, Core.Errors

func assertFlacWriterSamples(path: string, expected: [..] const s16, channels, sampleRate: u32)
{
    let sound = expect SoundFile.load(path, preloadData: false)
    Swag.require(sound.sampleEncoding() == .Flac)
    Swag.require(sound.numChannels() == channels and sound.sampleRateHz() == sampleRate)
    Swag.require(sound.sampleFrameCount() == expected.count / channels)
    var decoded: Array!{s16}
    expect sound.decodePcm16(func|decoded = ref decoded|(part: [..] const s16)->bool
    {
        decoded.add(part)
        return true
    })
    Swag.require(Slice.equals(decoded.toSlice(), expected))
}

// Every channel count the decoder supports survives split input and a flushed playable prefix.
#test
{
    for channels in [1_u16, 2, 6, 8]
    {
        let path = audioTempPath("flac-channels", "flac")
        defer discard catch File.delete(path)
        var writer = expect Flac.Writer.create(path.toString(), channels, 48_000)
        var samples: Array!{s16}
        for frame in 9_000
        {
            let value = cast(s16, cast(s32, frame % 401) - 200)
            for channel in channels
            {
                samples.add(value + cast(s16, channel * 3))
            }
        }

        let first = 4_100_u64 * channels
        expect writer.addFrames(samples.toSlice()[until first])
        Swag.require(writer.sampleFrameCount() == 4_100)
        expect writer.flush()
        assertFlacWriterSamples(path.toString(), samples.toSlice()[until first], channels, 48_000)

        expect writer.addFrames(samples.toSlice()[first until samples.count])
        expect writer.end()
        expect writer.end()
        Swag.require(writer.sampleFrameCount() == 9_000)
        Swag.require(writer.writtenByteCount() == (expect File.info(path)).size)
        assertFlacWriterSamples(path.toString(), samples.toSlice(), channels, 48_000)
    }
}

// A sparse pulse produces long unary runs ahead of the unaligned verbatim channel.
#test
{
    let path = audioTempPath("flac-long-rice", "flac")
    defer discard catch File.delete(path)

    const Frames = 4096
    var samples: [Frames * 2] s16
    var state = 0x4893_8717_u32
    for frame in Frames
    {
        if frame == Frames / 2
        {
            samples[2 * frame] = 12_000
        }

        state = cast #wrap(u32, cast(u64, state) * 1_664_525 + 1_013_904_223)
        samples[2 * frame + 1] = cast #bit(s16, cast(u16, state >> 16))
    }

    let pcm    = Swag.makeSlice(ref samples[0], samples.count)
    var writer = expect Flac.Writer.create(path.toString(), 2, 48_000)
    expect writer.addFrames(pcm)
    expect writer.flush()
    assertFlacWriterSamples(path.toString(), pcm, 2, 48_000)
    expect writer.end()
}

// Blocks with changing residual widths use several Rice partitions.
#test
{
    let path = audioTempPath("flac-rice-partitions", "flac")
    defer discard catch File.delete(path)
    const Frames = 4096
    var samples: [Frames] s16
    for index in Frames
    {
        let magnitude = cast(s16, 1_u32 << (2 + (cast(u32, index) >> 9)))
        samples[index] = (index & 1) ? magnitude : -magnitude
    }

    let pcm    = Swag.makeSlice(ref samples[0], samples.count)
    var writer = expect Flac.Writer.create(path.toString(), 1, 48_000)
    expect writer.addFrames(pcm)
    expect writer.end()
    assertFlacWriterSamples(path.toString(), pcm, 1, 48_000)

    let file = expect File.readAllBytes(path)

    // Every sample has two low zero bits, encoded as unary 01.
    const Wasted = 2_u64
    let kind = file[66] & 0xFE
    Swag.require((file[66] & 1) and file[67] >> 6 == 1)
    Swag.require(kind == 0x12 or kind == 0x14)
    let warmup         = cast(u64, (kind - 0x10) >> 1)
    let bits           = 67 * 8 + Wasted + warmup * (16 - Wasted)
    let offset         = bits >> 3
    let word           = (cast(u32, file[offset]) << 8) | cast(u32, file[offset + 1])
    let residualHeader = (word >> (10 - cast(u32, bits & 7))) & 0x3F
    Swag.require(residualHeader == 3 or residualHeader == 4)
}

// A smooth periodic block can benefit from a third- or fourth-order fixed predictor.
#test
{
    let path = audioTempPath("flac-higher-predictor", "flac")
    defer discard catch File.delete(path)
    const Frames = 4096
    var samples: [Frames] s16
    for index in Frames
    {
        let radians = cast(f64, index) * (6.283185307179586_f64 / 257)
        samples[index] = cast(s16, Math.sin(radians) * 20_000)
    }

    let pcm    = Swag.makeSlice(ref samples[0], samples.count)
    var writer = expect Flac.Writer.create(path.toString(), 1, 48_000)
    expect writer.addFrames(pcm)
    expect writer.end()
    assertFlacWriterSamples(path.toString(), pcm, 1, 48_000)
    let file = expect File.readAllBytes(path)
    Swag.require(file[66] == 0x16 or file[66] == 0x18)
}

// Duplicated stereo uses one varying subframe, then resumes into independent stereo.
#test
{
    let path = audioTempPath("flac-duplicated-stereo", "flac")
    defer discard catch File.delete(path)
    const Frames     = 513
    const Duplicated = 257
    var samples: [Frames * 2] s16
    for index in Frames
    {
        let value = cast(s16, cast(s32, index % 31) - 15)
        samples[2 * index]     = value
        samples[2 * index + 1] = index < Duplicated ? value : -value
    }

    let pcm = Swag.makeSlice(ref samples[0], samples.count)
    scope
    {
        var writer = expect Flac.Writer.create(path.toString(), 2, 48_000)
        expect writer.addFrames(pcm[until 2 * Duplicated])
        expect writer.flush()
    }

    let prefix = expect File.readAllBytes(path)
    Swag.require(prefix[61] >> 4 == 10)
    assertFlacWriterSamples(path.toString(), pcm[until 2 * Duplicated], 2, 48_000)

    var writer = expect Flac.Writer.resume(path.toString())
    expect writer.addFrames(pcm[2 * Duplicated until])
    expect writer.end()
    let completed = expect File.readAllBytes(path)
    Swag.require(completed[prefix.count + 3] >> 4 == 1)
    assertFlacWriterSamples(path.toString(), pcm, 2, 48_000)
}

// Silence and smooth ramps choose compact subframes; irregular noise stays verbatim.
#test
{
    for pattern in 3
    {
        let path = audioTempPath("flac-modes", "flac")
        defer discard catch File.delete(path)
        var writer = expect Flac.Writer.create(path.toString(), 1, 44_100)
        var samples: Array!{s16}
        for index in 4_096
        {
            let value = pattern == 0 ? Swag.S16.Min :
                        (pattern == 1 ? cast(s16, cast(s32, index) - 2_048) :
                         cast #bit(s16, cast(u16, (cast(u32, index) * 17_323 + 9_137) & 0xFFFF)))
            samples.add(value)
        }

        expect writer.addFrames(samples.toSlice())
        expect writer.end()
        assertFlacWriterSamples(path.toString(), samples.toSlice(), 1, 44_100)

        let file = expect File.readAllBytes(path)
        let kind = file[66]
        Swag.require(kind == (pattern == 0 ? 0_u8 : (pattern == 1 ? 0x14_u8 : 0x02_u8)))
        if pattern < 2
        {
            Swag.require(file.count < samples.count * 2 / 4)
        }
    }
}

// Invalid configuration and incomplete sample frames fail before the writer advances.
#test
{
    let path = audioTempPath("flac-invalid", "flac")
    defer discard catch File.delete(path)
    var rejected: Swag.Error
    discard catch Flac.Writer.create(path.toString(), 0, 48_000) into rejected
    Swag.require(rejected.value() is BadParameterError and not File.exists(path))
    discard catch Flac.Writer.create(path.toString(), 9, 48_000) into rejected
    Swag.require(rejected.value() is BadParameterError and not File.exists(path))
    discard catch Flac.Writer.create(path.toString(), 1, 0x10_0000) into rejected
    Swag.require(rejected.value() is BadParameterError and not File.exists(path))

    var writer = expect Flac.Writer.create(path.toString(), 2, 48_000)
    const Partial: [3] s16 = [Swag.S16.Min, 0, Swag.S16.Max]
    discard catch writer.addFrames(Swag.makeSlice(ref Partial[0], 3)) into rejected
    Swag.require(rejected.value() is BadParameterError)
    Swag.require(writer.sampleFrameCount() == 0 and writer.writtenByteCount() == 58)
    expect writer.addFrames(Swag.makeSlice(ref Partial[0], 2))
    expect writer.end()
    discard catch writer.addFrames(Swag.makeSlice(ref Partial[0], 2)) into rejected
    Swag.require(rejected.value() is BadParameterError)
    assertFlacWriterSamples(path.toString(), Swag.makeSlice(ref Partial[0], 2), 2, 48_000)
}

// STREAMINFO's 20-bit sample-rate field accepts and stores its largest representable value.
#test
{
    const MaxRate = 0xF_FFFF_u32
    let path = audioTempPath("flac-max-rate", "flac")
    defer discard catch File.delete(path)

    var writer = expect Flac.Writer.create(path.toString(), 1, MaxRate)
    expect writer.end()
    let bytes = expect File.readAllBytes(path.toString())
    Swag.require(bytes.count == 58)
    let storedRate = (cast(u32, bytes[18]) << 12) |
                     (cast(u32, bytes[19]) << 4) |
                     (cast(u32, bytes[20]) >> 4)
    Swag.require(storedRate == MaxRate)
}

// Streaming chunk boundaries do not change FLAC frames or the PCM checksum.
#test
{
    let wholePath = audioTempPath("flac-whole", "flac")
    let splitPath = audioTempPath("flac-split", "flac")
    defer discard catch File.delete(wholePath)
    defer discard catch File.delete(splitPath)
    var samples: Array!{s16}
    for index in 8_193
    {
        let value = cast(s16, cast(s32, index % 1_001) - 500)
        samples.add(value)
        samples.add(-value)
    }

    var whole = expect Flac.Writer.create(wholePath.toString(), 2, 48_000)
    expect whole.addFrames(samples.toSlice())
    expect whole.end()

    var split = expect Flac.Writer.create(splitPath.toString(), 2, 48_000)
    expect split.addFrames([])
    var frame = 0_u64
    while frame < 8_193
    {
        let next = Math.min(frame + 1 + frame % 257, 8_193_u64)
        expect split.addFrames(samples.toSlice()[frame * 2 until next * 2])
        frame = next
    }

    expect split.end()

    let wholeBytes = expect File.readAllBytes(wholePath)
    let splitBytes = expect File.readAllBytes(splitPath)
    Swag.require(Slice.equals(wholeBytes.toSlice(), splitBytes.toSlice()))
    assertFlacWriterSamples(splitPath.toString(), samples.toSlice(), 2, 48_000)
}

// A one-sample final block and a long sample index retain the exact length and order.
#test
{
    let path = audioTempPath("flac-boundaries", "flac")
    defer discard catch File.delete(path)
    var writer = expect Flac.Writer.create(path.toString(), 1, 48_000)
    var samples: Array!{s16}
    for index in 70_000
    {
        samples.add(cast(s16, cast(s32, index % 7) - 3))
    }

    expect writer.addFrames(samples.toSlice())
    expect writer.end()
    let sound = expect SoundFile.load(path.toString(), preloadData: false)
    Swag.require(sound.packetCount() == 18)
    Swag.require((expect sound.packet(17)).sampleFrameCount == 368)
    assertFlacWriterSamples(path.toString(), samples.toSlice(), 1, 48_000)

    let single = audioTempPath("flac-single", "flac")
    defer discard catch File.delete(single)
    var one = expect Flac.Writer.create(single.toString(), 1, 48_000)
    const Last: [1] s16 = [Swag.S16.Min]
    expect one.addFrames(Swag.makeSlice(ref Last[0], 1))
    expect one.end()
    assertFlacWriterSamples(single.toString(), Swag.makeSlice(ref Last[0], 1), 1, 48_000)
}

// Short flushed prefixes keep legal STREAMINFO bounds and resume with their exact frame sizes.
#test
{
    const Samples: [19] s16 = [7, 15, 6, -4, 3, -5, 8, 9, -42, 7, 3, 4, 5, 8, 2, 10, 9, -8, 0]
    let pcm = Swag.makeSlice(ref Samples[0], Samples.count)
    for legacy in [false, true]
    {
        let path = audioTempPath("flac-short-prefix", "flac")
        defer discard catch File.delete(path)
        scope
        {
            var writer = expect Flac.Writer.create(path.toString(), 1, 48_000)
            expect writer.addFrames(pcm[until 1])
            expect writer.flush()
        }

        let prefix = expect File.readAllBytes(path)
        Swag.require(prefix[8] == 0 and prefix[9] == 16 and prefix[10] == 0 and prefix[11] == 16)
        assertFlacWriterSamples(path.toString(), pcm[until 1], 1, 48_000)
        if legacy
        {
            var oldPrefix = prefix
            oldPrefix[9]  = 1
            oldPrefix[11] = 1
            discard expect File.writeAllBytes(path, oldPrefix.toSlice())
        }

        var resumed = expect Flac.Writer.resume(path.toString())
        Swag.require(resumed.sampleFrameCount() == 1 and resumed.writtenByteCount() == prefix.count)
        expect resumed.addFrames(pcm[1 until])
        expect resumed.end()
        let completed = expect File.readAllBytes(path)
        Swag.require(completed[8] == 0 and completed[9] == 16 and completed[10] == 0 and completed[11] == 18)
        Swag.require(Slice.equals(completed.toSlice()[58 until prefix.count], prefix.toSlice()[58 until]))
        assertFlacWriterSamples(path.toString(), pcm, 1, 48_000)
    }
}

// Resume validates the committed prefix, discards an incomplete tail, and continues its MD5.
#test
{
    let path = audioTempPath("flac-resume", "flac")
    defer discard catch File.delete(path)
    var samples: Array!{s16}
    for index in 5_000
    {
        samples.add(cast(s16, cast(s32, index % 301) - 150))
    }

    var committedSize = 0_u64
    scope
    {
        var writer = expect Flac.Writer.create(path.toString(), 1, 48_000)
        expect writer.addFrames(samples.toSlice()[until 4_196])
        expect writer.flush()
        committedSize = writer.writtenByteCount()
        expect writer.addFrames(samples.toSlice()[4_196 until 4_300])
    }

    var tail = expect ByteSink.openAppendFile(path.toString())
    expect tail.writeText("incomplete frame")
    expect tail.close()
    Swag.require((expect File.info(path)).size > committedSize)
    assertFlacWriterSamples(path.toString(), samples.toSlice()[until 4_196], 1, 48_000)

    var writer = expect Flac.Writer.resume(path.toString())
    Swag.require(writer.sampleFrameCount() == 4_196 and writer.writtenByteCount() == committedSize)
    expect writer.addFrames(samples.toSlice()[4_196 until samples.count])
    expect writer.end()
    assertFlacWriterSamples(path.toString(), samples.toSlice(), 1, 48_000)

    var complete = expect Flac.Writer.resume(path.toString())
    Swag.require(complete.sampleFrameCount() == 5_000)
    expect complete.end()
    assertFlacWriterSamples(path.toString(), samples.toSlice(), 1, 48_000)
}

// Corruption in the committed FLAC frames fails before resume alters the source file.
#test
{
    let path = audioTempPath("flac-corrupt", "flac")
    defer discard catch File.delete(path)
    var writer = expect Flac.Writer.create(path.toString(), 1, 48_000)
    const Samples: [4] s16 = [4, 5, 6, 7]
    expect writer.addFrames(Swag.makeSlice(ref Samples[0], Samples.count))
    expect writer.end()
    let original = expect File.readAllBytes(path)
    var changed  = original
    changed[changed.count - 3] ^= 1
    discard expect File.writeAllBytes(path, changed.toSlice())
    var rejected: Swag.Error
    discard catch Flac.Writer.resume(path.toString()) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
    Swag.require((expect File.readAllBytes(path)).count == changed.count)

    changed     = original
    changed[50] = 0xFF
    discard expect File.writeAllBytes(path, changed.toSlice())
    discard catch Flac.Writer.resume(path.toString()) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
    Swag.require((expect File.info(path)).size == changed.count)

    changed     = original
    changed[26] ^= 1
    discard expect File.writeAllBytes(path, changed.toSlice())
    discard catch Flac.Writer.resume(path.toString()) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
    Swag.require((expect File.info(path)).size == changed.count)

    changed     = original
    changed[25] ^= 1
    discard expect File.writeAllBytes(path, changed.toSlice())
    discard catch Flac.Writer.resume(path.toString()) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
    Swag.require((expect File.info(path)).size == changed.count)
}

// Resume rejects a committed frame without a boundary before scanning the rest of the file.
#test
{
    let path = audioTempPath("flac-oversized-committed-frame", "flac")
    defer discard catch File.delete(path)
    var writer = expect Flac.Writer.create(path.toString(), 1, 48_000)
    const Sample: [1] s16 = [7]
    expect writer.addFrames(Swag.makeSlice(ref Sample[0], Sample.count))
    expect writer.end()

    var tail = expect ByteSink.openAppendFile(path.toString())
    var zeros: [65_536] u8
    Memory.set(ref zeros[0], 0, #sizeof(zeros))
    for 4
    {
        expect tail.write(Swag.makeSlice(ref zeros[0], zeros.count))
    }

    let checkpoint = Math.nativeToBigEndian(tail.position())
    expect tail.patch(50, Swag.makeSlice(cast([*] const u8, ref checkpoint), #sizeof(checkpoint)))
    expect tail.close()

    var rejected: Swag.Error
    discard catch Flac.Writer.resume(path.toString()) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
    Swag.require(Errors.message(rejected.value()) == "FLAC frame exceeds its maximum size before the next frame boundary")
}

// Empty files carry a legal FLAC prologue, even though SoundFile requires one packet to play.
#test
{
    let path = audioTempPath("flac-empty", "flac")
    defer discard catch File.delete(path)
    var writer = expect Flac.Writer.create(path.toString(), 2, 48_000)
    expect writer.end()
    expect writer.end()
    let bytes = expect File.readAllBytes(path)
    Swag.require(bytes.count == 58 and Slice.equals(bytes.toSlice()[until 4], "fLaC"))
    Swag.require(bytes[42] == 0x82)
    var resumed = expect Flac.Writer.resume(path.toString())
    Swag.require(resumed.sampleFrameCount() == 0 and resumed.writtenByteCount() == 58)
    const OneFrame: [2] s16 = [100, -100]
    expect resumed.addFrames(Swag.makeSlice(ref OneFrame[0], 2))
    expect resumed.end()
    assertFlacWriterSamples(path.toString(), Swag.makeSlice(ref OneFrame[0], 2), 2, 48_000)
}

// A channel with common low zero bits uses its actual width and remains resumable.
#test
{
    let path = audioTempPath("flac-wasted-bits", "flac")
    defer discard catch File.delete(path)
    const Frames = 4096
    var samples: [Frames * 2] s16
    var state = 0x4893_8717_u32
    for frame in Frames
    {
        state = cast #wrap(u32, cast(u64, state) * 1_664_525 + 1_013_904_223)
        let quantized = cast #bit(s16, cast(u16, state >> 16))
        samples[2 * frame]     = (quantized >> 8) << 8
        state = cast #wrap(u32, cast(u64, state) * 1_664_525 + 1_013_904_223)
        samples[2 * frame + 1] = cast #bit(s16, cast(u16, state >> 16))
    }

    var writer = expect Flac.Writer.create(path.toString(), 2, 48_000)
    expect writer.addFrames(samples)
    expect writer.end()
    let prefix = expect SoundFile.load(path.toString(), preloadData: false)
    Swag.require((expect prefix.packet(0)).byteSize < 13_000)
    assertFlacWriterSamples(path.toString(), samples, 2, 48_000)

    var resumed = expect Flac.Writer.resume(path.toString())
    Swag.require(resumed.sampleFrameCount() == Frames)
    samples[Frames * 2 - 2] |= 1
    expect resumed.addFrames(samples)
    expect resumed.end()
    let mixed = expect SoundFile.load(path.toString(), preloadData: false)
    Swag.require((expect mixed.packet(1)).byteSize > 16_000)
    var decoded: Array!{s16}
    expect mixed.decodePcm16(Frames, Frames, func|ref decoded|(part)
    {
        decoded.add(part)
        return true
    })
    Swag.require(Slice.equals(decoded.toSlice(), samples))
}
