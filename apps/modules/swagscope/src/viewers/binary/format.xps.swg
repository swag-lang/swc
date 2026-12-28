#global internal
#global namespace Viewers.Binary

using Core, Pixel

private const XpsNamespace     = "http://schemas.microsoft.com/xps/2005/06"
private const OpenXpsNamespace = "http://schemas.openxps.org/oxps/v1.0"
private const XpsRelation      = "http://schemas.microsoft.com/xps/2005/06/fixedrepresentation"
private const OpenXpsRelation  = "http://schemas.openxps.org/oxps/v1.0/fixedrepresentation"
private const OpcRelations     = "http://schemas.openxmlformats.org/package/2006/relationships"
private const OpcTypes         = "http://schemas.openxmlformats.org/package/2006/content-types"
private const XpsMemberLimit   = 4096_u64
private const XpsPageLimit     = 128_u64
private const XpsDocumentLimit = 32_u64
private const XpsPartLimit     = 1024 * 1024_u64
private const XpsXmlLimit      = 8 * 1024 * 1024_u64
private const XpsTokenLimit    = 8192_u64
private const XpsPathLimit     = 512_u64
private const XpsPreviewPages  = 2_u64
private const XpsPreviewSide   = 320.0_f32
private const XpsCoordinateMax = 16_384.0_f32
private const XpsGeometryLimit = 32 * 1024_u64
private const XpsPointLimit    = 4096_u64

private struct XpsMarkup
{
    scanner: Package.Scanner
    tokens:  u64
    depth:   u32
}

// OPC and XPS references are unqualified attributes. A foreign prefix has no meaning here.
private func xpsAttribute(token: *const Package.Token, name: string)->string
{
    for ref attribute in token.attributes where attribute.name == name
    {
        return attribute.value()
    }

    return ""
}

private impl XpsMarkup
{
    mtd nextToken(token: *Package.Token)->bool fail
    {
        if Swag.isCancelled()
        {
            fail Errors.InvalidFormatError{}
        }

        if not .scanner.next(token)
        {
            return false
        }

        .tokens += 1
        if .tokens > XpsTokenLimit
        {
            fail Errors.OverflowError{}
        }

        return true
    }

    mtd open(name, uri: string, token: *Package.Token) fail
    {
        while try .nextToken(token)
        {
            if token.kind != .Start
            {
                continue
            }

            if token.name == name and
               xpsAttribute(token, "xmlns") == uri and
               not xpsAttribute(token, "xml:base").count
            {
                .depth = token.empty ? 0 : 1
                return
            }

            break
        }

        fail Errors.InvalidFormatError{}
    }

    mtd nextChild(token: *Package.Token)->bool fail
    {
        while .depth and (try .nextToken(token))
        {
            if token.kind == .End
            {
                .depth -= 1
            }
            else if token.kind == .Start
            {
                let direct = .depth == 1
                if not token.empty
                {
                    .depth += 1
                }

                if direct
                {
                    return true
                }
            }
        }

        return false
    }
}

private struct XpsReader
{
    parts:         Package.PartReader
    xmlBytes:      u64 = XpsXmlLimit
    geometryBytes: u64 = XpsGeometryLimit
    points:        u64 = XpsPointLimit
}

private struct XpsPackage
{
    uri:   string = ""
    pages: Array!{String}
}

private struct XpsPage
{
    size:           Math.Point
    preview:        Image
    previewLimited: bool
}

private func xpsTarget(directory, reference: string)->String fail
{
    if not reference.count or
       reference.count > XpsPathLimit or
       Utf8.contains(reference, "//") or
       Utf8.contains(reference, ":") or
       Utf8.contains(reference, "%") or
       Utf8.contains(reference, "#") or
       Utf8.contains(reference, "?") or
       Utf8.endsWith(reference, "/")
    {
        fail Errors.InvalidFormatError{}
    }

    let path = Package.resolveRelationshipTarget(directory, reference)
    if path.isEmpty() or path.count > XpsPathLimit
    {
        fail Errors.InvalidFormatError{}
    }

    return path
}

private impl XpsReader
{
    mtd text(path: string)->String fail
    {
        let entry = .parts.tryFindEntry(path)
        if not entry or entry.isDirectory or entry.isLink() or entry.isTar or entry.isGzip
        {
            fail Errors.InvalidFormatError{}
        }

        if entry.uncompressedSize > Math.min(.xmlBytes, XpsPartLimit) or entry.compressedSize > XpsPartLimit
        {
            fail Errors.OverflowError{}
        }

        .xmlBytes -= entry.uncompressedSize
        return try .parts.text(path, limit: XpsPartLimit)
    }

    mtd references(path, uri, root, child: string, limit: u64)->Array!{String} fail
    {
        let source = try .text(path)
        let folder = Package.parentPath(path)
        var reader = XpsMarkup{scanner: Package.Scanner.create(source)}
        var token: Package.Token
        try reader.open(root, uri, ref token)
        var result: #returntype
        while try reader.nextChild(ref token)
        {
            let childUri = xpsAttribute(ref token, "xmlns")
            if token.name != child or
               (childUri.count and childUri != uri) or
               xpsAttribute(ref token, "xml:base").count
            {
                fail Errors.InvalidFormatError{}
            }

            if result.count == limit
            {
                fail Errors.OverflowError{}
            }

            result.add(try xpsTarget(folder, xpsAttribute(ref token, "Source")))
        }

        if result.isEmpty()
        {
            fail Errors.InvalidFormatError{}
        }

        return result
    }

    mtd open()->XpsPackage fail
    {
        let types       = try .text("[Content_Types].xml")
        var typesReader = XpsMarkup{scanner: Package.Scanner.create(types)}
        var typesToken: Package.Token
        try typesReader.open("Types", OpcTypes, ref typesToken)

        let source = try .text("_rels/.rels")
        var reader = XpsMarkup{scanner: Package.Scanner.create(source)}
        var token: Package.Token
        try reader.open("Relationships", OpcRelations, ref token)
        var result:   #returntype
        var sequence: String
        while try reader.nextChild(ref token)
        {
            let kind = xpsAttribute(ref token, "Type")
            if token.name != "Relationship" or (kind != XpsRelation and kind != OpenXpsRelation)
            {
                continue
            }

            let mode = xpsAttribute(ref token, "TargetMode")
            let uri  = xpsAttribute(ref token, "xmlns")
            if sequence.count or
               (mode.count and mode != "Internal") or
               (uri.count and uri != OpcRelations) or
               xpsAttribute(ref token, "xml:base").count or
               not xpsAttribute(ref token, "Id").count
            {
                fail Errors.InvalidFormatError{}
            }

            result.uri = kind == XpsRelation ? XpsNamespace : OpenXpsNamespace
            sequence   = try xpsTarget("", xpsAttribute(ref token, "Target"))
        }

        if sequence.isEmpty()
        {
            fail Errors.InvalidFormatError{}
        }

        let documents = try .references(sequence, result.uri, "FixedDocumentSequence", "DocumentReference", XpsDocumentLimit)
        for ref document in documents
        {
            let pages = try .references(deref document, result.uri, "FixedDocument", "PageContent", XpsPageLimit - result.pages.count)
            result.pages.add(pages.toSlice())
        }

        return result
    }
}

private func xpsNumber(source: string)->f32 fail
{
    let trimmed = Latin1.trim(source)
    let number  = try StrConv.parseF32Invariant(trimmed)
    if number.eat != trimmed.count or
       number.ovf or
       not Math.isFinite(number.value) or
       Math.abs(number.value) > XpsCoordinateMax
    {
        fail Errors.InvalidFormatError{}
    }

    return number.value
}

private struct XpsPath
{
    source: string
    offset: u64
}

private impl XpsPath
{
    mtd skipSeparators()
    {
        while .offset < .source.count and (Latin1.isSpace(.source[.offset]) or .source[.offset] == ',')
        {
            .offset += 1
        }
    }

    mtd number()->f32 fail
    {
        .skipSeparators()
        let number = try StrConv.parseF32Invariant(.source[.offset to])
        if not number.eat or
           number.ovf or
           not Math.isFinite(number.value) or
           Math.abs(number.value) > XpsCoordinateMax
        {
            fail Errors.InvalidFormatError{}
        }

        .offset += number.eat
        return number.value
    }

    mtd point(scale: f32, remaining: *u64)->Math.Point fail
    {
        if not deref remaining
        {
            fail Errors.OverflowError{}
        }

        deref remaining -= 1
        let x = try .number()
        let y = try .number()
        return {x * scale, y * scale}
    }
}

// The preview accepts closed absolute polygons with solid fills. Draw source values only after
// parsing them as finite coordinates and an ARGB color. No authored strings reach the painter.
private func paintXpsPath(canvas: *ImageCanvas, token: *const Package.Token, scale: f32, remainingBytes, remainingPoints: *u64) fail
{
    for ref attribute in token.attributes
    {
        if attribute.name != "Fill" and
           attribute.name != "Data" and
           attribute.name != "Name" and
           attribute.name != "x:Name"
        {
            fail Errors.InvalidFormatError{}
        }
    }

    let fill = xpsAttribute(token, "Fill")
    if (fill.count != 7 and fill.count != 9) or fill[0] != '#'
    {
        fail Errors.InvalidFormatError{}
    }

    var color = try StrConv.toU32(Format.toString("0x%", fill[1 to]))
    if fill.count == 7
    {
        color |= 0xFF000000
    }

    var data = Latin1.trim(xpsAttribute(token, "Data"))
    if not data.count
    {
        fail Errors.InvalidFormatError{}
    }

    if data.count > deref remainingBytes
    {
        fail Errors.OverflowError{}
    }

    deref remainingBytes -= data.count
    var rule = PathFillRule.EvenOdd
    if Utf8.startsWith(data, "F0") or Utf8.startsWith(data, "F1")
    {
        rule = data[1] == '0' ? .EvenOdd : .NonZero
        data = Latin1.trim(data[2 to])
    }

    if not data.count or data[0] != 'M'
    {
        fail Errors.InvalidFormatError{}
    }

    var commands = XpsPath{data, 1}
    var contours: LinePathList
    let contour  = contours.newPath()
    let start    = try commands.point(scale, remainingPoints)
    contour.start(start.x, start.y)
    for index in 256
    {
        commands.skipSeparators()
        if commands.offset == data.count
        {
            break
        }

        let command = data[commands.offset]
        if command == 'Z' or command == 'z'
        {
            commands.offset += 1
            commands.skipSeparators()
            if index >= 2 and commands.offset == data.count
            {
                contour.lineTo(start.x, start.y)
                contour.close()
                canvas.painter.fillPath(ref contours, Color.fromArgb(color), rule)
                return
            }

            break
        }

        if command == 'L'
        {
            commands.offset += 1
        }

        let point = try commands.point(scale, remainingPoints)
        contour.lineTo(point.x, point.y)
    }

    fail Errors.InvalidFormatError{}
}

private impl XpsReader
{
    mtd page(path, uri: string, withPreview: bool)->XpsPage fail
    {
        let source = try .text(path)
        var reader = XpsMarkup{scanner: Package.Scanner.create(source)}
        var token: Package.Token
        try reader.open("FixedPage", uri, ref token)

        var result: #returntype
        result.size = {try xpsNumber(xpsAttribute(ref token, "Width")), try xpsNumber(xpsAttribute(ref token, "Height"))}
        if result.size.x <= 0 or result.size.y <= 0
        {
            fail Errors.InvalidFormatError{}
        }

        if not withPreview
        {
            return result
        }

        for ref attribute in token.attributes
        {
            if attribute.name != "Width" and
               attribute.name != "Height" and
               attribute.name != "xml:lang" and
               attribute.name != "Name" and
               attribute.name != "x:Name" and
               attribute.name != "xmlns" and
               not Utf8.startsWith(attribute.name, "xmlns:")
            {
                return result
            }
        }

        let side   = Math.max(result.size.x, result.size.y)
        let scale  = Math.min(XpsPreviewSide / side, 1)
        let width  = cast(s32, Math.max(Math.round(result.size.x * scale), 1))
        let height = cast(s32, Math.max(Math.round(result.size.y * scale), 1))
        var canvas = try ImageCanvas.create(width, height)
        canvas.clear(Color.fromArgb(Argb.White))
        var paths = 0_u64
        while try reader.nextChild(ref token)
        {
            if token.name != "Path" or not token.empty
            {
                return result
            }

            if paths == 128
            {
                result.previewLimited = true
                return result
            }

            catch paintXpsPath(ref canvas, ref token, scale, ref .geometryBytes, ref .points) as error
            {
                result.previewLimited = error is Errors.OverflowError
                return result
            }

            paths += 1
        }

        result.preview = try canvas.toImage()
        return result
    }
}

// Adds an optional fixed-document report to the existing Binary inspection of a ZIP package.
// Archive remains the default viewer and can inspect raw members independently of this report.
func reportXpsPackage(fileName: string, size: u64, report: *Report, previews: *Array!{Preview})
    where ends previews
    where ends report.rows
{
    let suffix = Path.lowercaseExtension(fileName)
    if (suffix != ".xps" and suffix != ".oxps") or Swag.isCancelled()
    {
        return
    }

    let texts = texts()
    if size > LoadLimit
    {
        report.note(texts.xps_InspectionLimit)
        return
    }

    let archive = catch Archive.Zip.load(fileName) { report.note(texts.xps_InvalidPackage)
        return
    }
    if archive.entries.count > XpsMemberLimit
    {
        report.note(texts.xps_InspectionLimit)
        return
    }

    for ref entry, index in archive.entries where index
    {
        if Text.compareNames(archive.entries[index - 1].path.toSlice(), entry.path.toSlice(), {natural: false}) == 0
        {
            report.note(texts.xps_InvalidPackage)
            return
        }
    }

    var reader = XpsReader{parts: Package.PartReader{fileName, ref archive, texts.xps_InvalidPackage, texts.xps_InspectionLimit, opcNames: true}}
    let fixed  = catch reader.open() as error
    {
        report.note(error is Errors.OverflowError ? texts.xps_InspectionLimit : texts.xps_InvalidPackage)
        return
    }

    let formatName = fixed.uri == XpsNamespace ? "XPS" : "OpenXPS"
    report.formatName = formatName
    report.summary    = Format.toString("% · %", formatName, countText(fixed.pages.count, texts.word_Page, texts.word_Pages))
    report.beginGroup(texts.xps_Pages, Format.toString("%", fixed.pages.count), open: true)
    defer report.endGroup()
    for ref path, index in fixed.pages
    {
        if Swag.isCancelled()
        {
            return
        }

        let member = reader.parts.tryFindEntry(deref path)
        let label  = Format.toString(texts.xps_PageNumber, index + 1)
        report.beginGroup(label, deref path, offset: member?.localOffset orelse Swag.U64.Max, open: true)
        defer report.endGroup()

        let withPreview = index < XpsPreviewPages
        var page        = catch reader.page(deref path, fixed.uri, withPreview) as error
        {
            report.note(error is Errors.OverflowError ? texts.xps_InspectionLimit : texts.xps_InvalidPage)
            continue
        }

        report.derived("Width", Format.toString("%{f2}", page.size.x), texts.xps_PageUnits)
        report.derived("Height", Format.toString("%{f2}", page.size.y), texts.xps_PageUnits)
        if page.preview.isValid()
        {
            previews.add(Preview{#move page.preview, label})
        }
        else if withPreview
        {
            report.note(page.previewLimited ? texts.xps_InspectionLimit : texts.xps_OmittedPreview)
        }
    }

    if fixed.pages.count > XpsPreviewPages
    {
        report.note(Format.toString(texts.xps_PreviewLimit, XpsPreviewPages))
    }
}
