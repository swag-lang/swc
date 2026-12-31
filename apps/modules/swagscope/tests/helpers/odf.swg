#global #[Swag.StrictSafety]
#global internal

using Core

// Writes the OpenDocument test package in member order, omitting unused optional parts.
func writeOdfTestPackage(path, mime, content: string, styles = "", settings = "", manifest = "")
{
    let names  = ["mimetype", "content.xml", "styles.xml", "settings.xml", "META-INF/manifest.xml"]
    let values = [mime, content, styles, settings, manifest]
    var entries: Array!{StoredZipFile}
    for name, index in names
    {
        if not values[index].count and index >= 2
        {
            continue
        }

        entries.add({name: name, bytes: cast([..] const u8, values[index])})
    }

    discard expect File.writeAllBytes(path, storedZipBytes(entries.toSlice()).toSlice())
}
