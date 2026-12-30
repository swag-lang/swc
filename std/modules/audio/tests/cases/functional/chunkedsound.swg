#global #[Swag.StrictSafety]
#global private

using Core

struct ChunkedSoundCase
{
    name:      string
    encoding:  SoundFileEncoding
    tolerance: s32     // Largest difference from the samples that were encoded, for coarse encodings.
}

// Channel orders of a sound of six channels, from the layouts that containers state.
struct LayoutCase
{
    tag:   u8         // Low byte of the first half of a Core Audio layout tag.
    order: [6] u8     // The stored channel for each one in WAVE order.
    mask:  u32
}

private const WaveOrder: [6] u8 = [0, 1, 2, 3, 4, 5]

private const LayoutCases = [LayoutCase{121, [0, 1, 2, 3, 4, 5], 0x3F},
                             LayoutCase{122, [0, 1, 4, 5, 2, 3], 0x3F},
                             LayoutCase{123, [0, 2, 1, 5, 3, 4], 0x3F},
                             LayoutCase{124, [1, 2, 0, 5, 3, 4], 0x3F}]

private func openCopy(bytes: [..] const u8, extension = "m4a")->SoundFile fail
{
    let path = audioRunTempPath("chunked", extension)
    try File.writeAllBytes(path, bytes)
    return try SoundFile.load(path, preloadData: extension == "caf")
}

private func removeCopies()
{
    discard catch File.delete(audioRunTempPath("chunked", "m4a"))
    discard catch File.delete(audioRunTempPath("chunked", "caf"))
}

private func fixtureBytes(name: string)->Array!{u8} => expect File.readAllBytes(audioGetTestFixturePath(name))

// Returns the position after a four-character name.
private func afterName(bytes: [..] const u8, name: string)->u64
{
    let position = Slice.findSubslice(bytes, cast([..] const u8, name))
    Swag.require(position != Swag.U64.Max)
    return position + 4
}

// Checks a sound of six channels whose stored channel `c` has the samples `(c + 1) * 4000 + 5 * frame`.
private func requireOrder(sound: *const SoundFile, order: [..] const u8, tolerance = 0_s32, name = "")
{
    let samples = expect audioDecodeSoundPcm16(sound)
    Swag.require(sound.sampleFrameCount() == 600 and samples.count == 3600, name)
    for sample, index in samples
    {
        let expected = (cast(s32, order[index % 6]) + 1) * 4000 + cast(s32, index / 6) * 5
        Swag.require(Math.abs(cast(s32, sample) - expected) <= tolerance, name)
    }
}

// Uncompressed tracks of QuickTime play every sample, whatever its width and its byte order.
#test
{
    const Cases = [ChunkedSoundCase{"quicktime-pcm-s16le.m4a", .Pcm16, 0},
                   ChunkedSoundCase{"quicktime-pcm-s16be.m4a", .Pcm16Be, 0},
                   ChunkedSoundCase{"quicktime-pcm-s24le.m4a", .Pcm24, 0},
                   ChunkedSoundCase{"quicktime-pcm-s24be.m4a", .Pcm24Be, 0},
                   ChunkedSoundCase{"quicktime-pcm-s32be.m4a", .Pcm32Be, 0},
                   ChunkedSoundCase{"quicktime-pcm-f32be.m4a", .Float32Be, 1},
                   ChunkedSoundCase{"quicktime-pcm-f64le.m4a", .Float64, 1},
                   ChunkedSoundCase{"quicktime-pcm-u8.m4a", .Pcm8, 256},
                   ChunkedSoundCase{"quicktime-pcm-s8.m4a", .Pcm8Signed, 256},
                   ChunkedSoundCase{"quicktime-pcm-mulaw.m4a", .MuLaw, 512},
                   ChunkedSoundCase{"quicktime-pcm-alaw.m4a", .ALaw, 512}]
    for entry in Cases
    {
        let soundPath = audioGetTestFixturePath(entry.name)
        let sound = expect SoundFile.load(soundPath)
        Swag.require(sound.sampleEncoding() == entry.encoding and sound.sampleRateHz() == 8_000, entry.name)
        Swag.require(sound.numChannels() == 2 and sound.sampleFrameCount() == 300, entry.name)
        Swag.require(sound.speakerChannelMask() == 3 and not sound.isIncomplete(), entry.name)
        let samples = expect audioDecodeSoundPcm16(ref sound)
        Swag.require(samples.count == 600, entry.name)
        for frame in 300
        {
            let left  = cast(s32, frame) * 100 - 15_000
            let right = 12_000 - cast(s32, frame) * 70
            Swag.require(Math.abs(cast(s32, samples[frame * 2]) - left) <= entry.tolerance, entry.name)
            Swag.require(Math.abs(cast(s32, samples[frame * 2 + 1]) - right) <= entry.tolerance, entry.name)
        }
    }
}

// The three kinds of ADPCM are indexed by packet, though the tables of two of them count sample frames.
#test
{
    for name in ["quicktime-adpcm-ima-qt.m4a", "quicktime-adpcm-ms.m4a", "quicktime-adpcm-ima-wav.m4a"]
    {
        let soundPath = audioGetTestFixturePath(name)
        let sound   = expect SoundFile.load(soundPath)
        let samples = expect audioDecodeSoundPcm16(ref sound)
        Swag.require(sound.numChannels() == 2 and samples.count == sound.sampleFrameCount() * 2, name)
        Swag.require(sound.sampleFrameCount() >= 5000, name)

        // The measure takes a rate of 48,000 Hz, six times that of the files.
        audioRequireTone(samples.toSlice(), 100, 2, 0, 6 * 300, 9000.0 / 32_768)
        audioRequireTone(samples.toSlice(), 100, 2, 1, 6 * 500, 9000.0 / 32_768)
    }
}

// Channels stored in another order than that of WAVE come out in WAVE order, from every container that states one.
#test
{
    defer removeCopies()
    var movie = fixtureBytes("quicktime-pcm-s24be-5.1.m4a")
    var core  = fixtureBytes("pcm-s16be-5.1.caf")
    let wave  = expect openCopy(movie.toSlice())
    requireOrder(ref wave, WaveOrder)
    let coreWave = expect openCopy(core.toSlice(), "caf")
    requireOrder(ref coreWave, WaveOrder)
    let movieTag = afterName(movie.toSlice(), "chan") + 4
    let coreTag  = afterName(core.toSlice(), "chan") + 8
    for entry in LayoutCases
    {
        let record: [12] u8 = [0, entry.tag, 0, 6, 0, 0, 0, 0, 0, 0, 0, 0]
        for value, index in record
        {
            movie[movieTag + index] = value
            core[coreTag + index]   = value
        }

        let track = expect openCopy(movie.toSlice())
        let file  = expect openCopy(core.toSlice(), "caf")
        requireOrder(ref track, entry.order)
        requireOrder(ref file, entry.order)
        Swag.require(track.speakerChannelMask() == entry.mask and file.speakerChannelMask() == entry.mask)
        Swag.require(not track.hasUnmappedLayout() and not file.hasUnmappedLayout())
    }

    // MP4 states a configuration number, whose order starts with the center.
    var iso     = fixtureBytes("pcm-s16le-5.1.m4a")
    let isoWave = expect openCopy(iso.toSlice())
    requireOrder(ref isoWave, WaveOrder)
    let structure = afterName(iso.toSlice(), "chnl") + 4
    iso[structure + 1] = 6
    for index in 8_u32
    {
        iso[structure + 2 + index] = 0
    }

    let isoSound = expect openCopy(iso.toSlice())
    requireOrder(ref isoSound, LayoutCases[3].order)
    Swag.require(isoSound.speakerChannelMask() == 0x3F)
}

// Every read of a sound whose channels move gives the same bytes, wherever it starts.
#test
{
    defer removeCopies()
    var movie = fixtureBytes("quicktime-pcm-s24be-5.1.m4a")
    let tag   = afterName(movie.toSlice(), "chan") + 4
    let record: [8] u8 = [0, 124, 0, 6, 0, 0, 0, 0]
    for value, index in record
    {
        movie[tag + index] = value
    }

    let sound = expect openCopy(movie.toSlice())
    let whole = expect sound.readPayload(0, Swag.U64.Max)
    Swag.require(whole.count == 600 * 18 and sound.payloadSize() == whole.count)
    for offset in [0_u64, 1, 3, 17, 18, 5000, 10_799]
    {
        for size in [1_u64, 2, 19, 700, 20_000]
        {
            let part = expect sound.readPayload(offset, size)
            Swag.require(Slice.equals(part.toSlice(), whole.toSlice()[offset until offset + Math.min(size, whole.count - offset)]))
        }
    }

    // A range decodes to what the whole sound has there.
    let samples = expect audioDecodeSoundPcm16(ref sound)
    var range: [45 * 6] s16
    expect sound.decodePcm16(123, range)
    Swag.require(Slice.equals(range[to], samples.toSlice()[123 * 6 until 168 * 6]))
}

// A layout that WAVE positions cannot express is reported, and the channels stay in their stored order.
#test
{
    defer removeCopies()
    var movie          = fixtureBytes("quicktime-pcm-s24be-5.1.m4a")
    var core           = fixtureBytes("pcm-s16be-5.1.caf")
    let record: [8] u8 = [0, 200, 0, 6, 0, 0, 0, 0]
    let movieTag       = afterName(movie.toSlice(), "chan") + 4
    let coreTag        = afterName(core.toSlice(), "chan") + 8
    for value, index in record
    {
        movie[movieTag + index] = value
        core[coreTag + index]   = value
    }

    let track = expect openCopy(movie.toSlice())
    let file  = expect openCopy(core.toSlice(), "caf")
    requireOrder(ref track, WaveOrder)
    requireOrder(ref file, WaveOrder)
    Swag.require(track.hasUnmappedLayout() and
                 track.speakerChannelMask() == 0 and
                 not track.hasField(.SpeakerMask))
    Swag.require(file.hasUnmappedLayout() and file.speakerChannelMask() == 0)
}

// Samples of fragments play like those of a table.
#test
{
    let soundPath = audioGetTestFixturePath("pcm-f32le-5.1-fragments.m4a")
    let sound = expect SoundFile.load(soundPath)
    Swag.require(sound.sampleEncoding() == .Float32 and sound.speakerChannelMask() == 0x3F)
    requireOrder(ref sound, WaveOrder, 1)
}

// An edit list cuts uncompressed sound at the exact frame, on both sides.
#test
{
    defer removeCopies()
    var movie = fixtureBytes("quicktime-pcm-s16le.m4a")
    let edit  = afterName(movie.toSlice(), "elst") + 8

    // The movie clock has 1,000 ticks a second, and that of the sound 8,000.
    movie[edit + 3] = 20
    movie[edit + 7] = 101
    let sound   = expect openCopy(movie.toSlice())
    let samples = expect audioDecodeSoundPcm16(ref sound)
    Swag.require(sound.sampleFrameCount() == 160 and samples.count == 320)
    for frame in 160
    {
        Swag.require(samples[frame * 2] == (cast(s32, frame) + 101) * 100 - 15_000)
    }
}

// A cut file plays the frames it holds, in one long chunk too.
#test
{
    defer removeCopies()
    let bytes = fixtureBytes("quicktime-pcm-u8-faststart.m4a")
    let start = afterName(bytes.toSlice(), "mdat")
    let whole = expect openCopy(bytes.toSlice())
    Swag.require(whole.sampleFrameCount() == 10_000 and not whole.isIncomplete())
    for kept in [1_u64, 4095, 4096, 4097, 9_999]
    {
        let cut     = expect openCopy(bytes[until start + kept])
        let payload = expect cut.readPayload(0, Swag.U64.Max)
        Swag.require(cut.isIncomplete() and cut.sampleFrameCount() == kept)
        Swag.require(Slice.equals(payload.toSlice(), bytes[start until start + kept]))
    }
}

// Damage never reads outside of the file.
#test
{
    defer removeCopies()
    for name in ["quicktime-pcm-s24be.m4a", "quicktime-adpcm-ms.m4a", "pcm-s16le-5.1.m4a", "pcm-f32le-5.1-fragments.m4a"]
    {
        var bytes = fixtureBytes(name)
        let boxes = Slice.findSubslice(bytes.toSlice(), cast([..] const u8, "moov"))
        for index in 300_u32
        {
            let at    = (boxes + index * 2) % bytes.count
            let saved = bytes[at]
            bytes[at] = saved ^ 0xFF
            let sound = catch openCopy(bytes.toSlice()) orelse {}
            bytes[at] = saved
            if sound.sampleFrameCount()
            {
                discard catch audioDecodeSoundPcm16(ref sound) orelse {}
            }
        }
    }
}

// The priming that a tag states is left out when no edit list does it.
#test
{
    let tag = Mp4.GaplessTag.parse(" 00000000 00000840 000001C0 0000000000018E00 00000000 00000000")
    Swag.require(tag.priming == 0x840 and tag.padding == 0x1C0 and tag.length == 0x18E00)
    Swag.require(Mp4.GaplessTag.parse(" 00000000 00000840 000001C0").length == 0)
    Swag.require(Mp4.GaplessTag.parse(" 00000000 00000840 000001C0 00000000000018E00").length == 0)
    Swag.require(Mp4.GaplessTag.parse("").length == 0)

    for scale in 1_u64 until 3
    {
        var packets: Mp4.SoundPackets
        for index in 102_u32
        {
            packets.packets.add({index, 1, 1024 * cast(u32, scale)})
        }

        packets.frameCount = 102 * 1024 * scale
        var options: PacketStreamOptions
        let stated = Mp4.GaplessTag{2112, 1600, 102 * 1024 - 3712}
        stated.trim(ref packets, ref options)
        Swag.require(options.leadingTrimFrames == 2112 * scale and options.trailingTrimFrames == 576 * scale)
        Swag.require(packets.packets.count == 101 and packets.frameCount == 101 * 1024 * scale)

        // Now it describes another sound.
        options = {}
        stated.trim(ref packets, ref options)
        Swag.require(not options.leadingTrimFrames and packets.packets.count == 101)
    }
}
