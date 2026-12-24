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

    requireError(try Image.load(path, DecodeOptions{maxPixels: 768}), UnsupportedFormatError)

    var bytes    = expect File.readAllBytes(path)
    let aperture = Slice.findSubslice(bytes.toSlice(), "clap")
    Swag.require(aperture != U64.Max and aperture + 36 <= bytes.count)

    // A width of 32/3 pixels rounds to 11, and its left edge moves from 8 to 8 + 32/3, which rounds down.
    bytes[aperture + 11] = 3
    let narrow = expect Image.decode(path, bytes.toSlice())
    reference = referenceImage("ffmpeg-hevc-sao-boundary-main10.mp4")
    reference.orient(8)
    reference.crop(18, 24, 11, 24)
    reference.orient(2)
    Swag.require(narrow.width == 11 and narrow.height == 24)
    Swag.require(Slice.equals(narrow.pixels.toSlice(), reference.pixels.toSlice()))
    bytes[aperture + 11] = 1
    bytes[aperture + 35] = 0     // The vertical offset denominator is invalid.
    requireError(try Image.decode(path, bytes.toSlice()), InvalidFormatError)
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
    requireError(try Image.decode(path, bytes.toSlice(), DecodeOptions{maxPixels: 100}), UnsupportedFormatError)
    requireError(try Image.decode(path, bytes.toSlice(), DecodeOptions{maxInputBytes: 16}), UnsupportedFormatError)
    requireError(try Image.decode(path, bytes.toSlice()[0 until bytes.count - 1]), InvalidFormatError)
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

    requireError(try Heif.loadThumbnail(videoFixturePath(GridPicture)), UnsupportedFormatError)
    requireError(try Heif.loadThumbnail(path, DecodeOptions{maxPixels: 100}), UnsupportedFormatError)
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
    var entered, ready: Sync.Event
    entered.init()
    ready.init()

    // A thread of its own, so that no worker count can make the submission run here and wait for itself. The task
    // comes first, to outlive the thread that runs it.
    var task:   Swag.Task!{Image}
    var worker: Swag.Executor
    worker.start()
    task.submit(func|ref path, input, ref entered, ref ready|()->Image fail
    {
        entered.signal()
        ready.wait()
        Swag.require(Swag.isCancelled())
        return try Image.decode(path, input)
    },
                executor: ref worker)

    entered.wait()
    task.cancel()
    ready.signal()
    requireError(try task.take(), Heif.DecodeCancelledError)
}
