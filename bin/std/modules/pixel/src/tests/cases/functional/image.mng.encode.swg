#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

#test
{
    var source = Image.create(13, 9, .GrayAlpha16)
    for i in source.pixels.count
    {
        source.pixels[i] = cast(u8, (53 * i + i / 7) & 255)
    }

    Swag.require(Image.canSave("test.MNG"))
    let encoded = expect source.encodeToBytes("test.MNG", Png.EncodeOptions{interlace: true})
    let result  = expect Image.decode("test.mng", encoded.toSlice())
    Swag.require(result.pixelFormat == source.pixelFormat)
    Swag.require(result.width == source.width and result.height == source.height)
    Swag.require(Slice.equals(source.pixels.toSlice(), result.pixels.toSlice()))
}

#test
{
    let path = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("animation-%.mng", Guid64.random()))
    defer discard catch File.delete(path)

    var first = Image.create(19, 13, .RGBA8)
    for i in first.pixels.count
    {
        first.pixels[i] = cast(u8, (17 * i + i / 11) & 255)
    }

    var second = first.convertedTo(.BGRA8)
    second.pixels[3] = 0
    var third = Image.create(19, 13, .GrayAlpha8)
    third.fill(Color.fromArgb(61, 93, 93, 93))
    third.convertAlphaTo(.Premultiplied)

    let frames = [ref first, ref second, ref third]
    let times  = [17_u32, 113, 0x7FFF_FFFF]
    var writer = expect Mng.AnimationWriter.create(path, 19, 13, {loopCount: 7})
    for i in frames.count
    {
        expect writer.addFrame(deref frames[i], times[i])
    }

    expect writer.end()
    expect writer.end()

    var reader = expect ImageReader.load(path)
    Swag.require(reader.info.canvasWidth == 19 and reader.info.canvasHeight == 13)
    Swag.require(reader.info.loopCount == 7 and reader.info.frames.count == 3)
    for i in [2_u32, 0, 1, 2]
    {
        let info = reader.info.frames[i]
        Swag.require(info.kind == .Animation and info.durationSeconds == cast(f64, times[i]) / 1000)
        let image    = expect reader.read(i)
        var expected = deref frames[i]
        if expected.alphaMode == .Premultiplied
        {
            expected.convertAlphaTo(.Straight)
        }

        expected.convertTo(.RGBA8)
        let embedded = (expect reader.readFrame(i, composeAnimation: false)).convertedTo(.RGBA8)
        Swag.require(Slice.equals(embedded.pixels.toSlice(), expected.pixels.toSlice()))
        for pixel in expected.width * expected.height where not expected.pixels[4 * pixel + 3]
        {
            for channel in 3
            {
                expected.pixels[4 * pixel + channel] = 0
            }
        }

        Swag.require(Slice.equals(image.pixels.toSlice(), expected.pixels.toSlice()))
    }

    let still = expect Image.load(path)
    Swag.require(Slice.equals(still.pixels.toSlice(), first.pixels.toSlice()))
}

#test
{
    let path = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("animation-%.mng", Guid64.random()))
    defer discard catch File.delete(path)

    var error: Swag.Error
    discard catch Mng.AnimationWriter.create(path, 3, 5, {loopCount: 0x7FFF_FFFF}) into error
    Swag.require(error.value() is BadParameterError and not File.exists(path))

    var writer = expect Mng.AnimationWriter.create(path, 3, 5)
    catch writer.end() into error
    Swag.require(error.value() is InvalidFormatError)
    var source = Image.create(3, 5, .RGB8)
    source.fill(Color.fromRgb(32, 64, 128))
    catch writer.addFrame(source, 0) into error
    Swag.require(error.value() is BadParameterError)
    let wrongSize = Image.create(3, 4, .RGB8)
    catch writer.addFrame(wrongSize, 25) into error
    Swag.require(error.value() is InvalidFormatError)

    expect writer.addFrame(source, 21)
    expect writer.addFrame(source, 32)
    expect writer.end()
    catch writer.addFrame(source, 25) into error
    Swag.require(error.value() is BadParameterError)

    var reader = expect ImageReader.load(path)
    Swag.require(reader.info.loopCount == 0 and reader.info.frames.count == 2)
}
