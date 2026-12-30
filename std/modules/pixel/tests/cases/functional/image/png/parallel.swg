#global #[Swag.StrictSafety]
#global private

using Core.Math.Simd, Core.Math
using Swag, Core

// Fills an image large enough to compress its rows on several workers.
func largeImage(format: PixelFormat, seed: u32)->Image
{
    var image = Image.create(811, 607, format)
    var state = seed
    for i in image.pixels.count
    {
        state = state * #wrap 1_664_525_u32 + #wrap 1_013_904_223_u32
        image.pixels[i] = cast(u8, ((i / 97) + (state >> 29)) & 255)
    }

    return image
}

// Reads every chunk checksum and returns how many image data chunks the stream has.
func checkChunks(encoded: [..] const u8)->u32
{
    var result: u32
    var offset = 8_u64
    while offset < encoded.count
    {
        let length = cast(u64, Math.bigEndianToNative(Slice.loadAt!{u32}(encoded, offset)))
        let end    = offset + 8 + length
        let stored = Math.bigEndianToNative(Slice.loadAt!{u32}(encoded, end))
        Swag.require(stored == Hash.Crc32.compute(encoded[offset + 4 until end]))
        result += cast(u32, Slice.equals(encoded[offset + 4 until offset + 8], "IDAT"))
        offset = end + 4
    }

    return result
}

// A large image keeps every sample when its data is compressed in fragments.
#test
{
    for format in [PixelFormat.RGB8, .BGRA8, .GrayAlpha16, .RGB16]
    {
        let image = largeImage(format, 7)
        for interlace in [false, true]
        {
            let encoded = expect image.encodeToBytes("image.png", Png.EncodeOptions{interlace: interlace})
            Swag.require(checkChunks(encoded.toSlice()) == 1)
            let decoded = expect Image.decode("image.png", encoded.toSlice())
            Swag.require(Slice.equals(decoded.convertedTo(format).pixels.toSlice(), image.pixels.toSlice()))

            let repeated = expect image.encodeToBytes("image.png", Png.EncodeOptions{interlace: interlace})
            Swag.require(Slice.equals(repeated.toSlice(), encoded.toSlice()))
        }
    }
}

// The alpha plane of JNG and the frames of an animation use the same compression.
#test
{
    var wide = Image.create(1601, 1103, .RGBA8)
    for i in wide.width * wide.height
    {
        wide.pixels[4 * i + 3] = cast(u8, (i / 53 + i % 7) & 255)
    }

    let encoded = expect wide.encodeToBytes("image.jng")
    let decoded = expect Image.decode("image.jng", encoded.toSlice())
    for i in wide.width * wide.height
    {
        if decoded.pixels[4 * i + 3] != wide.pixels[4 * i + 3]
        {
            Swag.require(false)
        }
    }

    let path = makeTempImagePath(".png")
    defer { discard catch File.delete(path) }
    let frames = [largeImage(.RGBA8, 3), largeImage(.RGBA8, 11)]
    scope
    {
        var writer = expect Png.AnimationWriter.create(path, 811, 607)
        for ref frame in frames
        {
            expect writer.addFrame(deref frame, 40)
        }

        expect writer.end()
    }

    var reader = expect ImageReader.load(path)
    for ref frame, index in frames
    {
        let read = expect reader.read(cast(u32, index))
        Swag.require(Slice.equals(read.convertedTo(.RGBA8).pixels.toSlice(), frame.pixels.toSlice()))
    }
}

// Searching the colors listed for a cell gives the same choice as comparing all of them,
// including between colors at the same distance.
#test
{
    const Extent: F32x4 = [0.75, 1, 0.6, 1]
    const Steps:  F32x4 = [7, 7, 7, 7]
    var state = 5_u32
    for count in [1_u32, 7, 16, 17, 100, 254, 255, 256]
    {
        var points: Array!{F32x4}
        for index in count
        {
            state = state * #wrap 1_664_525_u32 + #wrap 1_013_904_223_u32

            // Coarse coordinates create repeated colors and equal distances.
            let steps: F32x4 = [cast(f32, (state >> 8) & 7), cast(f32, (state >> 14) & 7), cast(f32, (state >> 20) & 7), index % 3 ? 7_f32 : cast(f32, state >> 29)]
            points.add(steps * Extent / Steps)
        }

        var search: Png.PaletteSearch
        search.open(points.toSlice(), count % 2 ? 0 : 20_000)
        for step in 20_000_u32
        {
            state = state * #wrap 1_664_525_u32 + #wrap 1_013_904_223_u32
            let scale        = step % 2 ? 7_u32 : 63_u32
            let part         = Simd.splat(1_f32 / cast(f32, scale))
            let steps: F32x4 = [cast(f32, (state >> 6) & scale), cast(f32, (state >> 12) & scale), cast(f32, (state >> 18) & scale), cast(f32, (state >> 24) & scale)]
            let wish         = steps * part * Extent
            var best         = 1e30_f32
            var expected     = 0_u32
            for first in 4_u32
            {
                for var index = first; index < count; index += 4
                {
                    let gap      = points[index] - wish
                    let distance = squaredLength(gap)
                    if distance < best
                    {
                        best     = distance
                        expected = index
                    }
                }
            }

            // Two roundings can order nearly equal distances differently.
            let found = search.nearest(wish)
            Swag.require(found < count and squaredLength(points[found] - wish) <= best + 1e-6_f32)
            Swag.require(found == expected or squaredLength(points[found] - points[expected]) != 0)
        }
    }
}

func squaredLength(gap: F32x4)->f32
{
    let square = gap * gap
    return square[0] + square[1] + square[2] + square[3]
}
