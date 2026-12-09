#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors, Pixel

const OrientedPicture = "edited-hevc-main10-orient.heic"
const GridPicture     = "edited-hevc-grid.hif"

func referenceImage(name: string)->Image
{
    var reader = expect Reader.open(videoFixturePath(name), pictureOnly: true)
    var image: Image
    expect reader.decodeFrameInto(ref image, 0)
    return #move image
}

#test
{
    Heif.registerImageDecoder()
    Heif.registerImageDecoder()
    Swag.require(Heif.matchesFileName("photo.HEIC"))
    Swag.require(Heif.matchesFileName("photo.heif"))
    Swag.require(Heif.matchesFileName("photo.hif"))
    Swag.require(not Heif.matchesFileName("photo.avif"))
    var registrations = 0
    for format in Image.decodableFormats() where format.matches("photo.heic")
    {
        registrations += 1
    }

    Swag.require(registrations == 1)

    let path  = videoFixturePath(OrientedPicture)
    let probe = expect Image.load(path, DecodeOptions{decodePixels: false})
    Swag.require(probe.width == 64 and probe.height == 96 and not probe.pixels.count)
    let image = expect Image.load(path)
    Swag.require(image.width == probe.width and image.height == probe.height and image.pixelFormat == .RGB8)
    Swag.require(probe.metadata.count == 1 and image.metadata.count == 1)
    let properties = expect Exif.decode(image.metadata[0].toSlice())
    Swag.require(Exif.orientation(properties.toSlice()) == 1)
    Swag.require(properties.count == 2 and properties[1].value.toString() == "Swag")
    let noMetadata = expect Image.load(path, DecodeOptions{decodePixels: false, decodeMetadata: false})
    Swag.require(not noMetadata.metadata.count)

    var reference = referenceImage("ffmpeg-hevc-sao-boundary-main10.mp4")
    reference.orient(8)
    reference.orient(2)
    Swag.require(Slice.equals(image.pixels.toSlice(), reference.pixels.toSlice()))
}

#test
{
    Avif.registerImageDecoder()
    Heif.registerImageDecoder()
    let path      = videoFixturePath(OrientedPicture)
    var bytes     = expect File.readAllBytes(path)
    let reference = expect Image.load(path)
    let decoded   = expect Image.decode("renamed.avif", bytes.toSlice())
    Swag.require(decoded.width == reference.width and decoded.height == reference.height)
    Swag.require(decoded.pixelFormat == reference.pixelFormat)
    Swag.require(Slice.equals(decoded.pixels.toSlice(), reference.pixels.toSlice()))
}

#test
{
    Heif.registerImageDecoder()
    let image  = expect Image.load(videoFixturePath(GridPicture))
    let first  = referenceImage("ffmpeg-hevc-main.mp4")
    let second = referenceImage("ffmpeg-hevc-sao-boundary-main.mp4")
    Swag.require(image.width == first.width * 2 - 8 and image.height == first.height - 4)

    // Chroma interpolation may blend across the tile seam. Compare points inside each tile.
    for x in [5, 28, 84]
    {
        for y in [4, 17, 47]
        {
            Swag.require(image.pixelColor(x, y) == first.pixelColor(x, y))
            Swag.require(image.pixelColor(x + first.width, y) == second.pixelColor(x, y))
        }
    }
}

// Rotation before the aperture changes its coordinates, and the final mirror follows the crop.
#test
{
    Heif.registerImageDecoder()
    let path  = videoFixturePath("edited-hevc-clean-aperture.heic")
    let probe = expect Image.load(path, DecodeOptions{decodePixels: false})
    Swag.require(probe.width == 32 and probe.height == 24 and not probe.pixels.count)
    let image     = expect Image.load(path)
    var reference = referenceImage("ffmpeg-hevc-sao-boundary-main10.mp4")
    reference.orient(8)
    reference.crop(8, 24, 32, 24)
    reference.orient(2)
    Swag.require(image.width == reference.width and image.height == reference.height)
    Swag.require(Slice.equals(image.pixels.toSlice(), reference.pixels.toSlice()))

    var rejected: Swag.Error
    discard catch Image.load(path, DecodeOptions{maxPixels: 768}) into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)

    var bytes    = expect File.readAllBytes(path)
    let aperture = Slice.findSubslice(bytes.toSlice(), "clap")
    Swag.require(aperture != U64.Max and aperture + 36 <= bytes.count)
    bytes[aperture + 11] = 3     // Width denominator produces a fractional extent.
    discard catch Image.decode(path, bytes.toSlice()) into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)
    bytes[aperture + 11] = 1
    bytes[aperture + 35] = 0     // The vertical offset denominator is invalid.
    discard catch Image.decode(path, bytes.toSlice()) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
}

// Four full-height chroma tiles cross both grid boundaries and clip the right and bottom edges.
#test
{
    Heif.registerImageDecoder()
    let path  = videoFixturePath("edited-hevc-422-grid.hif")
    let image = expect Image.load(path)
    Swag.require(image.width == 248 and image.height == 156 and image.pixelFormat == .RGB8)
    Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == 0xFCD8DF19_u32)
}

#test
{
    Heif.registerImageDecoder()
    let path  = videoFixturePath(OrientedPicture)
    let bytes = expect File.readAllBytes(path)
    var rejected: Swag.Error
    discard catch Image.decode(path, bytes.toSlice(), DecodeOptions{maxPixels: 100}) into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)
    discard catch Image.decode(path, bytes.toSlice(), DecodeOptions{maxInputBytes: 16}) into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)
    discard catch Image.decode(path, bytes.toSlice()[0 until bytes.count - 1]) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
}

#test
{
    let path = videoFixturePath(OrientedPicture)

    // The advertised 64x64 item has inconsistent coded dimensions; the valid HEVC
    // thumbnail remains available, regardless of whether a minimum size was requested.
    let thumbnail = expect Heif.loadThumbnail(path, preferredSide: 64)
    Swag.require(thumbnail.width == 32 and thumbnail.height == 32)
    videoAssertColor(thumbnail.pixelColor(10, 10), 0, 0, 255, tolerance: 3)
    let jpeg = expect Heif.loadThumbnail(path, preferredSide: 16)
    Swag.require(jpeg.width == 16 and jpeg.height == 16 and jpeg.pixelFormat == .RGB8)
    videoAssertColor(jpeg.pixelColor(8, 8), 255, 0, 0, tolerance: 3)

    var rejected: Swag.Error
    discard catch Heif.loadThumbnail(videoFixturePath(GridPicture)) into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)
    discard catch Heif.loadThumbnail(path, DecodeOptions{maxPixels: 100}) into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)
}

// A cancelled picture task releases the decoder and does not publish an RGB raster.
#test
{
    // JIT Task.submit runs inline, so this barrier can only be released by a native worker.
    if Swag.jit()
    {
        return
    }

    Heif.registerImageDecoder()
    var path  = videoFixturePath(GridPicture)
    let bytes = expect File.readAllBytes(path)
    let input = bytes.toSlice()
    var entered, ready: Swag.AtomicFlag
    var task: Swag.Task!{Image}
    task.submit(func|ref path, input, ref entered, ref ready|()->Image fail
    {
        discard entered.raise()
        while not ready.isRaised()
        {
            Threading.Thread.sleep(1_ms)
        }

        Swag.require(Swag.isCancelled())
        return try Image.decode(path, input)
    })

    while not entered.isRaised()
    {
        Threading.Thread.sleep(1_ms)
    }

    task.cancel()
    discard ready.raise()
    var outcome: Swag.Error
    catch { discard try task.take() } into outcome
    Swag.require(outcome.value() is Heif.DecodeCancelledError)
}
