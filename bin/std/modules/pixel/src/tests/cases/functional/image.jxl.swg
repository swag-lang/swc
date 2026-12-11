#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func checkIntegerFixture(name: string, width, height, depth, channels: u32, format: PixelFormat)
{
    let image = expect Image.load(getTestFixturePath(name))
    Swag.require(image.width == width and image.height == height and image.pixelFormat == format)
    let raster  = cast([*] const u16, image.pixels.storage())
    let maximum = (1_u32 << depth) - 1
    for y in height
    {
        for x in width
        {
            for c in channels
            {
                let stored = (737 * x * x + 9979 * y + 11 * x * y + 1717 * c + 3921 * c * c) & maximum
                let sample = (stored * 65535 + (maximum >> 1)) / maximum
                let index  = ((height - 1 - y) * width + x) * channels + c
                Swag.require(raster[index] == sample)
            }
        }
    }
}

#test
{
    checkIntegerFixture("libjxl-rgb12.jxl", 19, 7, 12, 3, .RGB16)
    checkIntegerFixture("libjxl-gray-alpha10.jxl", 41, 13, 10, 2, .GrayAlpha16)
    checkIntegerFixture("libjxl-rgba16.jxl", 17, 9, 16, 4, .RGBA16)
}

#test
{
    let image = expect Image.load(getTestFixturePath("libjxl-tiled-palette.jxl"))
    Swag.require(image.width == 521 and image.height == 13 and image.pixelFormat == .RGB8)
    for y in 13_u32
    {
        for x in 521_u32
        {
            let shade = ((x / 3) ^ (y * 9 + x / 37)) & 15
            let index = ((12 - y) * 521 + x) * 3
            Swag.require(image.pixels[index] == shade * 17)
            Swag.require(image.pixels[index + 1] == (shade * 47 + 18) & 255)
            Swag.require(image.pixels[index + 2] == (shade * 59 + 3) & 255)
        }
    }
}

#test
{
    Swag.require(Image.canLoad("memory.JXL") and Image.canSave("memory.JXL"))
    for format in [PixelFormat.Gray8, .GrayAlpha8, .RGB8, .RGBA8, .Gray16, .GrayAlpha16, .RGB16, .RGBA16]
    {
        var image = Image.create(267, 261, format)
        for index in image.pixels.count
        {
            image.pixels[index] = (index / 47) % 7 ? cast(u8, 151 + index % 67) : 0_u8
        }

        let packet = expect image.encodeToBytes("memory.JXL")
        let pixels = expect Image.decode("memory.JXL", packet.toSlice())
        Swag.require(pixels.width == 267 and pixels.height == 261 and pixels.pixelFormat == format)
        Swag.require(Slice.equals(pixels.pixels.toSlice(), image.pixels.toSlice()))
    }
}

func appendWord(out: *Array!{u8}, value: u32)
{
    let word = Math.nativeToBigEndian(value)
    out.add(Swag.makeSlice(cast([*] const u8, ref word), 4))
}

func appendPart(out: *Array!{u8}, part: [..] const u8, index: u32)
{
    appendWord(out, cast(u32, part.count) + 12)
    out.add("jxlp")
    appendWord(out, index)
    out.add(part)
}

const TestExif: [14] u8 = [0x49, 0x49, 42, 0, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0]

func createMetadataContainer(packet: [..] const u8)->{bytes: Array!{u8}, secondPartStart: u64}
{
    const Header: [32] u8 = [0, 0, 0, 12, 0x4A, 0x58, 0x4C, 0x20, 13, 10, 0x87, 10,
                             0, 0, 0, 20, 0x66, 0x74, 0x79, 0x70, 0x6A, 0x78, 0x6C, 0x20,
                             0, 0, 0, 0, 0x6A, 0x78, 0x6C, 0x20]
    var container: Array!{u8}
    container.add(Header)
    appendWord(ref container, 26)
    container.add("Exif")
    appendWord(ref container, 0)
    container.add(TestExif)
    appendPart(ref container, packet[until 7], 0)
    let secondPartStart = container.count
    appendPart(ref container, packet[7 to], 0x8000_0001)
    return {container, secondPartStart}
}

#test
{
    var image = Image.create(3, 5, .RGBA8)
    image.fill(Color.fromArgb(107, 41, 53, 67))
    let packet = expect image.encodeToBytes("image.jxl")
    let {bytes: container} = createMetadataContainer(packet.toSlice())

    let picture = expect Image.decode("image.jxl", container.toSlice())
    Swag.require(Slice.equals(picture.pixels.toSlice(), image.pixels.toSlice()))
    Swag.require(picture.metadata.count == 1 and picture.metadata[0].isTag("Exif"))
    Swag.require(Slice.equals(picture.metadata[0].value.toSlice(), TestExif))
}

#test
{
    var image  = Image.create(3, 5, .RGBA8)
    let packet = expect image.encodeToBytes("image.jxl")
    let {bytes: container} = createMetadataContainer(packet.toSlice())
    let info   = expect Image.decode("image.jxl", container.toSlice(), {decodePixels: false, decodeMetadata: false})
    Swag.require(info.width == 3 and info.height == 5 and not info.pixels.count and not info.metadata.count)
}

#test
{
    var image   = Image.create(3, 5, .RGBA8)
    let packet  = expect image.encodeToBytes("image.jxl")
    let {bytes: container} = createMetadataContainer(packet.toSlice())
    var reader  = expect ImageReader.decode("image.jxl", container.toSlice())
    let indexed = expect reader.read(0)
    Swag.require(reader.info.frames.count == 1 and Slice.equals(indexed.pixels.toSlice(), image.pixels.toSlice()))
}

#test
{
    var image     = Image.create(3, 5, .RGBA8)
    let packet    = expect image.encodeToBytes("image.jxl")
    var container = createMetadataContainer(packet.toSlice())
    var error: Swag.Error
    discard catch Image.decode("image.jxl", container.bytes.toSlice(), {maxPixels: 14}) into error
    Swag.require(error.value() is UnsupportedFormatError)
    discard catch Image.decode("image.jxl", container.bytes.toSlice(), {maxDecodedBytes: 59}) into error
    Swag.require(error.value() is UnsupportedFormatError)
    container.bytes[container.secondPartStart + 11] = 2
    discard catch Image.decode("image.jxl", container.bytes.toSlice()) into error
    Swag.require(error.value() is InvalidFormatError)
    discard catch Image.decode("image.jxl", packet.toSlice()[until packet.count - 1]) into error
    Swag.require(error.value() is InvalidFormatError)
}

#test
{
    var image  = Image.create(3, 5, .RGBA8)
    let packet = expect image.encodeToBytes("image.jxl")
    let info   = expect Image.decode("image.jxl", packet.toSlice(), {decodePixels: false, decodeMetadata: false})
    Swag.require(info.width == 3 and info.height == 5 and not info.pixels.count)
}

#test
{
    const Width  = 513_u32
    const Height = 97_u32
    var image = Image.create(Width, Height, .RGB8)
    for y in Height
    {
        for x in Width
        {
            let index = (y * Width + x) * 3
            let shade = (x ^ (3 * y)) % 257
            image.pixels[index]     = cast(u8, shade & 255)
            image.pixels[index + 1] = cast(u8, (47 * shade + 18) & 255)
            image.pixels[index + 2] = cast(u8, ((59 * shade + 3) ^ (shade >> 8)) & 255)
        }
    }

    let packet = expect image.encodeToBytes("palette.jxl")
    Swag.require(packet.count < Width * Height)
    let decoded = expect Image.decode("palette.jxl", packet.toSlice())
    Swag.require(Slice.equals(image.pixels.toSlice(), decoded.pixels.toSlice()))
}

#test
{
    const Exif:  [14] u8 = [0x49, 0x49, 42, 0, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    const Gamma: [4] u8  = [0, 0, 0xD6, 0xD8]
    var image = Image.create(11, 9, .RGB8)
    image.fill(Color.fromRgb(35, 101, 173))
    var exif: ImageMetadata
    exif.tag = "EXIF"
    exif.value.add(Exif)
    image.metadata.add(#move exif)
    var transfer: ImageMetadata
    transfer.tag = "gAMA"
    transfer.value.add(Gamma)
    image.metadata.add(#move transfer)

    let packet  = expect image.encodeToBytes("metadata.jxl")
    let decoded = expect Image.decode("metadata.jxl", packet.toSlice())
    Swag.require(Slice.equals(image.pixels.toSlice(), decoded.pixels.toSlice()))
    Swag.require(decoded.metadata.count == 2)
    for ref record in decoded.metadata
    {
        if record.isTag("Exif")
        {
            Swag.require(Slice.equals(record.value.toSlice(), Exif))
        }
        else
        {
            Swag.require(record.isTag("gAMA") and Slice.equals(record.value.toSlice(), Gamma))
        }
    }
}

#test
{
    let path   = getTestFixturePath("libjxl-rgba12-orientation6.jxl")
    let header = expect Image.load(path, {decodeMetadata: false, decodePixels: false})
    Swag.require(header.width == 5 and header.height == 7 and not header.pixels.count)
    let picture = expect Image.load(path)
    Swag.require(picture.width == 5 and picture.height == 7 and picture.pixelFormat == .RGBA16)
    let pixels = cast([*] const u16, picture.pixels.storage())
    for y in 7_u32
    {
        for x in 5_u32
        {
            let sx = y
            let sy = 4 - x
            for c in 4_u32
            {
                let value = (737 * sx * sx + 9979 * sy + 11 * sx * sy + 1717 * c + 3921 * c * c) & 4095
                Swag.require(pixels[((6 - y) * 5 + x) * 4 + c] == (value * 65535 + 2047) / 4095)
            }
        }
    }
}

#test
{
    const ExifOrientation: [26] u8 = [0x49, 0x49, 42, 0, 8, 0, 0, 0, 1, 0,
                                      0x12, 1, 3, 0, 1, 0, 0, 0, 6, 0, 0, 0, 0, 0, 0, 0]
    var image = Image.create(7, 5, .RGB8)
    for i in image.pixels.count
    {
        image.pixels[i] = cast(u8, (21 + i * 19) & 255)
    }

    var orientation: ImageMetadata
    orientation.signature = 1
    orientation.tag       = "Exif"
    orientation.value.add(ExifOrientation)
    image.metadata.add(#move orientation)
    Swag.require(Exif.orientationOf(image.metadata.toSlice()) == 6)

    let packet  = expect image.encodeToBytes("upright.jxl")
    let actual  = expect Image.decode("upright.jxl", packet.toSlice())
    let upright = image.oriented(6)
    Swag.require(actual.width == 5 and actual.height == 7)
    Swag.require(Slice.equals(actual.pixels.toSlice(), upright.pixels.toSlice()))
    Swag.require(actual.metadata.count == 1 and Exif.orientationOf(actual.metadata.toSlice()) == 1)
}

#test
{
    let path    = getTestFixturePath("libjxl-rgb8-icc.jxl")
    let profile = expect File.readAllBytes(getTestFixturePath("libjxl-rgb8-icc.icc"))
    let image   = expect Image.load(path)
    Swag.require(image.width == 37 and image.height == 23 and image.pixelFormat == .RGB8)
    Swag.require(image.metadata.count == 1 and image.metadata[0].isTag("ICC"))
    Swag.require(Slice.equals(image.metadata[0].value.toSlice(), profile.toSlice()))
    for y in 23_u32
    {
        for x in 37_u32
        {
            for c in 3_u32
            {
                let expected = cast(u8, (27 * x + 31 * y + c * (19 + x)) & 255)
                Swag.require(image.pixels[((22 - y) * 37 + x) * 3 + c] == expected)
            }
        }
    }

    let packet   = expect image.encodeToBytes("profile.jxl")
    let restored = expect Image.decode("profile.jxl", packet.toSlice())
    Swag.require(restored.metadata.count == 1 and restored.metadata[0].isTag("ICC"))
    Swag.require(Slice.equals(restored.metadata[0].value.toSlice(), profile.toSlice()))
    Swag.require(Slice.equals(restored.pixels.toSlice(), image.pixels.toSlice()))

    let header = expect Image.load(path, {decodePixels: false})
    Swag.require(header.width == 37 and header.height == 23 and not header.pixels.count)
    Swag.require(header.metadata.count == 1 and header.metadata[0].isTag("ICC"))
    let withoutMetadata = expect Image.load(path, {decodeMetadata: false})
    Swag.require(not withoutMetadata.metadata.count)
    Swag.require(Slice.equals(withoutMetadata.pixels.toSlice(), image.pixels.toSlice()))
}

#test
{
    let image = expect Image.load(getTestFixturePath("libjxl-indexed-rct.jxl"))
    Swag.require(image.width == 513 and image.height == 87 and image.pixelFormat == .RGB8)
    Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == 0x2B358607_u32)
}

#test
{
    const Width  = 263_u32
    const Height = 97_u32
    let image = expect Image.load(getTestFixturePath("libjxl-rgb8-literal-runs.jxl"))
    Swag.require(image.width == Width and image.height == Height and image.pixelFormat == .RGB8)
    for y in Height
    {
        for x in Width
        {
            let index = ((Height - 1 - y) * Width + x) * 3
            let base  = cast(u32, x + 17 * (y / 4)) & 255
            Swag.require(image.pixels[index] == base)
            Swag.require(image.pixels[index + 1] == (base + 3 * y) & 255)
            Swag.require(image.pixels[index + 2] == (base + 1280 - 5 * y) & 255)
        }
    }
}

#test
{
    let rgb8 = expect Image.load(getTestFixturePath("libjxl-squeeze-rgb23.jxl"))
    Swag.require(rgb8.width == 23 and rgb8.height == 13 and rgb8.pixelFormat == .RGB8)
    Swag.require(Hash.Crc32.compute(rgb8.pixels.toSlice()) == 0x3325A8FD_u32)
    let grayalpha8 = expect Image.load(getTestFixturePath("libjxl-squeeze-gray-alpha.jxl"))
    Swag.require(grayalpha8.width == 37 and grayalpha8.height == 71 and grayalpha8.pixelFormat == .GrayAlpha8)
    Swag.require(Hash.Crc32.compute(grayalpha8.pixels.toSlice()) == 0xF26A6F5C_u32)
}

#test
{
    for name in ["libjxl-spatial-e2.jxl", "libjxl-spatial-e3.jxl"]
    {
        let image = expect Image.load(getTestFixturePath(name))
        Swag.require(image.width == 71 and image.height == 67 and image.pixelFormat == .RGB8)
        Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == 0x94958E95_u32)
    }
}

#test
{
    let image = expect Image.load(getTestFixturePath("libjxl-predicted-palette.jxl"))
    Swag.require(image.width == 23 and image.height == 13 and image.pixelFormat == .RGB8)
    Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == 0xC0029433_u32)
}
