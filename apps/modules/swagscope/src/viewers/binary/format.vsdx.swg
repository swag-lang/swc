#global internal
#global namespace Viewers.Binary

using Core

private const VisioNamespace      = "http://schemas.microsoft.com/office/visio/2012/main"
private const VisioLinkNamespace  = "http://schemas.microsoft.com/visio/2010/relationships/"
private const VisioOpcNamespace   = "http://schemas.openxmlformats.org/package/2006/relationships"
private const VisioTypeNamespace  = "http://schemas.openxmlformats.org/package/2006/content-types"
private const VisioIdNamespace    = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
private const VisioDocumentPart   = "visio/document.xml"
private const VisioPagesPart      = "visio/pages/pages.xml"
private const VisioPagesDirectory = "visio/pages"
private const VisioMemberLimit    = 4096_u64
private const VisioPageLimit      = 32_u64
private const VisioLabelLimit     = 16_u64
private const VisioPartLimit      = 256 * 1024_u64
private const VisioXmlLimit       = 2 * 1024 * 1024_u64

private struct VisioReader
{
    parts:    Package.PartReader
    xmlBytes: u64 = VisioXmlLimit
}

private func visioLocalName(qualified: string)->string
{
    let colon = Utf8.indexOf(qualified, ":")
    return colon == Swag.U64.Max ? qualified : qualified[colon + 1 to]
}

private func visioElement(document: *const XmlTree.Document, index: u64, name: string, uri = VisioNamespace)->bool
{
    return document.namespaceName(index) == uri and visioLocalName(document.name(index)) == name
}

private func visioAttribute(document: *const XmlTree.Document, index: u64, name: string, uri: string = "")->string
{
    let element = ref document.elements[index]
    for attribute in element.firstAttribute until element.firstAttribute + element.attributeCount
    {
        if document.attributeNamespace(attribute) == uri and visioLocalName(document.attributeName(attribute)) == name
        {
            return document.attributeValue(attribute)
        }
    }

    return ""
}

private func visioTarget(directory, reference: string)->String
{
    if reference.count > 512 or
       Utf8.contains(reference, ":") or
       Utf8.contains(reference, "%") or
       Utf8.contains(reference, "?") or
       Utf8.contains(reference, "#")
    {
        return {}
    }

    return Package.resolveRelationshipTarget(directory, reference)
}

private impl VisioReader
{
    mtd read(path, name: string, uri = VisioNamespace)->XmlTree.Document fail
    {
        let entry = .parts.tryFindEntry(path)
        if not entry or
           entry.isDirectory or
           entry.isLink() or
           entry.isTar or
           entry.isGzip or
           Swag.isCancelled()
        {
            fail Errors.InvalidFormatError{}
        }

        if entry.uncompressedSize > Math.min(.xmlBytes, VisioPartLimit) or entry.compressedSize > VisioPartLimit
        {
            fail Errors.OverflowError{}
        }

        .xmlBytes -= entry.uncompressedSize
        let source = try .parts.text(path, limit: VisioPartLimit)
        let result = try XmlTree.Document.fromBytes(cast([..] const u8, source.toString()))
        if not visioElement(ref result, 0, name, uri)
        {
            fail Errors.InvalidFormatError{}
        }

        return result
    }

    // Keeps each ID unique. Only internal relationships of the requested kind carry a target.
    mtd links(path, directory, kind: string)->HashTable!{String, String} fail
    {
        let document = try .read(path, "Relationships", VisioOpcNamespace)
        var expected = String.from(VisioLinkNamespace)
        expected += kind
        var result: #returntype
        for ref element, index in document.elements where element.parent == 0 and visioElement(ref document, index, "Relationship", VisioOpcNamespace)
        {
            if Swag.isCancelled()
            {
                fail Errors.InvalidFormatError{}
            }

            let id   = String.from(visioAttribute(ref document, index, "Id"))
            let mode = visioAttribute(ref document, index, "TargetMode")
            if id.isEmpty() or result.contains(id)
            {
                fail Errors.InvalidFormatError{}
            }

            var target: String
            if (not mode.count or mode == "Internal") and visioAttribute(ref document, index, "Type") == expected
            {
                target = visioTarget(directory, visioAttribute(ref document, index, "Target"))
            }

            result.add(id, target)
        }

        return result
    }

    mtd requireLink(path, directory, kind, destination: string) fail
    {
        let links = try .links(path, directory, kind)
        for _, target in links where deref target == destination
        {
            return
        }

        fail Errors.InvalidFormatError{}
    }

    mtd pages()->XmlTree.Document fail
    {
        let types      = try .read("[Content_Types].xml", "Types", VisioTypeNamespace)
        var hasDrawing = false
        var hasPages   = false
        for ref element, index in types.elements where element.parent == 0 and visioElement(ref types, index, "Override", VisioTypeNamespace)
        {
            let part = visioAttribute(ref types, index, "PartName")
            let kind = visioAttribute(ref types, index, "ContentType")
            hasDrawing = hasDrawing or (part == "/visio/document.xml" and kind == "application/vnd.ms-visio.drawing.main+xml")
            hasPages   = hasPages or (part == "/visio/pages/pages.xml" and kind == "application/vnd.ms-visio.pages+xml")
        }

        if not hasDrawing or not hasPages
        {
            fail Errors.InvalidFormatError{}
        }

        try .requireLink("_rels/.rels", "", "document", VisioDocumentPart)
        discard try .read(VisioDocumentPart, "VisioDocument")
        try .requireLink("visio/_rels/document.xml.rels", "visio", "pages", VisioPagesPart)
        return try .read(VisioPagesPart, "Pages")
    }

    // Counts declared page relationships without reading or exposing their targets.
    mtd omittedResources(page: string)->u64 fail
    {
        let part = Format.toString("%/_rels/%.rels", VisioPagesDirectory, Path.fileName(page) orelse "")
        if not .parts.tryFindEntry(part)
        {
            return 0
        }

        let document = try .read(part, "Relationships", VisioOpcNamespace)
        var count    = 0_u64
        for ref item, index in document.elements where item.parent == 0 and visioElement(ref document, index, "Relationship", VisioOpcNamespace)
        {
            count += 1
        }

        return count
    }
}

private func visioInspectionLimit(error: maybe any)->bool => error is Errors.OverflowError or error is Errors.UnsupportedFormatError

private func reportVisioPage(reader: *VisioReader, report: *Report, path: string)
{
    let texts = texts()
    let page  = catch reader.read(path, "PageContents") as error
    {
        if not Swag.isCancelled()
        {
            report.note(visioInspectionLimit(error) ? texts.visio_InspectionLimit : texts.visio_InvalidPage)
        }

        return
    }

    var shapes, labels, shown: u64
    for ref element, index in page.elements
    {
        if Swag.isCancelled()
        {
            return
        }

        if visioElement(ref page, index, "Shape")
        {
            shapes += 1
        }
        else if not element.summary.isEmpty() and
                element.parent != Swag.U64.Max and
                visioElement(ref page, index, "Text") and
                visioElement(ref page, element.parent, "Shape")
        {
            labels += 1
            if shown < VisioLabelLimit
            {
                report.derived(texts.visio_ShapeLabel, element.summary)
                shown += 1
            }
        }
    }

    report.listCut(shown, labels)
    report.derived(texts.visio_OmittedShapes, Format.toString("%", shapes))
    let resources = catch reader.omittedResources(path) as error
    {
        if not Swag.isCancelled()
        {
            report.note(visioInspectionLimit(error) ? texts.visio_InspectionLimit : texts.visio_InvalidPage)
        }

        return
    }

    report.derived(texts.visio_OmittedResources, Format.toString("%", resources))
}

// Adds a read-only report of the conventional VSDX package layout in declared page order.
func reportVsdxPackage(fileName: string, size: u64, report: *Report)
    where ends report.rows
{
    if Path.lowercaseExtension(fileName) != ".vsdx" or Swag.isCancelled()
    {
        return
    }

    let texts = texts()
    if size > LoadLimit
    {
        report.note(texts.visio_InspectionLimit)
        return
    }

    let archive = catch Archive.Zip.load(fileName) { report.note(texts.visio_InvalidPackage)
        return
    }
    if archive.entries.count > VisioMemberLimit
    {
        report.note(texts.visio_InspectionLimit)
        return
    }

    for ref entry, index in archive.entries where index
    {
        if Text.compareNames(archive.entries[index - 1].path.toSlice(), entry.path.toSlice(), {natural: false}) == 0
        {
            report.note(texts.visio_InvalidPackage)
            return
        }
    }

    var reader = VisioReader{parts: Package.PartReader{fileName, ref archive, texts.visio_InvalidPackage, texts.visio_InspectionLimit, opcNames: true}}
    let pages  = catch reader.pages() as error
    {
        if not Swag.isCancelled()
        {
            report.note(visioInspectionLimit(error) ? texts.visio_InspectionLimit : texts.visio_InvalidPackage)
        }

        return
    }

    var order: Array!{u64}
    var count = 0_u64
    for ref element, index in pages.elements where element.parent == 0 and visioElement(ref pages, index, "Page")
    {
        count += 1
        if order.count < VisioPageLimit
        {
            order.add(index)
        }
    }

    report.formatName = "VSDX"
    report.summary    = Format.toString("VSDX · %", countText(count, texts.word_Page, texts.word_Pages))
    report.beginGroup(texts.visio_Pages, Format.toString("%", count), open: true)
    defer report.endGroup()
    let links = catch reader.links("visio/pages/_rels/pages.xml.rels", VisioPagesDirectory, "page") as error
    {
        if not Swag.isCancelled()
        {
            report.note(visioInspectionLimit(error) ? texts.visio_InspectionLimit : texts.visio_InvalidPackage)
        }

        return
    }

    for index, ordinal in order
    {
        if Swag.isCancelled()
        {
            return
        }

        let name    = visioAttribute(ref pages, index, "Name")
        let display = name.count ? name : visioAttribute(ref pages, index, "NameU")
        let number  = Format.toString(texts.visio_PageNumber, ordinal + 1)
        let title   = display.count ? XmlTree.previewText(display) : number
        report.beginGroup(title, display.count ? number.toString() : "", open: true)
        defer report.endGroup()

        var id: String
        for child in index + 1 until pages.elements.count
        {
            let element = ref pages.elements[child]
            if element.nameStart >= pages.elements[index].end
            {
                break
            }

            if element.parent == index and visioElement(ref pages, child, "Rel")
            {
                id = String.from(visioAttribute(ref pages, child, "id", VisioIdNamespace))
                break
            }
        }

        let path = links.tryFind(id)?.value orelse ""
        if Package.parentPath(path) != VisioPagesDirectory or
           not Utf8.endsWith(path, ".xml") or
           path == VisioPagesPart
        {
            report.note(texts.visio_InvalidPage)
            continue
        }

        reportVisioPage(ref reader, report, path)
    }

    report.listCut(order.count, count)
}
