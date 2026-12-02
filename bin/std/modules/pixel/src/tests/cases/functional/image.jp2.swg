#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Errors

// Lossless fixtures generated from the color ramps used in the assertions.
const Jp2Rgb8 = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAAAtanAyaAAAABZpaGRyAAAAAwAAABMAAwcHAAAAAAAPY29scgEAAAAAABAAAAETanAyY/9P/1EALwAAAAAAEwAAAAMAAAAAAAAAAAAAABMAAAADAAAAAAAAAAAAAwcBAQcBAQcBAf9SAAwAAAABAAEEBAAB/1wAB0BASEhQ/2QAJQABQ3JlYXRlZCBieSBPcGVuSlBFRyB2ZXJzaW9uIDIuNS40/5AACgAAAAAAmAAB/5PfgKgH0o91SMZ8hdjnzutz07obpQM5C7TfgKgkOryx7Ib4PtRBamp+Y6EQuscBW7PfgLAi5TKtMVN7+V0mHh+6Svrk1gqMDJVXx9oHPwBYfaBALlmLHJR//38aa8faDT8AWPwBACPQthFUHxrgSzHwGMHcX8faCx9oJH4AgCFWtkIrFdNS8BaeM7//2Q=="
const Jp2Rgba8 = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAABPanAyaAAAABZpaGRyAAAAAwAAAAcABAcHAAAAAAAPY29scgEAAAAAABAAAAAiY2RlZgAEAAAAAAABAAEAAAACAAIAAAADAAMAAQAAAAAAv2pwMmP/T/9RADIAAAAAAAcAAAADAAAAAAAAAAAAAAAHAAAAAwAAAAAAAAAAAAQHAQEHAQEHAQEHAQH/UgAMAAAAAQABBAQAAf9cAAdAQEhIUP9kACUAAUNyZWF0ZWQgYnkgT3BlbkpQRUcgdmVyc2lvbiAyLjUuNP+QAAoAAAAAAEEAAf+T34BIB6r9ZefLQhOvz7QkB6t/EpKwzWg/z7QkF/8nSoYLYdDHz7QgE8V4RH8pOxiAgICA/9k="
const Jp2Gray16 = "/0//UQApAAAAAAAFAAAAAwAAAAAAAAAAAAAABQAAAAMAAAAAAAAAAAABDwEB/1IADAAAAAEAAQQEAAH/XAAHQICIiJD/ZAAlAAFDcmVhdGVkIGJ5IE9wZW5KUEVHIHZlcnNpb24gMi41LjT/kAAKAAAAAAAgAAH/k9/4kGgHzBmJi8vSNqpZ+s1tgP/Z"

#test
{
    Swag.require(Image.canLoad("photo.JP2") and Image.canLoad("raw.J2C"))
    var error: Swag.Error
    discard catch Image.decode("invalid.jp2", "invalid") as error
    Swag.require(error.value() is InvalidFormatError)
    let bytes = expect Base64.decode(Jp2Rgb8)
    discard catch Image.decode("limited.jp2", bytes.toSlice(), {maxInputBytes: 32}) as error
    Swag.require(error.value() is UnsupportedFormatError)
}

#test
{
    if Jp2.isAvailable()
    {
        let bytes = expect Base64.decode(Jp2Rgb8)
        let probe = expect Image.decode("geometry.jp2", bytes.toSlice(), {decodePixels: false})
        Swag.require(probe.width == 19 and probe.height == 3 and probe.pixelFormat == .RGB8)
        Swag.require(probe.pixels.count == 0)
        let image = expect Image.decode("photo.jp2", bytes.toSlice())
        for y in 3
        {
            for x in 19
            {
                let value = x * 13 + y * 19
                let at    = (2 - y) * 57 + x * 3
                Swag.require(image.pixels[at] == cast(u8, value & 255))
                Swag.require(image.pixels[at + 1] == cast(u8, (value + 43) & 255))
                Swag.require(image.pixels[at + 2] == cast(u8, (value + 79) & 255))
            }
        }

        var error: Swag.Error
        discard catch Image.decode("limited.jp2", bytes.toSlice(), {maxPixels: 56}) as error
        Swag.require(error.value() is UnsupportedFormatError)
        discard catch Image.decode("truncated.jp2", bytes.toSlice()[until 40]) as error
        Swag.require(error.value() is InvalidFormatError)
    }
}

#test
{
    if Jp2.isAvailable()
    {
        let rgbaBytes = expect Base64.decode(Jp2Rgba8)
        let rgba = expect Image.decode("photo.jp2", rgbaBytes.toSlice())
        Swag.require(rgba.pixelFormat == .RGBA8 and rgba.width == 7 and rgba.height == 3)
        Swag.require(rgba.pixels[0] == 38 and rgba.pixels[1] == 81 and rgba.pixels[2] == 117 and rgba.pixels[3] == 150)
        let grayBytes = expect Base64.decode(Jp2Gray16)
        let gray = expect Image.decode("raw.j2k", grayBytes.toSlice())
        Swag.require(gray.pixelFormat == .Gray16 and gray.width == 5 and gray.height == 3)
        let samples = cast(const [*] u16, gray.pixels.storage())
        Swag.require(samples[0] == 38 * 557 and samples[14] == 52 * 557)
    }
}
