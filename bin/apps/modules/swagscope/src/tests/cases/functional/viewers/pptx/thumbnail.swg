#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

func presentationPart(name, source: string)->StoredZipFile => {name, cast([..] const u8, source)}

// Select the first visible PowerPoint slide in package order. A later unreadable part cannot
// hold up the preview of the slide already found.
#test
{
    let order         = """
        <p:presentation><p:sldIdLst>
        <p:sldId r:id="hidden"/><p:sldId r:id="cover"/><p:sldId r:id="later"/>
        </p:sldIdLst></p:presentation>
        """
    let relationships = """
        <Relationships>
        <Relationship Id="hidden" Type="relationships/slide" Target="slides/hidden.xml"/>
        <Relationship Id="cover" Type="relationships/slide" Target="slides/cover.xml"/>
        <Relationship Id="later" Type="relationships/slide" Target="slides/later.xml"/>
        </Relationships>
        """
    let hidden        = """
        <p:sld show="0"><p:cSld><p:spTree><p:sp><p:txBody><a:p><a:r><a:t>Internal draft</a:t>
        </a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>
        """
    let cover         = """
        <p:sld><p:cSld><p:spTree><p:sp><p:txBody><a:p><a:r><a:t>Visible cover</a:t>
        </a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>
        """
    let entries       = [presentationPart("ppt/presentation.xml", order),
                         presentationPart("ppt/_rels/presentation.xml.rels", relationships),
                         presentationPart("ppt/slides/hidden.xml", hidden),
                         presentationPart("ppt/slides/cover.xml", cover),
                         presentationPart("ppt/slides/later.xml", "<p:sld")]
    let file = Testing.tempFilePath("scope-slide-preview-", ".pptx")
    defer discard catch File.delete(file)
    discard expect File.writeAllBytes(file, storedZipBytes(entries[0 until entries.count]).toSlice())

    let page = expect Pptx.loadPreviewSlide(file)
    Swag.require(page.shapes.count == 1 and Utf8.contains(page.shapes[0].plainText, "Visible cover"))
    let plugin    = Pptx.viewerPlugin()
    let thumbnail = unwrap plugin.thumbnail
    let image     = expect thumbnail(file, 96)
    Swag.require(image.isValid() and image.height == 96 and image.width < image.height)

    let damaged = expect thumbnail(scopeTestDataPath("viewer.damaged.pptx"), 96)
    Swag.require(not damaged.isValid())
}

// Impress stores every slide in one XML part. The shared reader stops after the first page for
// the preview, so a later page that exceeds the shape limit does not have to be materialized.
#[Swag.TestTag("stress")]
#test
{
    var content: String = """
        <office:document-content><office:body><office:presentation>
        <draw:page draw:name="Cover"><draw:frame><draw:text-box><text:p>Impress cover</text:p>
        </draw:text-box></draw:frame></draw:page>
        <draw:page draw:name="Later">
        """
    for 2049
    {
        content += """<draw:rect svg:width="1cm" svg:height="1cm"/>"""
    }

    content += "</draw:page></office:presentation></office:body></office:document-content>"
    let entries = [presentationPart("mimetype", "application/vnd.oasis.opendocument.presentation"),
                   presentationPart("content.xml", content)]
    let file = Testing.tempFilePath("scope-slide-preview-", ".odp")
    defer discard catch File.delete(file)
    discard expect File.writeAllBytes(file, storedZipBytes(entries[0 until entries.count]).toSlice())

    var error: Swag.Error
    discard catch Odp.load(file) into error
    Swag.require(error.value() is Errors.UnsupportedFormatError)

    let one = expect Odp.loadPresentation(file, textPreview: true)
    Swag.require(one.slides.count == 1 and Utf8.contains(one.slides[0].readingHtml(), "Impress cover"))
    let plugin = Odp.viewerPlugin()
    let image  = expect plugin.thumbnail!(file, 96)
    Swag.require(image.isValid() and image.height == 96 and image.width < image.height)
}
