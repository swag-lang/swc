#global internal
#global namespace Viewers.Typeface

using Core, Pixel, Gui, TrueType, Core.Errors

// Offers the glyph surface for a TrueType or OpenType font, whatever it is called.
//
// The version number of a TrueType font is `1.0` written as a fixed-point number, which is why
// the signature is four bytes rather than four letters. `ttcf` opens a collection, `true` is what
// an older Apple font writes in the same place, `OTTO` identifies OpenType CFF outlines, and
// `wOFF` wraps any of them in a compressed Web Open Font Format 1 container.
private func pluginProbe(content: Viewer.ProbeContent)->bool
{
    if content.startsWith("ttcf") or
       content.startsWith("true") or
       content.startsWith("OTTO") or
       content.startsWith("wOFF")
    {
        return true
    }

    return content.head.count >= 4 and
           content.head[0] == 0 and
           content.head[1] == 1 and
           content.head[2] == 0 and
           content.head[3] == 0
}

// Describes the font viewer to the host.
func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "font"
        .staticName   = "Font"
        .resolveName  = func()->string => texts().ui_Name
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Font)
        .create       = ref createViewer
        .probe        = ref pluginProbe
        .thumbnail    = ref loadThumbnail
        .smokeFixture = "otf/cjk.otf"
        .addSelectors(".ttf;.ttc;.otf;.woff")
    }

    return result
}

private const CommandWidth = 512.0

// The Unicode blocks the character map can jump to: their first and last code points, and their
// names in [[blockNames]].
const BlockFirst: [5] u32 = [0x20, 0xA0, 0x370, 0x400, 0x2000]
const BlockLast:  [5] u32 = [0x7E, 0xFF, 0x3FF, 0x4FF, 0x2BFF]

// Returns the names of the blocks of [[BlockFirst]] in the active language.
func blockNames()->[5] string
{
    let strings = texts()
    return [strings.ui_BasicLatin, strings.ui_Latin1, strings.ui_Greek, strings.ui_Cyrillic, strings.ui_Symbols]
}

// Holds coverage and optional metadata for the displayed face. The viewer reads them when it
// loads or selects the face, so refreshing the lens, range menu or sheet can reuse them.
struct FaceFacts
{
    coverage:    [BlockFirst.count] u32     // Characters of each block the face maps.
    hasMetadata: bool     // Whether the face's metadata could be read.
    weight:      u16      // Weight class, when `hasMetadata`.
    embedding:   u16      // Embedding permission bits, when `hasMetadata`.
    identity:    FaceIdentity
    unicode:     Coverage             // What the character maps cover.
    uses:        Array!{GlyphUse}     // Which composite glyphs draw each glyph.
}

private func countBlockCoverage(face: *Face)->[BlockFirst.count] u32
{
    var result: #returntype
    for ref covered, index in result
    {
        let last = BlockLast[index]
        face.visitCharacters(BlockFirst[index], func|covered, last|(character: rune, glyphIndex: u32)->bool
        {
            discard glyphIndex
            if cast(u32, character) > last
            {
                return false
            }

            deref covered += 1
            return true
        })
    }

    return result
}

// A collection face selection is keyed to one exact path and file content, then stores the
// collection's original member index. Paths themselves are never written to the preference file.
struct FaceSelection
{
    identity:    String
    memberIndex: u32
}

struct FaceSelectionStore
{
    entries: Array!{FaceSelection}
}

private const FaceSelectionLimit = 64_u64
var g_FaceSelectionStoreOverride: String     // Test-only destination; empty uses the app-data store.

private func faceSelectionStorePath()->String
{
    if g_FaceSelectionStoreOverride.count
    {
        return String.from(g_FaceSelectionStoreOverride)
    }

    return Path.combine(Env.getSpecialDirectory(.UserAppData), "Swag", "scope", "font-faces.json")
}

private func faceSelectionIdentity(path: string, bytes: [..] const u8)->String
{
    var filePath = String.from(path)
    if WINDOWS
    {
        filePath.makeLower(.Unicode)
    }

    var hash: Hash.Sha256
    hash.update(cast([..] const u8, filePath.toString()))
    const Separator: [1] u8 = [0]
    hash.update(Separator)
    hash.update(bytes)
    let digest         = hash.finalize()
    var result: String = "sha256:"
    for word in digest
    {
        result += Format.toString("%{X08}", word)
    }

    return result
}

private func readFaceSelectionStore(path: string)->FaceSelectionStore
{
    let bytes   = catch File.readAllBytes(path) { return {} }
    var decoder: Serialization.Decoder!{Serialization.Read.Json}
    let decoded = catch decoder.readAll!{FaceSelectionStore}(bytes.toSlice()) { return {} }
    var result  = #move deref decoded
    Memory.delete(decoded)
    return result
}

private func selectedFaceMember(path: string, identity: string)->u32
{
    if File.MountPrivacy.query(path).privateMode
    {
        return Swag.U32.Max
    }

    let store = readFaceSelectionStore(faceSelectionStorePath())
    for entry in store.entries where entry.identity == identity
    {
        return entry.memberIndex
    }

    return Swag.U32.Max
}

private func saveFaceSelection(path, identity: string, memberIndex: u32) fail
{
    if File.MountPrivacy.query(path).privateMode
    {
        return
    }

    let storePath = faceSelectionStorePath()
    var store     = readFaceSelectionStore(storePath)
    for entry, index in store.entries where entry.identity == identity
    {
        store.entries.removeAtOrdered(index)
        break
    }

    store.entries.insertAt(0, FaceSelection{String.from(identity), memberIndex})
    while store.entries.count > FaceSelectionLimit
    {
        store.entries.removeBack()
    }

    var encoder: Serialization.Encoder!{Serialization.Write.Json}
    var encoded: ConcatBuffer
    try encoder.writeAll(ref encoded, store)
    let folder = Path.directoryName(storePath) orelse ""
    if folder.count
    {
        try Directory.create(folder, recurse: true)
    }

    try File.writeAllTextAtomic(storePath, encoded.toString())
}

// What loading a font file produces: its source, the face and typeface built on it, the details
// line, the pages of the character map, and the facts the panel reads about the face.
#[Swag.NoCopy]
struct ViewerContent
{
    source:            FontSource
    face:              maybe *Face
    typeFace:          maybe *const TypeFace
    faceCount:         u32
    faceNames:         Array!{String}
    faceIndices:       Array!{u32}     // Original TTC member indices for the faces the parser can load.
    cacheKey:          String
    selectionIdentity: String
    selectedFaceIndex: u32
    collectionCount:   u32
    pageStarts:        Array!{u32}
    glyphCharacters:   Array!{rune}          // First mapped Unicode scalar for each glyph ID.
    glyphNames:        Array!{GlyphName}     // Post/CFF names sorted on the font-loading worker.
    facts:             FaceFacts
}

impl ViewerContent
{
    mtd opDrop()
    {
        .face?.destroy()
    }
}

// Loads a font file for the viewer: its first face, a type face cached under the path and content
// checksum, and the details line, which counts the faces of a collection.
func loadViewerContent(fileName: string, snapshot = false)->ViewerContent fail
{
    var result: #returntype

    // The cached typeface can retain this snapshot after the viewer closes.
    let allocator = Swag.getContext().defaultAllocator orelse Swag.getContext().allocator
    result.source = try FontSource.loadFile(fileName, allocator)
    let bytes = result.source.bytes()
    let collectionCount = try Face.countFaces(bytes)
    result.collectionCount = collectionCount
    var rememberedIndex = Swag.U32.Max
    if collectionCount > 1
    {
        let fileInfo = try File.info(fileName)
        result.selectionIdentity = faceSelectionIdentity(fileInfo.fullName, bytes)
        rememberedIndex = selectedFaceMember(fileName, result.selectionIdentity)
    }

    // A broken collection member cannot invalidate its neighbors. Probe every original index
    // independently and retain only faces whose outline parser can load.
    for memberIndex in 0 until collectionCount
    {
        var candidate:   maybe *Face
        var loadOutcome: Swag.Error
        catch { candidate = try result.source.loadFace(memberIndex) } into loadOutcome
        if loadOutcome.value() != null
        {
            continue
        }

        let face = unwrap candidate
        var name:  String
        var facts: FaceFacts
        catch
        {
            let metadata = try result.source.metadataAt(memberIndex)
            let family   = metadata.typographicFamilyName.isEmpty() ? metadata.familyName.toString() : metadata.typographicFamilyName.toString()
            let style    = metadata.typographicStyleName.isEmpty() ? metadata.styleName.toString() : metadata.typographicStyleName.toString()
            name              = style.count == 0 ? family : Format.toString("% · %", family, style)
            facts.weight      = metadata.weight
            facts.embedding   = metadata.embedding
            facts.hasMetadata = true
        }

        if name.isEmpty()
        {
            let style = face.styleName.isEmpty() ? texts().ui_Regular : face.styleName.toString()
            name = Format.toString("% · %", face.familyName, style)
        }

        if not result.face or memberIndex == rememberedIndex
        {
            result.face?.destroy()
            result.face  = face
            result.facts = facts
            result.selectedFaceIndex = cast(u32, result.faceIndices.count)
        }
        else
        {
            face.destroy()
        }

        result.faceIndices.add(memberIndex)
        result.faceNames.add(#move name)
    }

    result.faceCount = cast(u32, result.faceIndices.count)
    if not result.faceCount
    {
        fail InvalidFormatError{Errors.mkString(texts().ui_NoValidFaces)}
    }

    let selectedMember = result.faceIndices[result.selectedFaceIndex]
    if collectionCount > 1
    {
        result.cacheKey = Format.toString("%|scope-font|%", fileName, result.selectionIdentity)
    }
    else
    {
        result.cacheKey = Format.toString("%|scope-font|%{X08}", fileName, Hash.Crc32.compute(result.source.bytes()))
    }

    if not snapshot
    {
        result.typeFace = try TypeFace.createFromSource(result.cacheKey, ref result.source, selectedMember)
    }

    let face = unwrap result.face
    buildGlyphNameIndex(face, ref result.glyphNames)
    buildCharacterIndex(face, ref result.pageStarts, ref result.glyphCharacters)

    result.facts.coverage = countBlockCoverage(face)
    result.facts.identity = catch result.source.identityAt(selectedMember) orelse {}

    // A thumbnail shows the face alone, so it leaves the detail panel's facts out.
    if not snapshot
    {
        result.facts.unicode = Coverage.measure(face, result.glyphCharacters.toSlice())
        result.facts.uses    = buildGlyphUses(face)
    }

    return result
}

// Returns the character `query` names, or zero when it names none: one character typed as itself,
// or a Unicode code point written `U+` and its hexadecimal digits.
func queriedCharacter(query: string)->rune
{
    let text = Latin1.trim(query)
    if not text.count
    {
        return 0
    }

    let {c, eat} = Utf8.decodeRune(text)
    if eat == text.count
    {
        return c == ' ' ? 0 : c
    }

    if text.count < 3 or
       text.count > 8 or
       (text[0] != 'U'_u8 and text[0] != 'u'_u8) or
       text[1] != '+'_u8
    {
        return 0
    }

    var code = 0_u32
    for index in 2 until text.count
    {
        let digit = hexDigitValue(text[index])
        if digit >= 16
        {
            return 0
        }

        code = code * 16 + digit
    }

    let result = cast(rune, code)
    return Utf8.isValidRune(result) ? result : 0
}

// Reads a lens query written `#123` or `#0x7B` as a glyph ID. A sentinel distinguishes an
// ordinary lens query from an invalid or overflowing glyph-ID query.
func queriedGlyphIndex(query: string)->u32
{
    let text = Latin1.trim(query)
    if text.count < 2 or text[0] != '#'
    {
        return Swag.U32.Max
    }

    var base  = 10_u32
    var start = 1_u64
    if text.count >= 4 and text[1] == '0' and (text[2] == 'x' or text[2] == 'X')
    {
        base  = 16
        start = 3
    }

    if start >= text.count
    {
        return Swag.U32.Max
    }

    var value = 0_u32
    for at in start until text.count
    {
        let digit = base == 16 ? hexDigitValue(text[at]) :
                    text[at] >= '0' and text[at] <= '9' ? cast(u32, text[at] - '0') : 16
        if digit >= base or value > (Swag.U32.Max - digit) / base
        {
            return Swag.U32.Max
        }

        value = value * base + digit
    }

    return value
}

// The font viewer: a specimen of the face, a sample field, and the glyph pages browsed from the
// command bar.
private struct FaceOptions
{
    #[CommandLine.ArgParams(help: "Number of the face, from 1. Without it, the list of faces opens.")]
    face: u32
}

struct FontMapPosition
{
    pageStart: u32
    character: rune
    glyph:     u32 = NoGlyph     // Glyph the detail panel explained, if any.
}

#[Swag.ReflectPublic]
struct Panel
{
    using wnd: Wnd

    using steps: Viewer.PageSteps

    late
    {
        commands:   *Wnd
        sampleEdit: *EditBox
        pageLabel:  *IconButton
        faceButton: *PushButton
        document:   *DocumentView
    }

    details:           String
    fileName:          String
    facts:             FaceFacts
    faceCount:         u32
    collectionCount:   u32
    faceIndex:         u32
    faceNames:         Array!{String}
    faceIndices:       Array!{u32}
    cacheKey:          String
    selectionIdentity: String
    sampleDefault:     String
    load:              Viewer.BackgroundLoad!{ViewerContent}
    services:          Viewer.HostServices
    failure:           Viewer.FailureDiagnostic
    history:           Viewer.History!{FontMapPosition}
    detail:            DetailSubject     // What the detail panel explains.
    detailsCard:       maybe *FloatingPanel
    detailsView:       maybe *DetailsView
    notice:            maybe *Toast
}

private impl Panel
{
    mtd handlePageKey(key: *KeyEvent)->bool
    {
        let direction = Viewer.pageKeyDirection(key)
        if not direction or .load.isPending() or .document == null
        {
            return false
        }

        .steps.turn(direction)
        return true
    }

    mtd handleHistoryKey(key: *KeyEvent)->bool
    {
        // Without a place of its own left, the key returns to the document a link came from.
        let direction = Viewer.historyKeyDirection(key)
        if not direction or not .history.canGo(direction)
        {
            return false
        }

        .sendCommandEvent(direction < 0 ? "scope.font.back" : "scope.font.forward")
        return true
    }

    internal mtd currentMapPosition()->FontMapPosition
    {
        let character = .document.shown >= .document.pageStart and .document.shown <= .document.pageEnd ? .document.shown : cast(rune, 0)
        return {.document.pageStart, character, .detail.kind == .Glyph ? .detail.glyph : NoGlyph}
    }

    mtd targetPageStart(start: u32)->u32
    {
        if .document.pageStarts.isEmpty()
        {
            return 0
        }

        var target = .document.pageStarts[0]
        for page in .document.pageStarts where page <= start
        {
            target = page
        }

        return target
    }

    internal mtd jumpToCharacter(character: rune)
        where ends .history.backVisits
    {
        let target  = .targetPageStart(cast(u32, character))
        let current = .currentMapPosition()
        if current.pageStart != target or current.character != character
        {
            .history.visit(current)
        }

        .document.showCharacter(character)
        .refreshPageCommands()
    }

    internal mtd jumpToBlock(start: u32)
        where ends .history.backVisits
        where ends any DocumentView.cells
    {
        let target  = .targetPageStart(start)
        let current = .currentMapPosition()
        if current.pageStart != target
        {
            .history.visit(current)
        }

        .document.goToCharacterPage(start)
        .refreshPageCommands()
    }

    mtd restoreMapPosition(position: FontMapPosition)
    {
        .document.goToCharacterPage(position.pageStart)
        if position.character
        {
            .document.showCharacter(position.character)
        }
        else if .document.shown
        {
            .document.shown = 0
            .document.sigMarked.call(.document)
            .document.revealCharacterMap()
        }

        .restoreGlyph(position.glyph)
        .refreshPageCommands()
    }

    internal mtd goBack()
    {
        if .history.canGoBack()
        {
            .restoreMapPosition(.history.back(.currentMapPosition()))
        }
    }

    internal mtd goForward()
    {
        if .history.canGoForward()
        {
            .restoreMapPosition(.history.forward(.currentMapPosition()))
        }
    }

    internal mtd refreshPageCommands()
    {
        .pageLabel.enable(not .document.pageStarts.isEmpty())
        .previousButton.enable(.document.pageIndex > 0)
        .nextButton.enable(.document.hasNext)
        if .steps.showSteps(.document.pageStarts.count > 1)
        {
            .commands.preferredSize.x = CommandWidth - (.pageLabel.isLocallyVisible() ? 0 : Viewer.pageControlWidth(.themeMetrics()))
            .fitCommandBar()
            .services.chromeChanged(me)
        }

        .steps.setPageRange(.document.pageIndex, .document.pageStarts.count)
        .pageLabel.toolTip = Format.toString("% · U+%{X04}–U+%{X04}", appStrings().ui_GoToPage, .document.pageStart, .document.pageEnd)
    }

    mtd updateSample()
    {
        let replaceSample = .sampleEdit.text() == .sampleDefault.toString()
        .sampleDefault = .document != null ? .document.defaultSample(texts().ui_DefaultSample) : String.from(texts().ui_DefaultSample)
        let size = .themeMetrics().defaultFontSize
        let font = .document != null and .sampleDefault != texts().ui_DefaultSample ?
                   .app().renderer.fontCache().createFont(.document.typeFace, size) : .theme().createDefaultFont(size)
        .sampleEdit.style.setFont(font, .Regular)
        if replaceSample
        {
            .sampleEdit.setText(.sampleDefault)
        }
    }

    mtd retranslate()
    {
        .updateSample()
        .sampleEdit.setPlaceholder(texts().ui_SamplePlaceholder)
        .faceButton.setText(.faceNames.isEmpty() ? texts().ui_Faces : .faceNames[.faceIndex])
        .faceButton.toolTip     = texts().ui_ChooseFace
        .previousButton.toolTip = appStrings().ui_PreviousPage
        .nextButton.toolTip     = appStrings().ui_NextPage
        if .document != null
        {
            .refreshDetails()
            .refreshPageCommands()
            .retranslateDetails()
            .document.invalidate()
        }
    }

    mtd refreshDetails()
    {
        .details.clear()
        let unreadable = .collectionCount - .faceCount
        if unreadable
        {
            .details = Format.toString(texts().ui_UnreadableFaces, unreadable, .collectionCount)
        }
        else if .collectionCount > 1
        {
            .details = Format.toString(texts().ui_CollectionFaces, .collectionCount)
        }

        .services.showDetails(me, .details)
    }

    mtd showFaceMenu()
    {
        if .faceCount < 2
        {
            return
        }

        let icon         = .theme().icon(.GoTo, themeRowIconSize(.themeMetrics()))
        let panel        = me
        let names        = panel.faceNames
        let selectedFace = panel.faceIndex
        with let menu    = MenuCtrl.createPopup(me, owner: me)
        {
            for name, index in names
            {
                let label  = index == selectedFace ? Format.toString("✓ %", deref name) : deref name
                let option = Format.toString("face: %", index + 1)
                .addItem(label, "scope.font.chooseFace", icon).setArguments([option.toString()])
            }
        }

        discard menu.doModal(.faceButton.surfaceRect().center(), autoDestroy: true)
    }

    mtd chooseFace(arguments: [..] const string)
    {
        if not arguments.count
        {
            .showFaceMenu()
            return
        }

        var options: FaceOptions
        discard catch Commands.parse(ref options, arguments)
        {
            return
        }
        if not options.face or options.face > .faceCount
        {
            return
        }

        var error: Swag.Error
        catch .selectFace(options.face - 1) into error
        if error.value() != null
        {
            .services.failed(me, Viewer.failureText(error.value()))
        }
    }

    // Loads a collection member before replacing the displayed face, preserving the old specimen
    // if either the outline parser or Pixel's shared face cache rejects the requested index.
    internal mtd selectFace(index: u32) fail
    {
        if index >= .faceCount
        {
            fail Errors.InvalidFormatError{texts().ui_InvalidFace}
        }

        if index == .faceIndex
        {
            return
        }

        let memberIndex = .faceIndices[index]
        var face        = try .document.fontSource.loadFace(memberIndex)
        var ownsFace    = true
        defer if ownsFace
        {
            face.destroy()
        }

        let typeFace = try TypeFace.createFromSource(.cacheKey, ref .document.fontSource, memberIndex)

        var facts: FaceFacts
        facts.coverage = countBlockCoverage(face)
        facts.identity = catch .document.fontSource.identityAt(memberIndex) orelse {}
        facts.uses     = buildGlyphUses(face)

        catch
        {
            let metadata = try .document.fontSource.metadataAt(memberIndex)
            facts.weight      = metadata.weight
            facts.embedding   = metadata.embedding
            facts.hasMetadata = true
        }

        .document.replaceFace(face, typeFace)
        facts.unicode = Coverage.measure(face, .document.glyphCharacters.toSlice())
        .document.prepareSpecimen()
        .updateSample()
        ownsFace   = false
        .faceIndex = index
        .facts     = #move facts
        .faceButton.setText(.faceNames[index])
        .followFace()
        try saveFaceSelection(.fileName, .selectionIdentity, memberIndex)
        .refreshPageCommands()
        .services.showDetails(me, .details)
        .services.informationChanged(me)
    }

    internal func fontTableTag(tag: u32)->String
    {
        var text: #returntype
        for shift in [24_u32, 16, 8, 0]
        {
            let byte = (tag >> shift) & 0xFF
            if byte < 0x20 or byte > 0x7E
            {
                return Format.toString("0x%{X08}", tag)
            }

            text.append(cast(rune, byte))
        }

        return text
    }

    mtd showFontTables()
    {
        let document = .document
        let records  = catch document.fontSource.sfntTableDirectory(.faceIndices[.faceIndex]) orelse {}
        let strings  = texts()
        if records.isEmpty()
        {
            MessageDlg.ok(unwrap .surface, strings.ui_NoFontTables, {title: strings.ui_FontTables})
            return
        }

        const VisibleLimit = 128_u64
        var message: String
        for table, index in records where index < VisibleLimit
        {
            message += Format.toString(strings.ui_FontTableRecord, fontTableTag(table.tag), table.offset, table.length, table.checksum)
            message += "\n"
        }

        if records.count > VisibleLimit
        {
            message += Format.toString(strings.ui_FontTablesLimited, VisibleLimit, records.count)
        }

        const CopyTablesAction = "scope.font.tables.copy"
        let face   = unwrap document.face
        let title  = Format.toString("% · %", strings.ui_FontTables, face.familyName)
        let dialog = MessageDlg.create(unwrap .surface, message, {title: title})
        dialog.addButton(strings.ui_CopyFontTables, CopyTablesAction)
        dialog.surface!.cancelButton = dialog.addButton(Gui.strings().dlg_Close, Dialog.BtnOk, true)
        if dialog.doModal() == CopyTablesAction
        {
            var report = String.from(strings.ui_FontTableHeaders)
            for table in records
            {
                report += Format.toString("\n%\t%\t%\t0x%{X08}", fontTableTag(table.tag), table.offset, table.length, table.checksum)
            }

            Clipboard.setString(report)
        }
    }

    // Gives the lens the sample, the pages of the glyph grid and the blocks it can jump to.
    internal mtd describeLens(entries: *Viewer.LensEntries)
        where entries.invoke keeps me
        where entries.positionInvoke keeps me
    {
        entries.addPositionCommand("scope.font.showCharacter",
                                   texts().ui_CharacterRange,
                                   .GoTo,
                                   func|view = me|(position)
                                   {
                                       let character = queriedCharacter(position)
                                       if character and
                                          not view.load.isPending() and
                                          view.document != null and
                                          view.document.face and
                                          view.document.face.hasChar(character)
                                       {
                                           view.jumpToCharacter(character)
                                       }
                                   },
                                   list: false)

        let strings = texts()
        entries.addArgumentCommand("scope.font.chooseFace", strings.ui_ChooseFace, .GoTo, func|view = me|(args) { view.chooseFace(args) }, disabled: .faceCount < 2, argumentHelp: "Use face: with the one-based number of the face. Without it the list of faces opens.", argumentType: FaceOptions)
        if entries.query.count and .faceCount > 1
        {
            for name, index in .faceNames
            {
                let option = Format.toString("face: %", index + 1)
                entries.addInvocation("scope.font.chooseFace", [option.toString()], deref name, .GoTo, checked: .faceIndex == index)
            }
        }

        .describeDetailLens(entries)
        .steps.addPageJump(entries)
        entries.add(strings.ui_FontTables, .File, func|view = me|() { view.showFontTables() }, disabled: .document == null, bindId: "scope.font.tables")
        entries.add(strings.ui_CharacterRange, .GoTo, func|view = me|() { view.showRangeMenu() }, disabled: .document == null, bindId: "scope.font.range")
        entries.add(strings.ui_EditSample,
                    .Edit,
                    func|view = me|()
                    {
                        view.sampleEdit.setFocus()
                        view.sampleEdit.selectAll()
                    },
                    bindId: "scope.font.editSample")
        .steps.addPageTurn(entries, -1, strings.ui_PreviousPage, {.Control, .PageUp})
        .steps.addPageTurn(entries, 1, strings.ui_NextPage, {.Control, .PageDown})
        entries.add(strings.ui_Back, .ChevronLeft, func|view = me|() { view.goBack() }, disabled: not .history.canGoBack(), defaultKey: {modifiers: .Alt, key: .Left}, bindId: "scope.font.back", listed: false)
        entries.add(strings.ui_Forward, .ChevronRight, func|view = me|() { view.goForward() }, disabled: not .history.canGoForward(), defaultKey: {modifiers: .Alt, key: .Right}, bindId: "scope.font.forward", listed: false)

        // The character marked in the map, to paste elsewhere.
        if .document != null and .document.shown
        {
            var text: String
            text.append(.document.shown)
            entries.add(Format.toString(strings.ui_CopyCharacter, text),
                        .Copy,
                        func|view = me|() { discard view.document.copyMarkedCharacter() },
                        bindId: "scope.font.copyCharacter")
        }

        // A typed character, or its code point after `U+`, is a cell of the map to go to.
        let character = queriedCharacter(entries.query)
        if character and not .load.isPending() and .document != null
        {
            let code   = Format.toString("U+%{X04} %", cast(u32, character), character)
            let mapped = .document.face and .document.face.hasChar(character)
            let entry  = entries.addOptionInvocation("scope.font.showCharacter",
                                                     "position",
                                                     Format.toString("U+%{X04}", cast(u32, character)),
                                                     Format.toString(strings.ui_ShowCharacter, code),
                                                     .GoTo,
                                                     disabled: not mapped)
            if entry and not mapped
            {
                entry.detail = strings.ui_NotInFont
            }
        }

        // A `#` query addresses a glyph ID directly. Many-to-one cmap aliases resolve to the
        // first Unicode scalar in the existing ordered character map; unmapped glyphs are named.
        let glyphIndex = queriedGlyphIndex(entries.query)
        if glyphIndex != Swag.U32.Max and not .load.isPending() and .document != null
        {
            let inFont    = glyphIndex < .document.glyphCharacters.count
            let mapped    = inFont and .document.glyphCharacters[glyphIndex] != 0
            let title     = Format.toString(strings.ui_ShowGlyph, Format.toString("#%", glyphIndex))
            let character = mapped ? .document.glyphCharacters[glyphIndex] : cast(rune, 0)
            let entry     = entries.addOptionInvocation("scope.font.showCharacter",
                                                        "position",
                                                        Format.toString("U+%{X04}", cast(u32, character)),
                                                        title,
                                                        .GoTo,
                                                        disabled: not mapped)
            if entry and not mapped
            {
                entry.detail = inFont ? strings.ui_GlyphNoCharacter : strings.ui_GlyphIdAbsent
            }
        }

        // Glyph names are sorted once on the loading worker; exact lookup is binary and never
        // scans or reparses the face on the GUI thread.
        if entries.query.count >= 2 and not .load.isPending() and .document != null
        {
            let query = Latin1.trim(entries.query)
            var first = 0_u64
            var last  = .document.glyphNames.count
            while first < last
            {
                let middle = first + (last - first) / 2
                if Text.compareNames(.document.glyphNames[middle].name, query) < 0

                {
                    first = middle + 1
                }
                else
                {
                    last = middle
                }
            }

            if first < .document.glyphNames.count and
               Text.compareNames(.document.glyphNames[first].name, query) == 0
            {
                let name       = .document.glyphNames[first].name
                let glyphIndex = .document.glyphNames[first].id
                let mapped     = glyphIndex < .document.glyphCharacters.count and .document.glyphCharacters[glyphIndex] != 0
                let character  = mapped ? .document.glyphCharacters[glyphIndex] : cast(rune, 0)
                let title      = Format.toString(strings.ui_ShowGlyphName, name, glyphIndex)
                let entry      = entries.addOptionInvocation("scope.font.showCharacter",
                                                             "position",
                                                             Format.toString("U+%{X04}", cast(u32, character)),
                                                             title,
                                                             .GoTo,
                                                             disabled: not mapped)
                if entry and not mapped
                {
                    entry.detail = strings.ui_GlyphNoCharacter
                }
            }
        }

        // A block the face maps nothing of cannot be shown, so it is offered disabled.
        let names = blockNames()
        for range, index in BlockFirst
        {
            entries.add(names[index],
                        .GoTo,
                        func|view = me, range|()
                        {
                            view.jumpToBlock(range)
                        },
                        disabled: .facts.coverage[index] == 0,
                        bindId: Format.toString("scope.font.block.%", range))
        }
    }

    // Offers the Unicode blocks the glyph grid can jump to, and shows the first page of the one
    // chosen.
    internal mtd showRangeMenu()
        where ends any SurfaceWnd.children
        where ends any Wnd
    {
        let icon      = .theme().icon(.GoTo, themeRowIconSize(.themeMetrics()))
        with let menu = MenuCtrl.createPopup(me, owner: me)
        {
            let names = blockNames()
            for range, index in BlockFirst
            {
                .addItem(names[index], Format.toString("scope.font.block.%", range), icon, disabled: me.facts.coverage[index] == 0)
            }
        }

        discard menu.doModal(.pageLabel, autoDestroy: true)
    }
}

private impl IWnd for Panel
{
    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = Utf8.startsWith(evt.id, "scope.font.") and
                       Viewer.executeCommand(func|view = me|(entries) { view.describeLens(entries) }, .theme(), evt)
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        evt.accepted = .handleHistoryKey(evt) or .handlePageKey(evt) or .handleDetailKey(evt)
    }

    mtd impl onResizeEvent(_: *ResizeEvent) => .layoutDetails()

    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if not .load.claim(evt)
        {
            evt.accepted = false
            return
        }

        var content: ViewerContent
        .failure = .load.finishDiagnostic(ref content)
        if .failure.kind != .None
        {
            .services.failed(me, ref .failure)
            return
        }

        .publishFont(ref content)
        .services.loadingChanged(me)
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged
        {
            .retranslate()
        }
        else
        {
            evt.accepted = false
        }
    }
}

impl Panel
{
    mtd retire()->bool
    {
        return .load.retire()
    }

    mtd publishFont(content: *ViewerContent)
    {
        .document = createFontDocument(me, content, .sampleEdit)
        .updateSample()
        .document.sigMarked += func|view = me|(_)
        {
            view.followMarkedCharacter()
            view.services.informationChanged(view)
        }

        .collectionCount   = content.collectionCount
        .facts             = #move content.facts
        .faceCount         = content.faceCount
        .faceNames         = #move content.faceNames
        .faceIndices       = #move content.faceIndices
        .cacheKey          = #move content.cacheKey
        .selectionIdentity = #move content.selectionIdentity
        .faceIndex         = content.selectedFaceIndex
        .faceButton.enable(.faceCount > 1)
        .faceButton.show(.faceCount > 1)
        .faceButton.setText(.faceNames[.faceIndex])
        .refreshPageCommands()
        .applyLayout()

        .refreshDetails()
    }

    // Creates the specimen view of `fileName`, with its sample field and character-page controls
    // in `commands`, and starts loading the font in the background.
    func create(contentParent, commands: *Wnd, fileName: string, services: Viewer.HostServices)->*Panel
        where result from nothing
        where ends contentParent.children
    {
        with let result = Wnd.create!{Panel}(contentParent, "scope.font")
        {
            .backgroundStyle = .View
            .fileName        = fileName
            .services        = services
            .commands        = commands
            .sampleDefault   = texts().ui_DefaultSample
        }

        result.createCommandBar()
        result.hookOnChildEvent = func|view = result|(_, evt)->bool
        {
            if evt is KeyEvent as key
            {
                return view.handlePageKey(key)
            }

            return false
        }

        result.applyLayout()
        result.load.start(fileName, func(path: string)->ViewerContent fail => try loadViewerContent(path), result)
        return result
    }

    // Share a small row with the editable sample, including when a collection
    // needs a face selector. Restore the full controls when the pane grows.
    private mtd fitCommandBar()
    {
        let compact = .commands.position.width < 400
        let faces   = .faceButton.isLocallyVisible()
        let pages   = .pageLabel.isLocallyVisible()
        .faceButton.resize(compact ? 64 : 128, .faceButton.position.height, computeLayout: false)
        .pageLabel.resize(compact ? 56 : Viewer.PageReadoutWidth, .pageLabel.position.height, computeLayout: false)
        .sampleEdit.margin.x = faces or pages ? (compact ? 6 : 16) : 0
    }

    // Creates the sample field and the character-page controls in the command group.
    private mtd createCommandBar()
    {
        with .faceButton = PushButton.create(.commands, texts().ui_Faces, {0, 0, 128, 36})
        {
            .dockStyle = .Left
            .toolTip   = texts().ui_ChooseFace
            .enable(false)
            .hide()
            .sigPressed += func|view = me|(_)
            {
                view.sendCommandEvent("scope.font.chooseFace")
            }
        }

        let turn = func|view = me|(dir: s32)
        {
            if dir < 0
            {
                view.document.previousPage()
            }
            else
            {
                view.document.nextPage()
            }

            view.refreshPageCommands()
        }

        .steps.bindCommands(me, "scope.font.previousPage", "scope.font.nextPage", "scope.font.goToPage")
        .pageLabel = .steps.create(.commands, "scope.font.page", .Page, turn, func|view = me|(index) { view.jumpToBlock(view.document.pageStarts[index]) })
        .previousButton.enable(false)
        .nextButton.enable(false)
        .pageLabel.enable(false)

        with .sampleEdit = EditBox.create(.commands, .sampleDefault, {0, 0, 260, 36}, flags: .ClearButton | .ReleaseFocusOnEnterOrEscape)
        {
            .dockStyle = .Center
            .setMaximumLength(128)
            .setPlaceholder(texts().ui_SamplePlaceholder)
            .sigTextChanged += func|view = me|(_)
            {
                if view.document != null
                {
                    view.document.invalidate()
                }
            }
        }

        .commands.hookOnEvent = func|view = me|(_, evt)->bool
        {
            if evt is ResizeEvent
            {
                view.fitCommandBar()
            }

            return false
        }
    }
}

impl Panel
{
    // Describes the face in the information sheet, titled by its family with the file name
    // leading its identity: how many glyphs it draws, then its style and its design grid.
    mtd describeInformation(sheet: *InfoSheet)
        where ends sheet
    {
        if .document == null
        {
            return
        }

        let face = .document.face
        if not face or face.familyName.isEmpty()
        {
            return
        }

        sheet.setIdentity(Format.toString("% · %", sheet.title, sheet.identity))
        sheet.setTitle(face.familyName)
        var data: MediaInfoData
        data.addFigure(.Custom, glyphCountText(face.glyphCount))
        data.add(.Font, group: true)
        data.add(.Style, face.styleName.isEmpty() ? texts().ui_Regular : face.styleName.toString())
        data.add(.UnitsPerEm, Format.toString("%", face.unitsPerEm))

        // What the face says of itself, set literally: the names and the notice are its own text.
        if not face.version.isEmpty()
        {
            data.add(.Version, face.version.toString())
        }

        if not face.designer.isEmpty()
        {
            data.add(.Designer, face.designer.toString())
        }

        if not face.copyright.isEmpty()
        {
            data.add(.Copyright, face.copyright.toString())
        }

        // The weight class and the embedding permissions the OS/2 table declares.
        if .facts.hasMetadata
        {
            data.add(.Weight, weightText(.facts.weight))
            data.add(.Embedding, embeddingText(.facts.embedding))
        }

        data.describe(sheet)
        data.rows.clear()

        let identity = ref .facts.identity
        let strings  = texts()
        let readings: [8] struct {label, value: string} = [
            {strings.ui_FullName,         identity.fullName.toString()},
            {strings.ui_PostScriptName,   identity.postScriptName.toString()},
            {strings.ui_UniqueIdentifier, identity.uniqueIdentifier.toString()},
            {strings.ui_Manufacturer,     identity.manufacturer.toString()},
            {strings.ui_VendorId,         identity.vendorId.toString()},
            {strings.ui_Description,      identity.description.toString()},
            {strings.ui_License,          identity.license.toString()},
            {strings.ui_LicenseUrl,       identity.licenseUrl.toString()}]
        for reading in readings where reading.value.count
        {
            sheet.addSection(reading.label)
            sheet.addText(reading.value)
        }

        // How much of each block the character map jumps to the face maps.
        data.add(.Coverage, group: true)
        let names = blockNames()
        for count, index in .facts.coverage
        {
            data.addText(names[index], count ? characterCountText(count) : String.from(texts().ui_NotCovered))
        }

        // The character marked in the map: its code point and the glyph the face draws it with.
        let shown = .document.shown
        if shown
        {
            var text: String
            text.append(shown)
            data.add(.Character, group: true)
            data.addText("Unicode", Format.toString("U+%{X04} · %", cast(u32, shown), text))
            data.add(.GlyphIndex, Format.toString("%", face.glyphIndex(shown)))
        }

        data.describe(sheet)
    }
}

// Names a weight class by its number and the name of the nearest hundred: `400 · Regular`.
func weightText(weight: u16)->String
{
    let t     = texts()
    let names = [t.ui_WeightThin, t.ui_WeightExtraLight, t.ui_WeightLight, t.ui_Regular, t.ui_WeightMedium,
                 t.ui_WeightSemiBold, t.ui_WeightBold, t.ui_WeightExtraBold, t.ui_WeightBlack]
    let index = Math.clamp(cast(s32, Math.round(cast(f32, weight) / 100)) - 1, 0, 8)
    return Format.toString("% · %", weight, names[index])
}

// Names the embedding permissions of an OS/2 `fsType`: the least restrictive usage its bits set,
// as the specification reads several, then the restrictions that come with it.
func embeddingText(fsType: u16)->String
{
    let t = texts()
    var result: String
    if fsType & 0x8
    {
        result = String.from(t.ui_EmbedEditable)
    }
    else if fsType & 0x4
    {
        result = String.from(t.ui_EmbedPreview)
    }
    else if fsType & 0x2
    {
        result = String.from(t.ui_EmbedRestricted)
    }
    else
    {
        result = String.from(t.ui_EmbedInstallable)
    }

    if fsType & 0x100
    {
        result += Format.toString(" · %", t.ui_EmbedNoSubset)
    }

    if fsType & 0x200
    {
        result += Format.toString(" · %", t.ui_EmbedBitmap)
    }

    return result
}

// Creates the integrated TrueType specimen and character-map view.
func createFontDocument(parent: *Wnd, content: *ViewerContent, sampleEdit: maybe *EditBox = null)->*DocumentView
    where result from nothing
{
    let document = DocumentView.create(parent, unwrap content.face, unwrap content.typeFace, #move content.source, sampleEdit)
    content.face             = null
    document.pageStarts      = #move content.pageStarts
    document.glyphCharacters = #move content.glyphCharacters
    document.glyphNames      = #move content.glyphNames
    document.prepareSpecimen()
    return document
}

func createViewer(host: Viewer.Host)
{
    let services = host.services()
    let view     = Panel.create(host.contentParent(), host.createCommandGroup(CommandWidth), host.fileName(), services)
    host.attachView(view)
    host.setLensSource(func|view|(entries) { view.describeLens(entries) })
    host.setInformation(func|view|(sheet) { view.describeInformation(sheet) })

    host.setLifecycle(Viewer.loadLifecycle(view))
}
