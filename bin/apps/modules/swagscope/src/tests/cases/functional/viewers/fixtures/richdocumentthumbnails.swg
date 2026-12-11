#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// Both generated producer documents retain their opening text without materializing the book.
#test
{
    let wordFile   = scopeTestFixturePath("docx/christmas-carol.docx")
    let writerFile = scopeTestFixturePath("odt/christmas-carol.odt")
    let wordHtml   = expect Docx.loadPreviewHtml(wordFile)
    let writer     = expect Odt.loadPreview(writerFile)
    for source in [wordHtml.toString(), writer.html.toString()]
    {
        let text = HtmlView.extractText(source)
        Swag.require(Utf8.contains(text, "Project Gutenberg") and Utf8.contains(text, "Charles Dickens"))
        Swag.require(not Utf8.contains(text, "Marley was dead") and source.count <= RichThumbnailHtmlLimit)
    }

    let wordThumbnail   = unwrap Docx.viewerPlugin().thumbnail
    let writerThumbnail = unwrap Odt.viewerPlugin().thumbnail
    let wordImage       = expect wordThumbnail(wordFile, 96)
    let writerImage     = expect writerThumbnail(writerFile, 96)
    Swag.require(wordImage.isValid() and wordImage.height == 96 and wordImage.width < 96)
    Swag.require(writerImage.isValid() and writerImage.height == 96 and writerImage.width < 96)
}

// Embedded and external pictures do not send the text projection to other package parts.
#test
{
    let word   = expect Docx.loadPreviewHtml(scopeTestFixturePath("docx/image.docx"))
    let writer = expect Odt.loadPreview(scopeTestFixturePath("odt/image.odt"))
    Swag.require(Utf8.contains(word, "Embedded photo") and Utf8.contains(word, "External picture"))
    Swag.require(Utf8.contains(writer.html, "The image keeps") and Utf8.contains(writer.html, "The words continue"))
    for source in [word.toString(), writer.html.toString()]
    {
        Swag.require(not Utf8.contains(source, "<img") and not Utf8.contains(source, "Image not shown"))
    }
}

// A damaged package leaves the Explorer's existing neutral preview available.
#test
{
    let wordThumbnail = unwrap Docx.viewerPlugin().thumbnail
    let wordImage     = expect wordThumbnail(scopeTestFixturePath("docx/damaged.docx"), 96)
    Swag.require(not wordImage.isValid())
    let writerFile = Testing.tempFilePath("scope-writer-preview-", ".odt")
    defer discard catch File.delete(writerFile)
    discard expect File.writeAllText(writerFile, "Damaged OpenDocument package")
    let writerThumbnail = unwrap Odt.viewerPlugin().thumbnail
    let writerImage     = expect writerThumbnail(writerFile, 96)
    Swag.require(not writerImage.isValid())
}

// A retired Explorer request receives no image from either otherwise readable package.
#test
{
    let wordFile       = scopeTestFixturePath("docx/sample.docx")
    let writerFile     = scopeTestFixturePath("odt/sample.odt")
    let word:   string = wordFile
    let writer: string = writerFile
    var task:   Swag.Task!{bool}
    let request        = ref task
    task.submit(func|request, word, writer|()->bool
    {
        request.cancel()
        let wordThumbnail   = unwrap Docx.viewerPlugin().thumbnail
        let writerThumbnail = unwrap Odt.viewerPlugin().thumbnail
        let wordImage       = catch wordThumbnail(word, 96) { return false }
        let writerImage     = catch writerThumbnail(writer, 96) { return false }
        return not wordImage.isValid() and not writerImage.isValid()
    })

    Swag.require(expect task.take())
}

// Writer's named paragraph color reaches the raster capped at the thumbnail size.
#test
{
    const Body   = """<text:p text:style-name="Title">Field report</text:p><text:p>The survey starts here.</text:p>"""
    const Styles = """
        <styles>
          <style name="Title" family="paragraph"><text-properties font-size="42pt" font-weight="bold" color="#be3024"/></style>
          <page-layout-properties page-width="8in" margin-top="0.5in" margin-left="0.5in" margin-right="0.5in"/>
        </styles>
        """
    let styledFile = odtTestPackage(Body, Styles)
    defer discard catch File.delete(styledFile)
    let document = expect Odt.loadPreview(styledFile)
    Swag.require(document.layoutWidth == 768 and Utf8.contains(document.html, "#be3024"))

    let thumbnail = unwrap Odt.viewerPlugin().thumbnail
    let image     = expect thumbnail(styledFile, 1024)
    Swag.require(image.isValid() and image.height == 320 and image.width <= 256)
    var colored = false
    for y in image.height
    {
        for x in image.width
        {
            let ink = image.pixelColor(x, y)
            colored = colored or (ink.r > 150 and ink.g < 75 and ink.b < 70)
        }
    }

    Swag.require(colored)
}

// An unreadable optional style part leaves the decoded opening text available.
#test
{
    let path = odtTestPackage("<text:p>Readable opening paragraph.</text:p>", "<broken")
    defer discard catch File.delete(path)
    let document  = expect Odt.loadPreview(path)
    let thumbnail = unwrap Odt.viewerPlugin().thumbnail
    let image     = expect thumbnail(path, 96)
    Swag.require(document.layoutWidth == 0 and Utf8.contains(document.html, "Readable opening paragraph."))
    Swag.require(image.isValid() and image.height == 96)
}
