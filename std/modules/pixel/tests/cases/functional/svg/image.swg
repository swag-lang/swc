#global #[Swag.StrictSafety]
using Swag, Core

// A scaled embedded bitmap blends neighboring samples even when the surrounding painter uses
// pixel interpolation. Otherwise a manuscript's raster illustrations acquire jagged edges.
#test
{
    var source = Image.create(2, 1, .RGBA8)
    let samples: [8] u8 = [255, 0, 0, 255, 0, 0, 255, 255]
    Slice.copy(source.pixels.toSlice()[0 until 8], samples[0 until 8])
    let bytes   = expect source.encodeToBytes("embedded.png")
    let svg     = Format.toString("<svg width='32' height='16'><image width='32' height='16' href='data:image/png;base64,%'/></svg>", Base64.encode(bytes.toSlice()))
    let drawing = expect Svg.Drawing.parse(svg.toString())
    let image   = drawing.rasterize(32, 16, 1)
    let middle  = image.pixelColor(16, 8)
    Swag.require(middle.r > 64 and middle.r < 192)
    Swag.require(middle.b > 64 and middle.b < 192)
    Swag.require(middle.a == 255)
}

// A mirroring transform flips the picture in place. Reduced to its axis scales, it would land the
// bitmap upright beside its slot, where the enclosing clip hides it; the rectangle beside it is
// the same law for a shape.
#test
{
    var source = Image.create(2, 1, .RGBA8)
    let samples: [8] u8 = [255, 0, 0, 255, 0, 0, 255, 255]
    Slice.copy(source.pixels.toSlice()[0 until 8], samples[0 until 8])
    let bytes   = expect source.encodeToBytes("embedded.png")
    let svg     = Format.toString("<svg width='64' height='16'><image width='32' height='16' transform='translate(32,0) scale(-1,1)' href='data:image/png;base64,%'/><rect x='32' width='8' height='16' fill='lime' transform='translate(96,0) scale(-1,1)'/></svg>", Base64.encode(bytes.toSlice()))
    let drawing = expect Svg.Drawing.parse(svg.toString())
    let image   = drawing.rasterize(64, 16, 1)

    let left  = image.pixelColor(2, 8)
    let right = image.pixelColor(29, 8)
    Swag.require(left.b > 200 and left.r < 56)
    Swag.require(right.r > 200 and right.b < 56)

    Swag.require(image.pixelColor(60, 8).g > 200)
    Swag.require(image.pixelColor(36, 8).a == 0)
}

// The same embedded image can be placed and transformed independently from one decoded bitmap.
#test
{
    var source = Image.create(2, 1, .RGBA8)
    let samples: [8] u8 = [255, 0, 0, 255, 0, 0, 255, 255]
    Slice.copy(source.pixels.toSlice()[0 until 8], samples[0 until 8])
    let bytes = expect source.encodeToBytes("embedded.png")
    let data  = Base64.encode(bytes.toSlice())
    let svg   = Format.toString("""
        <svg width='64' height='16' xmlns:xlink='http://www.w3.org/1999/xlink'>\
        <image width='32' height='16' href='data:image/png;base64,%'/>\
        <image width='32' height='16' xlink:href='data:image/png;base64,%' \
        transform='translate(64,0) scale(-1,1)' opacity='0.5'/></svg>
        """, data, data)

    let drawing = expect Svg.Drawing.parse(svg.toString())
    Swag.require(drawing.rasterImages.count == 1)
    let image    = drawing.rasterize(64, 16, 1)
    let left     = image.pixelColor(2, 8)
    let mirrored = image.pixelColor(34, 8)
    Swag.require(left.r > 200 and left.b < 56 and left.a == 255)
    Swag.require(mirrored.b > 200 and mirrored.r < 56)
    Swag.require(Math.abs(cast(s32, mirrored.a) - 128) <= 2)
}

// Equal-length data URIs sharing a tail can still identify different bitmaps.
#test
{
    var red       = Image.create(2, 1, .RGBA8)
    var blue      = Image.create(2, 1, .RGBA8)
    let redPixel  = Color.fromArgb(Argb.Red)
    let bluePixel = Color.fromArgb(Argb.Blue)
    red.fill(redPixel)
    blue.fill(bluePixel)

    let redBytes  = expect red.encodeToBytes("red.qoi")
    let blueBytes = expect blue.encodeToBytes("blue.qoi")
    var redData   = Base64.encode(redBytes.toSlice())
    var blueData  = Base64.encode(blueBytes.toSlice())
    for _ in 64
    {
        redData.append(' '_u8)
        blueData.append(' '_u8)
    }

    Swag.require(redData.count == blueData.count and redData != blueData)

    let source = Format.toString("""
        <svg width='10' height='1'>\
        <image width='2' height='1' href='data:image/qoi;base64,%'/>\
        <image x='2' width='2' height='1' href='data:image/qoi;base64,%'/>\
        <image x='4' width='2' height='1' href='data:image/qoi;base64,%'/>\
        <image x='6' width='2' height='1' href='data:image/qoi;base64,%'/>\
        <image x='8' width='2' height='1' href='data:image/qoi;base64,%'/></svg>
        """,
                                 redData,
                                 redData,
                                 blueData,
                                 redData,
                                 blueData)

    let drawing = expect Svg.Drawing.parse(source.toString())
    let image   = drawing.rasterize(10, 1, 1)
    Swag.require(drawing.rasterImages.count == 2)
    Swag.require(image.pixelColor(0, 0) == redPixel and image.pixelColor(2, 0) == redPixel)
    Swag.require(image.pixelColor(4, 0) == bluePixel and image.pixelColor(6, 0) == redPixel)
    Swag.require(image.pixelColor(8, 0) == bluePixel)
}

// Relative raster references are decoded through Pixel only inside the configured resource root.
#test
{
    let imagePath = getTestFixturePath("basi2c08.png")
    let dataRoot  = unwrap Path.directoryName(imagePath.toString())
    var options: Svg.ParseOptions
    options.externalResourceRoot = dataRoot
    const Source = """
        <svg width='80' height='40'>\
        <image x='4' y='4' width='32' height='32' href='basi2c08.png'/>\
        <image x='44' y='4' width='32' height='32' href='basi2c08.png'/></svg>
        """

    let drawing = expect Svg.Drawing.parse(Source, options)
    let image   = drawing.rasterize(80, 40, 1)
    Swag.require(image.pixelColor(2, 2).a == 0)
    Swag.require(image.pixelColor(20, 20).a > 0)
    Swag.require(image.pixelColor(35, 35).a > 0)
    Swag.require(image.pixelColor(60, 20) == image.pixelColor(20, 20))
    Swag.require(image.pixelColor(75, 35) == image.pixelColor(35, 35))
}

// Data images need no filesystem authority, while a relative reference without a root is rejected.
#test
{
    const Embedded = "iVBORw0KGgoAAAANSUhEUgAAACAAAAAgAQAAAABbAUdZAAAABGdBTUEAAYagMeiWXwAAAFtJREFUeJwtzLEJAzAMBdHr0gSySiALejRvkBU8gsGNCmFFB1Hx4IovqurSpIRszqklUwbnUzRXEuIRsiG/SyY9G0JzJSVei9qynm9qyjBpLp0pYW7pbzBl8L8fEIdJL9AvFMkAAAAASUVORK5CYII="
    const Source   = #stringof("<svg width='4' height='4'><image width='4' height='4' href='data:image/png;base64,", Embedded, "'/></svg>")
    let drawing = expect Svg.Drawing.parse(Source)
    let image   = drawing.rasterize(4, 4, 1)
    Swag.require(image.pixelColor(2, 2).a > 0)

    const External = "<svg width='4' height='4'><image width='4' height='4' href='basi2c08.png'/></svg>"
    requireError(try Svg.Drawing.parse(External))

    let fixturePath = getTestFixturePath("basi2c08.png")
    var options: Svg.ParseOptions
    options.externalResourceRoot = unwrap Path.directoryName(fixturePath.toString())
    const Escape = "<svg width='4' height='4'><image width='4' height='4' href='../basi2c08.png'/></svg>"
    requireError(try Svg.Drawing.parse(Escape, options))
}

// The bitmap sampler reads sixteen-bit texels in the same eight-bit color domain.
#test
{
    const Width   = 132
    const Height  = 96
    const Samples = [20_u8, 60, 100, 16, 225, 35, 64, 200,
                     120, 10, 240, 127, 1, 128, 254, 230]

    func rasterize(source: *const Image, samples = 1_u8, paired = true)->Image
    {
        let bytes   = expect source.encodeToBytes("embedded.png")
        let svg     = Format.toString("""
            <svg width='132' height='96'>\
            <rect width='12' height='96' fill='#193942'/>\
            <image width='132' height='96' preserveAspectRatio='none' href='data:image/png;base64,%'/>\
            </svg>
            """, Base64.encode(bytes.toSlice()))
        let drawing = expect Svg.Drawing.parse(svg.toString(), {preferScanFills: true})
        if samples == 1
        {
            return drawing.rasterize(Width, Height, 1)
        }

        var cpu:      RenderCpu
        let renderer: IRenderer = ref cpu
        renderer.init()
        defer renderer.end()
        return drawing.rasterizeWithSampleTileSide(renderer, Width, Height, samples, 48, paired ? ref cpu : null)
    }

    let source8  = Image.create(2, 2, .RGBA8, Samples)
    var source16 = Image.create(2, 2, .RGBA16)
    let words    = pixelValues!{u16}(source16.pixels.toSlice())
    for value, index in Samples
    {
        words[index] = cast(u16, cast(u32, value) * 257 + 120)
    }

    let eight = rasterize(ref source8)
    let deep  = rasterize(ref source16)
    Swag.require(eight.isValid() and deep.isValid())
    Swag.require(deep.pixelColor(100, 25).a < 255)
    Swag.require(Slice.equals(eight.pixels.toSlice(), deep.pixels.toSlice()))

    for samples in [2_u8, 4]
    {
        let shared   = rasterize(ref source16, samples)
        let separate = rasterize(ref source16, samples, paired: false)
        Swag.require(shared.isValid() and separate.isValid())
        Swag.require(shared.pixelColor(100, 25).a < 255)
        Swag.require(Slice.equals(shared.pixels.toSlice(), separate.pixels.toSlice()))
    }
}

// Raster images default to centered meet. An explicit alignment moves the letterbox, and slice
// crops before the transform. An authored none stretches all the way to the viewport edges.
#test
{
    let path    = getTestFixturePath("svg.image.aspect-ratio.svg")
    let source  = expect File.readAllText(path.toString())
    let drawing = expect Svg.Drawing.parse(source.toString())
    let image   = drawing.rasterize(144, 32, 1)

    let red   = Color.fromArgb(Argb.Red)
    let green = Color.fromArgb(Argb.Lime)
    let blue  = Color.fromArgb(Argb.Blue)

    Swag.require(image.pixelColor(6, 8).a == 0)
    Swag.require(image.pixelColor(6, 11) == red)
    Swag.require(image.pixelColor(26, 20) == blue)
    Swag.require(image.pixelColor(26, 23).a == 0)

    Swag.require(image.pixelColor(34, 14).a == 0)
    Swag.require(image.pixelColor(34, 17) == red)
    Swag.require(image.pixelColor(54, 27) == blue)

    Swag.require(image.pixelColor(59, 12).a == 0)
    Swag.require(image.pixelColor(62, 8) == green)
    Swag.require(image.pixelColor(82, 23) == blue)
    Swag.require(image.pixelColor(84, 12).a == 0)

    Swag.require(image.pixelColor(87, 12).a == 0)
    Swag.require(image.pixelColor(90, 8) == green)
    Swag.require(image.pixelColor(110, 23) == red)
    Swag.require(image.pixelColor(112, 12).a == 0)

    Swag.require(image.pixelColor(118, 4) == red)
    Swag.require(image.pixelColor(138, 27) == blue)
}

// The edge of a picture keeps its color, whatever color its transparent pixels have.
#test
{
    var source = Image.create(3, 3, .RGBA8)
    for index in 9
    {
        let isInk = index == 4
        source.pixels[index * 4]     = isInk ? 255 : 0
        source.pixels[index * 4 + 3] = isInk ? 255 : 0
    }

    let bytes   = expect source.encodeToBytes("embedded.png")
    let svg     = Format.toString("<svg width='48' height='48'><image width='48' height='48' href='data:image/png;base64,%'/></svg>", Base64.encode(bytes.toSlice()))
    let drawing = expect Svg.Drawing.parse(svg.toString())
    let image   = drawing.rasterize(48, 48, 1)
    var soft: u64
    for y in 48
    {
        for x in 48
        {
            let color = image.pixelColor(x, y)
            if color.a > 32
            {
                Swag.require(color.r >= 248, Format.toString("%,%: %", x, y, color).toString())
                soft += color.a < 224 ? 1_u64 : 0
            }
        }
    }

    Swag.require(soft > 50 and image.pixelColor(24, 24).a >= 230)
}
