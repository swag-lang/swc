#global private

using Core, Gui.Testing, Pixel, Viewers

// A record of a 16-bit metafile: its size in words, its function, then its parameters.
private func addRecord(file: *Array!{u8}, function: u16, words: [..] const u16)
{
    addWord(file, cast(u16, words.count + 3))
    addWord(file, 0)
    addWord(file, function)
    for word in words
    {
        addWord(file, word)
    }
}

private func addWord(file: *Array!{u8}, word: u16)
{
    file.add(cast(u8, word & 255))
    file.add(cast(u8, word >> 8))
}

private func countPictures(html: string)->u64
{
    return Tokenize.split(html, "data:image/png;base64,").count - 1
}

private func pixelAt(picture: *const Package.Metafile.Picture, x, y: s32)->u32
{
    let color = picture.image.pixelColor(x * picture.image.width / 400, y * picture.image.height / 300)
    return color.a ? color.argb : 0
}

private struct PixelMark
{
    x:   s32
    y:   s32
    ink: u32
}

private func requireMarks(picture: *const Package.Metafile.Picture, marks: [..] const PixelMark)
{
    for ref mark in marks
    {
        let ink = pixelAt(picture, mark.x, mark.y)
        Swag.require(ink == mark.ink, Format.toString("% %: %", mark.x, mark.y, ink))
    }
}

// The figures, bitmaps and raster operations of a 16-bit metafile paint where the records place them, over a
// transparent ground.
#test
{
    let bytes   = expect File.readAllBytes(scopeTestFixturePath("metafile/shapes.wmf"))
    let picture = Package.Metafile.draw(bytes.toSlice())
    Swag.require(picture.image.isValid() and not picture.approximate)
    Swag.require(picture.natural == {400, 300})
    let marks: [?] PixelMark = [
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
        {5, 270, 0}     // Outside a clip box.
        ]
    requireMarks(ref picture, marks)
}

// The mapping, paths, world transforms, gradients, regions and translucent bitmaps of a 32-bit metafile.
#test
{
    let bytes   = expect File.readAllBytes(scopeTestFixturePath("metafile/shapes.emf"))
    let picture = Package.Metafile.draw(bytes.toSlice())
    Swag.require(picture.image.isValid() and not picture.approximate)
    Swag.require(Math.abs(picture.natural.x - 400) < 1 and Math.abs(picture.natural.y - 300) < 1)
    let marks: [?] PixelMark = [
        {60, 50, 0xFF4682C8},
        {60, 118, 0xFF008246},      // The miter of a wide line.
        {180, 170, 0xFF4682C8},     // A path with a curve.
        {133, 113, 0},
        {252, 113, 0},             // Outside the clip path of a gradient.
        {73, 222, 0xFF14285A},     // The edge of a turned box.
        {165, 250, 0xFFC82828},
        {270, 250, 0},     // Between the two parts of a clip region.
        {365, 230, 0xFF4682C8}
        ]
    requireMarks(ref picture, marks)

    // The gradient goes down from orange to purple.
    let above = pixelAt(ref picture, 320, 114)
    let below = pixelAt(ref picture, 320, 186)
    Swag.require(((above >> 16) & 255) > 200 and ((below >> 16) & 255) < 100 and (below & 255) > 100)

    // Half of the constant alpha covers the ground.
    let faint = picture.image.pixelColor(240 * picture.image.width / 400, 250 * picture.image.height / 300)
    Swag.require(faint.a > 100 and faint.a < 156 or faint.a == 255 and faint.r > 200 and faint.g > 120)
}

// A file cut anywhere, or with any value in a field, gives the part that can be drawn or nothing.
#test
{
    for name in ["metafile/shapes.wmf", "metafile/shapes.emf"]
    {
        let bytes = expect File.readAllBytes(scopeTestFixturePath(name))
        for part in 1_u64 until 8
        {
            let picture = Package.Metafile.draw(bytes[0 until bytes.count * part / 8])
            Swag.require(not picture.image.isValid() or picture.approximate, name)
        }

        // The sequence is fixed, so a failure repeats.
        var seed = 12_345_u64
        for 24
        {
            var damaged = bytes
            for 4
            {
                seed = (seed * 1103 + 12_345) % 1_000_003
                let at = 40 + seed % (bytes.count - 44)
                damaged[at]     = cast(u8, (seed >> 4) & 255)
                damaged[at + 1] = (seed & 4) != 0 ? 0xFF : 0x7F
            }

            let picture = Package.Metafile.draw(damaged.toSlice())
            Swag.require(picture.image.width <= 1280 and picture.image.height <= 1280)
        }
    }
}

// Records that ask for missing objects, more points than they hold, huge bitmaps or states never saved are left out.
#test
{
    var file: Array!{u8}
    file.add([0x01, 0x00, 0x09, 0x00, 0x00, 0x03, 0xFF, 0xFF, 0xFF, 0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F, 0x00, 0x00])
    addRecord(ref file, 0x020B, [0, 0])
    addRecord(ref file, 0x020C, [100, 100])
    addRecord(ref file, 0x012D, [0xFFFF])     // Selects an object that does not exist.
    addRecord(ref file, 0x01F0, [0x7FFF])     // Deletes one.
    addRecord(ref file, 0x0127, [0x8000])     // Restores a state that was never saved.
    addRecord(ref file, 0x0324, [0xFFFF, 1, 1])
    addRecord(ref file, 0x0538, [0xFFFF, 0xFFFF, 0xFFFF, 1, 1])
    addRecord(ref file, 0x0521, [0xFFFF, 0x4141])
    addRecord(ref file, 0x0626, [0x000F, 0xFFFF, 0x4141])     // An escape, never followed.
    addRecord(ref file, 0x0F43, [0x0020, 0x00CC, 0, 0x7FFF, 0x7FFF, 0, 0, 0x7FFF, 0x7FFF, 0, 0,
                                 40, 0, 0xFFFF, 0x7FFF, 0xFFFF, 0x7FFF, 1, 32, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    let nothing = Package.Metafile.draw(file.toSlice())
    Swag.require(not nothing.image.isValid())

    addRecord(ref file, 0x061D, [0x0021, 0x00F0, 50, 100, 0, 0])     // A pattern fill of the upper half.
    addRecord(ref file, 0, [])
    let half = Package.Metafile.draw(file.toSlice())
    Swag.require(half.image.isValid() and half.approximate)
    Swag.require(half.image.pixelColor(half.image.width / 2, half.image.height / 4).a == 255)
    Swag.require(half.image.pixelColor(half.image.width / 2, half.image.height * 3 / 4).a == 0)

    // Neither an empty file nor a file of another format is a metafile.
    Swag.require(not Package.Metafile.draw([]).image.isValid())
    Swag.require(not Package.Metafile.draw(cast([..] const u8, "a file that no metafile reader claims, although it has a length")).image.isValid())
}

// Repeated full-size work stops at a bound: the picture keeps what was drawn, with the notice.
#test
{
    var file: Array!{u8}
    file.add([0x01, 0x00, 0x09, 0x00, 0x00, 0x03, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    addRecord(ref file, 0x020B, [0, 0])
    addRecord(ref file, 0x020C, [100, 100])
    for 4000
    {
        addRecord(ref file, 0x061D, [0x0049, 0x005A, 100, 100, 0, 0])
    }

    addRecord(ref file, 0, [])
    let picture = Package.Metafile.draw(file.toSlice())
    Swag.require(picture.image.isValid() and picture.approximate)
}

// The office readers embed whole metafiles without a notice. A cut one is shown with it, and an empty one stays omitted.
#test
{
    let deck = expect Pptx.Presentation.load(scopeTestFixturePath("metafile/metafiles.pptx"))
    Swag.require(deck.slides.count == 3)
    let whole = deck.slides[0].canvasHtml(deck.width, deck.height)
    Swag.require(not deck.slides[0].simplified and not deck.slides[0].omittedImages)
    Swag.require(countPictures(whole) == 2)
    Swag.require(deck.slides[1].simplified and not deck.slides[1].omittedImages)
    Swag.require(deck.slides[2].omittedImages == 1 and Utf8.contains(deck.slides[2].readingHtml(), "[Image not shown]: Empty"))

    // An embedded object shows its preview and stays inert.
    let document = expect Docx.Document.load(scopeTestFixturePath("metafile/metafiles.docx"))
    Swag.require(not document.omittedImages and not document.stylesSimplified)
    Swag.require(countPictures(document.html) == 2)

    let workbook = expect Xlsx.Workbook.load(scopeTestFixturePath("metafile/metafiles.xlsx"))
    let shown    = ref workbook.sheets[0]
    let damaged  = ref workbook.sheets[1]
    Swag.require(shown.pictures.count == 2 and not shown.omittedDrawings and not shown.simplifiedDrawings)
    Swag.require(damaged.pictures.count == 1 and damaged.omittedDrawings == 1 and damaged.simplifiedDrawings)
}
