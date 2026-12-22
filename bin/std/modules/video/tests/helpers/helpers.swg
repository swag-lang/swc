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

// Waits until the Matroska reader has indexed its sound tracks, which it does in the background.
func waitForMatroskaAudio(reader: *Reader, count: u32)
{
    var attempts: u32
    while reader.audioTrackCount() != count and attempts < 1000
    {
        Threading.Thread.sleep(1_ms)
        attempts += 1
    }

    Swag.require(reader.audioTrackCount() == count)
}
