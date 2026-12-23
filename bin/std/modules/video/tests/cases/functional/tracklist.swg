#global private

using Core, Core.Errors

const AnimationFiles = ["ffmpeg-animation-aac.mov", "ffmpeg-fragments-animation-aac.mov"]

struct Expected
{
    kind:       TrackKind
    codecId:    string
    language:   string
    isPlayable: bool
}

func requireTracks(fileName: string, expected: [..] const Expected)
{
    let tracks = expect Reader.readTracks(fileName)
    Swag.require(tracks.count == expected.count)
    for ref track, index in tracks
    {
        let wanted = expected[index]
        Swag.require(track.kind == wanted.kind and track.codecId == wanted.codecId)
        Swag.require(track.language == wanted.language and track.isPlayable == wanted.isPlayable)
    }
}

func requireRefusal(error: Swag.Error, text: string)
{
    Swag.require(error.value() is UnsupportedFormatError)
    Swag.require(message(error.value()) == text)
}

func withTempFile(name, extension: string, bytes: [..] const u8)->String
{
    let path = videoTempPath(name, extension)
    expect File.writeAllBytes(path, bytes)
    return path
}

// The tracks are told apart before a decoder is chosen, whatever the file holds.
#test
{
    for name in AnimationFiles
    {
        requireTracks(videoFixturePath(name), [
            Expected{.Picture, "rle ", "", false}, Expected{.Sound, "mp4a", "eng", true}, Expected{.Sound, "mp4a", "fra", true}])
    }

    // Vorbis shares the sample entry of AAC.
    let vorbis = videoFixturePath("ffmpeg-h264-vorbis-aac.mp4")
    requireTracks(vorbis, [
        Expected{.Picture, "avc1", "", true}, Expected{.Sound, "mp4a", "eng", true}, Expected{.Sound, "mp4a", "fra", true}])
    let reader = expect Reader.open(vorbis)
    Swag.require(reader.frameCount() == 8 and reader.audioTrackCount() == 2)
    Swag.require(reader.audioTrack(0)!.sampleEncoding() == .Vorbis and reader.audioTrack(1)!.sampleEncoding() == .AacLc)

    // Without a decoder for a sound, or with a broken configuration, the pictures and the other sound still play.
    const VorbisObjectType = 0xDD_u8
    var bytes      = expect File.readAllBytes(vorbis)
    let descriptor = Slice.findSubslice(bytes.toSlice(), cast([..] const u8, "esds"))
    let objectType = descriptor + Slice.findSubslice(bytes.toSlice()[descriptor until], [VorbisObjectType])
    let setup      = Slice.findSubslice(bytes.toSlice(), cast([..] const u8, "vorbis"))
    for damaged in [objectType, setup]
    {
        let saved = bytes[damaged]
        bytes[damaged] = 0xC1
        let path = withTempFile("sound", "mp4", bytes.toSlice())
        defer discard catch File.delete(path)
        bytes[damaged] = saved

        let film = expect Reader.open(path)
        Swag.require(film.frameCount() == 8 and film.audioTrackCount() == 1)
        Swag.require(not film.track(1)!.isPlayable and film.audioTrackInfo(0)!.language == "fra")
    }

    requireTracks(videoFixturePath("generated-pgs.mkv"), [
        Expected{.Picture, "V_MPEG2", "und", true}, Expected{.Subtitle, "S_HDMV/PGS", "und", true}])
}

// The extension does not matter, and a file whose every track is refused still lists them.
#test
{
    var bytes = expect File.readAllBytes(videoFixturePath("unsupported-opus-audio-fallback.webm"))
    let named = withTempFile("tracks", "avi", bytes.toSlice())
    defer discard catch File.delete(named)
    let tracks = expect Reader.readTracks(named)
    Swag.require(tracks.count == 3)
    for ref track in tracks
    {
        Swag.require(track.isPlayable == (track.kind == .Sound))
    }

    for 2
    {
        let position = Slice.findSubslice(bytes.toSlice(), "A_OPUS")
        Swag.require(position != Swag.U64.Max)
        bytes[position + 2] = 'X'
    }

    let refused = withTempFile("tracks", "webm", bytes.toSlice())
    defer discard catch File.delete(refused)
    var error: Swag.Error
    discard catch Reader.open(refused) into error
    requireRefusal(error, "video decoder does not support Matroska codec 'V_TST'")
    for ref track in expect Reader.readTracks(refused)
    {
        Swag.require(not track.isPlayable)
    }
}

// A movie whose pictures have no decoder opens with its sound, which matches an independent decoder.
#test
{
    let reference = expect File.readAllBytes(videoFixturePath("ffmpeg-animation-aac.pcm"))
    for name, fileIndex in AnimationFiles
    {
        let reader = expect Reader.open(videoFixturePath(name))
        let info   = reader.streamInfo()
        Swag.require(info.unavailablePictureCodec == "rle " and info.codecName == "AAC-LC audio")
        Swag.require(reader.frameCount() == 0 and reader.width() == 0 and reader.height() == 0)
        Swag.require(reader.trackCount() == 3 and reader.audioTrackCount() == 2)
        Swag.require(reader.audioTrackInfo(0)!.language == "eng" and reader.audioTrackInfo(1)!.language == "fra")

        // The movie box of the fragmented file is written before the encoder states its delay, so
        // its sound starts with the 1024 samples the other file leaves out.
        const Compared = 23_000_u64
        let delay = fileIndex ? 1_024_u64 : 0
        let sound = unwrap reader.audioTrack(1)
        Swag.require(sound.sampleRateHz() == 16_000 and sound.numChannels() == 1)
        Swag.require(sound.sampleFrameCount() >= 24_000)
        for first in [0_u64, 5_000, 1_024, 20_000]
        {
            var samples: Array!{s16}
            samples.resize(Compared - first)
            expect sound.decodePcm16(first + delay, samples.toSlice())
            for sample, index in samples
            {
                let at   = (first + index) * 2
                let bits = Math.make16(reference[at + 1], reference[at])
                Swag.require(Math.abs(cast(s32, sample) - cast #bit (s16, bits)) <= 1)
            }
        }
    }
}

// Pictures asked for alone, and sound that cannot be streamed from memory, state the missing codec.
#test
{
    const Refusal = "video decoder does not support the MP4 'rle ' video codec"
    for name in AnimationFiles
    {
        var error: Swag.Error
        discard catch Reader.open(videoFixturePath(name), pictureOnly: true) into error
        requireRefusal(error, Refusal)

        let bytes = expect File.readAllBytes(videoFixturePath(name))
        var memoryError: Swag.Error
        discard catch Reader.openMemory(name, bytes.toSlice()) into memoryError
        requireRefusal(memoryError, Refusal)
    }
}

// A format that does not describe its tracks says so, and a cut description is not a shorter list.
#test
{
    var error: Swag.Error
    discard catch Reader.readTracks(videoFixturePath("fate-ts-dvb-subtitles.ts")) into error
    requireRefusal(error, "video format does not describe its tracks")

    for name in ["ffmpeg-fragments-animation-aac.mov", "generated-pgs.mkv"]
    {
        let path     = videoFixturePath(name)
        let bytes    = expect File.readAllBytes(path)
        let complete = (expect Reader.readTracks(path)).count
        let cut      = videoTempPath("cut", String.toLower(Path.extension(name)![1 to]))
        defer discard catch File.delete(cut)
        var refusals: u32
        for step in 81_u64
        {
            let size = 16 + step * 37
            expect File.writeAllBytes(cut, bytes.toSlice()[until size])
            var tracks: Array!{TrackInfo}
            var damage: Swag.Error
            tracks = catch Reader.readTracks(cut) into damage orelse {}
            Swag.require(damage.value() ? tracks.isEmpty() : tracks.count == complete)
            refusals += cast(u32, damage.value() != null)
        }

        Swag.require(refusals > 5)
    }
}
