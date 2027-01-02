#global private

using Core, Gui, TrueType, Viewers

func openFontView(host: *Testing.HeadlessHost, path: string, width = 1200, height = 760)->*Typeface.Panel
{
    let window = framedViewerWindow(host, path, false, width, height)
    let view   = assume cast(*Typeface.Panel, window.currentView)
    completeViewerBackgroundLoad(host, ref view.load)
    return view
}

func run(view: *Typeface.Panel, id: string, arguments: [..] const string = [])
{
    view.document.sendCommandEvent(id, arguments)
}

func page(view: *Typeface.Panel)->*const Typeface.DetailPage => ref view.detailsView!.page

// Returns the row of the open page labelled `label`, which must exist.
func rowIndex(view: *Typeface.Panel, label: string)->u64
{
    for ref row, index in page(view).rows where row.label == label
    {
        return index
    }

    Swag.require(false, Format.toString("no row % in\n%", label, page(view).report()))
    return Swag.U64.Max
}

func requireRow(view: *Typeface.Panel, label, value: string)
{
    let row = ref page(view).rows[rowIndex(view, label)]
    Swag.require(row.value == value, Format.toString("%: % instead of %", label, row.value, value))
}

// Rewrites the character map of the CJK fixture so that two characters share a glyph, one is
// private, and one variation selector is declared.
func variantFont()->Array!{u8}
{
    var bytes = expect File.readAllBytes(openTypeFixturePath())

    func append(target: *Array!{u8}, size: u32, values: [..] const u32)
    {
        for value in values
        {
            for index in size
            {
                target.add(cast(u8, (value >> ((size - 1 - index) * 8)) & 0xFF))
            }
        }
    }

    var map: Array!{u8}
    append(ref map, 2, [0, 2])

    // The variation sequences follow the 64 bytes of the ordinary map.
    append(ref map, 2, [0, 5])
    append(ref map, 4, [20 + 64])
    append(ref map, 2, [3, 10])
    append(ref map, 4, [20])

    append(ref map, 2, [12, 0])
    append(ref map, 4, [64, 0, 4])
    append(ref map, 4, [0x41, 0x42, 1])
    append(ref map, 4, [0x61, 0x61, 1])
    append(ref map, 4, [0x65E5, 0x65E5, 4])
    append(ref map, 4, [0xE000, 0xE000, 3])

    append(ref map, 2, [14])
    append(ref map, 4, [21 + 8 + 9, 1])
    append(ref map, 3, [0xFE00])
    append(ref map, 4, [21, 29])
    append(ref map, 4, [1])
    append(ref map, 3, [0x41])
    append(ref map, 1, [0])
    append(ref map, 4, [1])
    append(ref map, 3, [0x65E5])
    append(ref map, 2, [5])

    let tableCount = cast(u32, bytes[4]) << 8 | bytes[5]
    for index in tableCount
    {
        let record = 12 + index * 16
        if cast(string, bytes[record until record + 4]) == "cmap"
        {
            var place: Array!{u8}
            append(ref place, 4, [cast(u32, bytes.count), cast(u32, map.count)])
            for value, at in place
            {
                bytes[record + 8 + at] = value
            }
        }
    }

    bytes.add(map.toSlice())
    return bytes
}

// Blocks and scripts are found by character, by exact name and by the words a query starts.
#test
{
    let arabic = Typeface.blockIndexOf(0x639)
    Swag.require(Typeface.UnicodeBlocks[arabic].name == "Arabic" and Typeface.UnicodeBlocks[arabic].first == 0x600)
    Swag.require(Typeface.blockIndexOf(0x2FE0) == Typeface.NoRange)
    Swag.require(Typeface.UnicodeScripts[Typeface.scriptIndexOf(0x639)] == "Arabic")
    Swag.require(Typeface.UnicodeScripts[Typeface.scriptIndexOf('A')] == "Latin")
    Swag.require(Typeface.scriptIndexOf(0xE000) == Typeface.NoRange and Typeface.scriptIndexOf(0x378) == Typeface.NoRange)

    let hangul = Typeface.findUnicodeName(" hangul syllables ", false)
    Swag.require(hangul.text() == "Hangul Syllables")
    Swag.require(Typeface.findUnicodeName("Hangul Syllables", true).index == Typeface.NoRange)
    Swag.require(Typeface.scriptSize(Typeface.findUnicodeName("Hangul", true).index) > 11_172)

    let extended = Typeface.matchUnicodeNames("cyr ext")
    Swag.require(not extended.isEmpty())
    for name in extended
    {
        Swag.require(not name.isScript and Utf8.startsWith(name.text(), "Cyrillic Extended"), name.text())
    }

    Swag.require(Typeface.matchUnicodeNames("ar").isEmpty() and Typeface.matchUnicodeNames("rabic").isEmpty())
}

// Coverage counts the characters, the glyphs they share, the private ones and the variation
// sequences, and names the encoding records they come from.
#test
{
    let bytes = variantFont()
    let face  = expect Face.load(bytes.toSlice())
    defer face.destroy()

    var pages:      Array!{u32}
    var characters: Array!{rune}
    Typeface.buildCharacterIndex(face, ref pages, ref characters)
    let coverage = Typeface.Coverage.measure(face, characters.toSlice())
    Swag.require(coverage.characters == 5 and coverage.glyphs == 4 and coverage.unassigned == 1)

    let aliases = coverage.aliasesOf(1)
    Swag.require(coverage.aliases.count == 1 and aliases.count == 1 and aliases[0].character == 'a')
    Swag.require(coverage.aliasesOf(2).count == 0)

    let latin = coverage.of(Typeface.findUnicodeName("Latin", true))
    let han   = coverage.of(Typeface.findUnicodeName("CJK Unified Ideographs", false))
    Swag.require(latin.mapped == 3 and latin.first == 'A' and han.mapped == 1 and han.first == '日')

    Swag.require(coverage.maps.count == 2 and coverage.maps[0].format == 14 and not coverage.maps[0].selected)
    Swag.require(coverage.maps[1].format == 12 and coverage.maps[1].selected)
    Swag.require(coverage.selectors.count == 1 and cast(u32, coverage.selectors[0].selector) == 0xFE00)
    Swag.require(coverage.selectors[0].ordinary == 1 and coverage.selectors[0].replaced == 1)

    let holes = Typeface.missingRuns(face, 'A', 'e')
    Swag.require(holes.count == 2)
    Swag.require(holes[0].text() == "U+0043–U+0060" and
                 holes[0].count() == 30 and
                 holes[1].text() == "U+0062–U+0065")

    // The selector is known after two of the three characters it follows.
    const Selector = cast(rune, 0xFE00)
    var text: String
    for character in ['A', Selector, '日', Selector, 'B', Selector, 'Z', 'Z', 'z', '\n']
    {
        text.append(character)
    }

    let measured = Typeface.measureText(face, text)
    Swag.require(measured.distinct == 6 and not measured.truncated and measured.missing.count == 3)
    Swag.require(measured.missing[0].character == 'Z' and measured.missing[0].uses == 2)
    Swag.require(measured.missing[1].character == 'z' and
                 measured.missing[2].character == Selector and
                 measured.missing[2].uses == 1)

    let bounded = Typeface.measureText(face, text, 1)
    Swag.require(bounded.truncated and bounded.missing.isEmpty() and bounded.distinct == 1)
}

// The panel explains the marked character: its identity, its metrics, its outline and its record.
#test
{
    var host: Testing.HeadlessHost
    let view = openFontView(ref host, fontFixturePath())
    run(view, "scope.font.glyph.inspect", ["character: U+0628"])
    host.finishAnimations()
    Swag.require(view.document.shown == 'ب' and view.detail.glyph == 69)
    Swag.require(page(view).title == "uni0628" and page(view).caption == "#69 · U+0628", page(view).caption)

    let strings = Typeface.texts()
    requireRow(view, strings.ui_Block, "Arabic")
    requireRow(view, strings.ui_Script, "Arabic")
    requireRow(view, strings.ui_Advance, "993")
    requireRow(view, strings.ui_LeftBearing, "30")
    requireRow(view, strings.ui_RightBearing, "50")
    requireRow(view, strings.ui_InkBounds, "(30, -211) (943, 403)")
    requireRow(view, strings.ui_OutlineKind, strings.ui_CompositeOutline)
    requireRow(view, strings.ui_Contours, "2")
    requireRow(view, strings.ui_Points, "41 · 14 on curve")
    requireRow(view, strings.ui_Instructions, "9 bytes")
    requireRow(view, "uni066E (#168)", "0, 0")
    requireRow(view, "dotbelowar (#167)", "410, -23")
    requireRow(view, strings.ui_Table, "glyf")
    requireRow(view, strings.ui_RecordOffset, "12450")
    requireRow(view, strings.ui_RecordLength, "36 bytes")
    requireRow(view, strings.ui_GlyphClass, strings.ui_ClassBase)
    requireRow(view, strings.ui_Substitutions, "GSUB")

    // The outline is fitted to the rows, both metric lines inside its frame.
    let rows    = view.detailsView!.rows
    let drawing = ref rows.drawing
    Swag.require(drawing.shown and drawing.points.count == 41)
    Swag.require(drawing.origin > 0 and drawing.origin < drawing.advance and drawing.advance < drawing.width)
    Swag.require(drawing.width == rows.clientRect().width - 2 * view.themeMetrics().inspector_Padding)

    // The face's metrics and the ink box are drawn around the outline, inside the frame.
    Swag.require(view.detail.glyph == 69 and view.detailsView.page.glyph.ascender > 0 and view.detailsView.page.glyph.descender < 0)
    Swag.require(drawing.ascender > 0 and drawing.ascender < drawing.baseline and
                 drawing.baseline < drawing.descender and drawing.descender < drawing.height)
    Swag.require(drawing.box.width > 0 and drawing.box.y >= 0 and drawing.box.bottom() <= drawing.height)
    Swag.require(Math.abs(drawing.box.x - drawing.origin - 30 * (drawing.advance - drawing.origin) / 993) < 0.01)

    // A component leads to its glyph, which names the composites it belongs to; Back returns.
    Swag.require(rows.invoke(rowIndex(view, "dotbelowar (#167)")))
    Swag.require(view.detail.glyph == 167 and view.document.shown == 'ب' and page(view).title == "dotbelowar")
    requireRow(view, "uni0628 (#69)", "U+0628")
    let used = rowIndex(view, strings.ui_UsedBy)
    Swag.require(rowIndex(view, strings.ui_SourceRecord) == used + 41)
    view.goBack()
    Swag.require(view.detail.glyph == 69)
    view.goForward()
    Swag.require(view.detail.glyph == 167)

    // The page follows the character the keyboard marks.
    view.document.setFocus()
    host.keyPress(.Right)
    Swag.require(view.document.shown == cast(rune, 0x629))
    Swag.require(view.detail.glyph == view.document.face!.glyphIndex(cast(rune, 0x629)))
    Swag.require(page(view).caption == Format.toString("#% · U+0629", view.detail.glyph))
}

// PostScript glyphs state what is not decoded, and vertical metrics when the face has them.
#test
{
    var host: Testing.HeadlessHost
    let view = openFontView(ref host, openTypeFixturePath())
    run(view, "scope.font.glyph.inspect", ["character: 日"])
    let strings = Typeface.texts()
    requireRow(view, strings.ui_OutlineKind, strings.ui_PostScriptOutline)
    requireRow(view, strings.ui_Instructions, strings.ui_NotDecoded)
    requireRow(view, strings.ui_Advance, "1000")
    requireRow(view, strings.ui_LeftBearing, "176")
    requireRow(view, strings.ui_VerticalAdvance, "1000")
    requireRow(view, strings.ui_GlyphClass, strings.ui_ClassNone)

    // A glyph that no character draws is reached by its number.
    run(view, "scope.font.glyph.inspect", ["glyph: 0"])
    Swag.require(view.detail.glyph == 0 and page(view).caption == "#0 · no character", page(view).caption)

    // A glyph the face does not have leaves the page alone and says so.
    run(view, "scope.font.glyph.inspect", ["glyph: 5000"])
    Swag.require(view.detail.glyph == 0 and view.notice!.isVisible())
}

// Return and a second click open the panel, Escape closes it, and the marked cell stays in view.
#test
{
    var host: Testing.HeadlessHost
    let view     = openFontView(ref host, fontFixturePath())
    let document = view.document
    document.showCharacter('ع')
    document.setFocus()
    let columns = document.layout.columns
    host.keyPress(.Return)
    host.finishAnimations()
    let card = unwrap view.detailsCard
    Swag.require(view.detail.glyph == 6 and card.isVisible() and document.layout.columns < columns)
    Swag.require(card.position.x >= document.scroll.position.right())

    func markedInView(document: *Typeface.DocumentView)->bool
    {
        for ref cell, index in document.cells where cell.character == document.shown
        {
            let box = document.cellDocumentBounds(index)
            return box.y >= document.scrollPos.y and box.bottom() <= document.scrollPos.y + document.clientRect().height
        }

        return false
    }

    Swag.require(markedInView(document))
    run(view, "scope.font.details.copy")
    let report = Clipboard.getString()
    Swag.require(Utf8.startsWith(report, "uni0639\n#6 · U+0639\n") and Utf8.contains(report, "Advance\t507\n"), report)

    host.keyPress(.Escape)
    host.finishAnimations()
    Swag.require(view.detail.kind == .None and not card.isVisible() and document.layout.columns == columns)
    Swag.require(markedInView(document))

    // Under the wide width the panel lies over the map instead of squeezing it.
    host.surface.showNormalAt({0, 0, 640, 520})
    run(view, "scope.font.glyph.inspect")
    host.finishAnimations()
    Swag.require(card.isVisible() and document.scroll.margin.z == 0)
    Swag.require(card.position.x > 0 and card.position.right() < view.clientRect().width)
}

// The panel describes its rows to assistive tools, and a row that opens something is a button.
#test
{
    var host: Testing.HeadlessHost
    let view = openFontView(ref host, fontFixturePath())
    run(view, "scope.font.glyph.inspect", ["character: U+0628"])
    discard host.render(ref host.surfaceWnd)

    let rows   = view.detailsView!.rows
    let source = unwrap Accessibility.source(rows)
    let nodes  = source.snapshot()
    Swag.require(nodes[0].id.role == .Grid and nodes[0].name == "uni0628" and nodes[0].actions.has(.Copy))
    Swag.require(nodes.count > 4 and nodes.count < page(view).rows.count)
    var button: maybe *const Accessibility.Node
    for ref node in nodes where node.id.role == .Button and node.name == Typeface.texts().ui_Block
    {
        button = node
    }

    Swag.require(button and button.value == "Arabic" and button.actions.has(.Invoke))
    Swag.require(source.perform(nodes[0].id, .Focus) and rows.hasFocus())

    // The keyboard goes from one opening row to the next.
    host.keyPress(.Down)
    Swag.require(rows.chosen == 1)
    host.keyPress(.Down)
    Swag.require(rows.chosen == rowIndex(view, Typeface.texts().ui_Block))
    host.keyPress(.Return)
    Swag.require(view.detail.kind == .Name and page(view).title == "Arabic")
}

// Coverage counts what the face maps of each block, and lists what is missing of one of them.
#test
{
    var host: Testing.HeadlessHost
    let view    = openFontView(ref host, fontFixturePath())
    let strings = Typeface.texts()
    run(view, "scope.font.coverage")
    Swag.require(page(view).caption == "269 characters · 1201 glyphs", page(view).caption)
    requireRow(view, "Unicode (0, 3)", "format 4")
    requireRow(view, "Windows (3, 1)", "format 4 · in use")
    requireRow(view, strings.ui_GlyphsWithoutCharacter, "932")
    requireRow(view, "Inherited", "12 of 684")

    run(view, "scope.font.coverage", ["block: arabic"])
    requireRow(view, strings.ui_Covered, "255 of 256")
    requireRow(view, "U+061D", "")
    Swag.require(view.document.shown == 0)
    let rows = view.detailsView!.rows
    Swag.require(rows.invoke(rowIndex(view, strings.ui_ShowInMap)) and view.document.shown == cast(rune, 0x600))

    run(view, "scope.font.missing", ["range: U+0370-U+0373"])
    Swag.require(page(view).caption == "U+0370–U+0373")
    requireRow(view, "U+0370–U+0373", "4")

    run(view, "scope.font.missing", ["text: ععé"])
    Swag.require(page(view).caption == "1 of 2 different characters", page(view).caption)
    requireRow(view, "U+00E9", "Latin-1 Supplement · ×1")

    Clipboard.setString("€")
    run(view, "scope.font.missing", ["clipboard: true"])
    requireRow(view, "U+20AC", "Currency Symbols · ×1")

    defer expect host.app.setLanguage(ReferenceLanguage)
    expect host.app.setLanguage("fr")
    Swag.require(page(view).title == "Caractères manquants")
}

// The lens turns the name of a block or script into a jump the history can undo, and says when the
// face has nothing of it.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fontFixturePath(), false)
    let view   = assume cast(*Typeface.Panel, window.currentView)
    completeViewerBackgroundLoad(ref host, ref view.load)

    func lensRow(host: *Testing.HeadlessHost, window: *ViewerWindow, query, title: string)->maybe *Lens.Entry
    {
        window.lens.open(query)
        host.finishAnimations()
        for section in window.lens.results.sections
        {
            for ref entry in section!.entries where entry.title == title
            {
                return entry
            }
        }

        return null
    }

    let script = unwrap lensRow(ref host, window, "arab", "Show script Arabic in the Character Map")
    Swag.require(not script.disabled and script.detail == "237 characters", script.detail)
    let arguments = CommandLine.argumentViews(script.arguments.toSlice())
    window.sendCommandEvent(script.commandId(), arguments.toSlice())
    window.lens.close()
    host.finishAnimations()
    Swag.require(view.document.shown == cast(rune, 0x600) and view.history.canGoBack())
    view.goBack()
    Swag.require(view.document.shown == 0)

    let absent = unwrap lensRow(ref host, window, "hangul syll", "Show block Hangul Syllables in the Character Map")
    Swag.require(absent.disabled and absent.detail == Typeface.texts().ui_NotInFont)
    window.lens.close()
    host.finishAnimations()

    // Naming it to the command moves nothing and says why.
    run(view, "scope.font.showRange", ["block: Hangul Syllables"])
    Swag.require(view.document.shown == 0 and view.notice!.isVisible())

    // A glyph that no character draws is offered by its number.
    let glyph = unwrap lensRow(ref host, window, "#167", "Details of glyph dotbelowar")
    Swag.require(not glyph.disabled)
    window.lens.close()
}

// Another face of a collection describes the coverage again, and closes the page of a glyph whose
// number it does not share.
#test
{
    let previous = String.from(Typeface.g_FaceSelectionStoreOverride)
    let store    = Testing.tempFilePath("scope-font-detail-faces-", ".json")
    Typeface.g_FaceSelectionStoreOverride = store
    defer
    {
        discard catch File.delete(store)
        Typeface.g_FaceSelectionStoreOverride = previous
    }

    var host: Testing.HeadlessHost
    let view = openFontView(ref host, scopeTestFixturePath("ttc/arabic.ttc"))
    run(view, "scope.font.coverage")
    expect view.selectFace(1)
    Swag.require(view.detail.kind == .Coverage and view.facts.unicode.characters != 0)
    Swag.require(page(view).caption == Format.toString("% characters · % glyphs", view.facts.unicode.characters, view.document.face!.glyphCount))

    run(view, "scope.font.glyph.inspect", ["character: U+0639"])
    Swag.require(view.detail.kind == .Glyph)
    expect view.selectFace(0)
    Swag.require(view.detail.kind == .None and not view.detailsCard!.isVisible())
}
