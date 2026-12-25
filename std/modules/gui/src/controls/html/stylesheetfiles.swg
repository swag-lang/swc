#global internal

using Core

struct HtmlStyleSource
{
    files:     maybe *HtmlStyleFiles
    directory: string = ""
    root:      string = ""
    linked:    bool     // The rules come from a file of their own, whose folder their references start from.
    remote:    maybe *HtmlResourceStore     // Set for a document that came from a URL; `directory` is then a URL.
}

struct HtmlStyleFile
{
    text:      String
    directory: String
    version:   File.Version
    url:       String     // Set for a sheet that a host supplied.
}

// Imported sheets can be repeated after they leave the active chain; CSS source order still
// matters. A budget shared by the document bounds the depth, open attempts and bytes read.
struct HtmlStyleFiles
{
    active:   Array!{File.Version}
    urls:     Array!{String}     // The supplied sheets being read, outermost first.
    attempts: u64
    bytes:    u64
}

private const DepthLimit = 8_u64
private const FileLimit  = 64_u64
private const SheetBytes = 2 * 1024 * 1024_u64
private const TotalBytes = 8 * 1024 * 1024_u64

impl HtmlStyleFiles
{
    // Returns a sheet the host supplied, or an empty one while it is on its way. A supplied sheet
    // that is not UTF-8 is read as code page 1252, as a browser reads an unlabelled one.
    mtd readSupplied(location, base: string, store: *HtmlResourceStore)->HtmlStyleFile
    {
        if .active.count >= DepthLimit or .attempts >= FileLimit or .bytes >= TotalBytes
        {
            return {}
        }

        let entry = store.want(base, location, .StyleSheet)
        if not entry or store.stateOf(entry) != .Ready
        {
            return {}
        }

        let size = entry.bytes.count
        if size > SheetBytes or size > TotalBytes - .bytes
        {
            return {}
        }

        for ref previous in .urls where previous == entry.url
        {
            return {}
        }

        .attempts += 1
        .bytes    += size
        var result: #returntype
        result.url       = entry.url
        result.directory = entry.location
        if Utf8.isValid(entry.bytes.toSlice())
        {
            let skip = Text.hasBom(entry.bytes.toSlice(), .Utf8) ? Text.bomLength(.Utf8) : 0_u64
            result.text = String.from(cast(string, entry.bytes.toSlice()[skip to]))
        }
        else
        {
            result.text = Text.decode(entry.bytes.toSlice(), .Windows1252)
        }

        return result
    }

    mtd read(location, directory, root: string)->HtmlStyleFile
    {
        if not directory.count or
           .active.count >= DepthLimit or
           .attempts >= FileLimit or
           .bytes >= TotalBytes
        {
            return {}
        }

        let fileName = htmlLocalResourceFile(directory, location, root)
        if fileName.isEmpty()
        {
            return {}
        }

        .attempts += 1
        var stream = catch File.openReadRegular(fileName.toString()) { return {} }
        let actual = catch stream.version() { return {} }
        let size   = actual.size()
        if not size or size > SheetBytes or size > TotalBytes - .bytes
        {
            return {}
        }

        // Identity checks also catch cycles through dot segments, hard links and symlink aliases.
        for previous in .active where previous.sameFile(actual)
        {
            return {}
        }

        .bytes += size
        var bytes: Array!{u8}
        bytes.resize(size)
        let read = catch stream.readExact(bytes.toSlice()) { return {} }
        if not read or not Utf8.isValid(bytes.toSlice())
        {
            return {}
        }

        let skip   = Text.hasBom(bytes.toSlice(), .Utf8) ? Text.bomLength(.Utf8) : 0_u64
        let parent = Path.directoryName(fileName.toString()) orelse directory
        return {text: String.from(cast(string, bytes.toSlice()[skip to])), directory: String.from(parent), version: actual}
    }
}

struct HtmlImportPrelude
{
    location: String
    supports: String     // The condition of a `supports()` qualifier, or empty when there is none.
    media:    string = ""
}

// Reads a CSS import with a quoted string or url(...), followed by an optional `supports()` clause
// and media list. A layered import stays outside this path until layers order the cascade.
func htmlImportPrelude(source: string)->HtmlImportPrelude
{
    let value = Latin1.trim(source)
    if not value.count
    {
        return {}
    }

    var result: #returntype
    let url   = value.count > 4 and Utf8.compare(value[until 4], "url(", .Latin1NoCase) == 0
    var token = url ? Latin1.trim(value[4 to]) : value
    if not token.count
    {
        return {}
    }

    if token[0] == '"' or token[0] == '\''
    {
        let parsed = htmlScanCssString(token, 0, ref result.location)
        if not parsed.valid
        {
            return {}
        }

        token = Latin1.trim(token[parsed.next to])
    }
    else if url
    {
        let end = Utf8.indexOf(token, ')'_rune)
        if end == Swag.U64.Max
        {
            return {}
        }

        let path = Latin1.trim(token[until end])
        for byte in path where Latin1.isSpace(byte) or byte == '"' or byte == '\'' or byte == '(' or byte == '\\'
        {
            return {}
        }

        result.location = path
        token = token[end to]
    }
    else
    {
        return {}
    }

    if url
    {
        if not token.count or token[0] != ')'
        {
            return {}
        }

        token = Latin1.trim(token[1 to])
    }

    var keywordEnd = 0_u64
    while keywordEnd < token.count and Latin1.isLetter(token[keywordEnd])
    {
        keywordEnd += 1
    }

    let keyword = token[until keywordEnd]
    if Utf8.compare(keyword, "layer", .Latin1NoCase) == 0
    {
        return {}
    }

    if Utf8.compare(keyword, "supports", .Latin1NoCase) == 0
    {
        if keywordEnd >= token.count or token[keywordEnd] != '('
        {
            return {}
        }

        // The clause holds either a whole condition or one bare declaration.
        let condition = htmlReadBalanced(token, ref keywordEnd)
        result.supports = Format.toString("(%)", condition)
        token = Latin1.trim(token[keywordEnd to])
    }

    result.media = token
    return result
}
