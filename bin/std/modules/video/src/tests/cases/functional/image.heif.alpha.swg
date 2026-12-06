#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors, Pixel

const AlphaPicture      = "edited-hevc-alpha-monochrome.heic"
const AssociatedPicture = "edited-hevc-alpha-premultiplied.heic"
const InheritedPicture  = "edited-hevc-alpha-identity.heic"

func checkAlpha(name: string, mode: AlphaMode, turned: bool)
{
    let path  = videoFixturePath(name)
    let probe = expect Image.load(path, DecodeOptions{decodePixels: false})
    let image = expect Image.load(path)
    Swag.require(probe.pixelFormat == .RGBA8 and probe.alphaMode == mode and not probe.pixels.count)
    Swag.require(image.pixelFormat == .RGBA8 and image.alphaMode == mode)
    Swag.require(image.width == (turned ? 32 : 40) and image.height == (turned ? 40 : 32))
    Swag.require(image.width == probe.width and image.height == probe.height)

    for y in image.height
    {
        let start = cast(u64, image.height - 1 - y) * cast(u64, image.rowStride)
        for x in image.width
        {
            let originalX = turned ? 39 - y : x
            let originalY = turned ? x : y
            let alpha     = image.pixels[start + cast(u64, 4 * x + 3)]
            Swag.require(alpha == originalX * 3 + originalY * 4)
        }
    }
}

#test
{
    Heif.registerImageDecoder()
    checkAlpha(AlphaPicture, .Straight, false)
    checkAlpha(AssociatedPicture, .Premultiplied, true)
    checkAlpha(InheritedPicture, .Straight, true)
}

#test
{
    Heif.registerImageDecoder()
    let path     = videoFixturePath(AlphaPicture)
    let geometry = DecodeOptions{decodePixels: false}
    var data     = expect File.readAllBytes(path)
    var rejected: Swag.Error
    let image    = expect Image.decode(path, data.toSlice())

    // The alpha reference runs from auxiliary item 2 to primary item 1.
    const Auxiliary = 0x9F_u64
    Swag.require(data[Auxiliary + 1] == 2 and data[Auxiliary + 5] == 1)
    data[Auxiliary - 4] = 'f'     // Unknown reference type, yielding the same image without alpha.
    let opaque = expect Image.decode(path, data.toSlice())
    Swag.require(opaque.pixelFormat == .RGB8)
    for index in cast(u64, image.width * image.height)
    {
        Swag.require(Slice.equals(image.pixels.toSlice()[4 * index until 4 * index + 3],
                                  opaque.pixels.toSlice()[3 * index until 3 * index + 3]))
    }

    data[Auxiliary - 4] = 'a'
    discard catch Image.decode(path, data.toSlice(), DecodeOptions{maxDecodedBytes: 40 * 32 * 3}) into rejected
    Swag.require(rejected.value() is UnsupportedFormatError)

    // Select the auxiliary as primary and change its existing reference to target itself.
    const Primary = 0x52_u64
    Swag.require(data[Primary] == 1)
    data[Primary]       = 2
    data[Auxiliary + 5] = 2
    discard catch Image.decode(path, data.toSlice(), geometry) into rejected
    Swag.require(rejected.value() is InvalidFormatError)

    let associated = videoFixturePath(AssociatedPicture)
    var prem       = expect File.readAllBytes(associated)
    const Premultiplication = 0xAD_u64
    Swag.require(prem[Premultiplication + 5] == 2)
    prem[Premultiplication + 5] = 1
    discard catch Image.decode(associated, prem.toSlice(), geometry) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
}

#test
{
    Heif.registerImageDecoder()
    let path  = videoFixturePath("edited-hevc-alpha-grid.heic")
    let probe = expect Image.load(path, DecodeOptions{decodePixels: false})
    let image = expect Image.load(path)
    Swag.require(probe.pixelFormat == .RGBA8 and probe.width == 77 and probe.height == 29)
    Swag.require(image.width == probe.width and image.height == probe.height and image.pixelFormat == .RGBA8)
    for y in image.height
    {
        let start = cast(u64, image.height - 1 - y) * cast(u64, image.rowStride)
        for x in image.width
        {
            let alpha    = image.pixels[start + cast(u64, 4 * x + 3)]
            let expected = x < 40 ? 3 * x + 4 * y : 255 - 3 * (x - 40) - 4 * y
            Swag.require(alpha == expected)
        }
    }
}
