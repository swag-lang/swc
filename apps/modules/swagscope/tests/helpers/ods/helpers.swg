#global #[Swag.StrictSafety]
#global internal

using Core, Gui

func odsTestPackage(body: string, styles: string = "", settings: string = "", manifest: string = "")->String
{
    let content = Format.toString("""<office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0"><office:body><office:spreadsheet>%</office:spreadsheet></office:body></office:document-content>""", body)
    let path    = Testing.tempFilePath("scope-ods-", ".ods")
    writeOdfTestPackage(path, "application/vnd.oasis.opendocument.spreadsheet", content, styles, settings, manifest)
    return path
}
