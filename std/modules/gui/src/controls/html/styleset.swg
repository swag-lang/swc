#global #[Swag.StrictSafety]
#global internal

using Core

// The style rules a document is drawn with: the ones the host imposes, then the document's own.
//
// A completed style node is immutable while a streaming parser appends the rest of the document,
// so its rules remain in the sheet until a new document or host width.
struct HtmlStyleSet
{
    sheet:                HtmlStyleSheet
    styleFiles:           HtmlStyleFiles
    parsedStyleNodes:     HashTable!{u32, bool}
    styleSheetWidth = -1_f32
    styleSheetReaderMode: bool
    styleSheetAuthored:   bool
    readerStylesReady:    bool
}

impl HtmlStyleSet
{
    // Forgets the rules of a document that is being replaced.
    mtd clear()
        where ends .sheet
        where ends .parsedStyleNodes
    {
        .sheet.clear()
        .parsedStyleNodes.clear()
        .styleSheetWidth = -1
    }

    // Appends the stylesheets that became complete since the previous call. `source` resolves the
    // linked ones and `baseChanged` tells that it moved, which starts the set again.
    mtd collect(document: *const HtmlDocument, documentStyle: HtmlStyle, readerMode: bool, source: HtmlStyleSource, baseChanged = false)
        where ends .sheet
        where ends .styleFiles
        where ends .parsedStyleNodes
        where ends any HtmlStyleFiles.active
        where ends any HtmlStyleFiles.urls
    {
        // A reading measure the host asked for applies before anything the document says. A host
        // showing arbitrary web pages sets `pageOwnsWidth`: a page with an authored stylesheet owns
        // its columns, centering and margins, and narrowing its body would pin it to the left of a
        // wide viewport, which a browser never does.
        let authored = hasAuthoredStyleSheet(document)
        if baseChanged or
           .styleSheetWidth != documentStyle.maxContentWidth or
           .styleSheetReaderMode != readerMode or
           .styleSheetAuthored != authored
        {
            .sheet.clear()
            .styleFiles = {}
            .parsedStyleNodes.clear()
            .styleSheetWidth      = documentStyle.maxContentWidth
            .styleSheetReaderMode = readerMode
            .styleSheetAuthored   = authored
            .readerStylesReady    = false

            // The quotation marks a browser puts around <q>.
            .sheet.parse("q::before { content: open-quote } q::after { content: close-quote }")
            if .styleSheetWidth > 0 and not (authored and documentStyle.pageOwnsWidth)
            {
                .sheet.parse(Format.toString("body { max-width: %px; margin-left: auto; margin-right: auto }", .styleSheetWidth).toString())
            }
        }

        let parsedStyleCount = .parsedStyleNodes.count
        .appendStyleSheets(document, 0, source)
        if .parsedStyleNodes.count != parsedStyleCount
        {
            .readerStylesReady = false
        }

        if readerMode and not .readerStylesReady
        {
            // This reader sheet is appended after the page's sheets. It uses the same parsed DOM
            // and links, while giving semantic reading blocks a predictable measure and hiding
            // common page furniture. Scripts remain inert in both modes.
            .sheet.parse(HtmlReaderStyleSheet)
            .readerStylesReady = true
        }
    }

    // Reports whether the document carries a stylesheet of its own, inline or linked.
    private func hasAuthoredStyleSheet(document: *const HtmlDocument)->bool
    {
        for index in document.nodes.count
        {
            let element = cast(u32, index)
            let node    = document.constNode(element)
            if node.kind != .Element
            {
                continue
            }

            if node.tag == .Style or (node.tag == .Link and isStyleSheetLink(document, element))
            {
                return true
            }
        }

        return false
    }

    private mtd appendStyleSheets(document: *const HtmlDocument, node: u32, source: HtmlStyleSource)
        where ends .sheet
        where ends .parsedStyleNodes
        where ends any HtmlStyleFiles.active
        where ends any HtmlStyleFiles.urls
    {
        let current = document.constNode(node)
        if current.tag == .Svg
        {
            return
        }

        if current.kind == .Element
        {
            if current.tag == .Style
            {
                if .parsedStyleNodes.tryFind(node)
                {
                    return
                }

                if document.appendInlineStyleSheet(node, ref .sheet, source)
                {
                    .parsedStyleNodes.add(node, true)
                }

                return
            }

            if current.tag == .Link and isStyleSheetLink(document, node)
            {
                if .parsedStyleNodes.tryFind(node)
                {
                    return
                }

                .appendExternalStyleSheet(document, node, source)
                .parsedStyleNodes.add(node, true)
                return
            }
        }

        for child in document.children(node)
        {
            .appendStyleSheets(document, child, source)
        }
    }

    private func isStyleSheetLink(document: *const HtmlDocument, node: u32)->bool
    {
        for part in Tokenize.split(document.attribute(node, "rel"), ' '_u8) where Utf8.compare(part, "stylesheet", .Latin1NoCase) == 0
        {
            return true
        }

        return false
    }

    // Reads a linked stylesheet relative to the document's resource base.
    //
    // Only a relative or absolute local path is followed; a document is displayed without
    // reaching the network, whatever it links to.
    private mtd appendExternalStyleSheet(document: *const HtmlDocument, node: u32, source: HtmlStyleSource)
        where ends .sheet
        where ends any HtmlStyleFiles.active
        where ends any HtmlStyleFiles.urls
    {
        let href = document.attribute(node, "href")
        if not href.count or not source.directory.count
        {
            return
        }

        .sheet.appendStyleResource(href, document.attribute(node, "media"), source)
    }
}
