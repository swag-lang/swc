#global internal

using Core, Gui

func odtTestPackage(body: string, styles: string = "", manifest: string = "", mime: string = "application/vnd.oasis.opendocument.text")->String
{
    let content = Format.toString("""<office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0" xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0" xmlns:xlink="http://www.w3.org/1999/xlink"><office:body><office:text>%</office:text></office:body></office:document-content>""", body)
    let path    = Testing.tempFilePath("scope-odt-", ".odt")
    writeOdfTestPackage(path, mime, content, styles, manifest: manifest)
    return path
}
