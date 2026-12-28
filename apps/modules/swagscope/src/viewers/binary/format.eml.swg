#global internal
#global namespace Viewers.Binary

using Core, Net

private const MailSourceLimit      = 2 * 1024 * 1024_u64
private const MailHeaderLimit      = 32 * 1024_u64
private const MailHeaderValueLimit = 4 * 1024_u64
private const MailHeaderCount      = 64_u64
private const MailPartLimit        = 64_u64
private const MailDepthLimit       = 8_u64
private const MailDecodedLimit     = 256 * 1024_u64
private const MailTextLimit        = 32 * 1024_u64
private const MailTextLines        = 128_u64
private const MailLineLimit        = 1024_u64

private struct MailHeader
{
    name:   String
    value:  String
    offset: u64
    length: u64
}

private struct MailHeaders
{
    fields:  Array!{MailHeader}
    content: u64
}

func mailLine(source: string, start: u64)->struct {text: string, next: u64}
{
    let tail       = source[start to]
    let end        = Utf8.indexOf(tail, '\n'_rune)
    let length     = Math.min(end, tail.count)
    let text       = tail[until length]
    let terminated = end < tail.count
    return {terminated and Utf8.endsWith(text, "\r") ? text[until text.count - 1] : text,
            start + length + (terminated ? 1 : 0)}
}

private impl MailHeaders
{
    func read(source: string, start, end: u64)->MailHeaders fail
    {
        var result: #returntype
        let headerEnd = Math.min(end, start + MailHeaderLimit)
        var at        = start
        while at < headerEnd
        {
            let line = mailLine(source[until headerEnd], at)
            if not line.text.count and line.next > at
            {
                result.content = line.next
                return result
            }

            if line.text.count > MailHeaderValueLimit
            {
                fail Errors.OverflowError{}
            }

            if line.text[0] == ' ' or line.text[0] == '\t'
            {
                if result.fields.isEmpty()
                {
                    fail Errors.InvalidFormatError{}
                }

                let field = result.fields.backPtr()
                let value = Latin1.trim(line.text)
                if field.value.count + 1 + value.count > MailHeaderValueLimit
                {
                    fail Errors.OverflowError{}
                }

                field.value  += ' '_u8
                field.value  += value
                field.length = line.next - field.offset
            }
            else
            {
                let colon = Utf8.indexOf(line.text, ':'_rune)
                if not colon or colon == Swag.U64.Max
                {
                    fail Errors.InvalidFormatError{}
                }

                let name = line.text[until colon]
                for byte in name where byte <= 32 or byte >= 127
                {
                    fail Errors.InvalidFormatError{}
                }

                if result.fields.count == MailHeaderCount
                {
                    fail Errors.OverflowError{}
                }

                result.fields.add({name: String.toLower(name), value: Latin1.trim(line.text[colon + 1 to]), offset: at, length: line.next - at})
            }

            at = line.next
        }

        if headerEnd < end
        {
            fail Errors.OverflowError{}
        }

        fail Errors.InvalidFormatError{}
    }

    mtd const find(name: string)->maybe *const MailHeader
    {
        for ref field in .fields where field.name == name
        {
            return field
        }

        return null
    }

    mtd const value(name: string)->string
    {
        if let field = .find(name)
        {
            return field.value
        }

        return ""
    }
}

private func mailToken(value: string)->string
{
    let end = Utf8.indexOf(value, ';'_rune)
    return Latin1.trim(value[until Math.min(end, value.count)])
}

// Reads one MIME parameter, preserving semicolons and quoted pairs inside quoted values.
private func mailParameter(value, name: string)->String
{
    var at = Utf8.indexOf(value, ';'_rune)
    while at < value.count
    {
        var argument = Latin1.trim(value[at + 1 to])
        let equals   = Utf8.indexOf(argument, '='_rune)
        let next     = Utf8.indexOf(argument, ';'_rune)
        if equals >= next or equals == Swag.U64.Max
        {
            if next == Swag.U64.Max
            {
                return {}
            }

            at = value.count - argument.count + next
            continue
        }

        let key = Latin1.trim(argument[until equals])
        argument = Latin1.trim(argument[equals + 1 to])
        var decoded: String
        var end:     u64
        if argument.count and argument[0] == '"'
        {
            end = 1
            while end < argument.count and argument[end] != '"'
            {
                if argument[end] == '\\'
                {
                    end += 1
                    if end == argument.count
                    {
                        return {}
                    }
                }

                decoded += argument[end]
                end     += 1
            }

            if end == argument.count
            {
                return {}
            }

            end += 1
        }
        else
        {
            end     = Math.min(Utf8.indexOf(argument, ';'_rune), argument.count)
            decoded = Latin1.trim(argument[until end])
        }

        let suffix    = argument[end to]
        let following = Latin1.trim(suffix)
        if following.count and following[0] != ';'
        {
            return {}
        }

        if Utf8.compare(key, name, .Latin1NoCase) == 0
        {
            return decoded
        }

        let separator = Utf8.indexOf(suffix, ';'_rune)
        if separator == Swag.U64.Max
        {
            break
        }

        at = value.count - suffix.count + separator
    }

    return {}
}

private func mailHex(byte: u8)->u8 fail
{
    if Latin1.isDigit(byte)
    {
        return byte - '0'_u8
    }

    let lower = Latin1.toLower(byte)
    if lower >= 'a' and lower <= 'f'
    {
        return lower - 'a'_u8 + 10
    }

    fail Errors.InvalidFormatError{}
}

private func mailQuotedPrintable(source: string, limit: u64, headerWord = false)->Array!{u8} fail
{
    var result: #returntype
    var at = 0_u64
    while at < source.count
    {
        var byte = source[at]
        at += 1
        if byte == '='
        {
            let tail = source[at to]
            if not headerWord and (Utf8.startsWith(tail, "\r\n") or Utf8.startsWith(tail, "\n"))
            {
                at += tail[0] == '\r' ? 2 : 1
                continue
            }

            if tail.count < 2
            {
                fail Errors.InvalidFormatError{}
            }

            let high = try mailHex(tail[0])
            let low  = try mailHex(tail[1])
            byte = (high << 4) | low
            at   += 2
        }
        else if headerWord and byte == '_'
        {
            byte = ' '
        }

        if result.count == limit
        {
            fail Errors.OverflowError{}
        }

        result.add(byte)
    }

    return result
}

private func mailBase64(source: string, limit: u64)->Array!{u8} fail
{
    var units   = 0_u64
    var padding = 0_u64
    for byte in source where not Latin1.isSpace(byte)
    {
        if byte == '='
        {
            padding += 1
            if padding > 2
            {
                fail Errors.InvalidFormatError{}
            }
        }
        else if padding or (not (byte < 128 and Latin1.isLetterOrDigit(byte)) and byte != '+' and byte != '/')
        {
            fail Errors.InvalidFormatError{}
        }

        units += 1
    }

    if not units
    {
        return {}
    }

    if units & 3
    {
        fail Errors.InvalidFormatError{}
    }

    if units / 4 * 3 - padding > limit
    {
        fail Errors.OverflowError{}
    }

    return try Base64.decode(source, maxOutputBytes: limit)
}

private func mailCharacters(bytes: [..] const u8, charset: string)->String fail
{
    // A report line displays inert text. Control bytes other than line endings and tabs are invalid.
    for byte in bytes where (byte < 0x20 and byte != '\n' and byte != '\r' and byte != '\t') or byte == 0x7F
    {
        fail Errors.InvalidFormatError{}
    }

    let name = String.toLower(Latin1.trim(charset))
    switch name.toString()
    {
    case "utf-8", "utf8":
        if not Utf8.isValid(bytes)
        {
            fail Errors.InvalidFormatError{}
        }

        return cast(string, bytes)

    case "", "us-ascii", "ascii":
        for byte in bytes where byte >= 0x80
        {
            fail Errors.InvalidFormatError{}
        }

        return cast(string, bytes)

    case "iso-8859-1", "latin1", "latin-1":
        var result: #returntype
        for byte in bytes
        {
            result.append(cast(rune, byte))
        }

        return result

    case "windows-1252", "cp1252":
        return Text.decode(bytes, .Windows1252)
    }

    fail Errors.UnsupportedFormatError{}
}

private func mailEncodedWord(source: string)->struct {text: String, eat: u64} fail
{
    let tail    = source[2 to]     // The caller found `=?` at the start of this slice.
    let nameEnd = Utf8.indexOf(tail, '?'_rune)
    if not nameEnd or nameEnd >= tail.count or tail.count - nameEnd < 4 or tail[nameEnd + 2] != '?'
    {
        fail Errors.InvalidFormatError{}
    }

    let payload = tail[nameEnd + 3 to]
    let end     = Utf8.indexOf(payload, "?=")
    if end == Swag.U64.Max
    {
        fail Errors.InvalidFormatError{}
    }

    let kind = Latin1.toLower(tail[nameEnd + 1])
    var bytes: Array!{u8}
    switch kind
    {
    case 'q': bytes = try mailQuotedPrintable(payload[until end], MailHeaderValueLimit, headerWord: true)
    case 'b': bytes = try mailBase64(payload[until end], MailHeaderValueLimit)
    default:  fail Errors.UnsupportedFormatError{}
    }

    return {try mailCharacters(bytes.toSlice(), tail[until nameEnd]), nameEnd + end + 7}
}

// Keep decoded envelope fields and attachment names on one report row.
func mailSingleLine(source: string)->String
{
    var result: #returntype
    result.reserve(source.count)
    for byte in source
    {
        result += byte < 32 or byte == 127 ? ' '_u8 : byte
    }

    return result
}

// Keeps a decoded body readable: line endings and tabs stay, other control bytes become blanks.
func mailBodyText(source: string)->String
{
    var result: #returntype
    result.reserve(source.count)
    for byte in source
    {
        let control = (byte < 32 and byte != '\n' and byte != '\r' and byte != '\t') or byte == 127
        result += control ? ' '_u8 : byte
    }

    return result
}

private func mailHeaderText(source: string)->String
{
    var result: #returntype
    var remaining    = source
    var previousWord = false
    while remaining.count
    {
        let start = Utf8.indexOf(remaining, "=?")
        if start == Swag.U64.Max
        {
            result += remaining
            break
        }

        let before = remaining[until start]
        let word   = catch mailEncodedWord(remaining[start to])
        {
            result       += remaining[until start + 2]
            remaining    = remaining[start + 2 to]
            previousWord = false
            continue
        }

        if not previousWord or Latin1.trim(before).count
        {
            result += before
        }

        result       += word.text
        remaining    = remaining[start + word.eat to]
        previousWord = true
    }

    // RFC 6532 also permits direct UTF-8 header text. Preserve other bytes with replacement marks.
    return mailSingleLine(Text.decode(result.toSlice(), .Utf8))
}

private func mailAttachmentName(disposition, media: string)->String
{
    let extended = mailParameter(disposition, "filename*")
    if not extended.isEmpty()
    {
        func decode(value: string)->String fail
        {
            let charsetEnd = Utf8.indexOf(value, "'")
            if charsetEnd == Swag.U64.Max
            {
                fail Errors.InvalidFormatError{}
            }

            let rest = value[charsetEnd + 1 to]
            let lang = Utf8.indexOf(rest, "'")
            if lang == Swag.U64.Max
            {
                fail Errors.InvalidFormatError{}
            }

            let bytes = try Url.decodeComponent(rest[lang + 1 to])
            return try mailCharacters(bytes.toSlice(), value[until charsetEnd])
        }

        let name = catch decode(extended) orelse String{}
        if not name.isEmpty()
        {
            return mailSingleLine(name)
        }
    }

    let file = mailParameter(disposition, "filename")
    if not file.isEmpty()
    {
        return mailHeaderText(file)
    }

    return mailHeaderText(mailParameter(media, "name"))
}

// Lists the first lines of a decoded text body, one row per line, and says when the rest is left out.
func reportMailText(report: *Report, text: string)
    where ends report.rows
{
    var at        = 0_u64
    var truncated = false
    for index in MailTextLines where at < text.count
    {
        let line  = mailLine(text, at)
        var shown = Math.min(line.text.count, MailLineLimit)
        while shown and shown < line.text.count and (line.text[shown] & 0xC0) == 0x80
        {
            shown -= 1
        }

        report.derived(Format.toString("%", index + 1), line.text[until shown])
        truncated = truncated or shown < line.text.count
        at        = line.next
    }

    if truncated or at < text.count
    {
        report.note(texts().eml_TextClipped)
    }
}

// Decodes the body of a part from its transfer encoding, failing when it holds more than `limit`
// decoded bytes.
private func mailDecodeTransfer(source, encoding: string, limit: u64)->Array!{u8} fail
{
    let kind = String.toLower(Latin1.trim(encoding))
    var result: #returntype
    switch kind.toString()
    {
    case "base64":
        result = try mailBase64(source, limit)

    case "quoted-printable":
        result = try mailQuotedPrintable(source, limit)

    case "", "7bit", "8bit", "binary":
        if source.count > limit
        {
            fail Errors.OverflowError{}
        }

        result.add(cast([..] const u8, source))

    default:
        fail Errors.UnsupportedFormatError{}
    }

    return result
}

private struct MailReportReader
{
    source:      string
    report:      *Report
    parts:       u64
    decoded:     u64 = MailDecodedLimit
    limited:     bool
    htmlOmitted: bool
}

private impl MailReportReader
{
    mtd transfer(source, encoding: string, limit: u64)->Array!{u8} fail
    {
        let result = try mailDecodeTransfer(source, encoding, Math.min(.decoded, limit))
        .decoded -= result.count
        return result
    }

    mtd plain(head: *const MailHeaders, end: u64, charset, encoding: string)
    {
        let texts = texts()
        .report.beginGroup(texts.eml_PlainText, offset: head.content, length: end - head.content, open: true)
        defer .report.endGroup()

        let bytes = catch .transfer(.source[head.content until end], encoding, MailTextLimit) as error
        {
            .report.note(error is Errors.OverflowError ? texts.eml_InspectionLimit : texts.eml_UnreadablePart)
            return
        }

        let text = catch mailCharacters(bytes.toSlice(), charset) { .report.note(texts.eml_UnreadablePart)
            return
        }
        reportMailText(.report, text)
    }

    mtd attachment(head: *const MailHeaders, end: u64, name, media, encoding: string, complete: bool)
    {
        let texts = texts()
        .report.beginGroup(texts.eml_Attachment, name, mailSingleLine(media), offset: head.content, length: end - head.content, open: true)
        defer .report.endGroup()

        if not complete
        {
            .report.note(texts.eml_IncompletePart)
            return
        }

        // The reader extracts the attachment whatever the inspection budget allowed, within its own bound.
        let kept = catch mailDecodeTransfer(.source[head.content until end], encoding, MailAttachmentBytes - .report.attachmentBytes) orelse Array!{u8}{}

        if kept.count
        {
            discard .report.keepAttachment(name, kept.toSlice())
        }

        let bytes = catch .transfer(.source[head.content until end], encoding, MailDecodedLimit) as error
        {
            .report.note(error is Errors.OverflowError ? texts.eml_InspectionLimit : texts.eml_UnreadablePart)
            return
        }

        .report.derived(texts.eml_DecodedSize, displaySize(bytes.count))
    }

    mtd multipart(start, end, depth: u64, boundary: string)
    {
        let texts = texts()
        if not boundary.count or
           boundary.count > 70 or
           Utf8.contains(boundary, "\r") or
           Utf8.contains(boundary, "\n")
        {
            .report.note(texts.eml_UnreadablePart)
            return
        }

        let marker = Format.toString("--%", boundary)
        var at     = start
        var child  = Swag.U64.Max
        while at < end and not Swag.isCancelled()
        {
            let line       = mailLine(.source[until end], at)
            let boundaryAt = at
            at = line.next
            if not Utf8.startsWith(line.text, marker)
            {
                continue
            }

            let tail    = line.text[marker.count to]
            let closing = Utf8.startsWith(tail, "--") and not Latin1.trim(tail[2 to]).count
            if not closing and Latin1.trim(tail).count
            {
                continue
            }

            if child != Swag.U64.Max
            {
                .child(child, boundaryAt, depth, complete: true)
            }

            if closing or .limited
            {
                return
            }

            child = at
        }

        if not Swag.isCancelled()
        {
            if child != Swag.U64.Max
            {
                .child(child, end, depth, complete: false)
            }

            .report.note(texts.eml_IncompletePart)
        }
    }

    mtd child(start, end, depth: u64, complete: bool)
    {
        if .parts == MailPartLimit or depth >= MailDepthLimit
        {
            .limited = .parts == MailPartLimit
            .report.note(texts().eml_InspectionLimit)
            return
        }

        .parts += 1
        let head = catch MailHeaders.read(.source, start, end) as error
        {
            .report.note(error is Errors.OverflowError ? texts().eml_InspectionLimit : texts().eml_UnreadablePart)
            return
        }

        // Remove the delimiter's introducing line break only after reading the part's headers.
        var bodyEnd = end
        if complete and bodyEnd > head.content and .source[bodyEnd - 1] == '\n'
        {
            bodyEnd -= 1
            if bodyEnd > head.content and .source[bodyEnd - 1] == '\r'
            {
                bodyEnd -= 1
            }
        }

        .entity(ref head, bodyEnd, depth, complete)
    }

    mtd entity(head: *const MailHeaders, end, depth: u64, complete: bool)
    {
        let typeValue   = head.value("content-type")
        let media       = String.toLower(mailToken(typeValue))
        let disposition = head.value("content-disposition")
        let transfer    = head.value("content-transfer-encoding")
        let name        = mailAttachmentName(disposition, typeValue)
        if not name.isEmpty() or Utf8.compare(mailToken(disposition), "attachment", .Latin1NoCase) == 0
        {
            .attachment(head, end, name, media, transfer, complete)
        }
        else if media == "multipart/mixed" or
                media == "multipart/alternative" or
                media == "multipart/related"
        {
            let boundary = mailParameter(typeValue, "boundary")
            .multipart(head.content, end, depth + 1, boundary)
        }
        else if media.isEmpty() or media == "text/plain"
        {
            let charset = mailParameter(typeValue, "charset")
            .plain(head, end, charset, transfer)
            if not complete
            {
                .report.note(texts().eml_IncompletePart)
            }
        }
        else if media == "text/html"
        {
            if not .htmlOmitted
            {
                .report.note(texts().eml_HtmlOmitted)
                .htmlOmitted = true
            }
        }
        else
        {
            .report.note(Format.toString(texts().eml_TypeOmitted, mailSingleLine(media)))
        }
    }
}

// Returns the message length an Apple Mail `.emlx` file declares on its first line, and where the
// message starts. A file that does not begin with a bare decimal count is not an `.emlx`.
private func emlxPrefix(source: string)->struct {length: u64, start: u64, valid: bool}
{
    var result: #returntype
    let line  = mailLine(source[until Math.min(source.count, 32)], 0)
    let count = Latin1.trim(line.text)
    if not count.count or count.count > 10 or line.next == line.text.count
    {
        return result
    }

    var length = 0_u64
    for byte in count
    {
        if byte < '0' or byte > '9'
        {
            return result
        }

        length = length * 10 + cast(u64, byte - '0')
    }

    result.length = length
    result.start  = line.next
    result.valid  = true
    return result
}

// Adds bounded MIME inspection to Binary. A report is derived from inert local bytes only.
//
// An Apple Mail `.emlx` file is the same message behind one line giving its length; the property
// list that follows the message is not part of it.
func reportEml(fileName: string, image: *const BinaryImage, report: *Report)->bool
    where ends report.attachments
    where ends report.rows
{
    let extension = Path.lowercaseExtension(fileName)
    let apple     = extension == ".emlx"
    if (extension != ".eml" and not apple) or Swag.isCancelled()
    {
        return false
    }

    let limit = Math.min(image.bytes.count, MailSourceLimit)
    var start = 0_u64
    var end   = limit
    var whole = image.fileSize
    if apple
    {
        let prefix = emlxPrefix(cast(string, image.bytes[until Math.min(image.bytes.count, 32)]))
        if not prefix.valid or prefix.start > limit
        {
            return false
        }

        start = prefix.start
        whole = prefix.start + prefix.length
        end   = Math.min(limit, whole)
    }

    let name   = apple ? "EMLX" : "EML"
    let source = cast(string, image.bytes[until end])
    let head   = catch MailHeaders.read(source, start, end) as error
    {
        let first = mailLine(source[start until Math.min(source.count, start + 64)], 0).text
        let colon = Utf8.indexOf(first, ':'_rune)
        if colon == Swag.U64.Max
        {
            return false
        }

        let field = String.toLower(first[until colon])
        if field != "from" and
           field != "to" and
           field != "date" and
           field != "subject" and
           field != "mime-version" and
           field != "message-id" and
           field != "received" and
           field != "return-path"
        {
            return false
        }

        report.formatName = name
        report.summary    = name
        report.note(error is Errors.OverflowError ? texts().eml_InspectionLimit : texts().eml_UnreadablePart)
        return true
    }

    if not head.find("from") and
       not head.find("to") and
       not head.find("subject") and
       not head.find("mime-version")
    {
        return false
    }

    let texts   = texts()
    let subject = mailHeaderText(head.value("subject"))
    report.formatName = name
    report.summary    = subject.isEmpty() ? String.from(name) : subject
    report.beginGroup(texts.eml_Envelope, offset: start, length: head.content - start, open: true)
    for label in ["From", "To", "Cc", "Date", "Subject", "Message-ID"]
    {
        if let field = head.find(String.toLower(label))
        {
            let value = mailHeaderText(field.value)
            report.field(field.offset, field.length, label, value)
        }
    }

    report.endGroup()
    var reader   = MailReportReader{source, report}
    let complete = end == whole
    reader.entity(ref head, end, 0, complete)
    if not complete
    {
        report.note(texts.eml_InspectionLimit)
    }

    return true
}
