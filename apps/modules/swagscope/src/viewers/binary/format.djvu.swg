#global internal
#global namespace Viewers.Binary

using Core

private const DjvuComponentLimit = 128_u64
private const DjvuPageChunkLimit = 64_u64

// A DjVu file starts with the signature, an IFF FORM header and a recognized form type.
func isDjvuFile(bytes: [..] const u8)->bool
{
    if bytes.count < 16 or not Utf8.startsWith(bytes, "AT&TFORM")
    {
        return false
    }

    let kind = cast(string, bytes[12 until 16])
    return kind == "DJVU" or kind == "DJVM" or kind == "DJVI"
}

private struct DjvuChunk
{
    kind: string = ""
    start, payload, end: u64
}

private impl DjvuChunk
{
    // A sibling begins on a word boundary. The final chunk may end at the limit without padding.
    mtd const next(limit: u64)->u64 => .end < limit ? .end + (.end & 1) : .end
}

private func djvuChunk(image: *BinaryImage, start, limit: u64)->DjvuChunk
{
    if start > limit or limit - start < 8
    {
        return {}
    }

    let payload = start + 8
    let size    = cast(u64, image.u32At(start + 4))
    if size > limit - payload
    {
        return {}
    }

    return {cast(string, image.bytes[start until start + 4]), start, payload, payload + size}
}

private func djvuFormName(image: *BinaryImage, chunk: DjvuChunk)->string
{
    if chunk.kind != "FORM" or chunk.end - chunk.payload < 4
    {
        return ""
    }

    return cast(string, image.bytes[chunk.payload until chunk.payload + 4])
}

private func reportDjvuPage(image: *BinaryImage, report: *Report, page: DjvuChunk)
{
    var offset = page.payload + 4
    for _ in DjvuPageChunkLimit where offset < page.end and not Swag.isCancelled()
    {
        let chunk = djvuChunk(image, offset, page.end)
        if not chunk.end
        {
            report.note(texts().djvu_InvalidChunk)
            return
        }

        let size  = chunk.end - chunk.payload
        let label = image.fixedTextAt(chunk.start, 4)
        if chunk.kind == "INFO" and size >= 5
        {
            report.beginGroup(label, offset: chunk.start, length: 8 + size, open: true)
            report.numField(chunk.payload, 2, "Width", image.u16At(chunk.payload), "px")
            report.numField(chunk.payload + 2, 2, "Height", image.u16At(chunk.payload + 2), "px")
            let version = image.bytes[chunk.payload + 4]
            let high    = size >= 6 ? image.bytes[chunk.payload + 5] : 255_u8
            report.numField(chunk.payload + 4, high == 255 ? 1 : 2, "Version", cast(u64, version) + (high == 255 ? 0 : cast(u64, high) * 256))
            if size >= 8 and image.bytes[chunk.payload + 7] != 255
            {
                let dpi = cast(u64, image.bytes[chunk.payload + 6]) + cast(u64, image.bytes[chunk.payload + 7]) * 256
                report.numField(chunk.payload + 6, 2, "Resolution", dpi, "dpi")
            }

            report.endGroup()
        }
        else
        {
            report.field(chunk.start, 8 + size, label, displaySize(size))
        }

        offset = chunk.next(page.end)
    }

    if offset < page.end and not Swag.isCancelled()
    {
        report.note(texts().djvu_InspectionLimit)
    }
}

private func reportDjvuBundle(image: *BinaryImage, report: *Report, root: DjvuChunk)
{
    let local     = texts()
    let directory = djvuChunk(image, root.payload + 4, root.end)
    if directory.kind != "DIRM" or directory.end - directory.payload < 3
    {
        report.note(local.djvu_InvalidChunk)
        return
    }

    let flags = image.bytes[directory.payload]
    let count = cast(u64, image.u16At(directory.payload + 1))
    report.beginGroup(local.djvu_Directory, offset: directory.start, length: directory.end - directory.start, open: true)
    report.numField(directory.payload, 1, "Version", flags & 0x7F)
    report.numField(directory.payload + 1, 2, "ComponentCount", count)
    report.endGroup()
    if not (flags & 0x80) or (flags & 0x7F) != 1
    {
        report.note(local.djvu_DirectoryOutsideScope)
        return
    }

    if count > DjvuComponentLimit
    {
        report.note(local.djvu_InspectionLimit)
        return
    }

    let offsets = directory.payload + 3
    if count * 4 > directory.end - offsets
    {
        report.note(local.djvu_InvalidChunk)
        return
    }

    var forms: Array!{DjvuChunk}
    var at = directory.next(root.end)
    for _ in DjvuComponentLimit where at < root.end and not Swag.isCancelled()
    {
        let chunk = djvuChunk(image, at, root.end)
        if not chunk.end
        {
            report.note(local.djvu_InvalidChunk)
            return
        }

        if chunk.kind == "FORM"
        {
            forms.add(chunk)
        }

        at = chunk.next(root.end)
    }

    if at < root.end and not Swag.isCancelled()
    {
        report.note(local.djvu_InspectionLimit)
        return
    }

    var pageNumber = 0_u64
    for index in count where not Swag.isCancelled()
    {
        let field  = offsets + index * 4
        let offset = cast(u64, image.u32At(field))
        var form: DjvuChunk
        for ref member in forms where member.start == offset
        {
            form         = deref member
            member.start = 0
            break
        }

        let kind = djvuFormName(image, form)
        if not kind.count
        {
            report.note(local.djvu_InvalidComponent)
            continue
        }

        if kind == "DJVU"
        {
            pageNumber += 1
            report.beginGroup(Format.toString(local.djvu_Page, pageNumber), kind, offset: form.start, length: form.end - form.start, open: true)
            report.numField(field, 4, "FORMOffset", offset)
            reportDjvuPage(image, report, form)
            report.endGroup()
        }
        else
        {
            report.field(form.start, form.end - form.start, image.fixedTextAt(form.payload, 4), displaySize(form.end - form.payload))
        }
    }
}

// Reads container structure and page geometry without expanding compressed image or text chunks.
func reportDjvu(image: *BinaryImage, report: *Report)
    where ends report.rows
{
    let local = texts()
    image.bigEndian   = true
    report.formatName = "DjVu"
    report.summary    = local.djvu_Document
    let end = 12 + cast(u64, image.u32At(8))
    if end > image.fileSize
    {
        image.truncated = true
        return
    }

    if end > image.bytes.count
    {
        report.note(local.djvu_InspectionLimit)
        return
    }

    let root = djvuChunk(image, 4, end)
    let kind = djvuFormName(image, root)
    if not kind.count
    {
        report.note(local.djvu_InvalidChunk)
        return
    }

    report.beginGroup(kind, offset: root.start, length: root.end - root.start, open: true)
    defer report.endGroup()
    report.field(0, 4, "Signature", "AT&T")
    report.sizeField(8, 4, "FORMSize", root.end - root.payload)
    switch kind
    {
    case "DJVU": reportDjvuPage(image, report, root)
    case "DJVM": reportDjvuBundle(image, report, root)
    }
}
