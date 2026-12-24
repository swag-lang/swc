#global private

using Core, Core.Errors, Pixel

// One cue as an independent decoder shows it: the checksum covers the whole canvas, from the top
// row, in red, green, blue, and alpha bytes.
struct Expected
{
    startSeconds: f64
    endSeconds:   f64
    width:        s32
    height:       s32
    checksum:     u32
}

func canvasChecksum(picture: *const Subtitle.Picture)->u32
{
    let stride = cast(u64, picture.canvasWidth) * 4
    var canvas: Array!{u8}
    canvas.resize(stride * cast(u64, picture.canvasHeight))
    for ref part in picture.parts
    {
        Swag.require(part.image.pixelFormat == .RGBA8 and part.image.alphaMode == .Straight)
        Swag.require(part.x >= 0 and part.x + part.image.width <= picture.canvasWidth)
        Swag.require(part.y >= 0 and part.y + part.image.height <= picture.canvasHeight)
        let rowBytes = cast(u64, part.image.rowStride)
        for row in cast(u64, part.image.height)
        {
            // An image starts with its bottom row.
            let source = part.image.pixels.storage() + (cast(u64, part.image.height) - 1 - row) * rowBytes
            let target = canvas.storage() + (cast(u64, part.y) + row) * stride + cast(u64, part.x) * 4
            Memory.copy(target, source, rowBytes)
        }
    }

    return Hash.Crc32.compute(canvas.toSlice())
}

func requireCue(track: *const Subtitle.PictureTrack, index: u64, expected: Expected)
{
    let cue   = unwrap track.cue(index)
    let times = Format.toString("cue % from % to %", index, cue.startSeconds, cue.endSeconds)
    Swag.require(Math.abs(cue.startSeconds - expected.startSeconds) < 0.001, times)
    Swag.require(Math.abs(cue.endSeconds - expected.endSeconds) < 0.001, times)
    Swag.require(track.cueAtTime(cue.startSeconds) == index)
    let picture = expect track.decode(index)
    Swag.require(picture.canvasWidth == expected.width and picture.canvasHeight == expected.height)
    Swag.require(canvasChecksum(ref picture) == expected.checksum)
}

func requireTrack(track: *const Subtitle.PictureTrack, format: Subtitle.PictureFormat, expected: [..] const Expected)
{
    Swag.require(track.sourceFormat() == format and track.cueCount() == expected.count)
    for index in expected.count
    {
        requireCue(track, index, expected[index])
    }

    // No cue depends on the ones decoded before it.
    for index in reversed(expected.count)
    {
        requireCue(track, index, expected[index])
    }

    var rejected: Swag.Error
    discard catch track.decode(expected.count) into rejected
    Swag.require(rejected.value() is BadParameterError)
}

// Waits for the background index, which publishes the tracks beside the pictures.
func waitForSubtitles(reader: *Reader)
{
    var picture: PlanarFrame
    expect reader.decodeFramePlanesInto(ref picture, 0)
    while not reader.pictureSubtitleTrackCount()
    {
        Threading.Thread.sleep(1_ms)
    }
}

func requireFile(name: string, format: Subtitle.PictureFormat, language: string, expected: [..] const Expected)
{
    var reader = expect Reader.open(videoFixturePath(name))
    waitForSubtitles(ref reader)
    Swag.require(reader.pictureSubtitleTrackCount() == 1 and reader.subtitleTrackCount() == 0)
    Swag.require(reader.pictureSubtitleTrack(1) == null)
    let track = unwrap reader.pictureSubtitleTrack(0)
    Swag.require(track.languageTag() == language)
    requireTrack(track, format, expected)

    // A stream in memory keeps its own packets.
    let bytes  = expect File.readAllBytes(videoFixturePath(name))
    var memory = expect Reader.openMemory(name, bytes.toSlice())
    requireTrack(unwrap memory.pictureSubtitleTrack(0), format, expected)

    let pictures = expect Reader.open(videoFixturePath(name), pictureOnly: true)
    Swag.require(pictures.pictureSubtitleTrackCount() == 0)
}

// A fade that changes the palette alone, an object in several segments, and an acquisition point.
#test
{
    requireFile("generated-pgs.mkv", .Pgs, "und", [
        Expected{0, 0.4, 320, 200, 0xEF81C6EF},
        Expected{0.4, 0.6, 320, 200, 0x2A97B329},
        Expected{0.6, 0.8, 320, 200, 0x84F0AD8C},
        Expected{1.2, 1.6, 320, 200, 0x1088DAA7},
        Expected{1.6, 2, 320, 200, 0xEE7FF4B9}])
}

// The same pictures, with one packet for each segment.
#test
{
    requireFile("generated-ts-pgs.m2ts", .Pgs, "", [
        Expected{0, 0.4, 320, 200, 0xEF81C6EF},
        Expected{0.4, 0.6, 320, 200, 0x2A97B329},
        Expected{0.6, 0.8, 320, 200, 0x84F0AD8C},
        Expected{1.2, 1.6, 320, 200, 0x1088DAA7},
        Expected{1.6, 2, 320, 200, 0xEE7FF4B9}])
}

// Units of a DVD, compressed by the container. The second one is cut into two packets, the third one
// fades, and the fourth one lasts until the next.
#test
{
    requireFile("generated-vobsub-zlib.mkv", .VobSub, "en", [
        Expected{0.5, 1.524, 720, 480, 0x69909FB7},
        Expected{2, 3.3653, 720, 480, 0xCACFC491},
        Expected{4, 5.536, 720, 480, 0x915AFBD9},
        Expected{6, 7, 720, 480, 0xC9566B17},
        Expected{7, 7.9102, 720, 480, 0x6D82876B}])
}

// The same units in the program stream of a disc, which keeps the palette in another file. Letters are white
// and their outline black.
#test
{
    requireFile("generated-subpictures.vob", .VobSub, "", [
        Expected{0.5, 1.524, 720, 480, 0xB2808370},
        Expected{2, 3.3653, 720, 480, 0x0EE67CBF},
        Expected{4, 5.536, 720, 480, 0x94DEECDE},
        Expected{6, 7, 720, 480, 0xF732E014},
        Expected{7, 7.9102, 720, 480, 0x8E394CB1}])
}

// The same units in MP4, whose descriptor stores the palette in another color space.
#test
{
    let reader = expect Reader.open(videoFixturePath("generated-vobsub.mp4"))
    var other  = expect Reader.open(videoFixturePath("generated-vobsub-zlib.mkv"))
    for 10_000 where not other.pictureSubtitleTrackCount()
    {
        Threading.Thread.sleep(1_ms)
    }

    Swag.require(reader.pictureSubtitleTrackCount() == 1 and reader.subtitleTrackCount() == 0)
    let info = unwrap reader.pictureSubtitleTrackInfo(0)
    Swag.require(info.isPlayable and info.kind == .Subtitle)
    let track    = unwrap reader.pictureSubtitleTrack(0)
    let expected = unwrap other.pictureSubtitleTrack(0)
    Swag.require(track.sourceFormat() == .VobSub and track.cueCount() == 5)
    for index in track.cueCount()
    {
        let cue  = unwrap track.cue(index)
        let same = unwrap expected.cue(index)
        Swag.require(Math.abs(cue.startSeconds - same.startSeconds) < 0.002)
        Swag.require(Math.abs(cue.endSeconds - same.endSeconds) < 0.002)

        let picture = expect track.decode(index)
        let model   = expect expected.decode(index)
        Swag.require(picture.canvasWidth == 720 and picture.canvasHeight == 480)
        Swag.require(picture.parts.count == 1 and model.parts.count == 1)
        Swag.require(picture.parts[0].x == model.parts[0].x and picture.parts[0].y == model.parts[0].y)
        let pixels = picture.parts[0].image.pixels.toSlice()
        let wanted = model.parts[0].image.pixels.toSlice()
        Swag.require(pixels.count == wanted.count)
        for value, at in pixels
        {
            Swag.require(Math.abs(cast(s32, value) - cast(s32, wanted[at])) <= (at & 3 == 3 ? 0 : 6))
        }
    }
}

// Live subtitles of a broadcast, whose pages build on the ones before them.
#test
{
    requireFile("fate-dvb-subtitles.mkv", .Dvb, "eng", [
        Expected{15.6, 15.76, 720, 576, 0xA9532E4F},
        Expected{15.76, 16, 720, 576, 0xEBCF9CF1},
        Expected{16, 16.34, 720, 576, 0x09D0AD49},
        Expected{16.34, 16.94, 720, 576, 0x55840D70},
        Expected{16.94, 17.4, 720, 576, 0x844CBED5},
        Expected{17.4, 32.4, 720, 576, 0x26F25C35}])
}

// The same pages in a transport stream.
#test
{
    requireFile("fate-ts-dvb-subtitles.ts", .Dvb, "eng", [
        Expected{15.6, 15.76, 720, 576, 0xA9532E4F},
        Expected{15.76, 16, 720, 576, 0xEBCF9CF1},
        Expected{16, 16.34, 720, 576, 0x09D0AD49},
        Expected{16.34, 16.94, 720, 576, 0x55840D70},
        Expected{16.94, 17.4, 720, 576, 0x844CBED5},
        Expected{17.4, 32.4, 720, 576, 0x26F25C35}])
}

// Regions of every depth, map tables, default colors, and a canvas in high definition.
#test
{
    requireFile("generated-dvb-subtitles.mkv", .Dvb, "eng", [
        Expected{0, 0.28, 720, 576, 0x3B2BC653},
        Expected{0.28, 5.28, 720, 576, 0xD4486B6A},
        Expected{5.28, 10.3, 720, 576, 0x79617AE5},
        Expected{10.3, 13.9, 720, 576, 0xDEE032C5},
        Expected{13.9, 14.12, 1280, 720, 0xDF4A63C1}])
}

// A disc subtitle in high definition. The second display set lost its end, and fails alone.
#test
{
    var reader = expect Reader.open(videoFixturePath("fate-pgs.mkv"))
    waitForSubtitles(ref reader)
    let track = unwrap reader.pictureSubtitleTrack(0)
    Swag.require(track.cueCount() == 2)
    requireCue(track, 0, Expected{0, 0.334, 1920, 1080, 0xA9773FA4})

    var rejected: Swag.Error
    discard catch track.decode(1) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
    Swag.require(message(rejected.value()) == "PGS composition shows an object that is not there")

    // Nothing takes the last picture away.
    Swag.require(track.cue(1)!.endSeconds == Swag.F64.Inf and track.cueAtTime(1e6) == 1)
    Swag.require(track.cueAtTime(-1) == Swag.U64.Max)
}

// Only forced pictures are marked, and a time between two cues shows none.
#test
{
    let bytes  = expect File.readAllBytes(videoFixturePath("generated-pgs.mkv"))
    let reader = expect Reader.openMemory("generated-pgs.mkv", bytes.toSlice())
    let track  = unwrap reader.pictureSubtitleTrack(0)
    for index in track.cueCount()
    {
        Swag.require(track.cue(index)!.isForced == (index >= 3))
    }

    Swag.require(track.cueAtTime(1.0) == Swag.U64.Max and track.cueAtTime(2.5) == Swag.U64.Max)
    let info = unwrap reader.pictureSubtitleTrackInfo(0)
    Swag.require(info.codecId == "S_HDMV/PGS" and info.kind == .Subtitle)
    Swag.require(reader.pictureSubtitleTrackInfo(1) == null)
}

// One stream can carry several services, told apart by the pages they name.
#test
{
    var stream: MpegTs.Track
    stream.codec = .Subtitle
    stream.subtitleFormat = .Dvb
    stream.services.add(cast([..] const u8, "eng"))
    stream.services.add([0x10, 0, 1, 0, 9])
    stream.services.add(cast([..] const u8, "fra"))
    stream.services.add([0x20, 0, 2, 0, 9])

    var index: MpegTs.SubtitleIndex
    index.open(ref stream, "")
    Swag.require(index.tracks.count == 2)
    Swag.require(index.tracks[0].languageTag() == "eng" and index.tracks[1].languageTag() == "fra")

    // A page of the second service, which shows one region.
    let page: [14] u8 = [0x0F, 0x10, 0, 2, 0, 8, 5, 0x08, 1, 0, 0, 10, 0, 20]
    Swag.require(not index.tracks[0].addPacket(page, 0, page.count, 1, 0))
    Swag.require(index.tracks[1].addPacket(page, 0, page.count, 1, 0))
    index.tracks[1].closeCues()
    Swag.require(index.tracks[1].cue(0)!.endSeconds == 6)
}

// Whatever a damaged packet holds, decoding it ends with a picture or with an error.
#test
{
    for name in ["generated-pgs.mkv", "generated-vobsub-zlib.mkv", "generated-dvb-subtitles.mkv"]
    {
        let bytes  = expect File.readAllBytes(videoFixturePath(name))
        let reader = expect Reader.openMemory(name, bytes.toSlice())
        let source = unwrap reader.pictureSubtitleTrack(0)
        var random: Random.Generator!{Random.MersenneTwister64}
        random.seedU64(17)
        for round in 400
        {
            var track: Subtitle.PictureTrack
            track.format = source.format
            track.setup  = source.setup
            for packet in source.packets
            {
                var payload: Array!{u8}
                payload.add(source.stored.toSlice()[packet.offset until packet.offset + packet.size])
                if round & 1
                {
                    payload.resize(random.nextU64() % payload.count + 1)
                }
                else
                {
                    for 1 + random.nextU64() % 4
                    {
                        payload[random.nextU64() % payload.count] = cast(u8, random.nextU64() & 255)
                    }
                }

                discard track.addPacket(payload.toSlice(), 0, payload.count, cast(f64, track.sets.count), 0)
            }

            track.closeCues()
            for index in track.cueCount()
            {
                discard catch track.decode(index) {}
            }
        }
    }
}
