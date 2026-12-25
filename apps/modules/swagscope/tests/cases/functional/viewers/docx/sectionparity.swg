#global private

using Core, Gui, Viewers

private struct SectionStart
{
    earlierPages:   u64
    type:           string
    restart:        u64
    laterPage:      u64
    laterNumber:    u64
    paragraphBreak: bool
}

private func parityDocument(start: SectionStart, fileName: string) fail
{
    const WordNs = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    const RelNs  = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    var entries: [12] ZipFixtureEntry
    entries[0].name = "word/document.xml"
    entries[1].name = "word/_rels/document.xml.rels"
    entries[2].name = "word/settings.xml"
    entries[3].name = "word/footnotes.xml"
    entries[2].plain.add(Format.toString("""<w:settings xmlns:w="%"><w:evenAndOddHeaders/></w:settings>""", WordNs))
    entries[3].plain.add(Format.toString("""<w:footnotes xmlns:w="%"><w:footnote w:id="1"><w:p><w:r><w:t>Note attached to later body</w:t></w:r></w:p></w:footnote></w:footnotes>""", WordNs))
    entries[10].name = "_rels/.rels"
    entries[10].plain.add(Format.toString("""

        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="document" Type="%/officeDocument" Target="word/document.xml"/>
        </Relationships>
        """, RelNs))
    entries[11].name = "[Content_Types].xml"
    var contentTypes = String.from("""

        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>
        <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
        """)

    var relationships = String.from("""<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">""")
    for kind in ["settings", "footnotes"]
    {
        relationships += Format.toString("""<Relationship Id="%" Type="%/%" Target="%.xml"/>""", kind, RelNs, kind, kind)
        contentTypes  += Format.toString("""<Override PartName="/word/%.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.%+xml"/>""", kind, kind)
    }

    var references: String
    for kind, kindIndex in ["header", "footer"]
    {
        let tag = kindIndex ? "ftr" : "hdr"
        for variant, variantIndex in ["first", "even", "default"]
        {
            let name = Format.toString("%-%", kind, variant)
            let slot = 4 + 3 * kindIndex + variantIndex
            entries[slot].name = Format.toString("word/%.xml", name)
            entries[slot].plain.add(Format.toString("""<w:% xmlns:w="%"><w:p><w:r><w:t>% </w:t></w:r><w:fldSimple w:instr="PAGE"><w:r><w:t>99</w:t></w:r></w:fldSimple><w:r><w:t> of </w:t></w:r><w:fldSimple w:instr="NUMPAGES"><w:r><w:t>99</w:t></w:r></w:fldSimple></w:p></w:%>""", tag, WordNs, name, tag))
            relationships += Format.toString("""<Relationship Id="%" Type="%/%" Target="%.xml"/>""", name, RelNs, kind, name)
            contentTypes  += Format.toString("""<Override PartName="/word/%.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.%+xml"/>""", name, kind)
            references    += Format.toString("""<w:%Reference w:type="%" r:id="%"/>""", kind, variant, name)
        }
    }

    relationships += "</Relationships>"
    entries[1].plain.add(relationships)
    contentTypes += "</Types>"
    entries[11].plain.add(contentTypes)

    const EarlierLayout = """<w:pgSz w:w="12240" w:h="15840"/><w:pgMar w:top="1440" w:right="720" w:bottom="1440" w:left="720"/>"""
    let restart = start.restart ? Format.toString("""<w:pgNumType w:start="%"/>""", start.restart) : String{}
    var source  = Format.toString("""<w:document xmlns:w="%" xmlns:r="%"><w:body>""", WordNs, RelNs)
    if start.earlierPages
    {
        source += "<w:p><w:r><w:t>Earlier body one</w:t></w:r></w:p>"
        if start.earlierPages == 2
        {
            source += start.paragraphBreak ? """<w:p><w:pPr><w:pageBreakBefore/></w:pPr><w:r><w:t>Earlier body two</w:t></w:r></w:p>""" :
                      """<w:p><w:r><w:br w:type="page"/><w:t>Earlier body two</w:t></w:r></w:p>"""
        }

        source += Format.toString("<w:p><w:pPr><w:sectPr>% %<w:titlePg/></w:sectPr></w:pPr></w:p>", references, EarlierLayout)
        references.clear()
    }

    source += Format.toString("""

        <w:p><w:bookmarkStart w:id="1" w:name="LaterStart"/><w:r><w:t>Later body one</w:t><w:footnoteReference w:id="1"/></w:r><w:bookmarkEnd w:id="1"/></w:p>
        <w:p><w:pPr><w:pageBreakBefore/></w:pPr><w:hyperlink w:anchor="LaterStart"><w:r><w:t>Later body two</w:t></w:r></w:hyperlink></w:p>
        <w:p><w:r><w:br w:type="page"/><w:t>Later body three</w:t></w:r></w:p>
        <w:sectPr>%<w:type w:val="%"/><w:pgSz w:w="14400" w:h="17280"/>%<w:titlePg/></w:sectPr>
        </w:body></w:document>
        """, references, start.type, restart)
    entries[0].plain.add(source)
    for ref entry in entries
    {
        entry.packed = entry.plain
    }

    discard try File.writeAllBytes(fileName, buildZipEntries(entries[0 until entries.count]).toSlice())
}

// The type at the end of the incoming section acts on its start. Filler sheets count as physical pages,
// while the first-page slot, explicit PAGE restart, notes and bookmark links belong to the body page.
#test
{
    let cases: [8] SectionStart = [
        {1, "oddPage", 0, 3, 3},
        {1, "evenPage", 0, 2, 2},
        {2, "oddPage", 0, 3, 3, true},
        {2, "evenPage", 0, 4, 4},
        {1, "oddPage", 10, 3, 10},
        {2, "evenPage", 11, 4, 11, true},
        {0, "oddPage", 0, 1, 1},
        {0, "evenPage", 0, 2, 2}]

    for start in cases
    {
        let path = Testing.tempFilePath("scope-word-section-parity-", ".docx")
        defer discard catch File.delete(path)
        expect parityDocument(start, path)
        let document = expect Docx.Document.load(path)
        let html     = document.html.toString()
        let total    = start.laterPage + 2
        if start.earlierPages == 1 and start.laterPage == 3 and not start.restart
        {
            var host: Testing.HeadlessHost
            let window = framedViewerWindow(ref host, path, false)
            defer host.shutdown()
            Swag.require(window.activeChoiceIndex < window.instances.count)
            Swag.require(window.choices[window.activeChoiceIndex].key == "docx")
            Swag.require(window.currentView != null)
            let view = assume cast(*Docx.Panel, window.instances[window.activeChoiceIndex].view)
            Swag.require(view.view != null and view.document.html == html)
        }

        const PageOpening = "<div class=\"docx-section\""
        var pages: Array!{string}
        var offset = Utf8.indexOf(html, PageOpening)
        while offset != Swag.U64.Max
        {
            let startAt = offset + PageOpening.count
            let endAt   = Utf8.indexOf(html[startAt to], PageOpening)
            let end     = endAt == Swag.U64.Max ? html.count : startAt + endAt
            pages.add(html[startAt until end])
            offset = endAt == Swag.U64.Max ? endAt : end
        }

        Swag.require(pages.count == total and not document.sectionLayoutSimplified, html)

        for page, pageIndex in pages
        {
            let index   = pageIndex + 1
            let isBlank = index > start.earlierPages and index < start.laterPage
            Swag.require(Utf8.contains(page, "data-docx-parity-blank") == isBlank, page)
            if isBlank
            {
                Swag.require(Utf8.contains(page, "max-width:960.00px;min-height:1152.00px;"), page)
                Swag.require(Utf8.endsWith(page, "\"></div><hr>") and
                             not Utf8.contains(page, "<header>") and
                             not Utf8.contains(page, "<footer>"),
                             page)
                continue
            }

            let variant = index == 1 or index == start.laterPage ? "first" : index % 2 == 0 ? "even" : "default"
            let number  = index < start.laterPage ? index : start.laterNumber + index - start.laterPage
            let header  = Format.toString("<header><p>header-% % of %</p></header>", variant, number, total)
            let footer  = Format.toString("<footer><p>footer-% % of %</p></footer>", variant, number, total)
            Swag.require(Utf8.contains(page, header.toString()), page)
            Swag.require(Utf8.contains(page, footer.toString()), page)
        }

        let opening = pages[start.laterPage - 1]
        Swag.require(Utf8.contains(opening, "Later body one") and Utf8.contains(opening, "id=\"docx-bookmark-LaterStart\""), opening)
        Swag.require(Utf8.contains(opening, "Note attached to later body") and Utf8.contains(opening, "href=\"#docx-footnote-ref-1\""), opening)
        Swag.require(Utf8.contains(pages[start.laterPage], "href=\"#docx-bookmark-LaterStart\">Later body two"), html)
        let last = pages[start.laterPage + 1]
        Swag.require(Utf8.contains(last, "Later body three") and Utf8.contains(last, "max-width:960.00px;min-height:1152.00px;"), last)
    }
}
