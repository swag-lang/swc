#global private

using Core

// Every stored level of an 8-bit picture has its own bin, and clipping follows the color rule.
#test
{
    // Top row: white, pure red. Bottom row: black, half-transparent gray.
    var image = Image.create(2, 2, .BGRA8)
    image.fill(Argb.White)
    let bottom: [8] u8 = [0, 0, 0, 255, 100, 100, 100, 128]
    let top:    [8] u8 = [255, 255, 255, 255, 0, 0, 255, 255]
    Memory.copy(image.pixels.storage(), bottom.buffer, 8)
    Memory.copy(image.pixels.storage() + 8, top.buffer, 8)

    let whole = image.histogram()
    let red   = whole.channel(.Red)
    Swag.require(whole.pixelCount == 4 and red.bins.count == 256 and red.count == 4)
    Swag.require(red.bins[0] == 1 and red.bins[100] == 1 and red.bins[255] == 2)
    Swag.require(red.minimum == 0 and red.maximum == 1 and red.shadows == 1 and red.highlights == 2)
    Swag.require(Math.isEqualEpsilon(red.mean, (255 + 255 + 100) / 4.0_f32 / 255, 0.00001))
    Swag.require(whole.channel(.Blue).highlights == 1 and whole.channel(.Blue).shadows == 2)
    Swag.require(whole.channel(.Alpha).bins[128] == 1 and whole.channel(.Alpha).bins[255] == 3)
    Swag.require(whole.channel(.Luminance).bins[54] == 1)

    // One saturated channel clips the red pixel to white; its empty channels do not clip it to black.
    Swag.require(whole.highlightPixels == 2 and whole.shadowPixels == 1)

    // Coordinates count from the top-left corner, and thresholds move both ends.
    let part = image.histogram({region: {1, 1, 1, 1}, thresholds: {shadow: 100.0 / 255, highlight: 0.5}})
    Swag.require(part.pixelCount == 1 and part.channel(.Green).bins[100] == 1)
    Swag.require(part.shadowPixels == 1 and part.channel(.Green).shadows == 1 and part.highlightPixels == 0)
}

// Sixteen-bit neighbours that share one 8-bit level stay in separate bins.
#test
{
    let samples: [4] u16 = [0x8000, 0x8001, 0xFFFE, 0xFFFF]
    let image            = Image.create(4, 1, .Gray16, Swag.makeSlice(cast(*const u8, samples.buffer), 8))
    let histogram        = image.histogram()
    let gray             = histogram.channel(.Luminance)
    Swag.require(gray.bins.count == 65536 and gray.bins[0x8000] == 1 and gray.bins[0x8001] == 1)
    Swag.require(gray.bins[0xFFFE] == 1 and gray.highlights == 1 and histogram.highlightPixels == 1)
    Swag.require(not histogram.hasChannel(.Red) and not histogram.hasChannel(.Alpha))
}

// Floating-point samples keep values outside the nominal scale and set undefined ones aside.
#test
{
    let samples: [4] f32 = [-0.5, 0.25, 3.5, Swag.F32.Inf]
    let image            = Image.create(4, 1, .GrayF32, Swag.makeSlice(cast(*const u8, samples.buffer), 16))
    let histogram        = image.histogram()
    let gray             = histogram.channel(.Luminance)
    Swag.require(histogram.minimum == -0.5 and histogram.maximum == 3.5)
    Swag.require(gray.minimum == -0.5 and gray.maximum == 3.5 and gray.count == 3)
    Swag.require(gray.bins[0] == 1 and gray.bins[65535] == 1)
    Swag.require(gray.shadows == 1 and gray.highlights == 1 and histogram.nonFinitePixels == 1)
}

// Regions added one after the other count the same samples as the whole image.
#test
{
    var image = Image.create(5, 7, .RGB8)
    for offset in image.byteCount
    {
        image.pixels[offset] = cast(u8, (offset * 37) & 0xFF)
    }

    let whole = image.histogram()
    var parts = ImageHistogram.create(.RGB8)
    Swag.require(parts.add(ref image, {0, 0, 5, 3}) and parts.add(ref image, {0, 3, 5, 4}))
    Swag.require(parts.pixelCount == whole.pixelCount and parts.highlightPixels == whole.highlightPixels)
    for channel, index in whole.channels
    {
        let other = ref parts.channels[index]
        Swag.require(other.mean == channel.mean and
                     other.minimum == channel.minimum and
                     other.maximum == channel.maximum)
        for count, bin in channel.bins
        {
            Swag.require(other.bins[bin] == count)
        }
    }
}

// A rendition shows one set of samples, and marks clipping from the samples it shows.
#test
{
    let pixels: [12] u8 = [255, 10, 20, 0, 0, 0, 0, 255, 90, 120, 60, 128]
    let image  = Image.create(3, 1, .RGBA8, pixels)
    let opaque = image.inspected({rendition: .Opaque})
    Swag.require(opaque.pixelColor(0, 0) == Color.fromRgb(255, 10, 20))

    let green = image.inspected({rendition: .Green})
    Swag.require(green.pixelColor(0, 0) == Color.fromRgb(10, 10, 10) and green.pixelColor(2, 0) == Color.fromRgb(120, 120, 120))

    let alpha = image.inspected({rendition: .Alpha, markClipping: true})
    Swag.require(alpha.pixelColor(0, 0) == Color.fromRgb(0, 0, 0) and alpha.pixelColor(1, 0) == Color.fromRgb(255, 255, 255))

    var marked = ImageInspection{markClipping: true}
    let color  = image.inspected(marked)
    Swag.require(color.pixelColor(0, 0) == marked.highlightColor and color.pixelColor(1, 0) == marked.shadowColor)
    Swag.require(color.pixelColor(2, 0) == image.pixelColor(2, 0))

    marked.rendition = .Blue
    let blue = image.inspected(marked)
    Swag.require(blue.pixelColor(0, 0) == Color.fromRgb(20, 20, 20) and blue.pixelColor(1, 0) == marked.shadowColor)

    Swag.require(ImageInspection{}.isNeutral() and not marked.isNeutral())
    Swag.require(image.pixelColor(0, 0) == Color{r: 255, g: 10, b: 20, a: 0})
}

// Sixteen-bit clipping is decided before the samples are reduced to eight bits.
#test
{
    let samples: [2] u16 = [0xFFF0, 0xFFFF]
    let image  = Image.create(2, 1, .Gray16, Swag.makeSlice(cast(*const u8, samples.buffer), 4))
    let marked = image.inspected({rendition: .Luminance, markClipping: true})
    Swag.require(marked.pixelColor(0, 0) == Color.fromRgb(255, 255, 255))
    Swag.require(marked.pixelColor(1, 0) == ImageInspection{}.highlightColor)
}
