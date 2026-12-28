#global private

using Core, Core.Errors

const AnimationFiles = ["ffmpeg-animation-aac.mov", "ffmpeg-fragments-animation-aac.mov"]

struct Expected
{
    kind:       TrackKind
    codecId:    string
    language:   string
    isPlayable: bool
    obstacle:   TrackObstacle = .Codec     // Of a track that does not play.
}

func requireTracks(fileName: string, expected: [..] const Expected)
{
    let tracks = expect Reader.readTracks(fileName)
    Swag.require(tracks.count == expected.count)
    for ref track, index in tracks
    {
        let wanted = expected[index]
        Swag.require(track.kind == wanted.kind and track.codecId == wanted.codecId, track.codecId)
        Swag.require(track.language == wanted.language and track.isPlayable == wanted.isPlayable, track.language)
        Swag.require(track.obstacle == (wanted.isPlayable ? .None : wanted.obstacle))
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

    for _ in 2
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
    discard catch Reader.readTracks(videoFixturePath("ffmpeg-hevc-annexb-main.hevc")) into error
    requireRefusal(error, "video format does not describe its tracks")

    for name in ["ffmpeg-fragments-animation-aac.mov", "generated-pgs.mkv", "edited-two-pcm-record-group.avi"]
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

// Transport streams name their tracks by stream type, AVI files by the header of each stream, and program
// streams by what the first packets hold.
#test
{
    const Mpeg2Video = Expected{.Picture, "MPEG-2 Video", "", true}
    requireTracks(videoFixturePath("fate-ts-dvb-subtitles.ts"), [Mpeg2Video, Expected{.Subtitle, "DVB subtitles", "eng", true}])
    requireTracks(videoFixturePath("generated-ts-pgs.m2ts"), [Mpeg2Video, Expected{.Subtitle, "PGS", "", true}])
    requireTracks(videoFixturePath("generated-ts-teletext.ts"), [Mpeg2Video, Expected{.Subtitle, "Teletext", "eng", true}])
    requireTracks(videoFixturePath("ffmpeg-ts-avc-latm.ts"), [
        Expected{.Picture, "H.264 / AVC", "", true}, Expected{.Sound, "AAC (LATM)", "", true}])
    requireTracks(videoFixturePath("ffmpeg-ts-two-programs.ts"), [
        Expected{.Picture, "H.264 / AVC", "", true}, Expected{.Sound, "MPEG audio", "", true}])
    requireTracks(videoFixturePath("synthetic-ts-truehd-ac3.ts"), [Expected{.Sound, "AC-3", "", true}])
    requireTracks(videoFixturePath("ffmpeg-m2ts-private-aac.m2ts"), [
        Expected{.Picture, "H.264 / AVC", "", true}, Expected{.Sound, "AAC", "", true}])

    let identified = expect Reader.readTracks(videoFixturePath("ffmpeg-ts-two-programs.ts"))
    Swag.require(identified[0].id == 0x100 and identified[1].id == 0x102 and identified[0].isDefault)

    requireTracks(videoFixturePath("generated-subpictures.vob"), [Mpeg2Video, Expected{.Subtitle, "DVD subpictures", "", true}])
    requireTracks(videoFixturePath("ffmpeg-mpeg2-ac3.vob"), [Mpeg2Video, Expected{.Sound, "AC-3", "", true}])
    requireTracks(videoFixturePath("ffmpeg-mpeg2-pcm16-stereo.vob"), [Mpeg2Video, Expected{.Sound, "PCM", "", true}])
    requireTracks(videoFixturePath("ffmpeg-mpeg1-mp3.mpg"), [
        Expected{.Picture, "MPEG-1 Video", "", true}, Expected{.Sound, "MP3", "", true}])
    requireTracks(videoFixturePath("generated-mpeg2-frames.m2v"), [Mpeg2Video])

    requireTracks(videoFixturePath("edited-two-pcm-record-group.avi"), [
        Expected{.Picture, "Uncompressed RGB", "", true}, Expected{.Sound, "PCM", "", true}, Expected{.Sound, "PCM", "", true}])
    requireTracks(videoFixturePath("ffmpeg-mjpeg-mp2.avi"), [
        Expected{.Picture, "MJPG", "", true}, Expected{.Sound, "MPEG Layer II", "", true}])
}

// Windows Media files describe their tracks in their header. Flash Video and MXF files show them in what comes first.
#test
{
    requireTracks(videoFixturePath("generated-vc1-groups-mp3.wmv"), [
        Expected{.Picture, "VC-1", "en", true}, Expected{.Sound, "MP3", "", true}])
    requireTracks(videoFixturePath("ffmpeg-wmv8-ac3.wmv"), [
        Expected{.Picture, "Windows Media Video 8", "", false}, Expected{.Sound, "AC-3", "", true}])
    requireTracks(videoFixturePath("ffmpeg-flv-h264-aac.flv"), [
        Expected{.Picture, "H.264 / AVC", "", true}, Expected{.Sound, "AAC", "", true}])
    requireTracks(videoFixturePath("ffmpeg-mxf-mono-pair.mxf"), [
        Expected{.Picture, "MPEG-2 Video", "", true}, Expected{.Sound, "PCM", "", true}, Expected{.Sound, "PCM", "", true}])
    requireTracks(videoFixturePath("generated-mxf-sound.mxf"), [Expected{.Sound, "PCM", "", true}])
}

// The pictures of a Flash Video file that come late are listed, whatever sound is stored before them.
#test
{
    const SoundSize  = 65_535_u32
    const SoundCount = 20_u64
    const HeaderSize = 13_u64
    let film = expect File.readAllBytes(videoFixturePath("ffmpeg-flv-h264-aac.flv"))
    var tag: Array!{u8}
    tag.add([8_u8, 0, 0xFF, 0xFF, 0, 0, 0, 0, 0, 0, 0, 0x3F])
    tag.resize(tag.count + SoundSize - 1)
    tag.addBigEndian(SoundSize + 11)
    var bytes: Array!{u8}
    bytes.add(film.toSlice()[until HeaderSize])
    for _ in SoundCount
    {
        bytes.add(tag.toSlice())
    }

    bytes.add(film.toSlice()[HeaderSize to])
    let path = withTempFile("late-pictures", "flv", bytes.toSlice())
    defer discard catch File.delete(path)
    let tracks = expect Reader.readTracks(path)
    Swag.require(tracks[0].kind == .Picture and tracks[0].isPlayable)
}

// Private data that nothing names, and TrueHD without the AC-3 frames beside it, have no decoder.
#test
{
    func damaged(name, extension: string, pattern, replacement: [..] const u8)->String
    {
        var bytes = expect File.readAllBytes(videoFixturePath(name))
        var at    = Slice.findSubslice(bytes.toSlice(), pattern)
        Swag.require(at != Swag.U64.Max)
        while at < bytes.count
        {
            Memory.copy(ref bytes[at], replacement.buffer, replacement.count)
            let next = Slice.findSubslice(bytes.toSlice()[at + 1 to], pattern)
            at = next == Swag.U64.Max ? next : at + 1 + next
        }

        return withTempFile("tracks", extension, bytes.toSlice())
    }

    // The extension of the stream identifier that announces AC-3, and the start of the first frame of AAC.
    let lossless = damaged("synthetic-ts-truehd-ac3.ts", "ts", [0x01, 0x81, 0x76], [0x01, 0x81, 0x72])
    let data     = damaged("ffmpeg-m2ts-private-aac.m2ts", "m2ts", [0xFF, 0xF1], [0x00, 0xF1])
    defer
    {
        discard catch File.delete(lossless)
        discard catch File.delete(data)
    }

    requireTracks(lossless, [Expected{.Sound, "TrueHD", "", false}])
    requireTracks(data, [
        Expected{.Picture, "H.264 / AVC", "", true}, Expected{.Other, "stream type 0x6", "", false}])
}

// A track that does not play says why.
#test
{
    func edited(name, extension: string, pattern, replacement: [..] const u8, isLast = false)->String
    {
        var bytes = expect File.readAllBytes(videoFixturePath(name))
        var at    = Slice.findSubslice(bytes.toSlice(), pattern)
        Swag.require(at != Swag.U64.Max)
        if isLast
        {
            at += 1 + Slice.findSubslice(bytes.toSlice()[at + 1 to], pattern)
        }

        for value, index in replacement
        {
            bytes[at + index] = value
        }

        return withTempFile("obstacle", extension, bytes.toSlice())
    }

    // The second mention of the codec is the one of the bitmap header.
    let cinepak = edited("ffmpeg-mjpeg-mp3.avi", "avi", cast([..] const u8, "MJPG"), cast([..] const u8, "cvid"), isLast: true)
    defer discard catch File.delete(cinepak)
    requireTracks(cinepak, [Expected{.Picture, "cvid", "", false, .Codec}, Expected{.Sound, "MP3", "", true}])

    let protected = edited("ffmpeg-h264-mp3.mp4", "mp4", cast([..] const u8, "avc1"), cast([..] const u8, "encv"), isLast: true)
    defer discard catch File.delete(protected)
    let tracks = expect Reader.readTracks(protected)
    Swag.require(tracks[0].codecId == "encv" and tracks[0].obstacle == .Protection and tracks[1].isPlayable)

    // Tracks that no decoder reads stand beside the sound that plays.
    let mixed = expect Reader.readTracks(videoFixturePath("unsupported-opus-audio-fallback.webm"))
    for ref track in mixed where track.kind == .Picture
    {
        Swag.require(track.obstacle == .Codec)
    }
}
