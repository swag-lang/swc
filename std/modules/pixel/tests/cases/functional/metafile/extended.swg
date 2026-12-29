#global #[Swag.StrictSafety]
#global private

using Core

private const Red   = 0xFFFF0000_u32
private const Green = 0xFF00FF00_u32
private const Blue  = 0xFF0000FF_u32

// Two signed 16-bit coordinates.
private func pair(x, y: s16)->u32 => cast(u32, cast #bit(u16, x)) | (cast(u32, cast #bit(u16, y)) << 16)

private func writePicture(dual: bool, unknown = false, ended = true)->MetafileWriter
{
    var file = MetafileWriter.emf()
    file.startExtended(dual)
    file.extended(0x400A, 0xC000, [Red, 1, pair(0, 0), pair(48, 96)])
    if unknown
    {
        file.extended(0x4037, 0, [0, 0])
    }

    if ended
    {
        file.extended(0x4002, 0, [])
    }

    file.endComment()

    // The same place in blue for a reader without EMF+.
    file.longs(39, [1, 0, 0xFF0000, 0])
    file.longs(37, [1])
    file.longs(37, [0x80000008])
    file.longs(43, [0, 0, 48, 96])
    return file
}

// A dual file draws its EMF+ records when they are complete, and the others when they are not. Without the flag, only
// EMF+ records count.
#test
{
    var both  = writePicture(true)
    let whole = both.finish()
    Swag.require(whole.size == {96, 96} and not whole.omitted)
    const WholeMarks: [?] MetafileMark = [{20, 50, 0xFFFF0000}, {70, 50, 0}]
    requireMarks(ref whole, WholeMarks)

    var strange = writePicture(true, unknown: true)
    let other   = strange.finish()
    const OtherMarks: [?] MetafileMark = [{20, 50, 0xFF0000FF}]
    requireMarks(ref other, OtherMarks)

    var cut   = writePicture(true, ended: false)
    let short = cut.finish()
    const ShortMarks: [?] MetafileMark = [{20, 50, 0xFF0000FF}]
    requireMarks(ref short, ShortMarks)

    var only = writePicture(false, unknown: true)
    let lone = only.finish()
    const LoneMarks: [?] MetafileMark = [{20, 50, 0xFFFF0000}]
    requireMarks(ref lone, LoneMarks)
}

// The world transform, the clip and the saved states of EMF+ records.
#test
{
    var file = MetafileWriter.emf()
    file.startExtended()
    file.extended(0x4025, 0, [0])
    file.extended(0x4032, 0, [0, 0, floatBits(96), floatBits(48)])
    file.extended(0x402A, 0, [floatBits(2), 0, 0, floatBits(2), floatBits(10), floatBits(10)])
    file.extended(0x400A, 0xC000, [Red, 1, pair(0, 0), pair(20, 40)])
    file.extended(0x4026, 0, [0])
    file.extended(0x400A, 0xC000, [Green, 1, pair(60, 60), pair(20, 20)])
    file.extended(0x4002, 0, [])
    file.endComment()
    let picture = file.finish()
    Swag.require(not picture.omitted)
    const PictureMarks: [?] MetafileMark = [{5, 20, 0}, {12, 12, 0xFFFF0000}, {48, 40, 0xFFFF0000}, {30, 60, 0}, {70, 70, 0xFF00FF00}]
    requireMarks(ref picture, PictureMarks)
}

// A path with a curve, filled by a gradient, and a bitmap that an image record places.
#test
{
    var file = MetafileWriter.emf()
    file.startExtended()

    // A path object: version, count, flags for compressed points, points, and the kinds of the points.
    file.extended(0x4008, 0x0300, [0xDBC01002, 4, 0x4000, pair(0, 0), pair(96, 0), pair(96, 40), pair(0, 40), 0x81010100])

    // A linear gradient brush from red to blue across the picture.
    file.extended(0x4008, 0x0101, [0xDBC01002, 4, 0, 0, 0, 0, floatBits(96), floatBits(40), Red, Blue, Red, Blue])
    file.extended(0x4014, 0, [1])

    // A bitmap of two by one pixels, `PixelFormat32bppARGB`.
    file.extended(0x4008, 0x0502, [0xDBC01002, 1, 2, 1, 8, 0x0026200A, 0, Green, Red])
    file.extended(0x402B, 0, [])
    file.extended(0x401E, 0, [])
    file.extended(0x4021, 5, [])
    file.extended(0x401A, 2, [0, 2, 0, 0, floatBits(2), floatBits(1), 0, floatBits(50), floatBits(96), floatBits(40)])
    file.extended(0x4002, 0, [])
    file.endComment()
    let picture = file.finish()
    Swag.require(not picture.omitted)

    let drawing = expect Svg.Drawing.parse(picture.svg.toString())
    let image   = drawing.rasterize(96, 96)
    let left    = image.pixelColor(2, 20)
    let right   = image.pixelColor(93, 20)
    Swag.require(left.r > 240 and left.b < 15 and right.b > 240 and right.r < 15)
    Swag.require(image.pixelColor(48, 45).a == 0)
    Swag.require(image.pixelColor(12, 70).argb == Green and image.pixelColor(84, 70).argb == Red)
}
