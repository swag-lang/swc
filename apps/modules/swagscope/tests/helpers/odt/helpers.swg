#global #[Swag.StrictSafety]
#global internal

using Core, Gui, Viewers

func odtTestPackage(body: string, styles: string = "", manifest: string = "", mime: string = "application/vnd.oasis.opendocument.text")->String
{
    let content = Format.toString("""<office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0" xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0" xmlns:xlink="http://www.w3.org/1999/xlink"><office:body><office:text>%</office:text></office:body></office:document-content>""", body)
    let path    = Testing.tempFilePath("scope-odt-", ".odt")
    writeOdfTestPackage(path, mime, content, styles, manifest: manifest)
    return path
}

// A text whose content part is too long to be read at once, with `body` after its first paragraphs.
func longOdtText(body: string = "", styles: string = "")->String
{
    var text: String = "<text:h text:outline-level=\"1\">A long text</text:h>"
    for i in 4
    {
        text += Format.toString("<text:p>Paragraph % of the first page</text:p>", i)
    }

    text += body
    for i in 9000
    {
        text += Format.toString("""<text:p text:style-name="Body">Paragraph % goes on with <text:span>its own words</text:span> to the end of a line.</text:p>""", i)
    }

    text += "<text:h text:outline-level=\"1\">The end of the long text</text:h>"
    return odtTestPackage(text, styles)
}

// The text of an opening, without what closes its page and its columns.
func odtOpeningText(opening: *const Odt.Document)->string
{
    var html = opening.html.toString()
    for ending in ["</body></html>", "</div></div>"] where Utf8.endsWith(html, ending)
    {
        html = html[until html.count - ending.count]
    }

    return html
}
