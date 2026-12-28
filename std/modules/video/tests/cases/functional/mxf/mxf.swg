#global private

using Core, Core.Errors, Audio

func fixturePath(name: string)->String => videoFixturePath(Format.toString("%.mxf", name))

// Checks that a tenth of a second of the sound at `first` is a 440 Hz tone.
func requireToneAt(sound: *const SoundFile, first: u64)
{
    var samples: Array!{s16}
    samples.resize(4800)
    expect sound.decodePcm16(first, samples.toSlice())
    var crossings = 0_u32
    for index in 1_u64 until samples.count where samples[index - 1] < 0 and samples[index] >= 0
    {
        crossings += 1
    }

    Swag.require(crossings >= 43 and crossings <= 45)
}

// Operational pattern 1a: MPEG-2 pictures that are not shown in the order they are stored, and PCM.
#test
{
    const Name = "ffmpeg-mxf-mpeg2"
    var reader = expect Reader.open(fixturePath(Name))
    let info   = reader.streamInfo()
    Swag.require(info.codecName == "MPEG-2 Video" and info.width == 96 and info.height == 64)
    Swag.require(info.frameRate.numerator() == 25 and info.frameRate.denominator() == 1)
    for index in reader.frameCount()
    {
        Swag.require(Math.abs(reader.frameTimestamp(index) - cast(f64, index) / 25) < 0.0001)
    }

    videoRequirePictures(ref reader, Name)

    Swag.require(reader.trackCount() == 2 and reader.audioTrackCount() == 1)
    Swag.require(reader.track(1)!.kind == .Sound and
                 reader.track(1)!.isPlayable and
                 reader.track(1)!.codecId == "PCM")
    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.sampleEncoding() == .Pcm16 and sound.sampleRateHz() == 48_000 and sound.numChannels() == 1)
    Swag.require(sound.sampleFrameCount() == 19_200 and sound.timelineStartSeconds() == 0)
    requireToneAt(sound, 0)
    requireToneAt(sound, 14_000)

    let silent = expect Reader.open(fixturePath(Name), pictureOnly: true)
    Swag.require(silent.frameCount() == 10 and silent.audioTrackCount() == 0)
}

// ProRes pictures with 24-bit sound, and operational pattern Atom with DNxHR in one clip.
#test
{
    var prores = expect Reader.open(fixturePath("ffmpeg-mxf-prores"))
    Swag.require(prores.streamInfo().codecName == "Apple ProRes")
    videoRequirePictures(ref prores, "ffmpeg-mxf-prores")
    let sound = unwrap prores.audioTrack(0)
    Swag.require(sound.sampleEncoding() == .Pcm24 and sound.sampleFrameCount() == 5760)
    requireToneAt(sound, 960)

    var atom = expect Reader.open(fixturePath("ffmpeg-mxf-opatom-dnxhr"))
    Swag.require(atom.streamInfo().codecName == "Avid DNxHR" and atom.audioTrackCount() == 0)
    Swag.require(Math.abs(atom.frameTimestamp(2) - 0.08) < 0.0001 and atom.frameAtTime(0.05) == 1)
    videoRequirePictures(ref atom, "ffmpeg-mxf-opatom-dnxhr")
}

// Counts how often the channel `channel` of `sound` rises through zero.
func crossingsOf(sound: *const SoundFile, channel: u64)->u32
{
    let channels = cast(u64, sound.numChannels())
    var samples: Array!{s16}
    samples.resize(cast(u64, sound.sampleFrameCount()) * channels)
    expect sound.decodePcm16(0, samples.toSlice())
    var result = 0_u32
    for frame in 1_u64 until samples.count / channels
    {
        let at = frame * channels + channel
        if samples[at - channels] < 0 and samples[at] >= 0
        {
            result += 1
        }
    }

    return result
}

// The layout of a D-10 tape: pictures with lines above the part that is shown, whose height is that of a field,
// and sound in the first four of eight AES3 channels. The tones are 100 Hz apart.
#test
{
    const Name = "generated-mxf-d10"
    var reader = expect Reader.open(fixturePath(Name))
    let info   = reader.streamInfo()
    Swag.require(info.width == 96 and info.height == 48 and info.displayWidth == 64 and info.displayHeight == 48)
    videoRequirePictures(ref reader, Name)

    Swag.require(reader.audioTrackCount() == 1 and reader.track(1)!.codecId == "PCM")
    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.sampleEncoding() == .PcmAes3 and sound.sampleRateHz() == 8000 and sound.numChannels() == 4)
    Swag.require(sound.sampleFrameCount() == 1280)
    for channel in 4_u64
    {
        let expected = cast(f64, 200 + channel * 100) * 1280 / 8000
        Swag.require(Math.abs(cast(f64, crossingsOf(sound, channel)) - expected) <= 1)
    }
}

// The two tracks of one channel of a file are the sides of one sound.
#test
{
    var reader = expect Reader.open(fixturePath("ffmpeg-mxf-mono-pair"))
    Swag.require(reader.trackCount() == 3 and reader.audioTrackCount() == 1)
    Swag.require(reader.track(1)!.isPlayable and reader.track(2)!.isPlayable)
    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.numChannels() == 2 and sound.sampleRateHz() == 48_000 and sound.sampleFrameCount() == 4800)
    Swag.require(Math.abs(cast(f64, crossingsOf(sound, 0)) - 44) <= 1)
    Swag.require(Math.abs(cast(f64, crossingsOf(sound, 1)) - 88) <= 1)
}

// Any other number of them stay apart, as nothing says which ones belong together.
#test
{
    let reader = expect Reader.open(fixturePath("ffmpeg-mxf-mono-three"))
    Swag.require(reader.trackCount() == 4 and reader.audioTrackCount() == 3)
    for index in 3_u32
    {
        let sound = unwrap reader.audioTrack(index)
        Swag.require(sound.sampleEncoding() == .Pcm16 and
                     sound.numChannels() == 1 and
                     sound.sampleFrameCount() == 1920)
        Swag.require(reader.track(index + 1)!.isPlayable)
    }
}

// The labels of the channels tell which tracks make one sound, and where its channels go. The tones of the tracks
// are 250 Hz apart.
#test
{
    let reader = expect Reader.open(fixturePath("generated-mxf-groups"))
    Swag.require(reader.trackCount() == 9 and reader.audioTrackCount() == 2)
    for index in 1_u32 until 9
    {
        let track = unwrap reader.track(index)
        Swag.require(track.isPlayable and track.language == (index <= 6 ? "en" : "fr-CA"))
    }

    // The file has L, C, R, Ls, Rs and LFE, then the right and the left side of a second sound.
    let surround = unwrap reader.audioTrack(0)
    Swag.require(surround.numChannels() == 6 and
                 surround.speakerChannelMask() == 0x3F and
                 surround.sampleFrameCount() == 5760 and
                 surround.language() == "en")
    for expected, channel in [30, 90, 60, 180, 120, 150]
    {
        Swag.require(Math.abs(cast(s32, crossingsOf(surround, channel)) - expected) <= 1)
    }

    let stereo = unwrap reader.audioTrack(1)
    Swag.require(stereo.numChannels() == 2 and stereo.speakerChannelMask() == 3 and stereo.language() == "fr-CA")
    for expected, channel in [240, 210]
    {
        Swag.require(Math.abs(cast(s32, crossingsOf(stereo, channel)) - expected) <= 1)
    }
}

// The channels of one track can have labels too, in any order.
#test
{
    let reader = expect Reader.open(fixturePath("generated-mxf-labels"))
    Swag.require(reader.audioTrackCount() == 1 and reader.track(1)!.language == "de")
    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.numChannels() == 6 and
                 sound.speakerChannelMask() == 0x3F and
                 sound.sampleFrameCount() == 3840)
    for expected, channel in [40, 20, 60, 120, 80, 100]
    {
        Swag.require(Math.abs(cast(s32, crossingsOf(sound, channel)) - expected) <= 1)
    }
}

// VC-1 pictures of the advanced profile, wrapped by frame.
#test
{
    var reader = expect Reader.open(fixturePath("generated-mxf-vc1"))
    Swag.require(reader.streamInfo().codecName == "VC-1" and reader.frameCount() == 12)
    for index in reader.frameCount()
    {
        Swag.require(Math.abs(reader.frameTimestamp(index) - cast(f64, index) / 25) < 0.0001)
        Swag.require(reader.syncFrameAt(index) == (index + 3) / 4 * 4)
    }

    videoRequirePictures(ref reader, "generated-vc1-groups")
}

// MPEG-4 Part 2 pictures whose layer header is a property of the metadata alone. Each of the two elements of a track
// holds several edit units, and the sound of the second one follows that of the first.
#test
{
    const Name = "generated-mxf-mpeg4"
    var reader = expect Reader.open(fixturePath(Name))
    let info   = reader.streamInfo()
    Swag.require(info.codecName == "MPEG-4 Part 2" and info.width == 96 and info.height == 64)
    Swag.require(reader.frameCount() == 12 and reader.syncFrameAt(3) == 6 and reader.syncFrameAt(8) == 11)
    for index in reader.frameCount()
    {
        Swag.require(Math.abs(reader.frameTimestamp(index) - cast(f64, index) / 25) < 0.0001)
    }

    videoRequirePictures(ref reader, Name)

    let sound = unwrap reader.audioTrack(0)
    Swag.require(sound.sampleFrameCount() == 3840 and sound.sampleRateHz() == 8000)
    Swag.require(Math.abs(cast(f64, crossingsOf(sound, 0)) - 440.0 * 3840 / 8000) <= 1)
}

// H.264 fields of several slices each. The second field predicts from the first one, and the picture
// still starts a decode.
#test
{
    var reader   = expect Reader.open(fixturePath("ffmpeg-mxf-h264-field-slices"))
    var original = expect Reader.open(videoFixturePath("fate-slice2-field-aurora4.h264"))
    Swag.require(reader.frameCount() == 2 and reader.streamInfo().codecName == "H.264 / AVC")

    // The stream stores fifteen pictures between these two.
    for index in 2_u64
    {
        var expected, picture: PlanarFrame
        expect reader.decodeFramePlanesInto(ref picture, index)
        expect original.decodeFramePlanesInto(ref expected, index * 16)
        Swag.require(Slice.equals(picture.luma.toSlice(), expected.luma.toSlice()))
        Swag.require(Slice.equals(picture.chromaB.toSlice(), expected.chromaB.toSlice()))
        Swag.require(Slice.equals(picture.chromaR.toSlice(), expected.chromaR.toSlice()))
    }
}

// VC-1 pictures of the main profile have no start codes. Their setup is in the metadata alone, and only the index table
// tells where those of a clip are, counted from the key of the clip or, as some writers do, from its content.
#test
{
    const Pictures  = "generated-wmv9-groups"
    const FirstUnit = 8004_u64     // Where the first entry of the index table states its place.
    const EntrySize = 11_u64
    const HeadSize  = 25_u8     // Key and length of the clip.
    var clip = expect File.readAllBytes(fixturePath("generated-mxf-wmv9-clip"))
    for form in 3_u32
    {
        if form == 2
        {
            for unit in 12_u64
            {
                let at    = FirstUnit + unit * EntrySize
                let place = Math.make16(clip[at], clip[at + 1]) - HeadSize
                clip[at]     = cast(u8, place >> 8)
                clip[at + 1] = cast(u8, place & 255)
            }
        }

        var reader = form ? expect Reader.openMemory("clip.mxf", clip.toSlice()) : expect Reader.open(fixturePath("generated-mxf-wmv9"))
        Swag.require(reader.width() == 80 and reader.height() == 64 and reader.frameCount() == 12)
        for index in reader.frameCount()
        {
            Swag.require(Math.abs(reader.frameTimestamp(index) - cast(f64, index) / 25) < 0.0001)
        }

        videoRequirePictures(ref reader, Pictures)
    }

    // Without the table, nothing does.
    var rejected: Swag.Error
    discard catch Reader.openMemory("clip.mxf", clip.toSlice()[until FirstUnit - 200]) into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)
}

// Every field of these H.264 pictures is an edit unit of its own.
#test
{
    var reader = expect Reader.open(fixturePath("generated-mxf-h264-fields"))
    Swag.require(Math.abs(reader.streamInfo().frameRate.framesPerSecond() - 25) < 0.001)
    Swag.require(Math.abs(reader.durationInSeconds() - 2) < 0.001 and Math.abs(reader.frameTimestamp(30) - 1.2) < 0.001)
    videoRequirePictures(ref reader, "generated-mxf-h264-fields")
}

// A file that lost its end, and with it its footer, keeps the pictures before. A lost picture costs
// itself and what predicts from it.
#test
{
    const Name = "ffmpeg-mxf-prores"
    let bytes = expect File.readAllBytes(fixturePath(Name))
    var whole = expect Reader.openMemory("clip.mxf", bytes.toSlice())
    var expected, picture: PlanarFrame
    expect whole.decodeFramePlanesInto(ref expected, 0)

    var last = 0_u64
    for index in bytes.count - 4 where Utf8.startsWith(bytes.toSlice()[index to], "icpf")
    {
        last = index
    }

    var cut = expect Reader.openMemory("clip.mxf", bytes.toSlice()[until last + 100])
    Swag.require(cut.frameCount() == 2)
    expect cut.decodeFramePlanesInto(ref picture, 0)
    Swag.require(Slice.equals(picture.luma.toSlice(), expected.luma.toSlice()))
}

// Essence that has no decoder is named.
#test
{
    var bytes = expect File.readAllBytes(fixturePath("ffmpeg-mxf-prores"))
    for index in bytes.count - 4 where Utf8.startsWith(bytes.toSlice()[index to], "icpf")
    {
        bytes[index] = 'x'
    }

    var rejected: Swag.Error
    discard catch Reader.openMemory("clip.mxf", bytes.toSlice()) into rejected
    Swag.require(rejected.value() != null)
    let message = String.from(Core.Errors.message(rejected.value()))
    Swag.require(Utf8.startsWith(message.toSlice(), "video decoder does not support the '"))
    Swag.require(Utf8.endsWith(message.toSlice(), "' pictures of this MXF file"))
}

// No damage makes the reader leave its buffers.
#test
{
    for name in ["ffmpeg-mxf-mpeg2", "ffmpeg-mxf-prores", "ffmpeg-mxf-opatom-dnxhr", "ffmpeg-mxf-h264-field-slices", "ffmpeg-mxf-mono-pair", "generated-mxf-d10", "generated-mxf-groups", "generated-mxf-h264-fields", "generated-mxf-labels", "generated-mxf-mpeg4", "generated-mxf-vc1", "generated-mxf-wmv9", "generated-mxf-wmv9-clip"]
    {
        let bytes = expect File.readAllBytes(fixturePath(name))
        var random: Random.Generator!{Random.MersenneTwister64}
        random.seedU64(47)
        for turn in 60_u64
        {
            var damaged: Array!{u8}
            damaged.add(bytes.toSlice()[until turn % 5 ? bytes.count : random.nextU64() % bytes.count + 1])
            for _ in 1 + turn % 16
            {
                // The header metadata takes the first eight kilobytes, and only a part of the file.
                let range = turn & 1 ? Math.min(damaged.count, 8192) : damaged.count
                damaged[random.nextU64() % range] = cast(u8, random.nextU64() & 255)
            }

            var rejected: Swag.Error
            var reader = catch Reader.openMemory("clip.mxf", damaged.toSlice()) into rejected orelse {}
            if rejected.isEmpty()
            {
                var picture: PlanarFrame
                catch reader.decodeFramePlanesInto(ref picture, 0)
                catch reader.decodeFramePlanesInto(ref picture, reader.frameCount() / 2)
            }
        }
    }
}
