#global if #command == Swag.CompilerCommand.Test
#global internal

using Core, Gui

func odgTestPackage(body: string, styles: string = "", pageAttributes: string = "", rawPages = false, destination: string = "")->String
{
    let page    = rawPages ? body : Format.toString("""<draw:page %>%</draw:page>""", pageAttributes, body)
    let content = Format.toString("""<office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0" xmlns:svg="urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0" xmlns:dr3d="urn:oasis:names:tc:opendocument:xmlns:dr3d:1.0" xmlns:xlink="http://www.w3.org/1999/xlink"><office:body><office:drawing>%</office:drawing></office:body></office:document-content>""", page)
    let names   = ["mimetype", "content.xml", "styles.xml"]
    let values  = ["application/vnd.oasis.opendocument.graphics", content.toString(), styles]
    var entries: Array!{ZipFixtureEntry}
    for name, index in names
    {
        if not values[index].count and index == 2
        {
            continue
        }

        var entry: ZipFixtureEntry
        entry.name = name
        entry.plain.add(values[index])
        entry.packed = entry.plain
        entries.add(entry)
    }

    let path = destination.count == 0 ? Testing.tempFilePath("scope-odg-", ".odg") : String.from(destination)
    discard expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())
    return path
}
