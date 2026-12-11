#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

// Both generated producer documents retain their opening text without materializing the book.
#test
{
    let wordFile   = scopeTestDataPath("viewer.christmas-carol.docx")
    let writerFile = scopeTestDataPath("viewer.christmas-carol.odt")
    let wordHtml   = expect Docx.loadPreviewHtml(wordFile)
    let writerHtml = expect Odt.loadPreviewHtml(writerFile)
    for source in [wordHtml.toString(), writerHtml.toString()]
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
    let word   = expect Docx.loadPreviewHtml(scopeTestDataPath("viewer.image.docx"))
    let writer = expect Odt.loadPreviewHtml(scopeTestDataPath("viewer.image.odt"))
    Swag.require(Utf8.contains(word, "Embedded photo") and Utf8.contains(word, "External picture"))
    Swag.require(Utf8.contains(writer, "The image keeps") and Utf8.contains(writer, "The words continue"))
    for source in [word.toString(), writer.toString()]
    {
        Swag.require(not Utf8.contains(source, "<img") and not Utf8.contains(source, "Image not shown"))
    }
}

// A damaged package leaves the Explorer's existing neutral preview available.
#test
{
    let wordThumbnail = unwrap Docx.viewerPlugin().thumbnail
    let wordImage     = expect wordThumbnail(scopeTestDataPath("viewer.damaged.docx"), 96)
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
    let wordFile       = scopeTestDataPath("viewer.docx")
    let writerFile     = scopeTestDataPath("viewer.odt")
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
