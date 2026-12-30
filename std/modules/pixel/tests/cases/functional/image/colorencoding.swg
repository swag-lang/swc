#global #[Swag.StrictSafety]
#global private

using Core

// Middle gray in linear light. Shown as it is stored, it gives 46.
const MiddleGray     = 0.18_f32
const MiddleGrayByte = 118_u8

func linearImage(format = PixelFormat.RGBF32, alphaMode = AlphaMode.Straight)->Image
{
    // Below black, middle gray, brighter than the diffuse white, and undefined.
    const Light: [16] f32 = [-0.5, 0, 0.0021, 1, MiddleGray, MiddleGray, MiddleGray, 1, 4, 1, 0.5, 1, Swag.F32.NaN, 1, 0, 1]
    var image = Image.create(4, 1, .RGBAF32, Slice.asBytes(Light)[0 until 64])
    image.setColorEncoding(.Linear)
    var result: #returntype = image.convertedTo(format)
    if format.hasAlpha()
    {
        result.convertAlphaTo(alphaMode)
    }

    return result
}

const Shown: [4] Color = [Color.fromRgb(0, 0, 7), Color.fromRgb(118, 118, 118), Color.fromRgb(255, 255, 188), Color.fromRgb(0, 255, 0)]

func requireShown(image: *const Image)
{
    for x in 4
    {
        Swag.require(image.pixelColor(x, 0) == Shown[x])
    }
}

#test
{
    Swag.require(linearToSrgbByte(MiddleGray) == MiddleGrayByte)
    Swag.require(linearToSrgbByte(-1) == 0 and linearToSrgbByte(1) == 255 and linearToSrgbByte(50) == 255)
    Swag.require(linearToSrgbByte(Swag.F32.NaN) == 0)
}

// Integer destinations receive encoded samples, and floating-point ones keep the light.
#test
{
    for format in [PixelFormat.RGBF32, .RGBAF32, .RGBF16, .RGBAF16]
    {
        let light = linearImage(format)
        Swag.require(light.colorEncoding == .Linear)
        requireShown(ref light)
        for target in [PixelFormat.RGB8, .RGBA8, .BGR8, .BGRA8, .RGB16, .RGBA16]
        {
            let encoded = light.convertedTo(target)
            Swag.require(encoded.colorEncoding == .Srgb and encoded.pixelFormat == target)
            requireShown(ref encoded)

            // A second conversion does not encode again.
            let again = encoded.convertedTo(target == .RGBA8 ? PixelFormat.RGB8 : .RGBA8)
            requireShown(ref again)
        }
    }

    // The luminance is weighted in light before the curve.
    var green = Image.create(1, 1, .RGBF32)
    green.setColorEncoding(.Linear)
    green.fill(Color.fromRgb(0, 255, 0))
    Swag.require(green.convertedTo(.Gray8).pixels[0] == linearToSrgbByte(0.7152))
    Swag.require(green.pixelColor(0, 0) == Color.fromRgb(0, 255, 0))
}

// Unspecified floats are shown as they are stored.
#test
{
    var image = Image.create(1, 1, .GrayF32)
    pixelValues!{f32}(image.pixels.toSlice())[0] = MiddleGray
    Swag.require(image.colorEncoding == .Unspecified and image.pixelColor(0, 0).r == 46)
    Swag.require(image.convertedTo(.Gray8).pixels[0] == 46)
    image.setColorEncoding(.Linear)
    Swag.require(image.pixelColor(0, 0).r == MiddleGrayByte and image.convertedTo(.Gray8).pixels[0] == MiddleGrayByte)
    let samples = image.convertedSamplesTo(.Gray8)
    Swag.require(samples.pixels[0] == 46 and samples.colorEncoding == .Unspecified)
}

// Premultiplied light is divided by its alpha before the curve.
#test
{
    var image = Image.create(1, 1, .RGBAF32)
    image.setColorEncoding(.Linear)
    let samples = pixelValues!{f32}(image.pixels.toSlice())
    samples[0] = MiddleGray
    samples[1] = MiddleGray
    samples[2] = MiddleGray
    samples[3] = 0.5
    image.convertAlphaTo(.Premultiplied)
    Swag.require(image.colorEncoding == .Linear and image.pixelColor(0, 0) == Color{r: 118, g: 118, b: 118, a: 128})
    let encoded = image.convertedTo(.RGBA8)
    Swag.require(encoded.alphaMode == .Premultiplied and encoded.pixels[0] == 59)
}

// Explicit conversions go both ways and keep the format.
#test
{
    var image = linearImage()
    image.convertColorEncoding(.Srgb)
    Swag.require(image.pixelFormat == .RGBF32 and image.colorEncoding == .Srgb)
    requireShown(ref image)
    let samples = pixelValues!{f32}(image.pixels.toSlice())
    Swag.require(Math.abs(samples[6] - 1) < 1e-5)
    image.convertColorEncoding(.Linear)
    Swag.require(image.colorEncoding == .Linear and Math.abs(samples[3] - MiddleGray) < 1e-5)
    requireShown(ref image)
}

// Transforms keep the encoding of the samples they move or filter.
#test
{
    for format in [PixelFormat.RGBF32, .RGBAF16]
    {
        let image   = linearImage(format)
        let flipped = image.flipped()
        requireShown(ref flipped)
        let results = [image.resized(2, 1, .Area), image.resized(8, 2, .Bilinear), image.resized(8, 2), image.cropped(1, 0, 2, 1), image.expanded(1, 1, 1, 1)]
        for ref result in results
        {
            Swag.require(result.colorEncoding == .Linear and result.pixelFormat == format)
        }

        // A uniform picture keeps its color through every filter.
        var uniform = Image.create(8, 8, format)
        uniform.setColorEncoding(.Linear)
        uniform.fill(Color.fromRgb(118, 118, 118))
        uniform.halve()
        uniform.resize(3, 3, .Bicubic)
        Swag.require(uniform.colorEncoding == .Linear and uniform.pixelColor(1, 1) == Color.fromRgb(118, 118, 118))
    }
}

// Inspection judges the stored light and shows it encoded.
#test
{
    let image = linearImage()
    let gray  = image.inspected({rendition: .Green})
    Swag.require(gray.pixelColor(1, 0).r == MiddleGrayByte)
    let plain = image.inspected({rendition: .Opaque})
    requireShown(ref plain)
}

// Renderers show the encoded colors, whether they copy or borrow the image.
#test
{
    let sources = [linearImage(), linearImage(.RGBAF16), linearImage(.RGBAF32, .Premultiplied)]
    for ref source in sources
    {
        for borrows in [false, true]
        {
            var cpu: RenderCpu
            cpu.begin(4, 1)
            let renderer: IRenderer = ref cpu
            defer renderer.end()
            var texture = borrows ? cpu.addBorrowedImage(source) : renderer.addImage(deref source)
            defer renderer.removeTexture(ref texture)
            Swag.require(texture.pixelFormat == .RGBA8)
            let bytes = renderer.readTexturePixels(texture, .RGBA8)
            let shown = Image.create(4, 1, .RGBA8, bytes.toSlice())
            requireShown(ref shown)
        }
    }
}

// OpenEXR and Radiance files hold linear light, so encoded samples are linearized for them.
#test
{
    var gray = Image.create(8, 1, .RGBF32)
    gray.setColorEncoding(.Linear)
    gray.fill(Color.fromRgb(118, 118, 118))
    for extension in [".exr", ".hdr"]
    {
        let bytes  = expect gray.encodeToBytes(extension)
        let linear = expect Image.decode(extension, bytes.toSlice())
        let probe  = expect Image.decode(extension, bytes.toSlice(), {decodePixels: false})
        Swag.require(linear.colorEncoding == .Linear and probe.colorEncoding == .Linear)
        Swag.require(linear.pixelColor(3, 0) == Color.fromRgb(118, 118, 118))

        var encoded = gray
        encoded.convertColorEncoding(.Srgb)
        let other = expect Image.decode(extension, (expect encoded.encodeToBytes(extension)).toSlice())
        Swag.require(other.pixelColor(3, 0) == Color.fromRgb(118, 118, 118))
    }

    let bytes = expect (gray.convertedTo(.RGB8)).encodeToBytes(".exr")
    let light = expect Image.decode(".exr", bytes.toSlice())
    Swag.require(light.pixelColor(3, 0) == Color.fromRgb(118, 118, 118))
}

// Containers of floating-point textures and JPEG XR floats hold linear light. PFM does not say.
#test
{
    let image = linearImage()
    for extension in [".dds", ".ktx2", ".jxr"]
    {
        let bytes   = expect image.encodeToBytes(extension)
        let decoded = expect Image.decode(extension, bytes.toSlice())
        Swag.require(decoded.colorEncoding == .Linear)
        Swag.require(decoded.pixelColor(1, 0) == Shown[1])
    }

    let bytes   = expect image.encodeToBytes(".pfm")
    let decoded = expect Image.decode(".pfm", bytes.toSlice())
    Swag.require(decoded.colorEncoding == .Unspecified and decoded.pixelColor(1, 0).g == 46)
}

// The archive keeps the encoding.
#test
{
    let path = makeTempImagePath(".scc", prefix: "pixel-scc-")
    defer discard catch File.delete(path)
    let image = linearImage()
    var writer: Scc.Writer
    writer.initialize(Guid128.random())
    let id = expect SccImage.add(ref writer, ref image, {codecId: Scc.deflateCodecId()})
    expect writer.saveAtomic(path)
    var reader: Scc.Reader
    expect reader.initialize(path)
    let restored = expect SccImage.read(ref reader, id)
    Swag.require(restored.colorEncoding == .Linear)
    requireShown(ref restored)
}
