#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func webpAnimationPath()->String
{
    let name = Format.toString("webp-animation-%.webp", Guid64.random())
    return Path.combine(Env.getSpecialDirectory(.Temp).toString(), name)
}

// Full-canvas replacement keeps all color and alpha bytes, even through indexed replay.
#test
{
    const Width  = 29
    const Height = 17
    let path = webpAnimationPath()
    defer discard catch File.delete(path)

    var first = Image.create(Width, Height, .RGB8)
    for i in first.pixels.count
    {
        first.pixels[i] = cast(u8, ((13 * i + i / 11) & 255))
    }

    var second = first.convertedTo(.BGRA8)
    for i in Width * Height
    {
        second.pixels[4 * i + 3] = cast(u8, ((17 * i) & 255))
    }

    var third = Image.create(Width, Height, .GrayAlpha8)
    third.fill(Color.fromArgb(61, 93, 93, 93))
    third.convertAlphaTo(.Premultiplied)

    let frames = [ref first, ref second, ref third]
    let times  = [17_u32, 113, 0xFF_FFFF]
    var writer = expect Webp.AnimationWriter.create(path, Width, Height, {loopCount: 7})
    for i in frames.count
    {
        expect writer.addFrame(deref frames[i], times[i])
    }

    expect writer.end()
    expect writer.end()

    let bytes     = expect File.readAllBytes(path)
    let container = expect Webp.parseContainer(bytes.toSlice())
    Swag.require(container.animated and container.expectsAlpha and container.frames.count == 3)
    let still     = expect Image.load(path)
    let firstRgba = first.convertedTo(.RGBA8)
    Swag.require(Slice.equals(still.pixels.toSlice(), firstRgba.pixels.toSlice()))

    var reader = expect ImageReader.load(path)
    Swag.require(reader.info.canvasWidth == Width and reader.info.canvasHeight == Height)
    Swag.require(reader.info.loopCount == 7 and reader.info.frames.count == 3)
    for i in [2_u32, 0, 1, 2]
    {
        let info = reader.info.frames[i]
        Swag.require(info.kind == .Animation and info.blend == .Replace and info.disposal == .Keep)
        Swag.require(info.x == 0 and info.y == 0 and info.width == Width and info.height == Height)
        Swag.require(info.durationSeconds == cast(f64, times[i]) / 1000)
        let actual   = expect reader.read(i)
        var expected = deref frames[i]
        if expected.alphaMode == .Premultiplied
        {
            expected.convertAlphaTo(.Straight)
        }

        expected.convertTo(.RGBA8)
        Swag.require(Slice.equals(actual.pixels.toSlice(), expected.pixels.toSlice()))
        Swag.require(container.frames[i].image.kind == Webp.WEBP_FOURCC_VP8L)
    }
}

// VP8 frame payloads decode exactly like the corresponding stills, including ALPH.
#test
{
    const Width  = 19
    const Height = 13
    let path = webpAnimationPath()
    defer discard catch File.delete(path)

    let settings = Webp.EncodeOptions{compression: .Lossy, quality: 72}
    var source   = Image.create(Width, Height, .BGRA8)
    for i in source.pixels.count
    {
        source.pixels[i] = cast(u8, ((37 * i + i / 7) & 255))
    }

    let opaque = source.convertedTo(.BGR8)
    let frames: [2] *const Image = [ref opaque, ref source]
    var writer = expect Webp.AnimationWriter.create(path, Width, Height, {webp: settings})
    for i in frames.count
    {
        expect writer.addFrame(deref frames[i], cast(u32, i) * 55)
    }

    expect writer.end()

    let bytes     = expect File.readAllBytes(path)
    let container = expect Webp.parseContainer(bytes.toSlice())
    Swag.require(container.loopCount == 0 and container.expectsAlpha and container.frames.count == 2)
    Swag.require(not container.frames[0].alpha.data and container.frames[1].alpha.data != null)
    var reader = expect ImageReader.load(path)
    for i in frames.count
    {
        Swag.require(container.frames[i].image.kind == Webp.WEBP_FOURCC_VP8)
        Swag.require(reader.info.frames[i].durationSeconds == cast(f64, i * 55) / 1000)
        let encoded = expect frames[i].encodeToBytes("frame.webp", settings)
        let still   = expect Image.decode("frame.webp", encoded.toSlice())
        let replay  = expect reader.read(cast(u32, i))
        Swag.require(Slice.equals(still.pixels.toSlice(), replay.pixels.toSlice()))
    }
}

// Invalid settings and rejected frames leave existing data and valid later frames intact.
#test
{
    let path = webpAnimationPath()
    defer discard catch File.delete(path)
    discard expect File.writeAllBytes(path, [41_u8, 92, 83])

    var failure: Swag.Error
    discard catch Webp.AnimationWriter.create(path, 0, 1) into failure
    Swag.require(failure.value() is InvalidFormatError)
    discard catch Webp.AnimationWriter.create(path, 16384, 1, {webp: {compression: .Lossy}}) into failure
    Swag.require(failure.value() is UnsupportedFormatError)
    discard catch Webp.AnimationWriter.create(path, 1, 1, {webp: {compression: .Lossy, quality: 101}}) into failure
    Swag.require(failure.value() is BadParameterError)
    let untouched = expect File.readAllBytes(path)
    Swag.require(Slice.equals(untouched.toSlice(), [41_u8, 92, 83]))

    var writer = expect Webp.AnimationWriter.create(path, 1, 1, {loopCount: 3})
    let image  = Image.create(1, 1, .RGB8, [219_u8, 41, 79])
    discard catch writer.end() into failure
    Swag.require(failure.value() is InvalidFormatError)
    discard catch writer.addFrame(image, 0x100_0000) into failure
    Swag.require(failure.value() is BadParameterError)
    discard catch writer.addFrame(Image.create(2, 1, .RGB8), 30) into failure
    Swag.require(failure.value() is InvalidFormatError)
    discard catch writer.addFrame(Image.create(1, 1, .Gray16), 30) into failure
    Swag.require(failure.value() is UnsupportedFormatError)

    expect writer.addFrame(image, 67)
    expect writer.end()
    discard catch writer.addFrame(image, 68) into failure
    Swag.require(failure.value() is BadParameterError)
    let bytes     = expect File.readAllBytes(path)
    let container = expect Webp.parseContainer(bytes.toSlice())
    Swag.require(container.frames.count == 1 and not container.expectsAlpha and container.loopCount == 3)
}

// Odd changed origins expand to WebP's even frame coordinates while preserving exact alpha.
#test
{
    const Width  = 11
    const Height = 9
    for compression in [Webp.Compression.Lossless, Webp.Compression.Lossy]
    {
        let path = webpAnimationPath()
        defer discard catch File.delete(path)

        var first = Image.create(Width, Height, .RGBA8)
        for i in Width * Height
        {
            first.pixels[4 * i]     = cast(u8, ((17 * i) & 255))
            first.pixels[4 * i + 1] = cast(u8, ((29 * i) & 255))
            first.pixels[4 * i + 2] = cast(u8, ((71 * i) & 255))
            first.pixels[4 * i + 3] = 255
        }

        var second = first
        second.pixels[4 * ((Height - 1 - 5) * Width + 3) + 3] = 0
        let changedFormat = second.convertedTo(.BGRA8)
        var writer        = expect Webp.AnimationWriter.create(path, Width, Height, {
            cropChangedFrames: true, webp: {compression: compression}})
        expect writer.addFrame(first, 15)
        expect writer.addFrame(second, 45)
        expect writer.addFrame(second, 60)
        expect writer.addFrame(changedFormat, 90)
        expect writer.end()

        var reader = expect ImageReader.load(path)
        Swag.require(reader.info.frames.count == 4)
        let area = reader.info.frames[1]
        Swag.require(area.x == 2 and area.y == 4 and area.width == 2 and area.height == 2)
        let last = reader.info.frames[3]
        Swag.require(last.x == 0 and last.y == 0 and last.width == Width and last.height == Height)
        let durations = [15, 45, 60, 90]
        for i in [3_u32, 1, 0, 2]
        {
            let frame = expect reader.read(i)
            Swag.require(reader.info.frames[i].durationSeconds == cast(f64, durations[i]) / 1000)
            let expected = i ? ref second : ref first
            for pixel in Width * Height
            {
                Swag.require(frame.pixels[4 * pixel + 3] == expected.pixels[4 * pixel + 3])
            }

            if compression == .Lossless
            {
                Swag.require(Slice.equals(frame.pixels.toSlice(), expected.pixels.toSlice()))
            }
        }

        let before = expect reader.read(1)
        let repeat = expect reader.read(2)
        Swag.require(Slice.equals(before.pixels.toSlice(), repeat.pixels.toSlice()))
    }
}
