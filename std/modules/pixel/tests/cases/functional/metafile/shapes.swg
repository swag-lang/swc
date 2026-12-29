#global #[Swag.StrictSafety]
#global private

using Core

private func convertFixture(name: string)->Metafile.Conversion
{
    let bytes = expect File.readAllBytes(getTestFixturePath(name))
    return expect Metafile.convert(bytes.toSlice())
}

// The figures, bitmaps and raster operations of a 16-bit metafile paint where the records place them, over a
// transparent ground.
#test
{
    let picture = convertFixture("shapes.wmf")
    Swag.require(picture.size == {400, 300})
    const Marks: [?] MetafileMark = [
        {60, 50, 0xFFDC5A46},     // A filled rectangle.
        {10, 50, 0xFF14285A},     // Its outline.
        {120, 50, 0},
        {180, 145, 0},     // The inner figure of a polygon with alternate filling.
        {135, 115, 0xFFDC5A46},
        {320, 120, 0},     // The open side of a pie.
        {320, 180, 0xFFDC5A46},
        {278, 252, 0xFFFA7814},     // A bitmap painted through its mask.
        {250, 252, 0xFFDC5A46},
        {85, 268, 0xFFC82828},     // A copied bitmap, its first row at the top.
        {135, 290, 0xFFE6C828},
        {5, 270, 0}]     // Outside a clip box.
    requireMarks(ref picture, Marks)
}

// The mapping, paths, world transforms, gradients, regions and translucent bitmaps of a 32-bit metafile.
#test
{
    let picture = convertFixture("shapes.emf")
    Swag.require(Math.abs(picture.size.x - 400) < 1 and Math.abs(picture.size.y - 300) < 1)
    const Marks: [?] MetafileMark = [
        {60, 50, 0xFF4682C8},
        {60, 118, 0xFF008246},      // The miter of a wide line.
        {180, 170, 0xFF4682C8},     // A path with a curve.
        {133, 113, 0},
        {252, 113, 0},             // Outside the clip path of a gradient.
        {73, 222, 0xFF14285A},     // The edge of a turned box.
        {165, 250, 0xFFC82828},
        {270, 250, 0},     // Between the two parts of a clip region.
        {365, 230, 0xFF4682C8}]
    requireMarks(ref picture, Marks)
}

// Without a placeable header, the picture keeps the proportions of its window and counts 400 pixels along its longest side.
#test
{
    var file = MetafileWriter.wmf(false)
    file.words(0x02FC, [0, 0x00FF, 0, 0])     // A red brush.
    file.words(0x012D, [0])
    file.words(0x061D, [0x0021, 0x00F0, 48, 96, 0, 0])
    let picture = file.finish()
    Swag.require(picture.size == {400, 400} and not picture.omitted)
    const Marks: [?] MetafileMark = [{200, 100, 0xFFFF0000}, {200, 300, 0}]
    requireMarks(ref picture, Marks)
}

// A saved state gives back the brush, the mapping and the clip box.
#test
{
    var file = MetafileWriter.wmf()
    file.words(0x02FC, [0, 0x00FF, 0, 0])
    file.words(0x02FC, [0, 0xFF00, 0, 0])
    file.words(0x012D, [0])
    file.words(0x001E, [])
    file.words(0x012D, [1])
    file.words(0x0416, [48, 48, 0, 0])
    file.words(0x061D, [0x0021, 0x00F0, 96, 96, 0, 0])
    file.words(0x0127, [0xFFFF])
    file.words(0x061D, [0x0021, 0x00F0, 48, 48, 48, 48])
    let picture = file.finish()
    const Marks: [?] MetafileMark = [{20, 20, 0xFF00FF00}, {70, 70, 0xFFFF0000}, {70, 20, 0}, {20, 70, 0}]
    requireMarks(ref picture, Marks)
}

// A repeated tile of one color leaves no seam.
#test
{
    var file = MetafileWriter.wmf()
    file.words(0x0209, [0x4080, 0x00C0])     // The ink of a pattern whose bits are all clear.
    file.words(0x0142, [3, 0, 40, 0, 8, 0, 8, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0xFFFF, 0xFF, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    file.words(0x012D, [0])
    file.words(0x061D, [0x0021, 0x00F0, 96, 96, 0, 0])
    let picture = file.finish()
    Swag.require(not picture.omitted and not Utf8.contains(picture.svg.toString(), "<pattern"))
    const Marks: [?] MetafileMark = [{8, 8, 0xFF8040C0}, {50, 50, 0xFF8040C0}]
    requireMarks(ref picture, Marks)
}

// Text takes the glyphs of the resolved face as outlines, and leaves the document without font references.
#test
{
    var file = MetafileWriter.wmf()
    file.words(0x02FB, [0xFFC0, 0, 0, 0, 700, 0, 0, 0, 0, 0x7241, 0x6169, 0x006C])     // Arial, 64 units high.
    file.words(0x012D, [0])
    file.words(0x0102, [1])     // A transparent ground.
    file.words(0x0521, [1, 0x0049, 0, 40])     // I at 40, 0.
    let picture = file.finish()
    let text    = picture.svg.toString()
    Swag.require(not picture.omitted and not Utf8.contains(text, "font-family"))

    let drawing = expect Svg.Drawing.parse(text)
    let image   = drawing.rasterize(96, 96)
    var ink: u64
    for y in 96
    {
        for x in 96 where image.pixelColor(x, y).a > 128
        {
            Swag.require(x >= 40 and x < 60 and y > 8 and y < 72)
            ink += 1
        }
    }

    Swag.require(ink > 100)
}

// The thinnest line of a small picture stays thin when the picture is shown larger.
#test
{
    var file = MetafileWriter.wmf()
    file.words(0x02FA, [0, 0, 0, 0, 0])     // A black pen without a width.
    file.words(0x012D, [0])
    file.words(0x0214, [48, 0])
    file.words(0x0213, [48, 96])     // From 0, 48 to 96, 48.
    let picture = file.finish()
    let drawing = expect Svg.Drawing.parse(picture.svg.toString())
    let image   = drawing.rasterize(384, 384)
    var ink: s32
    for y in 384
    {
        ink += image.pixelColor(192, y).a
    }

    Swag.require(ink >= 255 and ink <= 255 * 2, Format.toString("%", ink).toString())
}
