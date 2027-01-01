#global internal
#global namespace Viewers.Archive

using Core, Gui

// The largest message, page or notebook whose text is searched.
private func contentsTextLimit()->u64 => Hardware.memoryShare(256 * 1024 * 1024_u64)

// SCC chunk IDs identify payloads independently of their directory order or display names.
func collectChunks(path: string, collector: *ContentsCollector) fail
    where ends collector.entries
{
    var reader: Scc.Reader
    try reader.initialize(path)
    var captureKind, previewRole: Guid128
    discard Guid128.tryParse("4a67acc2-5930-4e81-81dc-d12675bc6deb", ref captureKind)
    discard Guid128.tryParse("9b5e375d-e615-4a80-8680-6c7c37f94ceb", ref previewRole)
    let capture = reader.kind() == captureKind
    for ref chunk in reader.chunks()
    {
        let name = capture and chunk.roleId == previewRole ?
                   Format.toString("preview-%.png", chunk.id) : Format.toString("%.bin", chunk.id)
        if collector.wants(name, chunk.decodedSize)
        {
            var bytes = try reader.readChunk(chunk.id)
            collector.take(#move bytes)
        }

        if collector.done()
        {
            return
        }
    }
}

func collectMessage(path: string, collector: *ContentsCollector) fail
    where ends collector.entries
{
    var document: Viewers.Binary.Document
    if not document.open(path)
    {
        fail Errors.InvalidFormatError{Errors.mkString(document.image.failureReason.toString())}
    }

    for ref attachment, index in document.report.attachments
    {
        collector.offer(Viewers.Binary.attachmentFileName(attachment.name, index), attachment.data.toSlice())
        if collector.done()
        {
            return
        }
    }
}

// The attachments come first, then each picture once, in the order of the pages. Only pictures
// the document keeps as complete image files are listed.
func collectPdf(path: string, collector: *ContentsCollector) fail
    where ends collector.entries
{
    var reader = #move try Pdf.Reader.open(path)

    // A member read again is found by its object number, without going through the pages.
    if collector.pass == .Read
    {
        let object = cast(u32, collector.locator & 0xFFFF_FFFF)
        collector.found = true
        if collector.locator >> 32
        {
            var bytes = #move try reader.readAttachment({streamNumber: object}, Zip.previewLimit())
            collector.take(#move bytes)
        }
        else
        {
            var stream = #move try reader.readImageStream({objectNumber: object})
            collector.take(#move stream.bytes)
        }

        return
    }

    let inventory = reader.loadInventory()
    let names     = Viewers.PdfDocument.attachmentFileNames(inventory.attachments.toSlice())
    for ref attachment, index in inventory.attachments
    {
        let size = attachment.size == Swag.U64.Max ? 0_u64 : attachment.size
        discard collector.wants(names[index], size, (1_u64 << 32) | attachment.streamNumber)
        if collector.done()
        {
            return
        }
    }

    var seen: HashSet!{u32}
    var pages = reader.pageCount()
    if collector.pass == .Probe
    {
        pages = Math.min(pages, ContentsProbePages)
    }

    for page in pages
    {
        try Zip.checkArchiveCancellation()
        let images = catch reader.loadPageImages(page) { continue }
        for ref image in images
        {
            let extension = Viewers.PdfDocument.imageExtension(image.encoding)
            if not extension.count or not image.objectNumber or seen.contains(image.objectNumber)
            {
                continue
            }

            seen.add(image.objectNumber)
            discard collector.wants(contentsName(Format.toString("page-%-image-%", page + 1, image.objectNumber), extension), image.storedSize, image.objectNumber)
            if collector.done()
            {
                return
            }
        }
    }
}

private func contentsHexDigit(value: u8)->s32
{
    switch value
    {
    case '0' to '9': return cast(s32, value - '0'_u8)
    case 'a' to 'f': return cast(s32, value - 'a'_u8) + 10
    case 'A' to 'F': return cast(s32, value - 'A'_u8) + 10
    default:         return -1
    }
}

// Reads the picture whose control word ends at `at`, and moves `at` to the end of its group.
private func readRtfPicture(source: [..] const u8, at: *u64)->Array!{u8}
{
    var result: #returntype
    var depth  = 0_u64
    var nibble = -1_s32
    while deref at < source.count
    {
        let value = source[deref at]
        deref at += 1
        switch value
        {
        case '{':
            depth += 1

        case '}':
            if not depth
            {
                return result
            }

            depth -= 1

        case '\\':
            let start = deref at
            while deref at < source.count and Latin1.isLetter(source[deref at])
            {
                deref at += 1
            }

            let word = cast(string, source[start until deref at])
            if not word.count
            {
                deref at += 1
                continue
            }

            var number = 0_u64
            if deref at < source.count and source[deref at] == '-'
            {
                deref at += 1
            }

            while deref at < source.count and Latin1.isDigit(source[deref at])
            {
                number   = Math.min(number * 10 + (source[deref at] - '0'_u8), 1_u64 << 40)
                deref at += 1
            }

            if deref at < source.count and source[deref at] == ' '
            {
                deref at += 1
            }

            if word == "bin"
            {
                let end = Math.min(source.count, deref at + number)
                if not depth
                {
                    result.add(source[deref at until end])
                }

                deref at = end
            }

        default:
            let digit = contentsHexDigit(value)
            if depth or digit < 0
            {
                continue
            }

            if nibble < 0
            {
                nibble = digit
            }
            else
            {
                result.add(cast(u8, nibble * 16 + digit))
                nibble = -1
            }
        }
    }

    return result
}

func collectRtf(path: string, collector: *ContentsCollector) fail
    where ends collector.entries
{
    let source = #move try ContentsSource.open(path)
    let bytes  = source.bytes()
    let text   = cast(string, bytes)
    var at     = 0_u64
    var index  = 0_u64
    while at < bytes.count
    {
        try Zip.checkArchiveCancellation()
        let found = Utf8.indexOf(text[at to], "\\pict")
        if found == Swag.U64.Max
        {
            return
        }

        // Writers repeat a picture in a second form for older readers, which would list it twice.
        const Fallback = "\\nonshppict{"
        let start = at + found
        at = start + 5
        if at < bytes.count and Latin1.isLetter(bytes[at])
        {
            continue
        }

        let repeated  = start >= Fallback.count and contentsMatch(bytes, start - Fallback.count, Fallback)
        let picture   = readRtfPicture(bytes, ref at)
        let extension = contentsExtension(picture.toSlice(), "")
        if repeated or not extension.count
        {
            continue
        }

        index += 1
        collector.offer(contentsName(Format.toString("image-%", index), extension), picture.toSlice())
        if collector.done()
        {
            return
        }
    }
}

// Decodes the base64 characters of `source` from `at` until `closing`, skipping the quotes, commas
// and escapes that split a long value over several lines. Moves `at` past the value.
private func readSplitBase64(source: [..] const u8, at: *u64, closing: u8)->Array!{u8}
{
    var encoded: String
    while deref at < source.count and source[deref at] != closing
    {
        let value = source[deref at]
        deref at += 1
        if value == '\\' and deref at < source.count
        {
            if source[deref at] == '/'
            {
                encoded += '/'_u8
            }

            deref at += 1
        }
        else if Latin1.isLetter(value) or
                Latin1.isDigit(value) or
                value == '+' or
                value == '/' or
                value == '='
        {
            encoded += value
        }
    }

    return catch Base64.decode(encoded, Zip.previewLimit()) orelse {}
}

func collectNotebook(path: string, collector: *ContentsCollector) fail
    where ends collector.entries
{
    let source = #move try ContentsSource.open(path)
    let bytes  = source.bytes()
    if bytes.count > contentsTextLimit()
    {
        fail PreviewLimit.Bytes
    }

    let text  = cast(string, bytes)
    var at    = 0_u64
    var index = 0_u64
    while at < bytes.count
    {
        try Zip.checkArchiveCancellation()
        let found = Utf8.indexOf(text[at to], "\"image/")
        if found == Swag.U64.Max
        {
            return
        }

        at += found + 7
        while at < bytes.count and bytes[at] != '"'
        {
            at += 1
        }

        at += 1
        while at < bytes.count and (bytes[at] == ':' or bytes[at] <= ' ')
        {
            at += 1
        }

        if at >= bytes.count or (bytes[at] != '"' and bytes[at] != '[')
        {
            continue
        }

        let closing = bytes[at] == '[' ? ']'_u8 : '"'_u8
        at += 1
        let picture   = readSplitBase64(bytes, ref at, closing)
        let extension = contentsExtension(picture.toSlice(), "")
        if not extension.count
        {
            continue
        }

        index += 1
        collector.offer(contentsName(Format.toString("image-%", index), extension), picture.toSlice())
        if collector.done()
        {
            return
        }
    }
}

private const MediaTypes: [13] ContentsLabel = [
    {"image/svg+xml",            ".svg"},
    {"image/x-icon",             ".ico"},
    {"image/vnd.microsoft.icon", ".ico"},
    {"image/icns",               ".icns"},
    {"image/avif",               ".avif"},
    {"text/css",                 ".css"},
    {"text/html",                ".html"},
    {"text/javascript",          ".js"},
    {"application/json",         ".json"},
    {"font/woff2",               ".woff2"},
    {"application/font-woff2",   ".woff2"},
    {"audio/mpeg",               ".mp3"},
    {"text/plain",               ".txt"}]

// Returns the extension of a picture, font or recording a page carries under `mediaType`.
private func mediaTypeExtension(mediaType: string)->string
{
    for type in MediaTypes where Utf8.compare(type.text, mediaType, .Latin1NoCase) == 0
    {
        return type.extension
    }

    return ".bin"
}

// Lists the base64 payload of one `data:` address. `name` replaces the numbered name when given.
func collectDataUri(uri: string, name: string, collector: *ContentsCollector)
    where ends collector.entries
{
    const Marker = ";base64,"
    let marker = Utf8.indexOf(uri[0 until Math.min(uri.count, 160)], Marker)
    if not Utf8.startsWith(uri, "data:") or marker == Swag.U64.Max
    {
        return
    }

    let payload = catch Base64.decode(uri[marker + Marker.count to], Zip.previewLimit())
    {
        return
    }
    if payload.isEmpty()
    {
        return
    }

    let header    = uri[5 until marker]
    let mediaType = header[0 until Math.min(Utf8.indexOf(header, ";"), header.count)]
    let extension = contentsExtension(payload.toSlice(), mediaTypeExtension(mediaType))
    let title     = name.count ? String.from(name) : Format.toString("image-%", collector.count + 1)
    collector.offer(Path.extension(title) ? title : contentsName(title, extension), payload.toSlice())
}

func collectMarkup(path: string, collector: *ContentsCollector) fail
    where ends collector.entries
{
    let source = #move try ContentsSource.open(path)
    let bytes  = source.bytes()
    if bytes.count > contentsTextLimit()
    {
        fail PreviewLimit.Bytes
    }

    let text = cast(string, bytes)
    var at   = 0_u64
    while at < bytes.count
    {
        try Zip.checkArchiveCancellation()
        let found = Utf8.indexOf(text[at to], "data:")
        if found == Swag.U64.Max
        {
            return
        }

        let start = at + found
        var end   = start + 5
        while end < bytes.count and
              bytes[end] != '"' and
              bytes[end] != '\'' and
              bytes[end] != ')' and
              bytes[end] != '<' and
              bytes[end] != '>' and
              bytes[end] != ' '
        {
            end += 1
        }

        at = end
        collectDataUri(text[start until end], "", collector)
        if collector.done()
        {
            return
        }
    }
}
