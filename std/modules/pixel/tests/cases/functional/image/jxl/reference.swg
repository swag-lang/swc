#global #[Swag.StrictSafety]
#global private

using Swag, Core, Core.Errors

// Compares every picture of a file with the rasters of libjxl, stacked from top to bottom in one PNG image.
func checkReference(name: string, frames: u32 = 1, tolerance: s32 = 1)
{
    var reader   = expect ImageReader.load(getTestFixturePath(Format.toString("libjxl-%.jxl", name)))
    let expected = expect Image.load(getTestFixturePath(Format.toString("libjxl-%.png", name)))
    Swag.require(reader.info.frames.count == frames)
    for index in frames
    {
        let picture  = expect reader.read(index)
        let channels = cast(u32, picture.pixelFormat.bitsPerPixel() / 8)
        let stride   = cast(u32, picture.width) * channels
        Swag.require(picture.pixelFormat == expected.pixelFormat and picture.width == expected.width)
        Swag.require(picture.height * cast(s32, frames) == expected.height)
        let base = cast(u64, expected.height - picture.height * cast(s32, index + 1)) * stride
        for i in picture.pixels.count
        {
            Swag.require(Math.abs(cast(s32, picture.pixels[i]) - expected.pixels[base + i]) <= tolerance)
        }
    }
}

// Transform sizes, progressive passes, and frames stored below their size.
#test
{
    checkReference("vardct-shapes")
    checkReference("vardct-rgba")
    checkReference("vardct-progressive")
    checkReference("vardct-resampled")
}

// Chroma stored at half size, on one axis then on both.
#test
{
    checkReference("jpeg-422")
    checkReference("jpeg-420")
}

#test
{
    checkReference("modular-lossy")
    checkReference("squeeze-xyb-alpha")
    checkReference("extra-upsampled")
}

// Additions made over the coded samples.
#test
{
    checkReference("vardct-patches")
    checkReference("splines-xyb")
    checkReference("splines-alpha")
    checkReference("noise-upsampled")
}

// Layers that extend beyond the canvas, with every blend mode.
#test
{
    checkReference("layer-over")
    checkReference("layers-add")
    checkReference("layers-multiply")
    checkReference("layers-replace")
    checkReference("layers-weighted")
}

#test
{
    checkReference("animation", frames: 4)
    let path   = getTestFixturePath("libjxl-animation.jxl")
    var reader = expect ImageReader.load(path)
    let info   = ref reader.info
    Swag.require(info.canvasWidth == 64 and info.canvasHeight == 48 and info.loopCount == 0)
    for duration, index in [0.1, 0.25, 0.05, 0.4]
    {
        let frame = ref info.frames[index]
        Swag.require(frame.kind == .Animation and Math.abs(frame.durationSeconds - duration) < 1e-6)
    }

    // Pictures are independent of the order in which they are read.
    let last  = expect reader.read(3)
    let first = expect reader.read(0)
    let still = expect Image.load(path)
    Swag.require(Slice.equals(first.pixels.toSlice(), still.pixels.toSlice()))
    Swag.require(not Slice.equals(first.pixels.toSlice(), last.pixels.toSlice()))
}

// Half samples keep their exact bits.
#test
{
    let image = expect Image.load(getTestFixturePath("libjxl-half.jxl"))
    Swag.require(image.width == 24 and image.height == 16 and image.pixelFormat == .RGBF16)
    let raster = pixelValues!{u16}(image.pixels.toSlice())
    for y in 16_u32
    {
        for x in 24_u32
        {
            for c in 3_u32
            {
                Swag.require(raster[((15 - y) * 24 + x) * 3 + c] == 14336 + 64 * y + 40 * x)
            }
        }
    }
}

// A damaged block may announce more coefficients than it can hold.
#test
{
    let bytes = expect File.readAllBytes(getTestFixturePath("libjxl-jpeg-420.jxl"))
    var state = 1_u32
    for _ in 400
    {
        var damaged = bytes
        for _ in 2
        {
            state = state * #wrap 1664525 + #wrap 1013904223
            damaged[bytes.count / 2 + (state >> 8) % (bytes.count / 2)] = cast(u8, state >> 24)
        }

        var error: Swag.Error
        discard catch Image.decode("damaged.jxl", damaged.toSlice()) into error
        Swag.require(error.value() == null or
                     error.value() is InvalidFormatError or
                     error.value() is UnsupportedFormatError)
    }
}
