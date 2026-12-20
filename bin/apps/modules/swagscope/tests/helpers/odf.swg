#global internal

using Core

// Writes the OpenDocument test package in member order, omitting unused optional parts.
func writeOdfTestPackage(path, mime, content: string, styles = "", settings = "", manifest = "")
{
    let names  = ["mimetype", "content.xml", "styles.xml", "settings.xml", "META-INF/manifest.xml"]
    let values = [mime, content, styles, settings, manifest]
    var entries: Array!{ZipFixtureEntry}
    for name, index in names
    {
        if not values[index].count and index >= 2
        {
            continue
        }

        var entry: ZipFixtureEntry
        entry.name = name
        entry.plain.add(values[index])
        entry.packed = entry.plain
        entries.add(entry)
    }

    discard expect File.writeAllBytes(path, buildZipEntries(entries.toSlice()).toSlice())
}
