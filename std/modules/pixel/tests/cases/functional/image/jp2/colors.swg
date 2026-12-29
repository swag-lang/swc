#global #[Swag.StrictSafety]
#global private

using Core, Core.Errors

// The channels hold a ramp with a different offset each. OpenJPEG coded them without loss.
const Rgba        = "/0//UQAyAAAAAAAIAAAACAAAAAAAAAAAAAAACAAAAAgAAAAAAAAAAAAEBwEBBwEBBwEBBwEB/1IADAAAAAEAAAQEAAH/XAAEQED/kAAKAAAAAAEOAAH/k8+0+BDbrd49M/N/CHJEIp2rBhHvdMu3A8zCatc2WUgJHYxUpRvajaMyb91LUIx9D/aFvveqV9Ltnw6s2T4xOIm/z7T0EgQFl5xiXcpRoDADxdLo0a/iujO/i9kQJ44xfrs4qJhjod2xKaW9mH56bLfa7g6GwkLR7ssql5UkTiJujc+08Bm1WCdRJxEYexiK63TqyiqyU4E991eVjFWEbB9aapBNvPoDBMNNID4a6r+GDmqxYm3z/K3micROInETgc+09ASe6VN8xS3DZDGlfEyXe2fCO469KSnQcLpXj4fdIINWwRxHTPgBhs4m7hSifYlLtxZAZqz6FTVVVVlG11//2Q=="
const Cmyk        = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAAAtanAyaAAAABZpaGRyAAAACAAAAAgABAcHAAAAAAAPY29scgEAAAAAAAwAAAFianAyY/9P/1EAMgAAAAAACAAAAAgAAAAAAAAAAAAAAAgAAAAIAAAAAAAAAAAABAcBAQcBAQcBAQcBAf9SAAwAAAABAAAEBAAB/1wABEBA/5AACgAAAAABDgAB/5PPtPgQ263ePTPzfwhyRCKdqwYR73TLtwPMwmrXNllICR2MVKUb2o2jMm/dS1CMfQ/2hb73qlfS7Z8OrNk+MTiJv8+09BIEBZecYl3KUaAwA8XS6NGv4rozv4vZECeOMX67OKiYY6HdsSmlvZh+emy32u4OhsJC0e7LKpeVJE4ibo3PtPAZtVgnUScRGHsYiut06soqslOBPfdXlYxVhGwfWmqQTbz6AwTDTSA+Guq/hg5qsWJt8/yt5onETiJxE4HPtPQEnulTfMUtw2QxpXxMl3tnwjuOvSkp0HC6V4+H3SCDVsEcR0z4AYbOJu4Uon2JS7cWQGas+hU1VVVZRtdf/9k="
const Lab         = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAAAtanAyaAAAABZpaGRyAAAACAAAAAgAAwcHAAAAAAAPY29scgEAAAAAAA4AAAEfanAyY/9P/1EALwAAAAAACAAAAAgAAAAAAAAAAAAAAAgAAAAIAAAAAAAAAAAAAwcBAQcBAQcBAf9SAAwAAAABAAAEBAAB/1wABEBA/5AACgAAAAAAzgAB/5PPtPgQ263ePTPzfwhyRCKdqwYR73TLtwPMwmrXNllICR2MVKUb2o2jMm/dS1CMfQ/2hb73qlfS7Z8OrNk+MTiJv8+09BIEBZecYl3KUaAwA8XS6NGv4rozv4vZECeOMX67OKiYY6HdsSmlvZh+emy32u4OhsJC0e7LKpeVJE4ibo3PtPAZtVgnUScRGHsYiut06soqslOBPfdXlYxVhGwfWmqQTbz6AwTDTSA+Guq/hg5qsWJt8/yt5onETiJxE4H/2Q=="
const LabRanges   = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAABJanAyaAAAABZpaGRyAAAACAAAAAgAAwcHAAAAAAArY29scgEAAAAAAA4AAABkAAAAAAAAAP8AAACAAAAA/wAAAIAARDUwAAABH2pwMmP/T/9RAC8AAAAAAAgAAAAIAAAAAAAAAAAAAAAIAAAACAAAAAAAAAAAAAMHAQEHAQEHAQH/UgAMAAAAAQAABAQAAf9cAARAQP+QAAoAAAAAAM4AAf+Tz7T4ENut3j0z838IckQinasGEe90y7cDzMJq1zZZSAkdjFSlG9qNozJv3UtQjH0P9oW+96pX0u2fDqzZPjE4ib/PtPQSBAWXnGJdylGgMAPF0ujRr+K6M7+L2RAnjjF+uziomGOh3bEppb2Yfnpst9ruDobCQtHuyyqXlSROIm6Nz7TwGbVYJ1EnERh7GIrrdOrKKrJTgT33V5WMVYRsH1pqkE28+gMEw00gPhrqv4YOarFibfP8reaJxE4icROB/9k="
const ExtendedYcc = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAABJanAyaAAAABZpaGRyAAAACAAAAAgAAwcHAAAAAAAPY29scgEAAAAAABgAAAAcY2RlZgADAAAAAAADAAEAAAACAAIAAAABAAABH2pwMmP/T/9RAC8AAAAAAAgAAAAIAAAAAAAAAAAAAAAIAAAACAAAAAAAAAAAAAMHAQEHAQEHAQH/UgAMAAAAAQAABAQAAf9cAARAQP+QAAoAAAAAAM4AAf+Tz7T4ENut3j0z838IckQinasGEe90y7cDzMJq1zZZSAkdjFSlG9qNozJv3UtQjH0P9oW+96pX0u2fDqzZPjE4ib/PtPQSBAWXnGJdylGgMAPF0ujRr+K6M7+L2RAnjjF+uziomGOh3bEppb2Yfnpst9ruDobCQtHuyyqXlSROIm6Nz7TwGbVYJ1EnERh7GIrrdOrKKrJTgT33V5WMVYRsH1pqkE28+gMEw00gPhrqv4YOarFibfP8reaJxE4icROB/9k="

// Compares the first pixels of the top row.
func assertPixels(encoded: string, format: PixelFormat, expected: [..] const u8, tolerance: s32)
{
    let bytes = expect Base64.decode(encoded)
    let image = expect Image.decode("colors.jp2", bytes.toSlice())
    assertImage(image, 8, 8, format)

    let probe = expect Image.decode("colors.jp2", bytes.toSlice(), {decodePixels: false})
    Swag.require(probe.pixelFormat == format and probe.width == 8 and probe.height == 8)

    let row = image.pixels.toSlice()[7 * cast(u64, image.rowStride) to]
    for value, index in expected
    {
        Swag.require(Math.abs(cast(s32, row[index]) - cast(s32, value)) <= tolerance)
    }
}

// The fourth channel is opacity when nothing states its role.
#test
{
    assertPixels(Rgba, .RGBA8, [20, 57, 94, 131, 33, 70, 107, 144], 0)
}

#test
{
    assertPixels(Cmyk, .RGB8, [114, 96, 78, 97, 81, 64, 80, 66, 52], 0)
}

// The expected colors come from OpenJPEG, which converts them with Little CMS.
#test
{
    assertPixels(Lab, .RGB8, [0, 39, 24, 0, 45, 20, 0, 54, 14], 1)
    assertPixels(LabRanges, .RGB8, [0, 46, 69, 0, 50, 62, 0, 57, 55], 1)
}

// The channel definitions store the luma in the last component.
#test
{
    assertPixels(ExtendedYcc, .RGB8, [0, 195, 0, 0, 194, 5, 6, 194, 41], 1)
}
