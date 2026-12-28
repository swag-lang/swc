#global internal
#global namespace Viewers.Typeface

using Core, Pixel, Gui, TrueType

// The index of no glyph.
const NoGlyph = Swag.U32.Max

// What the detail panel explains.
enum DetailSubjectKind
{
    None         // The panel is closed.
    Glyph        // One glyph of the face.
    Coverage     // Everything the character maps cover.
    Name         // One Unicode block or script.
    Aliases      // The characters that share a glyph with an earlier one.
    Text         // The characters of a text the face does not map.
    Range        // The characters of an interval the face does not map.
}

// The subject of the detail panel, enough to describe it again in another language.
struct DetailSubject
{
    kind:  DetailSubjectKind
    glyph: u32 = NoGlyph     // With `Glyph`.
    name:  UnicodeName       // With `Name`.
    range: CharacterRun      // With `Range`.
    text:  String            // With `Text`.
}

private
{
    // Composites listed under a glyph at most: a comma or an accent can be part of hundreds.
    const UseLimit = 48_u64

    // Names a lens query offers at most.
    const NameRowLimit = 8

    // Width of the panel, and the narrowest view that makes room for it instead of lying under it.
    const DetailsWidth     = 344.0_f32
    const DetailsWideWidth = 900.0_f32

    struct GlyphOptions
    {
        #[CommandLine.ArgParams(help: "Index of the glyph.")]
        glyph: u32 = NoGlyph

        #[CommandLine.ArgParams(help: "Character, or its code point, such as U+0041.")]
        character: String
    }

    struct RangeOptions
    {
        #[CommandLine.ArgParams(help: "Unicode block, by name.")]
        block: String

        #[CommandLine.ArgParams(help: "Unicode script, by name.")]
        script: String
    }

    struct CoverageOptions
    {
        #[CommandLine.ArgParams(help: "Unicode block to check, by name.")]
        block: String

        #[CommandLine.ArgParams(help: "Unicode script to check, by name.")]
        script: String

        #[CommandLine.ArgParams(help: "List the characters that share a glyph.")]
        aliases: bool
    }

    struct MissingOptions
    {
        #[CommandLine.ArgParams(help: "Text to check. Without it, the sample text is checked.")]
        text: String

        #[CommandLine.ArgParams(help: "Range of characters to check, such as U+0600-U+06FF.")]
        range: String

        #[CommandLine.ArgParams(help: "Check the text of the clipboard.")]
        clipboard: bool
    }
}

// Reads `U+0600-U+06FF`, or one code point, as an interval of characters. Both ends are zero when
// `text` is neither.
func parseCharacterRun(text: string)->CharacterRun
{
    let typed = Latin1.trim(text)
    let dash  = Utf8.indexOf(typed, "-")
    let first = queriedCharacter(dash == Swag.U64.Max ? typed : typed[until dash])
    let last  = dash == Swag.U64.Max ? first : queriedCharacter(typed[dash + 1 to])
    if not first or last < first
    {
        return {}
    }

    return {cast(u32, first), cast(u32, last)}
}

// Writes a length in font units, with a decimal only when it falls between two units.
func unitText(value: f32)->String
{
    let whole = Math.round(value)
    return Math.abs(value - whole) < 0.05 ? Format.toString("%", cast(s32, whole)) : Format.toString("%{f1}", value)
}

private func boundsText(bounds: GlyphBounds)->String =>
    Format.toString("(%, %) (%, %)", unitText(bounds.xMin), unitText(bounds.yMin), unitText(bounds.xMax), unitText(bounds.yMax))

private func platformText(record: CharMapRecord)->String
{
    var platform: String
    switch record.platformID
    {
    case 0:  platform = "Unicode"
    case 1:  platform = "Macintosh"
    case 3:  platform = "Windows"
    default: platform = "?"
    }

    return Format.toString("% (%, %)", platform, record.platformID, record.encodingID)
}

private func glyphClassText(value: GlyphClass)->string
{
    let strings = texts()
    switch #complete value
    {
    case .None:      return strings.ui_ClassNone
    case .Base:      return strings.ui_ClassBase
    case .Ligature:  return strings.ui_ClassLigature
    case .Mark:      return strings.ui_ClassMark
    case .Component: return strings.ui_ClassComponent
    }
}

// The glyph details, the coverage and the missing characters of the font viewer.
impl Panel
{
    // Names a glyph by its font name and its index, or by its index alone.
    private mtd glyphLabel(glyph: u32)->String
    {
        let name = .document.face!.glyphName(glyph)
        return name ? Format.toString("% (#%)", name, glyph) : Format.toString("#%", glyph)
    }

    private mtd addGlyphLink(page: *DetailPage, glyph: u32, value: string)
    {
        let argument = Format.toString("glyph: %", glyph)
        page.addLink(.glyphLabel(glyph), value, "scope.font.glyph.inspect", argument)
    }

    private mtd addNameLink(page: *DetailPage, label: string, name: UnicodeName)
    {
        let argument = Format.toString(name.isScript ? "script: %" : "block: %", name.text())
        page.addLink(label, name.text(), "scope.font.coverage", argument)
    }

    private mtd describeGlyph(page: *DetailPage, index: u32)
    {
        let strings  = texts()
        let face     = unwrap .document.face
        let coverage = ref .facts.unicode
        page.hasGlyph = true
        page.glyph    = GlyphDetails.read(face, index, .document.glyphCharacters[index], coverage)
        let glyph = ref page.glyph
        page.title   = glyph.name.isEmpty() ? Format.toString(strings.ui_GlyphNumber, index) : glyph.name
        page.caption = Format.toString("#% · %", index, glyph.characters.isEmpty() ? String.from(strings.ui_NoCharacter) : codeText(cast(u32, glyph.characters[0])))

        if not glyph.characters.isEmpty()
        {
            page.addHeading(strings.ui_Characters)
            for character in glyph.characters
            {
                page.addLink(codeText(cast(u32, character)), "", "scope.font.showCharacter", Format.toString("position: %", codeText(cast(u32, character))))
            }

            let first  = cast(u32, glyph.characters[0])
            let block  = blockIndexOf(first)
            let script = scriptIndexOf(first)
            if block != NoRange
            {
                .addNameLink(page, strings.ui_Block, {block, false})
            }

            if script != NoRange
            {
                .addNameLink(page, strings.ui_Script, {script, true})
            }

            for selector in coverage.selectors where face.hasVariant(glyph.characters[0], selector.selector)
            {
                let variant = face.glyphIndexVariant(glyph.characters[0], selector.selector)
                .addGlyphLink(page, variant, Format.toString("+ %", codeText(cast(u32, selector.selector))))
            }
        }

        page.addHeading(strings.ui_GlyphMetrics)
        page.addReading(strings.ui_Advance, Format.toString("%", glyph.advance))
        if glyph.record.hasLeftSideBearing
        {
            page.addReading(strings.ui_LeftBearing, Format.toString("%", glyph.record.leftSideBearing))
        }

        let drawn = glyph.readable and not glyph.commands.isEmpty()
        if drawn
        {
            page.addReading(strings.ui_RightBearing, unitText(glyph.advance - glyph.ink.xMax))
            page.addReading(strings.ui_InkBounds, boundsText(glyph.ink))
            page.addReading(strings.ui_ControlBounds, boundsText(glyph.control))
        }

        if glyph.hasVertical
        {
            page.addReading(strings.ui_VerticalAdvance, Format.toString("%", glyph.advanceY))
            page.addReading(strings.ui_TopBearing, Format.toString("%", glyph.topBearing))
        }

        page.addHeading(strings.ui_Outline)
        if not glyph.readable
        {
            page.addNote(strings.ui_UnreadableGlyph)
        }
        else if not drawn
        {
            page.addNote(strings.ui_NoOutline)
        }
        else
        {
            let kind = face.isPostScript() ? strings.ui_PostScriptOutline :
                       glyph.record.components.isEmpty() ? strings.ui_SimpleOutline : strings.ui_CompositeOutline
            page.addReading(strings.ui_OutlineKind, kind)
            page.addReading(strings.ui_Contours, Format.toString("%", glyph.contourCount))
            page.addReading(strings.ui_Points, Format.toString(strings.ui_PointsReading, glyph.points.count, glyph.onCurveCount()))
        }

        let hints = face.isPostScript() ? String.from(strings.ui_NotDecoded) :
                    glyph.record.instructionBytes ? Format.toString(strings.ui_Bytes, glyph.record.instructionBytes) :
                    String.from(strings.ui_NoInstructions)
        page.addReading(strings.ui_Instructions, hints)

        if not glyph.record.components.isEmpty()
        {
            page.addHeading(strings.ui_Components)
            for component in glyph.record.components
            {
                let place = component.hasOffset ? Format.toString("%, %", component.xOffset, component.yOffset) :
                            Format.toString(strings.ui_PointAlignment, component.parentPoint, component.childPoint)
                .addGlyphLink(page, component.glyphIndex, place)
            }
        }

        let uses = usesOfGlyph(.facts.uses.toSlice(), index)
        if uses.count
        {
            page.addHeading(strings.ui_UsedBy)
            for use in uses[until Math.min(uses.count, UseLimit)]
            {
                let character = .document.glyphCharacters[use.composite]
                .addGlyphLink(page, use.composite, character ? codeText(cast(u32, character)) : String{})
            }

            if uses.count > UseLimit
            {
                page.addNote(Format.toString(strings.ui_MoreGlyphs, uses.count - UseLimit))
            }
        }

        if not glyph.layers.isEmpty()
        {
            page.addHeading(strings.ui_ColorLayers)
            for layer in glyph.layers
            {
                .addGlyphLink(page, layer.glyphIndex, layer.hasColor ? Format.toString("#%{X08}", layer.argb) : String.from(strings.ui_TextColor))
            }
        }

        page.addHeading(strings.ui_SourceRecord)
        if glyph.record.tableTag
        {
            page.addReading(strings.ui_Table, fontTableTag(glyph.record.tableTag))
            page.addReading(strings.ui_RecordOffset, Format.toString("%", glyph.record.offset))
        }

        page.addReading(strings.ui_RecordLength, Format.toString(strings.ui_Bytes, glyph.record.length))
        page.addReading(strings.ui_GlyphClass, glyphClassText(glyph.record.glyphClass))
        .describeUndecoded(page)
    }

    // Names the tables that can change how a glyph looks and that this viewer does not read, so
    // their absence from the page is not taken for their absence from the font.
    private mtd describeUndecoded(page: *DetailPage)
    {
        let strings = texts()
        let families: [5] struct {tag, label: string} = [
            {"GSUB", strings.ui_Substitutions},
            {"GPOS", strings.ui_Anchors},
            {"SVG ", strings.ui_SvgOutlines},
            {"CBDT", strings.ui_ColorBitmaps},
            {"sbix", strings.ui_ColorBitmaps}]
        let tables = catch .document.fontSource.sfntTableDirectory(.faceIndices[.faceIndex]) orelse {}
        var headed = false
        for family in families
        {
            for table in tables where fontTableTag(table.tag) == family.tag
            {
                if not headed
                {
                    page.addHeading(strings.ui_NotDecoded)
                    headed = true
                }

                page.addReading(family.label, family.tag)
            }
        }
    }

    private mtd describeCoverage(page: *DetailPage)
    {
        let strings  = texts()
        let coverage = ref .facts.unicode
        let glyphs   = .document.face!.glyphCount
        page.title   = strings.ui_UnicodeCoverage
        page.caption = Format.toString(strings.ui_CoverageCaption, coverage.characters, glyphs)

        page.addHeading(strings.ui_CharacterMaps)
        for map in coverage.maps
        {
            page.addReading(platformText(map), Format.toString(map.selected ? strings.ui_MapInUse : strings.ui_MapFormat, map.format))
        }

        if coverage.maps.isEmpty()
        {
            page.addNote(strings.ui_NoCharacterMap)
        }

        page.addReading(strings.ui_GlyphsWithoutCharacter, Format.toString("%", glyphs - coverage.glyphs))
        if coverage.aliases.isEmpty()
        {
            page.addReading(strings.ui_SharedGlyphs, "0")
        }
        else
        {
            page.addLink(strings.ui_SharedGlyphs, Format.toString("%", coverage.aliases.count), "scope.font.coverage", "aliases: true")
        }

        if coverage.unassigned
        {
            page.addReading(strings.ui_OutsideScripts, Format.toString("%", coverage.unassigned))
        }

        page.addHeading(strings.ui_VariationSelectors)
        if coverage.selectors.isEmpty()
        {
            page.addNote(strings.ui_NoVariationSelectors)
        }

        for selector in coverage.selectors
        {
            page.addReading(codeText(cast(u32, selector.selector)), Format.toString(strings.ui_SelectorReading, selector.ordinary, selector.replaced))
        }

        page.addHeading(strings.ui_Blocks)
        for entry, index in coverage.blocks where entry.mapped
        {
            let block = ref UnicodeBlocks[index]
            page.addLink(block.name, Format.toString(strings.ui_CountOf, entry.mapped, block.assigned), "scope.font.coverage", Format.toString("block: %", block.name))
        }

        page.addHeading(strings.ui_Scripts)
        for entry, index in coverage.scripts where entry.mapped
        {
            let name = UnicodeScripts[index]
            page.addLink(name, Format.toString(strings.ui_CountOf, entry.mapped, scriptSize(cast(u32, index))), "scope.font.coverage", Format.toString("script: %", name))
        }
    }

    private mtd describeRuns(page: *DetailPage, runs: [..] const CharacterRun)
    {
        page.addHeading(texts().ui_MissingCharacters)
        if not runs.count
        {
            page.addNote(texts().ui_NoneMissing)
        }

        for run in runs
        {
            page.addReading(run.text(), run.count() == 1 ? String{} : Format.toString("%", run.count()))
        }
    }

    private mtd describeName(page: *DetailPage, name: UnicodeName)
    {
        let strings = texts()
        let entry   = .facts.unicode.of(name)
        let face    = unwrap .document.face
        page.title = name.text()
        var assigned: u32
        var runs:     Array!{CharacterRun}
        if name.isScript
        {
            page.caption = strings.ui_Script
            assigned     = scriptSize(name.index)
            for run in ScriptRuns where run.script == name.index
            {
                runs.add(missingRuns(face, run.first, run.first + run.count - 1).toSlice())
            }
        }
        else
        {
            let block = ref UnicodeBlocks[name.index]
            page.caption = Format.toString("% · %", strings.ui_Block, CharacterRun{block.first, block.last}.text())
            assigned     = block.assigned
            runs         = missingRuns(face, block.first, block.last)
        }

        page.addReading(strings.ui_Covered, Format.toString(strings.ui_CountOf, entry.mapped, assigned))
        if entry.mapped
        {
            page.addLink(strings.ui_ShowInMap, codeText(cast(u32, entry.first)), "scope.font.showRange", Format.toString(name.isScript ? "script: %" : "block: %", name.text()))
        }

        .describeRuns(page, runs.toSlice())
    }

    private mtd describeAliases(page: *DetailPage)
    {
        let strings = texts()
        page.title   = strings.ui_SharedGlyphs
        page.caption = Format.toString("%", .facts.unicode.aliases.count)
        var glyph = NoGlyph
        for shared in .facts.unicode.aliases
        {
            if shared.glyph != glyph
            {
                glyph = shared.glyph
                .addGlyphLink(page, glyph, codeText(cast(u32, .document.glyphCharacters[glyph])))
            }

            page.addLink("", codeText(cast(u32, shared.character)), "scope.font.showCharacter", Format.toString("position: %", codeText(cast(u32, shared.character))))
        }
    }

    private mtd describeText(page: *DetailPage)
    {
        let strings = texts()
        let text    = measureText(unwrap .document.face, .detail.text)
        page.title   = strings.ui_MissingCharacters
        page.caption = Format.toString(strings.ui_MissingCaption, text.missing.count, text.distinct)
        if text.truncated
        {
            page.addNote(Format.toString(strings.ui_TextTruncated, TextCoverageLimit))
        }

        if text.missing.isEmpty()
        {
            page.addNote(strings.ui_NoneMissing)
        }

        for entry in text.missing
        {
            let code  = cast(u32, entry.character)
            let block = blockIndexOf(code)
            page.addReading(codeText(code), Format.toString("% · ×%", block == NoRange ? "?" : UnicodeBlocks[block].name, entry.uses))
        }
    }

    private mtd describeRange(page: *DetailPage, range: CharacterRun)
    {
        page.title   = texts().ui_MissingCharacters
        page.caption = range.text()
        .describeRuns(page, missingRuns(unwrap .document.face, range.first, range.last).toSlice())
    }

    // Describes the subject of the open panel, again when the language or the face changes.
    mtd refreshDetailPage()
    {
        if .detail.kind == .None
        {
            return
        }

        var page: DetailPage
        switch #complete .detail.kind
        {
        case .None:     break
        case .Glyph:    .describeGlyph(ref page, .detail.glyph)
        case .Coverage: .describeCoverage(ref page)
        case .Name:     .describeName(ref page, .detail.name)
        case .Aliases:  .describeAliases(ref page)
        case .Text:     .describeText(ref page)
        case .Range:    .describeRange(ref page, .detail.range)
        }

        .detailsView!.present(#move page)
    }

    // Shows the detail panel on `subject`, or closes it when the subject is `None`.
    private mtd showDetailSubject(subject: #move DetailSubject)
    {
        let opens = subject.kind != .None
        if opens and not .detailsCard
        {
            with .detailsCard = FloatingPanel.create(me, {}, "scope.font.detailsCard")
            {
                .padding = {}
                .hide()
            }

            .detailsView = DetailsView.create(.detailsCard)
        }

        let changes = opens != (.detail.kind != .None)
        .detail = #move subject
        if changes
        {
            // The map reflows beside the panel, so the reader keeps the character they were on.
            let place = .document.placeToKeep()
            .detailsCard!.show(opens)
            .layoutDetails()
            .document.restorePlace(place)
        }

        .refreshDetailPage()
    }

    // Stands the panel at the right of the view, which makes room for it when it is wide enough.
    mtd layoutDetails()
    {
        let card = .detailsCard
        if not card
        {
            return
        }

        let open   = .detail.kind != .None
        let inset  = .themeMetrics().floating_Inset
        let bounds = .clientRect()
        let width  = Math.min(DetailsWidth, Math.max(0, bounds.width - 2 * inset))
        let top    = Math.max(inset, .stripInset() + .themeMetrics().action_Gap)
        let room   = open and bounds.width >= DetailsWideWidth ? width + inset : 0.0_f32
        card.setPosition({bounds.width - inset - width, top, width, Math.max(0, bounds.height - top - inset)})
        if .document.scroll.margin.z != room
        {
            .document.scroll.margin.z = room
            .applyLayout()
        }
    }

    mtd closeDetails()
    {
        if .detail.kind == .None
        {
            return
        }

        let held = .detailsView!.rows.hasFocus()
        .showDetailSubject({})
        if held
        {
            .document.setFocus()
        }
    }

    mtd copyDetails()
    {
        if let view = .detailsView where .detail.kind != .None
        {
            Clipboard.setString(view.page.report())
        }
    }

    // Escape closes the panel, wherever the focus is in the viewer.
    mtd handleDetailKey(key: *KeyEvent)->bool
    {
        if key.kind != .Pressed or
           key.modifiers != .None or
           key.key != .Escape or
           .detail.kind == .None
        {
            return false
        }

        .sendCommandEvent("scope.font.details.close")
        return true
    }

    mtd retranslateDetails()
    {
        .detailsView?.retranslate()
        .refreshDetailPage()
    }

    // Describes the subject again after another face replaced the one it was read from. Glyph
    // numbers mean nothing across two faces, so the page of a glyph closes.
    mtd followFace()
    {
        if .detail.kind == .Glyph
        {
            .closeDetails()
        }

        .refreshDetailPage()
    }

    // Shows the glyph a step of the history explained, when the panel still explains glyphs.
    mtd restoreGlyph(glyph: u32)
    {
        if .detail.kind == .Glyph and glyph != .detail.glyph and glyph < .document.face!.glyphCount
        {
            .detail.glyph = glyph
            .refreshDetailPage()
        }
    }

    // Follows the character marked in the map while the panel explains a glyph.
    mtd followMarkedCharacter()
    {
        if .detail.kind != .Glyph or not .document.shown
        {
            return
        }

        let glyph = .document.face!.glyphIndex(.document.shown)
        if glyph != .detail.glyph
        {
            .detail.glyph = glyph
            .refreshDetailPage()
        }
    }

    // Explains `glyph`, going to its character in the map when it has one that is not marked yet.
    mtd inspectGlyph(glyph: u32)
        where ends .children
        where ends .history.backVisits
    {
        let face = unwrap .document.face
        if glyph >= face.glyphCount
        {
            .notify(texts().ui_GlyphIdAbsent)
            return
        }

        // A character already marked stays, whichever of the glyph's characters it is.
        let marked    = .document.shown != 0 and face.glyphIndex(.document.shown) == glyph
        let character = marked ? .document.shown : .document.glyphCharacters[glyph]
        let current   = .currentMapPosition()
        if (character and character != current.character) or (current.glyph != NoGlyph and current.glyph != glyph)
        {
            .history.visit(current)
        }

        if character and not marked
        {
            .document.showCharacter(character)
            .refreshPageCommands()
        }

        .showDetailSubject({kind: .Glyph, glyph: glyph})
    }

    private mtd inspect(arguments: [..] const string)
    {
        var options: GlyphOptions
        discard catch Commands.parse(ref options, arguments)
        {
            return
        }
        if options.glyph != NoGlyph
        {
            .inspectGlyph(options.glyph)
            return
        }

        var character = .document.shown
        if not options.character.isEmpty()
        {
            character = queriedCharacter(options.character)
            if not character or not .document.face!.hasChar(character)
            {
                .notify(texts().ui_NotInFont)
                return
            }
        }

        // Without a marked character, the page on screen starts the reading.
        if not character
        {
            character = .document.cells.isEmpty() ? cast(rune, 0) : .document.cells[0].character
        }

        if character and character != .document.shown
        {
            .jumpToCharacter(character)
        }

        .inspectGlyph(character ? .document.face!.glyphIndex(character) : 0)
    }

    // Finds the block or script two options name, and says so when Unicode has none of that name.
    private mtd resolveName(block, script: String)->UnicodeName
    {
        let isScript = block.isEmpty()
        let name     = isScript ? script : block
        let found    = findUnicodeName(name, isScript)
        if found.index == NoRange
        {
            .notify(Format.toString(texts().ui_UnknownName, name))
        }

        return found
    }

    private mtd showCoverage(arguments: [..] const string)
    {
        var options: CoverageOptions
        discard catch Commands.parse(ref options, arguments)
        {
            return
        }
        if options.aliases
        {
            .showDetailSubject({kind: .Aliases})
        }
        else if options.block.isEmpty() and options.script.isEmpty()
        {
            .showDetailSubject({kind: .Coverage})
        }
        else
        {
            let name = .resolveName(options.block, options.script)
            if name.index != NoRange
            {
                .showDetailSubject({kind: .Name, name: name})
            }
        }
    }

    // Goes to the first character the face maps of a block or script.
    private mtd showUnicodeName(arguments: [..] const string)
    {
        var options: RangeOptions
        discard catch Commands.parse(ref options, arguments)
        {
            return
        }
        if options.block.isEmpty() and options.script.isEmpty()
        {
            .showRangeMenu()
            return
        }

        let name = .resolveName(options.block, options.script)
        if name.index == NoRange
        {
            return
        }

        let entry = .facts.unicode.of(name)
        if entry.mapped
        {
            .jumpToCharacter(entry.first)
        }
        else
        {
            .notify(Format.toString(texts().ui_NameNotInFont, name.text()))
        }
    }

    private mtd showMissing(arguments: [..] const string)
    {
        var options: MissingOptions
        discard catch Commands.parse(ref options, arguments)
        {
            return
        }
        if not options.range.isEmpty()
        {
            let range = parseCharacterRun(options.range)
            if range.first
            {
                .showDetailSubject({kind: .Range, range: range})
            }
            else
            {
                .notify(texts().ui_InvalidRange)
            }

            return
        }

        let text = options.clipboard ? Clipboard.getString() :
                   options.text.isEmpty() ? String.from(.sampleEdit.text()) : options.text
        .showDetailSubject({kind: .Text, text: text})
    }

    // Says in a passing notice why a command showed nothing new.
    private mtd notify(message: string)
    {
        if not .notice
        {
            .notice = Toast.create(me, "scope.font.notice")
        }

        .notice.show(message, tone: .Failure)
    }

    // Gives the lens the glyph details, the coverage and the blocks and scripts a query names.
    mtd describeDetailLens(entries: *Viewer.LensEntries)
        where entries.invoke keeps me
    {
        let strings = texts()
        let ready   = .document != null
        let open    = .detail.kind != .None
        entries.addArgumentCommand("scope.font.glyph.inspect", strings.ui_InspectGlyph, .Information, func|view = me|(args) { view.inspect(args) }, disabled: not ready, argumentHelp: "Use glyph: with a glyph index, or character: with a character or its U+ code point. Without them the marked character is inspected.", argumentType: GlyphOptions)
        entries.addArgumentCommand("scope.font.coverage", strings.ui_UnicodeCoverage, .Information, func|view = me|(args) { view.showCoverage(args) }, disabled: not ready, argumentHelp: "Use block: or script: with a Unicode name to list what the font lacks of it, or aliases: for the characters sharing a glyph.", argumentType: CoverageOptions)
        entries.addArgumentCommand("scope.font.missing", strings.ui_MissingInSample, .Information, func|view = me|(args) { view.showMissing(args) }, disabled: not ready, argumentHelp: "Use text: with a text, clipboard: for the clipboard text, or range: with an interval such as U+0600-U+06FF. Without them the sample text is checked.", argumentType: MissingOptions)
        entries.addInvocation("scope.font.missing", ["clipboard: true"], strings.ui_MissingInClipboard, .Information, disabled: not ready)
        entries.addArgumentCommand("scope.font.showRange", strings.ui_CharacterRange, .GoTo, func|view = me|(args) { view.showUnicodeName(args) }, disabled: not ready, list: false, argumentHelp: "Use block: or script: with a Unicode name.", argumentType: RangeOptions)
        if open or entries.requestedId.count
        {
            entries.add(strings.ui_CopyReadings, .Copy, func|view = me|() { view.copyDetails() }, disabled: not open, bindId: "scope.font.details.copy")
            entries.add(strings.ui_CloseDetails, .WndClose, func|view = me|() { view.closeDetails() }, disabled: not open, bindId: "scope.font.details.close")
        }

        if not ready
        {
            return
        }

        // A glyph that no character draws has no cell to show, but it still has details.
        let glyph = queriedGlyphIndex(entries.query)
        if glyph < .document.face!.glyphCount
        {
            let name     = .document.face.glyphName(glyph)
            let argument = Format.toString("glyph: %", glyph)
            entries.addInvocation("scope.font.glyph.inspect", [argument.toString()], Format.toString(strings.ui_InspectGlyphNamed, name ? String.from(name) : Format.toString("%", glyph)), .Information, answered: true)
        }

        .describeNameRows(entries)
    }

    // Offers the blocks and scripts the query names, those the face maps first.
    private mtd describeNameRows(entries: *Viewer.LensEntries)
    {
        let strings = texts()
        let common  = blockNames()
        let names   = matchUnicodeNames(entries.query)
        var offered = 0
        for covered in [true, false]
        {
            for name in names
            {
                let entry = .facts.unicode.of(name)
                if (entry.mapped != 0) != covered or offered == NameRowLimit
                {
                    continue
                }

                // The common blocks already have a row of their own.
                var repeated = false
                for text in common where not name.isScript and text == name.text()
                {
                    repeated = true
                }

                if repeated
                {
                    continue
                }

                let title    = Format.toString(name.isScript ? strings.ui_ShowScript : strings.ui_ShowBlock, name.text())
                let argument = Format.toString(name.isScript ? "script: %" : "block: %", name.text())
                if let row = entries.addInvocation("scope.font.showRange", [argument.toString()], title, .GoTo, disabled: not covered, answered: true)
                {
                    row.detail = covered ? characterCountText(entry.mapped) : String.from(strings.ui_NotInFont)
                }

                offered += 1
            }
        }
    }
}
