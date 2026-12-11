#global internal
#global namespace Viewers.Package

using Core

// What an office document says of itself in its metadata. Every field is empty when the
// document does not say.
struct DocumentProperties
{
    title:       String
    author:      String     // The creator the document names first.
    created:     String     // The day the document was created, `YYYY-MM-DD`.
    application: String     // The program that last saved it, without its build details.
}

// The largest property part read; properties are a few kilobytes.
const DocumentPropertiesLimit = 256_u64 * 1024

impl DocumentProperties
{
    // Reads the properties of the package `fileName`; a missing, oversized or damaged part leaves
    // its fields empty rather than failing.
    func read(fileName: string)->DocumentProperties
    {
        let archive = catch Archive.Zip.load(fileName) { return {}; }
        return read(fileName, ref archive)
    }

    // Reads the properties of the package `fileName` from its already opened `archive`, as a reader
    // does on its loading worker; a missing, oversized or damaged part leaves its fields empty
    // rather than failing.
    func read(fileName: string, archive: *const Archive.Zip)->DocumentProperties
    {
        // Office Open XML keeps its core properties and the saving program apart.
        if let core = archive.tryFindEntry("docProps/core.xml")
        {
            var result: #returntype
            let text = readPart(fileName, core)
            result.title   = elementText(text, "title")
            result.author  = elementText(text, "creator")
            result.created = dayOf(elementText(text, "created"))
            if let application = archive.tryFindEntry("docProps/app.xml")
            {
                result.application = elementText(readPart(fileName, application), "Application")
            }

            return result
        }

        if let meta = archive.tryFindEntry("meta.xml")
        {
            return readOpenDocument(readPart(fileName, meta))
        }

        return {}
    }

    // Reads OpenDocument properties from a metadata part or a flat document's metadata subtree.
    func readOpenDocument(source: string)->DocumentProperties
    {
        if source.count > DocumentPropertiesLimit
        {
            return {}
        }

        var result: #returntype
        result.title  = elementText(source, "title")
        result.author = elementText(source, "initial-creator")
        if result.author.isEmpty()
        {
            result.author = elementText(source, "creator")
        }

        result.created = dayOf(elementText(source, "creation-date"))
        let generator = elementText(source, "generator")
        let build     = Utf8.indexOf(generator, "$")
        result.application = build == Swag.U64.Max ? generator : String.from(Latin1.trim(generator.toString()[0 until build]))
        return result
    }

    // Reports whether the document supplies any of the information sheet readings.
    mtd const isEmpty()->bool => .title.isEmpty() and .author.isEmpty() and .created.isEmpty() and .application.isEmpty()

    // Appends what the document says of itself to the information sheet, under a heading of its own.
    mtd const describe(data: *MediaInfoData)
    {
        if .isEmpty()
        {
            return
        }

        data.add(.Document, group: true)
        if not .title.isEmpty()
        {
            data.add(.Title, .title)
        }

        if not .author.isEmpty()
        {
            data.add(.Author, .author)
        }

        if not .created.isEmpty()
        {
            data.add(.Created, .created)
        }

        if not .application.isEmpty()
        {
            data.add(.Application, .application)
        }
    }
}

// Returns the text of one bounded package part, or nothing.
private func readPart(fileName: string, entry: *const Archive.ZipEntry)->String
{
    var result: #returntype
    if entry.uncompressedSize > DocumentPropertiesLimit
    {
        return result
    }

    let bytes = catch Archive.Zip.loadEntry(fileName, entry) { return result; }
    result = String.from(cast(string, bytes.toSlice()))
    return result
}

// Returns the trimmed text of the first element whose local name is `name`.
private func elementText(source, name: string)->String
{
    var result: #returntype
    var scanner = Scanner.create(source)
    var token:  Token
    var inside  = false
    while scanner.next(ref token)
    {
        switch token.kind
        {
        case .Start:
            if not token.empty and token.isElement(name)
            {
                inside = true
            }

        case .Text:
            if inside
            {
                result += token.text
            }

        case .End:
            if inside and token.isElement(name)
            {
                return String.from(Latin1.trim(result.toString()))
            }
        }
    }

    return {}
}

// Keeps the day of an ISO 8601 date and time, which is what a reader asks of a creation date.
private func dayOf(value: String)->String
{
    let text = value.toString()
    if text.count >= 10 and text[4] == '-'_u8 and text[7] == '-'_u8
    {
        return String.from(text[0 until 10])
    }

    return value
}
