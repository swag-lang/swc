#global internal
#global namespace Viewers.Typeface

using Core, Pixel, Gui, TrueType

private
{
    // Air around the document, and the width the pixel-size label reserves beside a specimen line.
    const ContentInset     = 48.0
    const SampleLabelWidth = 40.0

    // The specimen page: the size of its large "Aa", of the family's name, the width of its left
    // column, the air between the two columns, and the pitch of the row of glyphs.
    const SpecimenSize = 160_u32
    const FamilySize   = 28_u32
    const LeftColumn   = 400.0
    const ColumnGap    = 64.0
    const RowGlyphSize = 22_u32
    const RowPitch     = 34.0
    const WideWidth    = 900.0

    // Air between the two bands of the page, between a caption and what it names, and between two
    // specimen lines.
    const SectionGap = 40.0
    const CaptionGap = 18.0
    const SampleGap  = 12.0

    // One character cell: its width, the air between two of them, and the air it keeps inside its own
    // edges. Its height is measured rather than fixed, because it is whatever the glyph and the code
    // label need.
    internal const CellWidth = 88.0
    internal const CellGap   = 8.0
    const CellPadding        = 8.0

    // Sizes the document sets its own chrome at, and the sizes the specimen is shown at.
    const GlyphSize   = 40_u32
    const CaptionSize = 12_u32
    const CodeSize    = 11_u32
    const SampleCount = 5
    internal const SampleSizes: [SampleCount] u32 = [64, 36, 22, 15, 11]

    // The glyphs the row under the name shows, those the face maps, and the one chosen in it.
    internal const RowGlyphs: [12] rune = ['A', 'g', 'ß', 'é', 'ç', 'Ω', '&', '@', '€', '≠', '→', '3']
    const ChosenGlyph:        rune      = 'é'

    const CharacterPageSize = 192_u64
    const FirstCharacter    = 0x20_u32
}

// Collects one page of mapped Unicode scalars without materializing the whole character map.
func characterPage(face: *Face, start: u32, pageSize = CharacterPageSize)->struct {characters: Array!{rune}, end: u32, hasNext: bool}
{
    var result: #returntype
    result.end = Math.max(start, FirstCharacter)
    face.visitCharacters(result.end, func|pageSize, ref result|(character: rune, glyphIndex: u32)->bool
    {
        discard glyphIndex
        if result.characters.count == pageSize
        {
            result.hasNext = true
            return false
        }

        result.characters.add(character)
        result.end = cast(u32, character)
        return true
    })
    return result
}

// Builds the page starts and the first mapped character of each glyph in a single visit.
func buildCharacterIndex(face: *Face, pages: *Array!{u32}, glyphCharacters: *Array!{rune})
    where ends glyphCharacters
{
    pages.clear()
    glyphCharacters.clear()
    glyphCharacters.resize(face.glyphCount)
    var count = 0_u64
    face.visitCharacters(FirstCharacter, func|pages, glyphCharacters, ref count|(character: rune, glyphIndex: u32)->bool
    {
        if count % CharacterPageSize == 0
        {
            pages.add(cast(u32, character))
        }

        if not glyphCharacters[glyphIndex]
        {
            glyphCharacters[glyphIndex] = character
        }

        count += 1
        return true
    })
}

// One character of the loaded page, with the two texts its cell is drawn from.
//
// The texts are built when the page loads rather than when a cell is painted: the map repaints on
// every scroll notch, and formatting a page of code points again per frame would make scrolling
// allocate.
struct DocumentCell
{
    character: rune
    glyph:     String
    code:      String
}

// Where each band of the page sits, in content coordinates.
//
// The page is measured rather than assembled from fixed offsets. A specimen line is as tall as the
// face makes it at that size, so the character map below can only be placed once the lines above
// have been measured; a constant would work for one face and let a tall one overlap.
struct DocumentLayout
{
    markSize, nameSize: u32
    wide:               bool        // Whether the specimen stands in two columns beside the name.
    aaTop:              f32         // Top of the large "Aa".
    tabsTop:            f32         // Top of the style tabs.
    glyphsTop:          f32         // Top of the glyph-row caption.
    rowTop:             f32         // Top of the row of glyphs.
    glyphNameTop:       f32         // Top of the line naming the chosen glyph.
    sampleLeft:         f32         // Left edge of the specimen lines.
    sampleWidth:        f32         // Width the specimen lines may take.
    nameTop:            f32         // Top of the family name.
    metricsTop:         f32         // Top of the style, version, glyph count and units-per-em line.
    noticeTop:          f32         // Top of the designer and copyright line, when the face names either.
    sampleTops:         [SampleCount] f32     // Top of each specimen line, one per entry of `SampleSizes`.
    mapTop:             f32         // Top of the character-map caption.
    gridTop:            f32         // Top of the first row of cells.
    gridLeft:           f32         // Left edge of the first column.
    cellHeight:         f32         // Height one cell needs for its glyph and its code label.
    columns:            u32 = 1     // Cells one row holds.
    rows:               u64         // Rows the loaded page fills.
    height:             f32         // Total content height, which is what the scrollbar is given.
}

// A cell of the map and how far under the top of the view it stands.
struct MapPlace
{
    character: rune     // Zero when no cell is in view.
    offset:    f32
}

// A glyph name borrows bytes from the face that owns the index.
struct GlyphName
{
    late name: string
    id:        u32
}

func buildGlyphNameIndex(face: *Face, names: *Array!{GlyphName})
    where ends names
{
    names.clear()
    for glyphIndex in face.glyphCount
    {
        if let name = face.glyphName(cast(u32, glyphIndex))
        {
            names.add({name, cast(u32, glyphIndex)})
        }
    }

    names.sort(func(a, b) => Text.compareNames(a.name, b.name))
}

// Scrollable specimen and Unicode character map drawn with the inspected face.
struct DocumentView
{
    using wnd: Wnd

    late
    {
        scroll:    *ScrollWnd
        typeFace:  *const TypeFace
        fontGlyph: *Font
        fontLabel: *Font
        fontCode:  *Font
    }

    sampleEdit: maybe *EditBox

    fontSource: FontSource
    face:       maybe *Face

    specimenGlyphs:  Array!{rune}
    specimenMark:    String
    cells:           Array!{DocumentCell}
    layout:          DocumentLayout
    pageStarts:      Array!{u32}
    glyphCharacters: Array!{rune}          // First mapped Unicode scalar for each glyph ID.
    glyphNames:      Array!{GlyphName}     // Post/CFF names sorted once for binary lens lookup.
    pageIndex:       u64
    pageStart:       u32
    pageEnd:         u32
    hasNext:         bool
    shown:           rune     // Character the reader asked to see, marked in its cell; zero for none.
    faceRevision:    u32 = 1

    sigMarked: SigArray!{func||(*DocumentView)}     // Emitted when a click or the lens marks another character.
}

private impl DocumentView
{
    // Returns the face's version without the build details some foundries append after a
    // semicolon, such as `Version 1.000;PS 1.0;hotconv`.
    mtd versionText()->string
    {
        let version = .face!.version.toString()
        let end     = Utf8.indexOf(version, ";")
        return Latin1.trim(end == Swag.U64.Max ? version : version[until end])
    }

    // Returns the view the inspected face is drawn at for one specimen size.
    //
    // A font cache hands out views of shared glyph storage and walks a handful of entries to do it,
    // so resolving one on the draw path costs a lookup and no allocation. Caching four of them in
    // the view would only duplicate `SampleSizes` in a second place.
    mtd sampleFont(size: u32)->*Font => .app().renderer.fontCache().createFont(.typeFace, size)

    // Choose examples from the face itself, including faces that have no Latin letters.
    internal mtd prepareSpecimen()
        where ends .specimenGlyphs
    {
        .specimenGlyphs.clear()
        let latinMark = .face!.hasChar('A') and .face.hasChar('a')
        if latinMark
        {
            for glyph in RowGlyphs where .face.hasChar(glyph)
            {
                .specimenGlyphs.add(glyph)
            }
        }
        else
        {
            for glyph in .glyphCharacters where Unicode.isLetter(glyph)
            {
                .specimenGlyphs.add(glyph)
                if .specimenGlyphs.count == RowGlyphs.count
                {
                    break
                }
            }
        }

        if .specimenGlyphs.isEmpty()
        {
            for glyph in .glyphCharacters where glyph > 0x20 and not Unicode.isSpace(glyph)
            {
                .specimenGlyphs.add(glyph)
                if .specimenGlyphs.count == RowGlyphs.count
                {
                    break
                }
            }
        }

        .specimenMark = makeSpecimenMark(latinMark, .specimenGlyphs.toSlice())

        .refreshLayout()
    }

    internal mtd defaultSample(suggested: string)->String =>
        specimenSample(unwrap .face, suggested, .specimenGlyphs.toSlice())

    // Paints the specimen page: a large "Aa" in the face, the family's name over its identity and
    // its style as a tab, the row of glyphs with the chosen one on the Arc ground and its code,
    // then the sample text at each of `SampleSizes`, each led by its size in mono — beside that
    // column on a wide page, under it otherwise.
    mtd paintSpecimen(painter: *Painter)
    {
        let colors = .themeColors()
        let family = .face!.familyName
        let style  = .face.styleName.isEmpty() ? texts().ui_Regular : .face.styleName.toString()
        let left   = ContentInset

        painter.drawStringWithColorGlyphs(left - 4, .layout.aaTop, .specimenMark, .sampleFont(.layout.markSize), colors.text)
        let familyFont = .theme().createDefaultFont(.layout.nameSize, .Bold)
        painter.drawString(left, .layout.nameTop, family, familyFont, colors.text)
        let version = .versionText()
        var metrics = Format.toString(texts().ui_Metrics, .face.glyphCount, .face.unitsPerEm)
        if version.count
        {
            metrics += Format.toString(" · %", version)
        }

        painter.drawString(left, .layout.metricsTop, metrics, .fontCode, colors.faintText)

        // The style is a tab, the one in use.
        let tabFont = .theme().createDefaultFont(13)
        painter.drawString(left, tabFont.opticalLineTop(.layout.tabsTop + 10), style, tabFont, colors.text)
        if .sampleEdit
        {
            let tabWidth = Painter.measureString(style, tabFont).width
            painter.fillRect(Math.Rectangle{left, .layout.tabsTop + 22, tabWidth, 2}, colors.arc)
        }

        // The row of glyphs, the chosen one on the Arc ground.
        let glyphWidth = Math.min(LeftColumn, Math.max(0, .clientRect().width - 2 * left))
        SectionLabel.paint(me, painter, Math.Rectangle{left, .layout.glyphsTop, glyphWidth, .fontLabel.height}, texts().ui_Glyphs)
        let glyphFont = .sampleFont(RowGlyphSize)
        let radius    = .themeMetrics().corner_Control
        var x         = left
        var chosen    = Swag.U32.Max
        for glyph in .specimenGlyphs
        {
            var text: String
            text.append(glyph)
            let width = Math.max(Painter.measureString(text, glyphFont).width, 14)
            if x + width > left + glyphWidth
            {
                break
            }

            let cell = Math.Rectangle{x - 6, .layout.rowTop, width + 12, RowPitch}
            if .sampleEdit and (glyph == ChosenGlyph or (chosen == Swag.U32.Max and glyph == .specimenGlyphs[0] and not .face.hasChar(ChosenGlyph)))
            {
                chosen = cast(u32, glyph)
                painter.fillRoundRect(cell, radius, radius, colors.selection)
            }

            painter.drawStringWithColorGlyphs(x, glyphFont.opticalLineTop(cell.vertCenter()), text, glyphFont, colors.text)
            x += width + 18
        }

        if chosen != Swag.U32.Max
        {
            var text: String
            text.append(cast(rune, chosen))
            let line = Format.toString("% · U+%{X04}", text, chosen)
            painter.drawString(left, .layout.glyphNameTop, line, .fontCode, colors.faintText)
        }

        // The sample at each size, its size in mono before it.
        var specimen: String
        if not .sampleEdit
        {
            specimen = .defaultSample(texts().ui_DefaultSample)
        }

        let sample = .sampleEdit ? .sampleEdit.text() : specimen.toString()
        painter.pushClippingRect(Math.Rectangle{.layout.sampleLeft, 0, .layout.sampleWidth + SampleLabelWidth, .layout.mapTop})
        for size, index in SampleSizes
        {
            let top      = .layout.sampleTops[index]
            let font     = .sampleFont(size)
            let sizeText = Format.toString("%", size)
            painter.drawString(.layout.sampleLeft, font.opticalLineTop(top + font.height * 0.5) + (font.height - .fontCode.height) * 0.35, sizeText, .fontCode, colors.faintText)
            painter.drawStringWithColorGlyphs(.layout.sampleLeft + SampleLabelWidth, top, sample, font, colors.text)
        }

        painter.popClippingRect()
    }

    // Draws the cells the viewport crosses, `band` being the document band it shows.
    mtd paintCharacterMap(painter: *Painter, band: Math.Rectangle)
    {
        let colors = .themeColors()
        SectionLabel.paint(me, painter, Math.Rectangle{ContentInset, .layout.mapTop, Math.max(.clientRect().width - 2 * ContentInset, 0), .fontLabel.height}, texts().ui_CharacterMap)

        if .cells.isEmpty()
        {
            painter.drawString(ContentInset, .layout.gridTop, texts().ui_NoCharacters, .fontCode, colors.label_TextLight)
            return
        }

        // A page holds far more cells than a viewport shows, so the band names the rows to draw
        // instead of the loop walking every cell to reject it.
        let pitch = .layout.cellHeight + CellGap
        let first = Math.min(cast(u64, (Math.max(band.y - .layout.gridTop, 0) / pitch)), .layout.rows)
        let last  = Math.min(cast(u64, Math.ceil(Math.max(band.bottom() - .layout.gridTop, 0) / pitch)), .layout.rows)

        let corner = .themeRects().btnIcon_RoundSquareBk.radius
        for row in first until last
        {
            for column in .layout.columns
            {
                let index = row * .layout.columns + column
                if index >= .cells.count
                {
                    break
                }

                let cell = ref .cells[index]
                let box  = .cellDocumentBounds(index)
                painter.fillRoundRect(box, corner, corner, (.sampleEdit and cell.character == .shown) ? colors.listItem_SelectedBk : colors.wnd_Bk)

                let codeTop   = box.bottom() - CellPadding - .fontCode.height
                let codeWidth = Painter.measureString(cell.code, .fontCode).width
                painter.drawString(box.horzCenter() - codeWidth * 0.5, codeTop, cell.code, .fontCode, colors.label_TextFaint)

                // The glyph is centered on the ink of its own line rather than on its line box, so a
                // face that reserves room for accents it is not showing does not sit low in the cell
                // while a compact one sits high.
                let glyphWidth = Painter.measureString(cell.glyph, .fontGlyph).width
                let glyphTop   = .fontGlyph.opticalLineTop((box.y + CellPadding + codeTop) * 0.5)
                painter.drawStringWithColorGlyphs(box.horzCenter() - glyphWidth * 0.5, glyphTop, cell.glyph, .fontGlyph, colors.label_Text)
            }
        }
    }
}

impl IWnd for DocumentView
{
    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        if .face
        {
            .face.destroy()
            .face = null
        }
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        if .scroll == null
        {
            return
        }

        .refreshLayout()
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind != .ThemeChanged
        {
            evt.accepted = false
            return
        }

        // Both captions and every code label are set in the theme's own faces, so a theme change
        // replaces them and moves every band measured under them.
        .fontLabel = .theme().createDefaultFont(CaptionSize, .Bold)
        .fontCode  = .theme().createDefaultFontFs(CodeSize)
        .refreshLayout()
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if evt.kind != .Pressed
        {
            evt.accepted = false
            return
        }

        if evt.modifiers == .Control and evt.key == .C and .copyMarkedCharacter()
        {
            return
        }

        if evt.modifiers == .None and .moveMarkedCharacter(evt.key)
        {
            return
        }

        if evt.modifiers == .None and evt.key == .Return and .shown
        {
            .sendCommandEvent("scope.font.glyph.inspect")
            return
        }

        let line = .layout.cellHeight + CellGap
        let page = Math.max(.clientRect().height - line, line)
        switch evt.key
        {
        case .Up:       .scroll.setScrollPos(0, .scrollPos.y - line)
        case .Down:     .scroll.setScrollPos(0, .scrollPos.y + line)
        case .PageUp:   .scroll.setScrollPos(0, .scrollPos.y - page)
        case .PageDown: .scroll.setScrollPos(0, .scrollPos.y + page)
        case .Home:     .scroll.setScrollPos(0, 0)
        case .End:      .scroll.setScrollPos(0, .layout.height)
        default:        evt.accepted = false
        }
    }

    // A click on a cell of the map marks its character, and a second one opens its details.
    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if (evt.kind != .Pressed and evt.kind != .DoubleClick) or evt.button != .Left
        {
            evt.accepted = false
            return
        }

        var point = .surfaceToLocal(evt.surfacePos)
        point.x += .scrollPos.x
        point.y += .scrollPos.y
        let index = .cellAt(point)
        if index >= .cells.count
        {
            evt.accepted = false
            return
        }

        .setFocus()
        .markCharacter(.cells[index].character)
        if evt.kind == .DoubleClick
        {
            .sendCommandEvent("scope.font.glyph.inspect")
        }
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        // The paint transform already carries the scroll offset: this view *is* the viewport, and
        // the host translates it by [[Gui.Wnd.scrollPos]] before the content event. Everything below
        // therefore draws in document coordinates, and the position is read only to know which band
        // of the document the viewport is showing.
        let painter = evt.paintContext.painter
        var band    = .clientRect()
        band.offset(.scrollPos)

        painter.setParams(.Antialiased)
        if band.y < .layout.mapTop
        {
            .paintSpecimen(painter)
        }

        .paintCharacterMap(painter, band)
    }
}

impl DocumentView
{
    // Creates the scrollable specimen of `face` under `parent`, taking ownership of `face` and of
    // the source it was loaded from; `sampleEdit` supplies the specimen text.
    func create(parent: *Wnd, face: *Face, typeFace: *const TypeFace, fontSource: #move FontSource, sampleEdit: maybe *EditBox)->*DocumentView
    {
        with let scroll = Wnd.create!{ScrollWnd}(parent, "scope.font.scroll", {})
        {
            .dockStyle = .Center
            .updateFlags(.TransparentBars |
                         .DisableHorizontal |
                         (sampleEdit ? ScrollWndFlags.None : ScrollWndFlags.HideBars))
        }

        with let result = scroll.createView!{DocumentView}()
        {
            .scroll          = scroll
            .fontSource      = #move fontSource
            .face            = face
            .typeFace        = typeFace
            .sampleEdit      = sampleEdit
            .backgroundStyle = .View
            .focusPolicy     = .Tab
            .wndFlags        |= WndFlags.NoFocusRing | WndFlags.ClipChildren
        }

        let cache = result.app().renderer.fontCache()
        result.fontGlyph = cache.createFont(typeFace, GlyphSize)
        result.fontLabel = result.theme().createDefaultFont(CaptionSize, .Bold)
        result.fontCode  = result.theme().createDefaultFontFs(CodeSize)

        result.loadPage(FirstCharacter)
        return result
    }

    // Rebinds the specimen and character map to another member of the same collection. The caller
    // retains ownership of `face` unless this method returns successfully.
    mtd replaceFace(face: *Face, typeFace: *const TypeFace)
    {
        let oldFace = unwrap .face
        .face         = face
        .typeFace     = typeFace
        .fontGlyph    = .app().renderer.fontCache().createFont(typeFace, GlyphSize)
        .shown        = 0
        .pageIndex    = 0
        .faceRevision += 1
        buildCharacterIndex(face, ref .pageStarts, ref .glyphCharacters)
        buildGlyphNameIndex(face, ref .glyphNames)

        .loadPage(FirstCharacter)
        .scroll.setScrollPos(0, 0)
        .invalidate()
        oldFace.destroy()
    }

    // Reports whether the loaded page maps `character`.
    mtd hasCharacter(character: rune)->bool
    {
        for cell in .cells where cell.character == character
        {
            return true
        }

        return false
    }

    // Measures every band of the page for the current width, then republishes the scrollable height.
    mtd refreshLayout()
    {
        let client = .clientRect()
        .layout.wide = client.width >= WideWidth

        // The left column: "Aa", the name, the identity, the style, the row of glyphs.
        // The "Aa" stands on its own ink: the room a face keeps above its capitals is left out.
        let available = Math.max(1, Math.min(LeftColumn, client.width - 2 * ContentInset))
        let mark      = .sampleFont(SpecimenSize)
        let markWidth = Math.max(1, Painter.measureString(.specimenMark, mark).width)
        let nameWidth = Math.max(1, Painter.measureString(.face!.familyName, .theme().createDefaultFont(FamilySize, .Bold)).width)
        let top       = Math.min(ContentInset, Math.floor(client.height * 0.1))
        // The specimen scrolls. A short viewport must not shrink its mark to a few pixels.
        let markRoom  = Math.max(36, client.height - 2 * top - .theme().createDefaultFont(FamilySize, .Bold).height)
        let scale     = Math.min(available / markWidth, markRoom / mark.height, 1.0_f32)
        .layout.markSize = Math.max(1, cast(u32, SpecimenSize * scale))
        .layout.nameSize = Math.max(12, cast(u32, FamilySize * Math.min(1, available / nameWidth)))
        let aa = .sampleFont(.layout.markSize)
        var y  = top
        .layout.aaTop        = y - Math.round(aa.height * 0.2)
        y                    = .layout.aaTop + aa.height
        .layout.nameTop      = y
        y                    += .theme().createDefaultFont(.layout.nameSize, .Bold).height
        .layout.metricsTop   = y + 2
        y                    += .fontCode.height + 18
        .layout.tabsTop      = y
        y                    += 24 + 28
        .layout.glyphsTop    = y
        y                    += .fontLabel.height + 8
        .layout.rowTop       = y
        y                    += RowPitch + 8
        .layout.glyphNameTop = y
        y                    += .fontCode.height
        let leftBottom = y

        // The specimen lines: beside the column on a wide page, under it otherwise.
        if .layout.wide
        {
            .layout.sampleLeft  = ContentInset + LeftColumn + ColumnGap
            .layout.sampleWidth = Math.max(client.width - .layout.sampleLeft - SampleLabelWidth - ContentInset, 120)
            y = ContentInset + 16
        }
        else
        {
            .layout.sampleLeft  = ContentInset
            .layout.sampleWidth = Math.max(client.width - 2 * ContentInset - SampleLabelWidth, 120)
            y = leftBottom + SectionGap
        }

        for size, index in SampleSizes
        {
            .layout.sampleTops[index] = y
            y += .sampleFont(size).height + SampleGap
        }

        y = Math.max(y - SampleGap, leftBottom)
        .layout.mapTop     = y + SectionGap
        .layout.gridTop    = .layout.mapTop + .fontLabel.height + CaptionGap
        .layout.cellHeight = 3 * CellPadding + .fontGlyph.height + .fontCode.height

        let usable = Math.max(client.width - 2 * ContentInset, CellWidth)
        .layout.columns = Math.max(1, cast(u32, ((usable + CellGap) / (CellWidth + CellGap))))
        .layout.rows    = (.cells.count + .layout.columns - 1) / .layout.columns

        // The grid starts on the same edge as the name, so the page reads as one column.
        .layout.gridLeft = ContentInset

        var grid = .fontCode.height
        if .layout.rows
        {
            grid = cast(f32, .layout.rows) * (.layout.cellHeight + CellGap) - CellGap
        }

        .layout.height = .layout.gridTop + grid + ContentInset

        .scroll.setScrollSize(0, .layout.height)
        .invalidate()
    }

    // Shows the page of mapped characters that begins at or after `start`, one cell per character.
    mtd loadPage(start: u32)
        where ends .cells
    {
        let page = characterPage(unwrap .face, start)
        .pageStart = not page.characters.isEmpty() ? cast(u32, page.characters[0]) : start
        .pageEnd   = page.end
        .hasNext   = page.hasNext

        .cells.clear()
        .cells.reserve(page.characters.count)
        for character in page.characters
        {
            var cell: DocumentCell
            cell.character = character
            cell.glyph.append(character)
            cell.code = Format.toString("U+%{X04}", cast(u32, character))
            .cells.add(#move cell)
        }

        .refreshLayout()
    }

    mtd nextPage()
        where ends .cells
    {
        if not .hasNext
        {
            return
        }

        .pageIndex += 1
        .loadPage(.pageEnd + 1)
        .revealCharacterMap()
    }

    mtd previousPage()
        where ends .cells
    {
        if not .pageIndex or .pageStarts.isEmpty()
        {
            return
        }

        .pageIndex -= 1
        .loadPage(.pageStarts[.pageIndex])
        .revealCharacterMap()
    }

    mtd goToCharacterPage(start: u32)
        where ends .cells
    {
        if .pageStarts.isEmpty()
        {
            return
        }

        .pageIndex = 0
        for page, index in .pageStarts where page <= start
        {
            .pageIndex = index
        }

        .loadPage(.pageStarts[.pageIndex])
        .revealCharacterMap()
    }

    // Returns the cell of the loaded page under `point`, in document coordinates, or `Swag.U64.Max`
    // between cells or outside the map.
    mtd cellAt(point: Math.Point)->u64
    {
        let pitch = .layout.cellHeight + CellGap
        if point.y < .layout.gridTop or point.x < .layout.gridLeft
        {
            return Swag.U64.Max
        }

        let row    = cast(u64, (point.y - .layout.gridTop) / pitch)
        let column = cast(u64, (point.x - .layout.gridLeft) / (CellWidth + CellGap))
        if column >= .layout.columns or
           point.y - .layout.gridTop - cast(f32, row) * pitch > .layout.cellHeight or
           point.x - .layout.gridLeft - cast(f32, column) * (CellWidth + CellGap) > CellWidth
        {
            return Swag.U64.Max
        }

        let index = row * .layout.columns + column
        return index < .cells.count ? index : Swag.U64.Max
    }

    // Uses the same document-space geometry as painting and pointer hit testing.
    mtd const cellDocumentBounds(index: u64)->Math.Rectangle
    {
        let row    = index / .layout.columns
        let column = index % .layout.columns
        return {.layout.gridLeft + cast(f32, column) * (CellWidth + CellGap),
                .layout.gridTop + cast(f32, row) * (.layout.cellHeight + CellGap),
                CellWidth, .layout.cellHeight}
    }

    private mtd markCharacter(character: rune)
    {
        if .shown != character
        {
            .shown = character
            .invalidate()
            .sigMarked.call(me)
        }
    }

    private mtd moveMarkedCharacter(key: Input.Key)->bool
    {
        if not .shown
        {
            return false
        }

        var delta: s64
        switch key
        {
        case .Left:  delta = -1
        case .Right: delta = 1
        case .Up:    delta = -cast(s64, .layout.columns)
        case .Down:  delta = cast(s64, .layout.columns)
        default:     return false
        }

        let band = .clientRect()
        for cell, index in .cells where cell.character == .shown
        {
            let current = .cellDocumentBounds(index)
            let scrollY = .scrollPos.y
            if current.bottom() <= band.y + scrollY or current.y >= band.bottom() + scrollY
            {
                return false
            }

            let target = cast(u64, Math.clamp(cast(s64, index) + delta, 0, cast(s64, .cells.count - 1)))
            .markCharacter(.cells[target].character)
            let box = .cellDocumentBounds(target)
            if box.y < band.y + scrollY
            {
                .scroll.setScrollPos(0, box.y - band.y)
            }
            else if box.bottom() > band.bottom() + scrollY
            {
                .scroll.setScrollPos(0, box.bottom() - band.bottom())
            }

            return true
        }

        return false
    }

    // Returns the cell a change of width must leave where the reader sees it: the marked one while
    // it is in view, otherwise the first one in view. The specimen page has none.
    mtd placeToKeep()->MapPlace
    {
        let top = .scrollPos.y
        if top <= .layout.mapTop - CaptionGap
        {
            return {}
        }

        let bottom = top + .clientRect().height
        var result: #returntype
        for ref cell, index in .cells
        {
            let box = .cellDocumentBounds(index)
            if box.bottom() <= top or box.y >= bottom
            {
                continue
            }

            if not result.character or cell.character == .shown
            {
                result = {cell.character, box.y - top}
            }

            if cell.character == .shown
            {
                break
            }
        }

        return result
    }

    // Scrolls the cell of `place` back to its height in the view, after its row moved.
    mtd restorePlace(place: MapPlace)
    {
        for ref cell, index in .cells where place.character and cell.character == place.character
        {
            .scroll.setScrollPos(0, .cellDocumentBounds(index).y - place.offset)
            break
        }
    }

    mtd copyMarkedCharacter()->bool
    {
        if not .shown
        {
            return false
        }

        var text: String
        text.append(.shown)
        Clipboard.setString(text)
        return true
    }

    // Shows the page holding `character` and marks its cell in the middle of the view. A character
    // the face does not map shows nothing new.
    mtd showCharacter(character: rune)
    {
        let face = .face
        if not face or not Utf8.isValidRune(character) or not face.hasChar(character)
        {
            return
        }

        if not .hasCharacter(character)
        {
            .goToCharacterPage(cast(u32, character))
        }

        .markCharacter(character)
        for cell, index in .cells where cell.character == character
        {
            let box = .cellDocumentBounds(index)
            .scroll.setScrollPos(0, box.y - Math.max(.clientRect().height - box.height, 0) * 0.5)
            break
        }

        .invalidate()
    }

    // Brings the character-map caption to the top of the viewport, which is where a reader who just
    // turned a page is looking.
    mtd revealCharacterMap()
    {
        .scroll.setScrollPos(0, .layout.mapTop - CaptionGap)
    }
}

func makeSpecimenMark(latin: bool, glyphs: [..] const rune)->String
{
    if latin
    {
        return String.from("Aa")
    }

    var result: String
    for glyph in glyphs[until Math.min(glyphs.count, 2)]
    {
        result.append(glyph)
    }

    return result
}

func specimenSample(face: *Face, suggested: string, glyphs: [..] const rune)->String
{
    var letters, mapped: u32
    Utf8.visitRunes(suggested)
    {
        if Unicode.isLetterOrDigit(c)
        {
            letters += 1
            if face.hasChar(c)
            {
                mapped += 1
            }
        }
    }

    if mapped * 2 >= letters or not glyphs.count
    {
        return String.from(suggested)
    }

    var result: String
    for glyph in glyphs
    {
        result.append(glyph)
    }

    return result
}
