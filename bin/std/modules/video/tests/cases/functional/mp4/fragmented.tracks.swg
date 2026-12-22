#global private

using Core, Core.Errors

const Names = ["ffmpeg-fragments-h264-aac-text", "ffmpeg-fragments-hevc-ac3", "ffmpeg-fragments-vp9-mp3", "ffmpeg-fragments-mpeg2-mp2"]

func fragmentBytes(name: string)->Array!{u8} => expect File.readAllBytes(videoFixturePath(Format.toString("%.mp4", name)))

func pictureHashes(name: string)->Array!{u8} => expect File.readAllBytes(videoFixturePath(Format.toString("%.sha256", name)))

func requirePicture(reader: *Reader, picture: *PlanarFrame, hashes: *const Array!{u8}, index: u64)
{
    // Hashes the visible samples of a plane, whose rows may be longer.
    func addPlane(hash: *Hash.Sha256, plane: *const Array!{u8}, stride: u32, width, height: s32)
    {
        for row in height
        {
            let start = cast(u64, row) * stride
            hash.update(plane.toSlice()[start until start + cast(u64, width)])
        }
    }

    var hash: Hash.Sha256
    hash.reset()
    expect reader.decodeFramePlanesInto(picture, index)
    addPlane(ref hash, ref picture.luma, picture.strideLuma, picture.width, picture.height)
    addPlane(ref hash, ref picture.chromaB, picture.strideChroma, picture.width / 2, picture.chromaHeight())
    addPlane(ref hash, ref picture.chromaR, picture.strideChroma, picture.width / 2, picture.chromaHeight())
    for word, at in hash.finalize()
    {
        let offset = index * 32 + at * 4
        Swag.require(word == Math.make32(hashes[offset], hashes[offset + 1], hashes[offset + 2], hashes[offset + 3]))
    }
}

func requireOpenError(bytes: *const Array!{u8}, message: string)
{
    var rejected: Swag.Error
    discard catch Reader.openMemory("movie.mp4", bytes.toSlice()) into rejected
    Swag.require(rejected.value() != null)
    Swag.require(Core.Errors.message(rejected.value()) == message)
}

// Returns the position after the `index`th occurrence of a box name.
func boxPayload(bytes: *const Array!{u8}, name: string, index: u64)->u64
{
    var position = 0_u64
    for index + 1
    {
        let next = Slice.findSubslice(bytes.toSlice()[position to], name)
        Swag.require(next != Swag.U64.Max)
        position += next + name.count
    }

    return position
}

// One fragment holds the samples of every track, whichever way the writer states where they are.
#test
{
    for name in Names
    {
        let hashes = pictureHashes(name)
        var reader = expect Reader.open(videoFixturePath(Format.toString("%.mp4", name)))
        Swag.require(reader.frameCount() == 40 and hashes.count == 40 * 32)
        Swag.require(reader.width() == 96 and reader.height() == 64)
        Swag.require(reader.frameRate().framesPerSecond() == 25)

        var picture: PlanarFrame
        for index in 40_u64
        {
            Swag.require(Math.abs(reader.frameTimestamp(index) - cast(f64, index) / 25) < 1e-6)
            requirePicture(ref reader, ref picture, ref hashes, index)
        }

        for index in [39_u64, 11, 12, 0, 25, 24, 23, 37]
        {
            requirePicture(ref reader, ref picture, ref hashes, index)
        }

        Swag.require(reader.syncFrameAt(1) == 12 and reader.syncFrameAt(13) == 24)
    }
}

// The sound plays beside the pictures across a fragment boundary.
#test
{
    const FirstFrame = 30_000_u64
    const Encodings  = [Audio.SoundFileEncoding.AacLc, .Ac3, .Mp3, .Mp2]
    for name, index in Names
    {
        let reader = expect Reader.open(videoFixturePath(Format.toString("%.mp4", name)))
        Swag.require(reader.audioTrackCount() == 1)
        let sound = unwrap reader.audioTrack(0)
        Swag.require(sound.sampleEncoding() == Encodings[index] and sound.sampleRateHz() == 32_000)
        Swag.require(sound.numChannels() == 1 and sound.timelineStartSeconds() == 0)
        Swag.require(sound.durationInSeconds() >= 1.6 and sound.durationInSeconds() < 1.7)

        let expected = expect File.readAllBytes(videoFixturePath(Format.toString("%.pcm", name)))
        var actual: Array!{s16}
        actual.resize(expected.count / #sizeof(s16))
        expect sound.decodePcm16(FirstFrame, actual.toSlice())
        for sample, at in actual
        {
            let reference = cast #bit(s16, Math.make16(expected[at * 2 + 1], expected[at * 2]))
            Swag.require(Math.abs(cast(s32, sample) - reference) <= 8)
        }
    }
}

// Text in the fragments shows beside the pictures, although the last sample of each states no duration.
#test
{
    let reader = expect Reader.open(videoFixturePath("ffmpeg-fragments-h264-aac-text.mp4"))
    Swag.require(reader.subtitleTrackCount() == 1)
    let text = unwrap reader.subtitleTrack(0)
    Swag.require(text.cueCount() == 2)
    Swag.require(text.cueContent(0) == "First" and text.cueContent(1) == "Second\nline")
    for time, index in [0.2, 0.6, 0.9, 1.3]
    {
        let actual = index & 1 ? text.cueEndTime(index / 2) : text.cueStartTime(index / 2)
        Swag.require(Math.abs(actual - time) < 0.002)
    }
}

// QuickTime keeps the first samples in classic tables, describes media data after writing it, gives
// fragments no time of their own, and stores negative composition offsets in unsigned fields.
#test
{
    let hashes = pictureHashes("fate-frag-recording-negative-cts")
    var reader = expect Reader.open(videoFixturePath("fate-frag-recording-negative-cts.mov"))
    Swag.require(reader.frameCount() == 20 and hashes.count == 20 * 32)

    // The last picture has no successor to fill the slot before it.
    var picture: PlanarFrame
    for index in 20_u64
    {
        let slot = index < 19 ? index : 20
        Swag.require(Math.abs(reader.frameTimestamp(index) - cast(f64, slot) / 25) < 1e-6)
        requirePicture(ref reader, ref picture, ref hashes, index)
    }

    for index in [15_u64, 3, 19, 9, 10, 0]
    {
        requirePicture(ref reader, ref picture, ref hashes, index)
    }
}

// A recording cut inside its last fragment keeps the ones before it, for every track.
#test
{
    let name  = "ffmpeg-fragments-vp9-mp3"
    let whole = fragmentBytes(name)
    let path  = videoTempPath("fragments-cut", "mp4")
    defer discard catch File.delete(path)
    let third = boxPayload(whole, "moof", 2)
    for cut in [third + 40, boxPayload(whole, "mdat", 2) + 100]
    {
        expect File.writeAllBytes(path, whole.toSlice()[until cut])
        var reader = expect Reader.open(path)
        Swag.require(reader.frameCount() == 24)
        let sound = unwrap reader.audioTrack(0)
        Swag.require(sound.durationInSeconds() > 0.9 and sound.durationInSeconds() < 1.1)
        let hashes = pictureHashes(name)
        var picture: PlanarFrame
        requirePicture(ref reader, ref picture, ref hashes, 23)
    }
}

// Damage to any track of a fragment is reported.
#test
{
    let source = fragmentBytes("ffmpeg-fragments-vp9-mp3")
    let header = boxPayload(source, "tfhd", 1)
    let run    = boxPayload(source, "trun", 1)
    let first  = boxPayload(source, "trun", 0)
    let cases  = [
        {at: header + 1, value: 4_u8, message: "MP4 fragment track header is unsupported"},
        {at: header + 7, value: 9_u8, message: "MP4 fragment refers to an unsupported track"},
        {at: run,        value: 2_u8, message: "MP4 fragment sample fields are unsupported"},
        {at: run + 4,    value: 1_u8, message: "MP4 fragment sample count is outside the supported range"},
        {at: run + 6,    value: 1_u8, message: "MP4 fragment sample runs outside its media-data box"},
        {at: first + 9,  value: 1_u8, message: "MP4 fragment sample runs outside its media-data box"}]
    for test in cases
    {
        var bytes: Array!{u8}
        bytes.add(source.toSlice())
        bytes[test.at] = test.value
        requireOpenError(ref bytes, test.message)
    }
}
