#global private

using Swag, Core, Core.Errors

func pagePattern(width, height: s32, format: PixelFormat, seed: u32)->Image
{
    var image = Image.create(width, height, format)
    let bytes = image.pixels.storage()
    if format.bitDepth() == 32
    {
        for index in image.byteCount / 4
        {
            cast([*] f32, bytes)[index] = cast(f32, index * 7 + seed) / 16
        }
    }
    else
    {
        for index in image.byteCount
        {
            bytes[index] = cast(u8, (index * 31 + index / 7 * seed) & 0xFF)
        }
    }

    return image
}

// Pages of different sizes, formats and compressions come back in order with their names.
#test
{
    const Names:   [6] string           = ["", "abc", "four", "A name with several words", "", "x"]
    const Formats: [6] PixelFormat      = [.Gray16, .RGB8, .RGBA8, .RGBF32, .GrayAlpha16, .RGBAF32]
    const Methods: [4] Tiff.Compression = [.None, .PackBits, .Lzw, .Deflate]
    let path = makeTempTiffPath()
    defer catch File.delete(path)
    var writer = expect Tiff.PageWriter.create(path, {compression: .Deflate})
    var images: Array!{Image}
    for index in Formats.count
    {
        var image = pagePattern(cast(s32, 3 + index * 9), cast(s32, 31 - index * 5), Formats[index], cast(u32, index))
        if index == 3
        {
            var record: ImageMetadata
            record.tag = "ICC"
            record.value.add("not a profile")
            image.metadata.add(#move record)
        }

        images.add(#move image)
        if index < Methods.count
        {
            expect writer.addPage(images[index], Names[index], {compression: Methods[index]})
        }
        else
        {
            expect writer.addPage(images[index], Names[index])
        }
    }

    // A refused page leaves the others intact.
    var outcome: Swag.Error
    discard catch writer.addPage(Image{}) into outcome
    Swag.require(outcome.value() is InvalidFormatError)
    expect writer.end()
    expect writer.end()
    discard catch writer.addPage(images[0]) into outcome
    Swag.require(outcome.value() is BadParameterError)

    var reader = expect ImageReader.load(path)
    Swag.require(reader.info.frames.count == Formats.count)
    for index in cast(u32, Formats.count)
    {
        let frame    = ref reader.info.frames[index]
        let page     = expect reader.read(index)
        let expected = ref images[index]
        Swag.require(frame.kind == .Page and frame.name == Names[index])
        Swag.require(page.width == expected.width and page.height == expected.height)
        Swag.require(page.metadata.count == (index == 3 ? 1_u64 : 0_u64))
        let same = page.convertedTo(expected.pixelFormat)
        Swag.require(Slice.equals(same.pixels.toSlice(), expected.pixels.toSlice()))
    }
}

// A file without pages is refused when it ends.
#test
{
    let path = makeTempTiffPath()
    defer catch File.delete(path)
    var writer = expect Tiff.PageWriter.create(path)
    var outcome: Swag.Error
    discard catch writer.end() into outcome
    Swag.require(outcome.value() is InvalidFormatError)
}
