//! Role: Converts the pixels of an image to sRGB with the transform of a profile.

#global namespace Icc
#global private
#global #[Swag.Safety(.NaN, false)]

using Core.Math.Simd
using Swag, Core, Core.Errors

// Rows that one job converts.
private const RowsPerBatch = 16_u64

// Points of the color grid along each channel. The grid differs from the exact transform by less than half a step of eight
// bits on average, and by about ten at the edge of the gamut, where a channel leaves zero steeply.
private const GridPoints = 33_u64

// The result of a transform for the samples of an image, prepared once for all its rows.
//
// One of the three tables is in use, depending on the profile.
struct SampleTables!{T}
{
    grays:   Array!{T}         // The sRGB sample of each gray.
    colors:  Array!{F32x4}     // The sRGB colors of a lookup profile on a regular grid, encoded but not clipped.
    light:   Array!{f32}       // The linear device color of a matrix profile: every red, then every green, then every blue.
    columns: [3] F32x4         // The sRGB light of each linear device color.
}

impl SampleTables
{
    const Levels    = T == u16 ? 65536_u64 : 256_u64
    const FullScale = cast(f32, Levels - 1)

    // A sample takes the encoded value of its light.
    #[Swag.Inline]
    func encode(light: f32)->T
    {
        #static if T == u16
        {
            return linearToSrgbWord(light)
        }
        else
        {
            return linearToSrgbByte(light)
        }
    }

    mtd prepare(profile: *const Transform)
    {
        if profile.space == .Gray
        {
            .grays.reserve(Levels)
            for value in Levels
            {
                .grays.add(encode(profile.toLinearSrgb([cast(f32, value) / FullScale, 0, 0, 0]).y))
            }

            return
        }

        if profile.hasStages
        {
            .prepareGrid(profile)
            return
        }

        .light.reserve(3 * Levels)
        for channel in 3_u64
        {
            let column = profile.toSrgb.m[channel]
            .columns[channel] = cast(F32x4, [column[0], column[1], column[2], 0_f32])
            for value in Levels
            {
                .light.add(profile.inputs[channel].evaluate(cast(f32, value) / FullScale))
            }
        }
    }

    mtd prepareGrid(profile: *const Transform)
    {
        const Slice = GridPoints * GridPoints
        .colors.resize(GridPoints * Slice)
        let slices = Swag.partsOf(.colors.toSlice(), Slice)
        parallel for |slices, profile| red in slices.count()
        {
            const Step = 1.0 / cast(f32, GridPoints - 1)
            let colors = slices[red]
            for index in Slice
            {
                let green = index / GridPoints
                let blue  = index % GridPoints
                let light = profile.toLinearSrgb([cast(f32, red) * Step, cast(f32, green) * Step, cast(f32, blue) * Step, 0])
                colors[index] = cast(F32x4, [linearToSrgb(light.x), linearToSrgb(light.y), linearToSrgb(light.z), 0_f32])
            }
        }
    }

    // Reads the grid, from the corner of the cell that holds a color along the largest shares of it.
    #[Swag.Inline]
    mtd const interpolate(red, green, blue: T)->F32x4
    {
        const Steps: [3] u64 = [GridPoints * GridPoints, GridPoints, 1]
        const Scale = cast(f32, GridPoints - 1) / FullScale
        let samples: [3] T = [red, green, blue]
        var corner         = .colors.storage()
        var share:   [3] f32
        for axis in 3_u64
        {
            let position = cast(f32, samples[axis]) * Scale
            let cell     = Math.min(cast(u64, position), GridPoints - 2)
            corner      += cell * Steps[axis]
            share[axis] = position - cast(f32, cell)
        }

        var first  = share[0] >= share[1] ? 0_u64 : 1
        var second = 1 - first
        var third  = 2_u64
        if share[2] > share[second]
        {
            third  = second
            second = 2
            if share[2] > share[first]
            {
                second = first
                first  = 2
            }
        }

        let one = corner + Steps[first]
        let two = one + Steps[second]
        return corner[0] * splat(1 - share[first]) +
               one[0] * splat(share[first] - share[second]) +
               two[0] * splat(share[second] - share[third]) +
               two[Steps[third]] * splat(share[third])
    }

    // Converts a row of `size` samples per pixel in place, whose red one is at `red`.
    mtd const convertRow(row: [*] T, end, size, red: u64)
    {
        let blue = 2 - red
        var at   = 0_u64
        if not .grays.isEmpty()
        {
            let grays = .grays.storage()
            while at < end
            {
                let value = grays[row[at]]
                row[at] = value
                if size > 2
                {
                    row[at + 1] = value
                    row[at + 2] = value
                }

                at += size
            }

            return
        }

        if not .colors.isEmpty()
        {
            while at < end
            {
                let pixel  = row + at
                let color  = Math.saturate(.interpolate(pixel[red], pixel[1], pixel[blue]))
                let stored = cast([4] s32, truncateToS32(color * splat(FullScale) + splat(0.5_f32)))
                pixel[red]  = cast(T, stored[0])
                pixel[1]    = cast(T, stored[1])
                pixel[blue] = cast(T, stored[2])
                at          += size
            }

            return
        }

        let reds   = .light.storage()
        let greens = reds + Levels
        let blues  = greens + Levels
        while at < end
        {
            let pixel = row + at
            let light = cast([4] f32,
                             (splat(reds[pixel[red]]) * .columns[0] +
                              splat(greens[pixel[1]]) * .columns[1] +
                              splat(blues[pixel[blue]]) * .columns[2]))
            pixel[red]  = encode(light[0])
            pixel[1]    = encode(light[1])
            pixel[blue] = encode(light[2])
            at          += size
        }
    }
}

// Converts an image of straight integer samples.
func convertSamples!{T}(image: *Image, profile: *const Transform)
{
    let format = image.pixelFormat
    var tables: SampleTables!{T}
    tables.prepare(profile)
    let shared  = ref tables
    let size    = cast(u64, format.channels())
    let red     = format == .BGR8 or format == .BGRA8 ? 2_u64 : 0
    let stride  = cast(u64, image.rowStride)
    let batches = image.storedBands(RowsPerBatch)
    parallel for |batches, shared, stride, size, red| batch in batches.count()
    {
        let rows = batches[batch]
        for y in rows.count / stride
        {
            shared.convertRow(cast([*] T, rows.buffer + y * stride), stride / #sizeof(T), size, red)
        }
    }
}

// Converts each pixel with the whole transform. This suits images with fewer pixels than the tables have entries, and
// those whose colors are multiplied by their alpha.
func convertPixels(image: *Image, profile: *const Transform)
{
    let isGray = profile.space == .Gray
    let shape  = image.geometry()
    let rows   = image.storedRows()
    parallel for |const shape, rows, profile, isGray| y in rows.count()
    {
        let image = ref shape
        let row   = rows[y]
        var last:  [4] f32 = [-1, -1, -1, -1]
        var color: Math.Vector3
        for x in cast(u64, image.width)
        {
            let pixel = row[x * image.bytesPerPixel to][until image.bytesPerPixel]
            var value = readLogicalPixelValue(pixel, image.pixelFormat, image.alphaMode)
            let source: [4] f32 = [value.r, value.g, value.b, 0]
            if source != last
            {
                last = source
                let light = profile.toLinearSrgb(source)
                color = {linearToSrgb(light.x), linearToSrgb(light.y), linearToSrgb(light.z)}
            }

            value.r = isGray ? color.y : color.x
            value.g = color.y
            value.b = isGray ? color.y : color.z
            writeLogicalPixelValue(pixel, image.pixelFormat, image.alphaMode, value)
        }
    }
}

// Tells whether every color is a gray, as in a grayscale file that its decoder expanded to RGB.
func hasEqualChannels!{T}(image: *const Image)->bool
{
    let size = cast(u64, image.pixelFormat.channels())
    for y in cast(u64, image.height)
    {
        let row = cast([*] const T, (image.pixels.storage() + y * cast(u64, image.rowStride)))
        for x in cast(u64, image.width)
        {
            let pixel = row + x * size
            if pixel[0] != pixel[1] or pixel[1] != pixel[2]
            {
                return false
            }
        }
    }

    return true
}

// Converts the integer grays or colors of an image in place. It stays unchanged on failure.
internal func convertImageToSrgb(image: *Image, profile: *const Transform) fail
{
    if not image.isValid()
    {
        fail InvalidFormatError{"ICC conversion requires a decoded image"}
    }

    let format = image.pixelFormat
    let isWide = format.bitDepth() == 16
    var fits   = false
    if format.isNormalizedInteger() and format.bitDepth() <= 16
    {
        switch #complete profile.space
        {
        case .Gray: fits = format.isGrayscale() or (isWide ? hasEqualChannels!{u16}(image) : hasEqualChannels!{u8}(image))
        case .Rgb:  fits = not format.isGrayscale()
        case .Cmyk: break
        }
    }

    if not fits
    {
        fail UnsupportedFormatError{"ICC profile color space does not match the pixel format"}
    }

    let pixels  = cast(u64, image.width) * cast(u64, image.height)
    let entries = isWide ? SampleTables!{u16}.Levels : profile.hasStages ? GridPoints * GridPoints * GridPoints : 256
    if pixels < entries or (format.hasAlpha() and image.alphaMode == .Premultiplied)
    {
        convertPixels(image, profile)
    }
    else if isWide
    {
        convertSamples!{u16}(image, profile)
    }
    else
    {
        convertSamples!{u8}(image, profile)
    }
}

// Uses the native path that would apply to the image, so GPU lookup preserves
// both the direct color transform and the large-image quantization.
internal func grayComputeTable!{T}(profile: *const Transform, pixels: u64)->Array!{u32}
{
    const Levels = SampleTables!{T}.Levels
    var words: #returntype
    words.resize(Levels)
    if pixels >= Levels
    {
        var tables: SampleTables!{T}
        tables.prepare(profile)
        for value, i in tables.grays
        {
            words[i] = cast(u32, value)
        }
        return words
    }

    var samples = Image.create(cast(s32, Levels), 1, T == u8 ? .Gray8 : .Gray16)
    for i in Levels
    {
        Slice.storeAt(samples.pixels.toSlice(), i * #sizeof(T), cast(T, i))
    }
    convertPixels(ref samples, profile)
    for i in Levels
    {
        words[i] = cast(u32, Slice.loadAt!{T}(samples.pixels.toSlice(), i * #sizeof(T)))
    }
    return words
}
