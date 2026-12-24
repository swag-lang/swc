#global private

using Core, Gui.Testing, Pixel, Viewers

private func countDrawings(html: string)->u64 => Tokenize.split(html, "data:image/svg+xml;base64,").count - 1

// The pictures that the reader shows are vector drawings, which paint what the file holds.
private func requireShapes(drawing: *Svg.Drawing, size: Math.Vector2)
{
    Swag.require(Math.abs(size.x - 400) < 1 and Math.abs(size.y - 300) < 1)
    let image = drawing.rasterize(800, 600)
    Swag.require(image.pixelColor(120, 100).a == 255 and image.pixelColor(240, 100).a == 0)
}

// The office readers embed metafiles as drawings, with a notice when a record has no exact drawing or the file is cut.
// An empty one stays omitted.
#test
{
    // The 16-bit drawing inverts what is below a box, which the conversion can only do over paper.
    let exact  = expect File.readAllBytes(scopeTestFixturePath("metafile/shapes.emf"))
    let nearly = expect File.readAllBytes(scopeTestFixturePath("metafile/shapes.wmf"))
    Swag.require(not Package.convertMetafile(exact.toSlice()).omitted)
    Swag.require(Package.convertMetafile(nearly.toSlice()).omitted == .Operation)

    let deck = expect Pptx.Presentation.load(scopeTestFixturePath("metafile/metafiles.pptx"))
    Swag.require(deck.slides.count == 3)
    let whole = deck.slides[0].canvasHtml(deck.width, deck.height)
    Swag.require(deck.slides[0].simplified and not deck.slides[0].omittedImages)
    Swag.require(countDrawings(whole) == 2)
    Swag.require(deck.slides[1].simplified and not deck.slides[1].omittedImages)
    Swag.require(deck.slides[2].omittedImages == 1 and Utf8.contains(deck.slides[2].readingHtml(), "[Image not shown]: Empty"))

    // An embedded object shows its preview and stays inert.
    let document = expect Docx.Document.load(scopeTestFixturePath("metafile/metafiles.docx"))
    Swag.require(not document.omittedImages and document.stylesSimplified)
    Swag.require(countDrawings(document.html) == 2)

    let workbook = expect Xlsx.Workbook.load(scopeTestFixturePath("metafile/metafiles.xlsx"))
    let shown    = ref workbook.sheets[0]
    let damaged  = ref workbook.sheets[1]
    Swag.require(shown.pictures.count == 2 and not shown.omittedDrawings and shown.simplifiedDrawings)
    Swag.require(damaged.pictures.count == 1 and damaged.omittedDrawings == 1 and damaged.simplifiedDrawings)
}

// OpenDocument and rich text files show the drawings that they embed, as vector pictures.
#test
{
    let document = expect Odt.Document.load(scopeTestFixturePath("metafile/metafiles.odt"))
    Swag.require(not document.omitted and countDrawings(document.html) == 2)

    let deck = expect Odp.load(scopeTestFixturePath("metafile/metafiles.odp"))
    Swag.require(deck.slides.count == 1 and not deck.slides[0].omittedImages)
    Swag.require(countDrawings(deck.slides[0].canvasHtml(deck.width, deck.height)) == 2)

    for name in ["shapes.wmf", "shapes.emf"]
    {
        let bytes        = expect File.readAllBytes(scopeTestFixturePath(Path.combine("metafile", name)))
        let word         = name == "shapes.wmf" ? "wmetafile8" : "emfblip"
        var text: String = Format.toString("{\\rtf1\\ansi {\\pict\\%\\picwgoal6000\\pichgoal4500 ", word)
        for byte in bytes
        {
            text += Format.toString("%{X02}", byte)
        }

        text += "}\\par After the drawing.\\par}"
        let path = writeTempFile("metafile.rtf", cast([..] const u8, text.toString()))
        defer discard catch File.delete(path)
        let page = expect Rtf.Document.load(path)
        Swag.require(page.images == 1 and page.omittedObjects == 0)
        Swag.require(countDrawings(page.html) == 1 and Utf8.contains(page.html, "width=\"400\" height=\"300\""))
    }
}

// The image viewer opens both formats as drawings, and gives them a thumbnail at any size.
#test
{
    for name in ["metafile/shapes.wmf", "metafile/shapes.emf"]
    {
        let path    = scopeTestFixturePath(name)
        var drawing = expect Picture.loadViewerDrawing(path)
        requireShapes(ref drawing, drawing.naturalSize())
        let thumbnail = expect Picture.loadThumbnail(path, 200)
        Swag.require(thumbnail.width == 200 and thumbnail.height == 150)
    }

    // A file that draws nothing is not opened as an empty picture.
    let bytes = expect File.readAllBytes(scopeTestFixturePath("metafile/shapes.wmf"))
    let path  = writeTempFile("empty.wmf", bytes[0 until 60])
    defer discard catch File.delete(path)
    var error: Swag.Error
    discard catch Picture.loadViewerDrawing(path) into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}
