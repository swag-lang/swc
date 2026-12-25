#global internal

using Core, Pixel

// Returns the path of a fixture of this test suite.
func videoFixturePath(name: string)->String
{
    let extension = Path.extension(name) orelse ""
    Swag.require(extension.count > 1)
    return Path.combine(testSourceRoot(), "fixtures", String.toLower(extension[1 to]), name)
}

func videoGoldenPath(name: string)->String => Path.combine(testSourceRoot(), "goldens", name)

// Returns the SHA-256 of every picture of a fixture, 32 bytes each.
func videoPictureHashes(name: string)->Array!{u8} => expect File.readAllBytes(videoFixturePath(Format.toString("%.sha256", name)))

// Checks every picture of a stream in order, then from the last to the first, against the digests of
// the planes stored in `name`.sha256.
func videoRequirePictures(reader: *Reader, name: string)
{
    const DigestSize = 32_u64
    let hashes = videoPictureHashes(name)
    let count  = hashes.count / DigestSize
    Swag.require(reader.hasPlanarFrames() and reader.frameCount() == count)

    var picture: PlanarFrame
    for step in count * 2
    {
        let index = step < count ? step : count * 2 - 1 - step
        expect reader.decodeFramePlanesInto(ref picture, index)
        var hash: Hash.Sha256
        hash.reset()
        hash.update(picture.luma.toSlice())
        hash.update(picture.chromaB.toSlice())
        hash.update(picture.chromaR.toSlice())
        for word, at in hash.finalize()
        {
            let offset = index * DigestSize + at * 4
            Swag.require(word == Math.make32(hashes[offset], hashes[offset + 1], hashes[offset + 2], hashes[offset + 3]))
        }
    }
}

// Checks that `picture` is the picture `index` of the fixture `name`.
func videoRequirePicture(picture: *const PlanarFrame, name: string, index: u64)
{
    const DigestSize = 32_u64
    let hashes = videoPictureHashes(name)
    var hash: Hash.Sha256
    hash.reset()
    hash.update(picture.luma.toSlice())
    hash.update(picture.chromaB.toSlice())
    hash.update(picture.chromaR.toSlice())
    for word, at in hash.finalize()
    {
        let offset = index * DigestSize + at * 4
        Swag.require(word == Math.make32(hashes[offset], hashes[offset + 1], hashes[offset + 2], hashes[offset + 3]))
    }
}

// Checks a long file made of `count` copies of the fixture `name`, which has `pieceCount` pictures at 25 a
// second. Times past the first index are asked for before the index of the whole file is there.
//
// `isPlaced` tells that the file says where they are. Their ranks are the final ones once it does not lie.
func videoRequireNearbyPictures(path, name: string, count, pieceCount: u64, isPlaced: bool)
{
    const Checks = 5_u64

    // Held, the index of the whole file cannot arrive before the first answer does. A file that does not say where
    // its pictures are waits for that index, so it stays free.
    Atomic.exchange(ref g_HoldIndexing, isPlaced ? 1 : 0)
    defer Atomic.exchange(ref g_HoldIndexing, 0)
    var reader = expect Reader.open(path)
    let total  = count * pieceCount
    let isLong = not reader.frameCount()
    Swag.require(Math.abs(reader.durationInSeconds() * 25 - cast(f64, total)) < cast(f64, total) * 0.05)

    var picture:   PlanarFrame
    var positions: [Checks] FramePosition
    for index in Checks
    {
        // Between two pictures, the one before is on screen. The last time is that of the last picture.
        let rank     = index == Checks - 1 ? total - 1 : total * (index + Checks) / (2 * Checks) + index
        let position = expect reader.decodeFramePlanesNear(ref picture, (cast(f64, rank) + 0.5) / 25)
        videoRequirePicture(ref picture, name, rank % pieceCount)
        Swag.require(Math.abs(position.seconds * 25 - cast(f64, rank)) < 0.03)
        Swag.require(isPlaced or not position.isProvisional)
        positions[index] = position
    }

    // The first one was asked for before anything else could be read.
    Swag.require(not isLong or not isPlaced or positions[0].isProvisional)
    Atomic.exchange(ref g_HoldIndexing, 0)
    reader.waitForIndex()

    Swag.require(reader.frameCount() == total)
    for position, index in positions
    {
        let rank  = index == Checks - 1 ? total - 1 : total * (index + Checks) / (2 * Checks) + index
        let final = expect reader.resolvePosition(position)
        Swag.require(not final.isProvisional and final.index == rank)
    }
}

// Reads the next packet of a fixture that stores each after its big-endian size.
func readStoredPacket(source: *ByteSource)->Array!{u8} fail
{
    let size = try source.readBigEndian!{u32}()
    var result: Array!{u8}
    result.resize(size)
    try source.readExact(result.toSlice())
    return result
}

// Returns a unique path in the temporary directory, for a stream a test writes itself.
//
// `extension` carries no leading dot; it is what selects the codec the stream is written with.
func videoTempPath(name, extension: string)->String
{
    let directory = Env.getSpecialDirectory(.Temp)
    return Path.combine(directory.toString(), Format.toString("video-%-%.%", name, Guid64.random(), extension).toString())
}

func videoTestImage(width, height: s32, pixels: [..] const u8)->Image => Image.create(width, height, .RGB8, pixels)

// Returns an image whose every channel holds `value`, which encodes to a neutral frame.
func videoGrayImage(width, height: s32, value: u8)->Image
{
    var result: #returntype = Image.create(width, height, .RGB8)
    Memory.set(result.pixels.storage(), value, result.pixels.count)
    return result
}

// Returns one YUV4MPEG2 4:2:0 payload of a flat frame of luma `luma`.
func videoFlatPayload(width, height: s32, luma: u8)->Array!{u8}
{
    let lumaSize = cast(u64, width) * cast(u64, height)

    var result: #returntype
    result.resize(lumaSize + lumaSize / 2)
    Memory.set(result.storage(), luma, lumaSize)
    Memory.set(result.storage() + lumaSize, 128, lumaSize / 2)
    return result
}

// Returns the value the limited-range BT.601 conversion produces for a neutral `luma`.
//
// It is the decoder's own arithmetic, written out: a test that reused the module's conversion
// would agree with it whatever it computed.
func videoLumaToGray(luma: u8)->s32
{
    let c = Math.max(cast(s32, luma) - 16, 0)
    return Math.clamp((298 * c + 128) >> 8, 0, 255)
}

// Returns the neutral value a frame of `value` decodes back to once encoded.
//
// The encoder converts to limited-range BT.601 luma and the decoder converts back, so the two
// roundings are what the test compares against, not the value that was written.
func videoGrayRoundTrip(value: u8)->s32
{
    let luma = ((220 * cast(s32, value) + 128) >> 8) + 16
    return videoLumaToGray(cast(u8, Math.clamp(luma, 0, 255)))
}

func videoAssertColor(actual: Color, r, g, b: u8, tolerance = 3)
{
    Swag.require(Math.abs(cast(s32, actual.r) - r) <= tolerance)
    Swag.require(Math.abs(cast(s32, actual.g) - g) <= tolerance)
    Swag.require(Math.abs(cast(s32, actual.b) - b) <= tolerance)
}

func videoAssertGray(actual: Color, value: s32, tolerance = 3)
{
    videoAssertColor(actual, cast(u8, value), cast(u8, value), cast(u8, value), tolerance)
}

// One point of a fixture frame, and the colour it must hold.
//
// The `fixtures/mkv/ffmpeg-*` and `fixtures/mkv/edited-*` clips all show the same picture: three quadrants of
// fixed colour, which prove the frame was not turned over or transposed, and a fourth neutral
// one whose level identifies the frame. A seek landing on the wrong frame therefore cannot pass,
// and neither can a row order read backwards.
struct VideoFixtureSample
{
    x, y:    s32
    r, g, b: u8
}

// Returns the neutral level identifying frame `index` of a fixture clip.
func videoFixtureGray(index: u64)->s32 => cast(s32, (20 + 20 * index))

// Returns the four points frame `index` of a fixture of that geometry must hold.
func videoFixtureSamples(width, height: s32, index: u64)->[4] VideoFixtureSample
{
    let left   = width / 4
    let right  = width - width / 4
    let top    = height / 4
    let bottom = height - height / 4
    let gray   = cast(u8, videoFixtureGray(index))
    return [VideoFixtureSample{left, top, 255, 0, 0},
            VideoFixtureSample{right, top, 0, 255, 0},
            VideoFixtureSample{left, bottom, 0, 0, 255},
            VideoFixtureSample{right, bottom, gray, gray, gray}]
}

// Asserts that `frame` is frame `index` of a fixture clip.
func videoAssertFixtureFrame(frame: Image, index: u64, tolerance = 3)
{
    Swag.require(frame.isValid())
    for sample in videoFixtureSamples(frame.width, frame.height, index)
    {
        videoAssertColor(frame.pixelColor(sample.x, sample.y), sample.r, sample.g, sample.b, tolerance)
    }
}

// Asserts that `frame` is frame `index` of a fixture clip carrying luma alone.
//
// A monochrome stream keeps the luma of each quadrant and loses its colour, so the three fixed
// quadrants become the BT.601 luma of red, green and blue.
func videoAssertFixtureLumaFrame(frame: Image, index: u64, tolerance = 3)
{
    let samples = videoFixtureSamples(frame.width, frame.height, index)
    const Luma: [3] s32 = [76, 150, 29]
    for value, position in Luma
    {
        videoAssertGray(frame.pixelColor(samples[position].x, samples[position].y), value, tolerance)
    }

    videoAssertGray(frame.pixelColor(samples[3].x, samples[3].y), videoFixtureGray(index), tolerance)
}

private func testSourceRoot()->String
{
    let helpersDir = Path.directoryName(#curlocation.fileName)
    return unwrap Path.directoryName(helpersDir)
}

// Follows a quantizing encoder, keeping its elementary stream and the picture it predicts from
// after each packet, which is the picture a decoder must show.
struct EncodedStreamCheck
{
    bytes:    Array!{u8}
    pictures: Array!{PlanarFrame}
}

impl EncodedStreamCheck
{
    func create(encoder: *const H264.Encoder)->EncodedStreamCheck
    {
        var result: #returntype
        let config       = encoder.decoderConfig()
        let sequenceSize = cast(u64, Math.make16(config[6], config[7]))
        result.addUnit(config[8 until 8 + sequenceSize])
        result.addUnit(config[11 + sequenceSize until config.count])
        return result
    }

    private mtd addUnit(unit: [..] const u8)
    {
        .bytes.add([0_u8, 0, 0, 1])
        .bytes.add(unit)
    }

    mtd add(encoder: *H264.Encoder, packet: EncodedPacket)
    {
        var offset = 0_u64
        while offset < packet.bytes.count
        {
            let payload = packet.bytes[offset until packet.bytes.count]
            let size    = cast(u64, Math.make32(payload[0], payload[1], payload[2], payload[3]))
            .addUnit(payload[4 until 4 + size])
            offset += 4 + size
        }

        var picture: PlanarFrame
        let reference = encoder.lossy.reference()
        reference.width  = encoder.lossy.width
        reference.height = encoder.lossy.height
        reference.copyPlanes(ref picture)
        .pictures.add(#move picture)
    }

    // Decodes the stream from its start and compares every sample of every picture.
    mtd verify() fail
    {
        var reader = try Reader.openMemory("encoded.h264", .bytes.toSlice())
        Swag.require(reader.frameCount() == .pictures.count)
        var decoded: PlanarFrame
        for ref expected, index in .pictures
        {
            try reader.decodeFramePlanesInto(ref decoded, index)
            Swag.require(Slice.equals(decoded.luma.toSlice(), expected.luma.toSlice()))
            Swag.require(Slice.equals(decoded.chromaB.toSlice(), expected.chromaB.toSlice()))
            Swag.require(Slice.equals(decoded.chromaR.toSlice(), expected.chromaR.toSlice()))
        }
    }
}

// Waits until the Matroska reader has indexed its sound tracks, which it does in the background.
func waitForMatroskaAudio(reader: *Reader, count: u32)
{
    reader.waitForIndex()
    Swag.require(reader.audioTrackCount() == count)
}

// Returns the MD5 of every picture as planes, luminance then both chrominances.
//
// A Matroska reader only counts its pictures once it reaches the last one, so `count` states them.
func videoPlanesDigest(reader: *Reader, count = 0_u64)->String
{
    var digest: Hash.Md5
    digest.reset()
    for index in count ? count : reader.frameCount()
    {
        var planes: PlanarFrame
        expect reader.decodeFramePlanesInto(ref planes, index)
        digest.update(planes.luma.toSlice())
        digest.update(planes.chromaB.toSlice())
        digest.update(planes.chromaR.toSlice())
    }

    return Hash.Md5.toString(digest.finalize())
}

// Returns the first byte of `tag`, or the byte count when it is absent.
func mp4FindTag(bytes: [..] const u8, tag: string)->u64
{
    if tag.count > bytes.count
    {
        return bytes.count
    }

    for offset in bytes.count - tag.count + 1
    {
        var matches = true
        for index in tag.count where bytes[offset + index] != tag[index]
        {
            matches = false
            break
        }

        if matches
        {
            return offset
        }
    }

    return bytes.count
}
