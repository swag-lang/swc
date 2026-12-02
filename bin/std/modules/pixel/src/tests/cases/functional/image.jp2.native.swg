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

#test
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

// A two-layer, tiled 9/7 codestream with a nonzero canvas origin and an ICT.
#test
{
    const Encoded = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAAAtanAyaAAAABZpaGRyAAAADQAAABEAAwcHAAAAAAAPY29scgEAAAAAABAAAAK9anAyY/9P/1EALwAAAAAAFAAAABIAAAADAAAABQAAAAkAAAAHAAAAAQAAAAMAAwcBAQcBAQcBAf9SAA4BAgACAQEAAAAAIjP/XAALQkgkV9NX01di/2QAJQABQ3JlYXRlZCBieSBPcGVuSlBFRyB2ZXJzaW9uIDIuNS40/5AACgAAAAAARAAB/5POCAgrgICAgICAgICAgIDOCAXpgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgID/kAAKAAEAAABEAAH/k4CAgICAgICAxwQI/oCAgICAgICAgMcEAgqAgICAgICAgICAgICAgICAgICAgICAgICAgICAgP+QAAoAAgAAAEAAAf+TwfSCAAQPoBwQBn/B9IIACF+AwfSCAAR/gMPpBARPoBwIAcH0ggAHI6AOBAGAwPmAgAL/kAAKAAMAAABCAAH/k4CAxhgKe12AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgID/kAAKAAQAAABUAAH/k4DMMBQYuoDODA4+J4CAyMABda6AgICAzDAM/oWAgICAgMwgDLyAgICAgM4IBDiAgICAgICAgICAgICAgICAgICAgICAgID/kAAKAAUAAAA/AAH/k8fAHBwQBHEuBEjwIBzD4A4IgAsDOwgzvhBAKoCAw+kEBz+AgMD5gQAAf4DA+YEACH//kAAKAAYAAAA/AAH/k8HBAAIagMHBAAjagMEQCCiAofYBAAVnwfSCAARzoPpAgAPB9IEAB6D6QIAAwHxgQAb/kAAKAAcAAAA/AAH/k8GECEv0EKqAwPmBgANyV8OCAAKcgMOCAAxN/SBgfMCADQa/wRALUoDDgoHzAQL0CYD/kAAKAAgAAAAhAAH/k8D5gIAIgMD5gQAEf4DA+YCAB4D/2Q=="
    const Expected = "capycqtxdbBterZqg7Rvir51kkJ4nUV6oEl6pk98qFR9rVl/vlt8x1x9TGR3T2WSaXeDgH6KgH6KgH6LgH6LgH+FgIB/gIB+cnyLkGeLwEmM9DKN/yaM/y+E9EV/rHWGd5iNTGZ2gIpNgIpNgItIgItKgIVmgH+DgH6JjKFMratK2K9H3pdD33VF/05k/y59qS5fVzVBUF1sgJQbgJQbgJYRgJUVgIpNgH+GgHyTrssUzvUO7f8Iw/8CoNoK5YNQ/yuHrABERQABVVJbgIF8gIF8gIF8gIF8gIB+gICAgICBuMZmwtldze9YxvZmwu585r+f/4q3yGuTlV5wUk5UgG3jgG3jgGvsgGzpgHaygIF6gIRutLO8rKq2qqi2y8jV6+nz6O3w3uvn5O7q6u/uUj67gHHNgHHNgHDUgHDRgHmmgIF8gINykY+em5irrKi/u7bLysbX1d7i3vPr6fjy7/f1ur6ogHmmgHmmgHiqgHiogHyTgIB+gIF5dHR0kZGRtLS0rq6uqKioxsbG5eXl5+fn4uLisbSiLy8vMzMzQUFBVVVVbm5ugoKCiIiIgICAgICAgICAfHx6fX18lpWdsq/AwL3OxsPTuKmSKysrLy8vPDw8UFBQa2trg4ODiYmJgICAgICAgICAfHx8fn59lJSWrayxubi+vr3CsqKDGBgYHBwcKSkpPT09YmJihISEjIyMgICAgICAgICAfn6Bf36BiY13lZxvm6N0naR5r5l1BgYGCgoKFRUVKioqWVlZhYWFj4+PgICAgICAgICAgH+HgH+Ff4ZZfo0tfY0qfYswrJFlAgICBgYGEBAQJSUlV1dXhYWFkJCQgICAgICAgICAgX+IgH+FfYVSeIoedogZdYYgpolc"
    let bytes = expect Base64.decode(Encoded)
    let oracle = expect Base64.decode(Expected)
    let image = expect Image.decode("tiled.jp2", bytes.toSlice())
    Swag.require(image.width == 17 and image.height == 13 and image.pixelFormat == .RGB8)
    Swag.require(image.pixels.count == oracle.count)
    for index in oracle.count
    {
        let difference = cast(s32, image.pixels[index]) - cast(s32, oracle[index])
        Swag.require(Math.abs(difference) <= 1)
    }
}

#test
{
    let path = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("pixel-jpeg2000-preview-%.jp2", Guid128.random()))
    defer discard catch File.delete(path)
    let bytes = expect Base64.decode(Jp2Rgb8)
    discard expect File.writeAllBytes(path, bytes.toSlice())
    let preview = expect Jp2.loadPreview(path, 12, {maxPixels: 20})
    Swag.require(preview.width == 10 and preview.height == 2 and preview.pixelFormat == .RGB8)
    Swag.require(preview.pixels.count == 60)
    let probe = expect Jp2.loadPreview(path, 12, {decodePixels: false})
    Swag.require(probe.width == 10 and probe.height == 2 and probe.pixels.isEmpty())
    var error: Swag.Error
    discard catch Jp2.loadPreview(path, 19) as error
    Swag.require(error.value() is UnsupportedFormatError)
}
