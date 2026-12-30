#global #[Swag.StrictSafety]
#global private

using Swag, Core

// libtiff wrote the logarithmic fixtures and decoded each one to its floating-point reference.

func loadFixture(name: string)->Image => expect Image.load(getTestFixturePath(name))

// Every sample stays within single-precision rounding of the largest channel of its pixel.
func requireClose(actual, expected: *const Image)
{
    const Tolerance = 1e-6
    Swag.require(actual.pixelFormat == expected.pixelFormat)
    Swag.require(actual.width == expected.width and actual.height == expected.height)
    let channels  = actual.pixelFormat == .GrayF32 ? 1_u64 : 3_u64
    let values    = pixelValues!{f32}(actual.pixels.toSlice())
    let reference = pixelValues!{f32}(expected.pixels.toSlice())
    for pixel in cast(u64, actual.width) * cast(u64, actual.height)
    {
        var largest: f32
        for channel in channels
        {
            largest = Math.max(largest, Math.abs(reference[pixel * channels + channel]))
        }

        for channel in channels
        {
            let index = pixel * channels + channel
            Swag.require(Math.abs(values[index] - reference[index]) <= largest * Tolerance)
        }
    }
}

// Checks the leading channel of 9-pixel rows against digits listed from the top.
func requireGray(image: *const Image, rows: [..] const string, step: u32)
{
    Swag.require(image.pixelFormat == .BGR8)
    Swag.require(image.width == 9 and cast(u64, image.height) == rows.count)
    for row, y in rows
    {
        let pixels = image.pixels.toSlice()[(rows.count - 1 - y) * cast(u64, image.rowStride) until image.pixels.count]
        for x in 9_u64
        {
            Swag.require(pixels[x * 3] == (row[x] - cast(u8, '0')) * step)
        }
    }
}

// Run-length and packed LogLuv samples become linear RGB, and LogL samples become luminance.
#test
{
    for name in ["logluv-tiles", "logluv-packed", "logl"]
    {
        let actual   = loadFixture(Format.toString("%.tiff", name))
        let expected = loadFixture(Format.toString("%-reference.tiff", name))
        requireClose(ref actual, ref expected)
    }
}

// A region across several tiles holds the pixels of the whole page.
#test
{
    let whole  = loadFixture("logluv-tiles.tiff")
    var reader = expect ImageReader.map(getTestFixturePath("logluv-tiles.tiff"))
    let part   = expect reader.readRegion(0, 25, 9, 12, 14)
    for y in 14
    {
        for x in 12
        {
            let actual   = part.pixels.toSlice()[cast(u64, (13 - y) * part.rowStride + x * 12) until part.pixels.count]
            let expected = whole.pixels.toSlice()[cast(u64, (32 - 9 - y) * whole.rowStride + (x + 25) * 12) until whole.pixels.count]
            Swag.require(Slice.loadAt!{f32}(actual, 0) == Slice.loadAt!{f32}(expected, 0) and Slice.loadAt!{f32}(actual, 4) == Slice.loadAt!{f32}(expected, 4) and
                         Slice.loadAt!{f32}(actual, 8) == Slice.loadAt!{f32}(expected, 8))
        }
    }
}

// ThunderScan rows use samples, two- and three-bit deltas, and runs that reach the edge.
#test
{
    let image = loadFixture("thunderscan.tiff")
    requireGray(ref image, ["555555555", "344363333", "123456789"], 17)
}

// NeXT rows hold literal bytes, a span over white, or runs.
#test
{
    let image = loadFixture("next.tiff")
    requireGray(ref image, ["012332101", "333301233", "222221111"], 85)
}
