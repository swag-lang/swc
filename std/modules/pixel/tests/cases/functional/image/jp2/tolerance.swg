#global #[Swag.StrictSafety]
#global private

using Core, Core.Errors

// Streams that depart from the standard as existing encoders and damaged files do. OpenJPEG coded their
// samples, and the headers were written again around them.

func assertRamp(encoded: string)
{
    let bytes = expect Base64.decode(encoded)
    let image = expect Image.decode("ramp.j2k", bytes.toSlice())
    assertImage(image, 8, 8, .Gray8)
    for y in 8_u64
    {
        for x in 8_u64
        {
            Swag.require(image.pixels[(7 - y) * 8 + x] == (x * 13 + y * 29) % 200 + 20)
        }
    }
}

const Reset          = "/0//UQApAAAAAAAIAAAACAAAAAAAAAAAAAAACAAAAAgAAAAAAAAAAAABBwEB/1IADAAAAAIAAAQEAAH/XAAEQED/kAAKAAAAAABSAAH/k87ZABDbrd49M/N/CHJEIp2rBhHvdMu3A8zCatc2WUgJHYxUpRvajaMyb91LUIx9D/aFvveq/SMAV9Ltnw6s2T4xOIm//9k="
const Trailing       = "/0//UQApAAAAAAAIAAAACAAAAAAAAAAAAAAACAAAAAgAAAAAAAAAAAABBwEB/1IADAAAAAEAAAQEAAH/XAAEQED/kAAKAAAAAABWAAH/k8+0+BDbrd49M/N/CHJEIp2rBhHvdMu3A8zCatc2WUgJHYxUpRvajaMyb91LUIx9D/aFvveqV9Ltnw6s2T4xOIm/VVVVVVVVVf/Z"
const NoEmptyPackets = "/0//UQApAAAAAAAIAAAACAAAAAAAAAAAAAAACAAAAAgAAAAAAAAAAAABBwEB/1IADAAAAAMAAAQEAAH/XAAEQED/kAAKAAAAAABPAAH/k8+0+BDbrd49M/N/CHJEIp2rBhHvdMu3A8zCatc2WUgJHYxUpRvajaMyb91LUIx9D/aFvveqV9Ltnw6s2T4xOIm//9k="
const Repeated       = "/0//UQApAAAAAAAIAAAACAAAAAAAAAAAAAAACAAAAAgAAAAAAAAAAAABBwEB/1IADAAAAAEAAAQEAAH/XAAEQED/kAAKAAAAAABPAAL/k8+0+BDbrd49M/N/CHJEIp2rBhHvdMu3A8zCatc2WUgJHYxUpRvajaMyb91LUIx9D/aFvveqV9Ltnw6s2T4xOIm//5AACgAAAAAAIgEC/1IADAAAAAEAAAQEAAH/XAAEQED/k//Z"
const GrayTransform  = "/0//UQApAAAAAAAIAAAACAAAAAAAAAAAAAAACAAAAAgAAAAAAAAAAAABBwEB/1IADAAAAAEBAAQEAAH/XAAEQED/kAAKAAAAAABPAAH/k8+0+BDbrd49M/N/CHJEIp2rBhHvdMu3A8zCatc2WUgJHYxUpRvajaMyb91LUIx9D/aFvveqV9Ltnw6s2T4xOIm//9k="
const NoEnd          = "/0//UQApAAAAAAAIAAAACAAAAAAAAAAAAAAACAAAAAgAAAAAAAAAAAABBwEB/1IADAAAAAEAAAQEAAH/XAAEQED/kAAKAAAAAABPAAH/k8+0+BDbrd49M/N/CHJEIp2rBhHvdMu3A8zCatc2WUgJHYxUpRvajaMyb91LUIx9D/aFvveqV9Ltnw6s2T4xOIm/AAAA"

// The width of the length field starts again at three bits in the second layer.
#test
{
    assertRamp(Reset)
}

// Padding follows the packets of the tile part, or the last tile part without an end marker.
#test
{
    assertRamp(Trailing)
    assertRamp(NoEnd)
}

// The packets of the last two layers are empty and missing.
#test
{
    assertRamp(NoEmptyPackets)
}

// The second tile part repeats the coding parameters.
#test
{
    assertRamp(Repeated)
}

// A color transform cannot apply to a single component.
#test
{
    assertRamp(GrayTransform)
}

const ShallowPalette   = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAABxanAyaAAAABZpaGRyAAAACAAAAAgAAQEHAAAAAAAPY29scgEAAAAAABAAAAAWaWhkcgAAAAgAAAAIAAMHBwAAAAAAGnBjbHIABAMBAQF/ECD6uI8DAgFYScwAAAAUY21hcAAAAQAAAAEBAAABAgAAAG9qcDJj/0//UQApAAAAAAAIAAAACAAAAAAAAAAAAAAACAAAAAgAAAAAAAAAAAABAQEB/1IADAAAAAEAAAQEAAH/XAAEQBD/kAAKAAAAAAAkAAH/k91QEeajf9GaeaUhg45KfWtYwzrUYYf/2Q=="
const OuterMappings    = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAABHanAyaAAAABZpaGRyAAAACAAAAAgAAQEHAAAAAAAPY29scgEAAAAAABAAAAAacGNscgAEAwcHB38QIPq4jwMCAVhJzAAAABRjbWFwAAABAAAAAQAAAAEAAAAA02pwMmP/T/9RACkAAAAAAAgAAAAIAAAAAAAAAAAAAAAIAAAACAAAAAAAAAAAAAEBAQH/UgAMAAAAAQAABAQAAf9cAARAEP+QAAoAAAAAACQAAf+T3VAR5qN/0Zp5pSGDjkp9a1jDOtRhh//Z"
const DamagedTrailer   = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAABbanAyaAAAABZpaGRyAAAACAAAAAgAAQEHAAAAAAAPY29scgEAAAAAABAAAAAacGNscgAEAwcHB38QIPq4jwMCAVhJzAAAABRjbWFwAAABAAAAAQEAAAECAAAAb2pwMmP/T/9RACkAAAAAAAgAAAAIAAAAAAAAAAAAAAAIAAAACAAAAAAAAAAAAAEBAQH/UgAMAAAAAQAABAQAAf9cAARAEP+QAAoAAAAAACQAAf+T3VAR5qN/0Zp5pSGDjkp9a1jDOtRhh//ZDQoNCmp1bmtqdW5r"
const MissingAlphaRole = "AAAADGpQICANCocKAAAAFGZ0eXBqcDIgAAAAAGpwMiAAAABJanAyaAAAABZpaGRyAAAACAAAAAgABAcHAAAAAAAPY29scgEAAAAAABAAAAAcY2RlZgADAAAAAAABAAEAAAACAAIAAAADAAABYmpwMmP/T/9RADIAAAAAAAgAAAAIAAAAAAAAAAAAAAAIAAAACAAAAAAAAAAAAAQHAQEHAQEHAQEHAQH/UgAMAAAAAQAABAQAAf9cAARAQP+QAAoAAAAAAQ4AAf+Tz7T4ENut3j0z838IckQinasGEe90y7cDzMJq1zZZSAkdjFSlG9qNozJv3UtQjH0P9oW+96pX0u2fDqzZPjE4ib/PtPQSBAWXnGJdylGgMAPF0ujRr+K6M7+L2RAnjjF+uziomGOh3bEppb2Yfnpst9ruDobCQtHuyyqXlSROIm6Nz7TwGbVYJ1EnERh7GIrrdOrKKrJTgT33V5WMVYRsH1pqkE28+gMEw00gPhrqv4YOarFibfP8reaJxE4icROBz7T0BJ7pU3zFLcNkMaV8TJd7Z8I7jr0pKdBwulePh90gg1bBHEdM+AGGzibuFKJ9iUu3FkBmrPoVNVVVWUbXX//Z"

func assertIndexed(encoded: string)
{
    const Colors: [4] Math.Vector3 = [{127, 16, 32}, {250, 184, 143}, {3, 2, 1}, {88, 73, 204}]
    let bytes = expect Base64.decode(encoded)
    let image = expect Image.decode("indexed.jp2", bytes.toSlice())
    assertImage(image, 8, 8, .RGB8)
    for y in 8_u64
    {
        for x in 8_u64
        {
            let pixel = image.pixels.toSlice()[((7 - y) * 8 + x) * 3 until image.pixels.count]
            let color = Colors[(x + y) % 4]
            Swag.require(pixel[0] == cast(u8, color.x))
            Swag.require(pixel[1] == cast(u8, color.y))
            Swag.require(pixel[2] == cast(u8, color.z))
        }
    }
}

// The palette declares the depth of its indices, and a second image header follows the first one.
#test
{
    assertIndexed(ShallowPalette)
}

// The component mappings are outside of the header and name the first column only. The codestream
// box announces more bytes than the file holds.
#test
{
    assertIndexed(OuterMappings)
}

// The box after the codestream is damaged.
#test
{
    assertIndexed(DamagedTrailer)
}

// Three definitions leave the fourth channel without a role.
#test
{
    let bytes = expect Base64.decode(MissingAlphaRole)
    requireError(try Image.decode("undefined.jp2", bytes.toSlice()), UnsupportedFormatError)
}
