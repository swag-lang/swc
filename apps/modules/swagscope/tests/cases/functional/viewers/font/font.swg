#global private

using Core, Pixel, Gui, TrueType, Viewers

internal func fontFixturePath()->String     => scopeTestFixturePath("ttf/arabic.ttf")
internal func openTypeFixturePath()->String => scopeTestFixturePath("otf/cjk.otf")

func containsCharacter(characters: [..] const rune, expected: rune)->bool
{
    for character in characters where character == expected
    {
        return true
    }

    return false
}

// A TTC exposes its named faces; switching replaces the owned outline and renderer face together.
#test
{
    let previousStore = String.from(Typeface.g_FaceSelectionStoreOverride)
    let storePath     = Gui.Testing.tempFilePath("scope-font-face-state-", ".json")
    Typeface.g_FaceSelectionStoreOverride = storePath
    defer
    {
        discard catch File.delete(storePath)
        Typeface.g_FaceSelectionStoreOverride = previousStore
    }

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("ttc/arabic.ttc"), false)
    let view   = assume cast(*Typeface.Panel, window.instances[window.activeChoiceIndex].view)
    completeViewerBackgroundLoad(ref host, ref view.load)

    Swag.require(view.faceCount == 2 and view.faceButton.isVisible() and view.faceButton.isEnabled())
    Swag.require(Utf8.contains(view.faceNames[0], "Regular") and Utf8.contains(view.faceNames[1], "Bold"))
    let regular = unwrap view.document.face
    Swag.require(not view.document.typeFace.isBold() and view.document.hasCharacter('ع'))
    var choseFace: bool
    host.app.sigFrame += func|host = ref host, view, ref choseFace|(_)
    {
        if let sheet = host.capturedOptionSheet() where not choseFace
        {
            choseFace = true
            Swag.require(sheet.page.rows.count == 2 and sheet.page.rows[0].checked and not sheet.page.rows[1].checked)
            Swag.require(sheet.activateRow(view.faceNames[1]))
        }
    }

    host.clickWnd(view.faceButton)
    host.app.sigFrame.clear()
    Swag.require(choseFace)
    let bold = view.document.face
    Swag.require(bold != regular and view.document.typeFace.isBold())
    Swag.require(bold.styleName == "Bold" and view.document.hasCharacter('ع'))
    Swag.require(view.faceButton.text() == view.faceNames[1] and view.faceIndex == 1)
    let sheet = InfoSheet.create(ref host.surfaceWnd)
    view.describeInformation(sheet)
    Swag.require(Utf8.contains(sheet.text(), "PostScript name\nSwagScopeArabicFixture-Bold"))

    // The name index borrows the current member's bytes after the old face is released.
    let glyphIndex = bold.glyphIndex('ع')
    let name       = unwrap bold.glyphName(glyphIndex)
    var found      = false
    for indexed in view.document.glyphNames where indexed.id == glyphIndex
    {
        Swag.require(indexed.name == name and indexed.name.buffer == name.buffer)
        found = true
        break
    }

    Swag.require(found)

    expect view.selectFace(0)
    Swag.require(not view.document.typeFace.isBold() and view.faceIndex == 0)
}

// A damaged middle collection member is skipped; valid faces before and after it remain selectable.
#test
{
    let previousStore = String.from(Typeface.g_FaceSelectionStoreOverride)
    let storePath     = Gui.Testing.tempFilePath("scope-font-partial-face-state-", ".json")
    Typeface.g_FaceSelectionStoreOverride = storePath
    defer
    {
        discard catch File.delete(storePath)
        Typeface.g_FaceSelectionStoreOverride = previousStore
    }

    let path   = scopeTestFixturePath("ttc/arabic-partial.ttc")
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    let view   = assume cast(*Typeface.Panel, window.instances[window.activeChoiceIndex].view)
    completeViewerBackgroundLoad(ref host, ref view.load)

    Swag.require(view.faceCount == 2 and view.faceNames.count == 2 and view.faceIndices.count == 2)
    Swag.require(view.faceIndices[0] == 0 and view.faceIndices[1] == 2)
    Swag.require(Utf8.contains(view.details, "1 of 3 collection faces could not be read"), view.details)
    Swag.require(not view.document.typeFace.isBold())
    expect view.selectFace(1)
    Swag.require(view.document.typeFace.isBold() and view.faceIndex == 1)

    defer expect host.app.setLanguage(ReferenceLanguage)
    expect host.app.setLanguage("fr")
    Swag.require(view.details == "Variantes illisibles : 1 sur 3")
    Swag.require(view.faceIndex == 1)
}

// Face choice persists across reopening only for the same canonical path and exact file content.
#test
{
    let previousStore = String.from(Typeface.g_FaceSelectionStoreOverride)
    let storePath     = Gui.Testing.tempFilePath("scope-font-face-persist-", ".json")
    let copyPath      = Gui.Testing.tempFilePath("scope-font-face-copy-", ".ttc")
    defer
    {
        discard catch File.delete(storePath)
        discard catch File.delete(copyPath)
        Typeface.g_FaceSelectionStoreOverride = previousStore
    }

    Typeface.g_FaceSelectionStoreOverride = storePath
    let sourcePath  = scopeTestFixturePath("ttc/arabic.ttc")
    let sourceBytes = expect File.readAllBytes(sourcePath)
    expect File.writeAllBytes(copyPath, sourceBytes.toSlice())

    var saved: String
    scope
    {
        var host: Testing.HeadlessHost
        let first     = framedViewerWindow(ref host, sourcePath, false)
        let firstView = assume cast(*Typeface.Panel, first.instances[first.activeChoiceIndex].view)
        completeViewerBackgroundLoad(ref host, ref firstView.load)
        expect firstView.selectFace(1)
        Swag.require(firstView.faceIndex == 1 and firstView.document.typeFace.isBold())
        saved = expect File.readAllText(storePath)
    }

    Swag.require(not Utf8.contains(saved, "ttc/arabic.ttc"))

    scope
    {
        var host: Testing.HeadlessHost
        let otherFile = framedViewerWindow(ref host, copyPath, false)
        let otherView = assume cast(*Typeface.Panel, otherFile.instances[otherFile.activeChoiceIndex].view)
        completeViewerBackgroundLoad(ref host, ref otherView.load)
        Swag.require(otherView.faceIndex == 0 and not otherView.document.typeFace.isBold())
    }

    scope
    {
        var host: Testing.HeadlessHost
        let reopened     = framedViewerWindow(ref host, sourcePath, false)
        let reopenedView = assume cast(*Typeface.Panel, reopened.instances[reopened.activeChoiceIndex].view)
        completeViewerBackgroundLoad(ref host, ref reopenedView.load)
        Swag.require(reopenedView.faceIndex == 1 and reopenedView.document.typeFace.isBold())
    }
}

#test
{
    let bytes = expect File.readAllBytes(fontFixturePath())
    let face  = expect Face.load(bytes.toSlice())
    defer face.destroy()

    let page = Typeface.characterPage(face, 0x600, 192)
    Swag.require(page.characters.count == 192)
    Swag.require(containsCharacter(page.characters.toSlice(), 'ع'))
    Swag.require(page.end >= 0x0639 and page.hasNext)
}

// An openly licensed CFF-flavoured OpenType font is identified and rendered by the same viewer.
#test
{
    let path    = openTypeFixturePath()
    let choices = createViewerPluginRegistry().choices(path)
    Swag.require(not choices.isEmpty() and choices[0].key == "font")

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    let view   = assume cast(*Typeface.Panel, window.instances[window.activeChoiceIndex].view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    Swag.require(view.document.hasCharacter('日'), view.details)
    Swag.require(not view.document.specimenMark.isEmpty() and view.document.specimenMark != "Aa")
    Swag.require(view.sampleEdit.text().count != 0 and view.sampleEdit.text() != Typeface.texts().ui_DefaultSample)
}

private struct FontFailureCapture
{
    kind:   Viewer.FailureKind
    detail: String
}

private func captureFontFailureDiagnostic(wnd: *Wnd, diagnostic: *const Viewer.FailureDiagnostic)
{
    let captured = cast(*FontFailureCapture, unwrap wnd.userData)
    captured.kind   = diagnostic.kind
    captured.detail = diagnostic.detail
}

// A damaged CFF table reports a loading error while Binary and Hex remain available.
#test
{
    let path        = scopeTestFixturePath("otf/damaged.otf")
    let choices     = createViewerPluginRegistry().choices(path)
    var foundFont   = false
    var foundBinary = false
    var foundHex    = false
    for ref choice in choices
    {
        foundFont   = foundFont or choice.key == "font"
        foundBinary = foundBinary or choice.key == "binary"
        foundHex    = foundHex or choice.key == "hex"
    }

    Swag.require(foundFont and foundBinary and foundHex)

    var host: Testing.HeadlessHost
    host.setup(640, 360)
    var result = openTestViewer(Typeface.viewerPlugin(),
                                ref host.root,
                                path,
                                commandParent: ref host.root,
                                services: {reportFailureDiagnostic: ref captureFontFailureDiagnostic})
    let view = assume cast(*Typeface.Panel, result.view)
    var failure: FontFailureCapture
    view.userData = ref failure
    completeViewerBackgroundLoad(ref host, ref view.load)
    Swag.require(view.failure.kind == .InvalidContent)
    Swag.require(not view.failure.detail.isEmpty(), view.failure.detail)
    Swag.require(failure.kind == view.failure.kind)
    Swag.require(failure.detail == view.failure.detail and not failure.detail.isEmpty())
}

#test
{
    var host: Testing.HeadlessHost
    host.setup(760, 520)
    defer discard catch host.app.setLanguage(ReferenceLanguage)

    let fixture = fontFixturePath()
    var result  = openTestViewer(Typeface.viewerPlugin(), ref host.root, fixture, commandParent: ref host.root)
    Swag.require(result.view != null and result.commands != null)

    let view = assume cast(*Typeface.Panel, result.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    Swag.require(view.pageLabel.arrowPosition == .None)
    Swag.require(view.document.face!.familyName == "Swag Scope Arabic Fixture" and view.details.isEmpty())
    Swag.require(view.document.hasCharacter('ع'))
    let firstStart = view.document.pageStart
    view.document.nextPage()
    Swag.require(view.document.pageStart > firstStart)
    view.document.previousPage()
    Swag.require(view.document.pageStart == firstStart)
    view.document.goToCharacterPage(0x370)
    Swag.require(view.document.pageStart <= 0x370 and view.document.pageEnd >= 0x370)

    let oldPlaceholder = String.from(view.sampleEdit.name.text)
    expect host.app.setLanguage("fr")
    host.notify(.LanguageChanged)
    Swag.require(view.sampleEdit.name.text == Typeface.texts().ui_SamplePlaceholder and view.sampleEdit.name.text != oldPlaceholder)
    Swag.require(Typeface.texts().ui_ShowGlyph == "Afficher le glyphe % dans la table des caractères" and
                 Typeface.texts().ui_GlyphNoCharacter == "Ce glyphe n'a pas de caractère Unicode associé" and
                 Typeface.texts().ui_GlyphIdAbsent == "L'identifiant est hors de cette police")
    Swag.require(view.previousButton.toolTip == appStrings().ui_PreviousPage)
    Swag.require(view.nextButton.toolTip == appStrings().ui_NextPage)
}

#test
{
    let fileName = Gui.Testing.tempFilePath("scope-font-", ".ttf")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, "not a font")

    var host: Testing.HeadlessHost
    host.setup(640, 360)

    var result = openTestViewer(Typeface.viewerPlugin(), ref host.root, fileName, commandParent: ref host.root)
    Swag.require(result.view != null and result.commands != null)
    let view = assume cast(*Typeface.Panel, result.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    Swag.require(view.failure.kind != .None and not view.failure.detail.isEmpty())

    // A file that is no font has no specimen to redraw when the sample or the language changes.
    view.sampleEdit.setText("Sample")
    host.notify(.LanguageChanged)
}

// A character typed into the lens, or its `U+` code point, is a row that shows its cell marked
// in the character map; one the face does not map is named so and cannot be chosen.
#test
{
    Swag.require(Typeface.queriedCharacter("ع") == 'ع' and Typeface.queriedCharacter(" u+0639 ") == 'ع')
    Swag.require(Typeface.queriedCharacter("U+20AC") == '€' and Typeface.queriedCharacter("U+") == 0)
    Swag.require(Typeface.queriedCharacter("U+D800") == 0 and Typeface.queriedCharacter("U+110000") == 0)
    Swag.require(Typeface.queriedCharacter("ab") == 0 and Typeface.queriedCharacter("") == 0)
    Swag.require(Typeface.queriedGlyphIndex("#123") == 123 and
                 Typeface.queriedGlyphIndex(" #0x7B ") == 123)
    Swag.require(Typeface.queriedGlyphIndex("#") == Swag.U32.Max and
                 Typeface.queriedGlyphIndex("#0xGG") == Swag.U32.Max and
                 Typeface.queriedGlyphIndex("#4294967296") == Swag.U32.Max)

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fontFixturePath(), false)
    let view   = assume cast(*Typeface.Panel, window.instances[window.activeChoiceIndex].view)
    completeViewerBackgroundLoad(ref host, ref view.load)

    func lensRow(host: *Testing.HeadlessHost, window: *ViewerWindow, query: string)->maybe *Lens.Entry
    {
        window.lens.open(query)
        host.finishAnimations()
        for section in window.lens.results.sections
        {
            for ref entry in section!.entries where Utf8.startsWith(entry.title.toSlice(), "Show U+")
            {
                return entry
            }
        }

        Swag.require(false, query)
        return null
    }

    // The open information sheet follows the character the lens marks, as it follows a click.
    window.toggleInformation()
    host.finishAnimations()
    let row = unwrap lensRow(ref host, window, "U+0639")
    Swag.require(row.title == Format.toString(Typeface.texts().ui_ShowCharacter, "U+0639 ع") and not row.disabled)
    let arguments = CommandLine.argumentViews(row.arguments.toSlice())
    window.sendCommandEvent(row.commandId(), arguments.toSlice())
    window.lens.close()
    host.finishAnimations()
    Swag.require(view.document.shown == 'ع' and
                 view.document.pageStart <= 0x639 and
                 view.document.pageEnd >= 0x639)
    Swag.require(view.history.canGoBack() and not view.history.canGoForward())
    view.goBack()
    Swag.require(view.document.shown == 0)
    Swag.require(view.history.canGoForward())
    view.goForward()
    Swag.require(view.document.shown == 'ع')

    // A block-row destination records the same logical page position and can be undone.
    var otherBlockPage = 0_u32
    for pageStart in view.document.pageStarts where pageStart != view.document.pageStart
    {
        otherBlockPage = pageStart
        break
    }

    Swag.require(otherBlockPage != 0)
    view.jumpToBlock(otherBlockPage)
    Swag.require(view.history.canGoBack())
    view.goBack()
    Swag.require(view.document.shown == 'ع' and
                 view.document.pageStart <= 0x639 and
                 view.document.pageEnd >= 0x639)

    let information = window.infoSheet.text()
    Swag.require(Utf8.contains(information, "Unicode\nU+0639 · ع"), information)
    let top = view.document.scroll.scrollPosition().y
    Swag.require(view.document.layout.gridTop < top + view.document.clientRect().height)

    let none = unwrap lensRow(ref host, window, "U+1F600")
    Swag.require(none.disabled and none.detail == Typeface.texts().ui_NotInFont)
    window.lens.close()
    host.finishAnimations()

    // A glyph-ID search resolves through the generated font's cmap and marks that character.
    let face       = unwrap view.document.face
    let glyphIndex = face.glyphIndex('ع')
    Swag.require(glyphIndex < view.document.glyphCharacters.count and view.document.glyphCharacters[glyphIndex] == 'ع')
    let glyphName = unwrap face.glyphName(glyphIndex)
    Swag.require(glyphName == "uni0639")

    // A post-table glyph-name query resolves to the same mapped character without rescanning
    // the cmap when the lens query changes.
    window.lens.open(glyphName)
    host.finishAnimations()
    var namedGlyph: maybe *Lens.Entry
    for section in window.lens.results.sections
    {
        for ref entry in section!.entries where Utf8.contains(entry.title.toSlice(), glyphName)
        {
            namedGlyph = entry
        }
    }

    Swag.require(namedGlyph != null)
    let named = namedGlyph
    Swag.require(named.title == Format.toString(Typeface.texts().ui_ShowGlyphName, glyphName, glyphIndex) and not named.disabled)
    let namedArguments = CommandLine.argumentViews(named.arguments.toSlice())
    window.sendCommandEvent(named.commandId(), namedArguments.toSlice())
    window.lens.close()
    host.finishAnimations()
    Swag.require(view.document.shown == 'ع')

    let glyphQuery = Format.toString("#%", glyphIndex)
    window.lens.open(glyphQuery)
    host.finishAnimations()
    var glyphRow: maybe *Lens.Entry
    for section in window.lens.results.sections
    {
        for ref entry in section!.entries where Utf8.contains(entry.title.toSlice(), glyphQuery.toString())
        {
            glyphRow = entry
        }
    }

    Swag.require(glyphRow != null)
    let found = glyphRow
    Swag.require(found.title == Format.toString(Typeface.texts().ui_ShowGlyph, glyphQuery) and not found.disabled)
    let glyphArguments = CommandLine.argumentViews(found.arguments.toSlice())
    window.sendCommandEvent(found.commandId(), glyphArguments.toSlice())
    window.lens.close()
    host.finishAnimations()
    Swag.require(view.document.shown == 'ع')

    // Glyph zero exists as .notdef but has no Unicode character; an out-of-range ID is distinct.
    window.lens.open("#0")
    host.finishAnimations()
    var missingCharacter: maybe *Lens.Entry
    for section in window.lens.results.sections
    {
        for ref entry in section!.entries where Utf8.contains(entry.title.toSlice(), "#0")
        {
            missingCharacter = entry
        }
    }

    Swag.require(missingCharacter != null)
    Swag.require(missingCharacter.disabled and missingCharacter.detail == Typeface.texts().ui_GlyphNoCharacter)
    window.lens.close()
    host.finishAnimations()

    let absentQuery = Format.toString("#%", face.glyphCount)
    window.lens.open(absentQuery)
    host.finishAnimations()
    var absentGlyph: maybe *Lens.Entry
    for section in window.lens.results.sections
    {
        for ref entry in section!.entries where Utf8.contains(entry.title.toSlice(), absentQuery.toString())
        {
            absentGlyph = entry
        }
    }

    Swag.require(absentGlyph != null)
    Swag.require(absentGlyph.disabled and absentGlyph.detail == Typeface.texts().ui_GlyphIdAbsent)
    window.lens.close()
    host.finishAnimations()
}

// The information sheet uses the selected face's own descriptive, identity and legal text.
#test
{
    var host: Testing.HeadlessHost
    host.setup(760, 520)
    var result = openTestViewer(Typeface.viewerPlugin(), ref host.root, fontFixturePath(), commandParent: ref host.root)
    let view   = assume cast(*Typeface.Panel, result.view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    let face = unwrap view.document.face
    Swag.require(not face.version.isEmpty() and not face.copyright.isEmpty())

    let sheet = InfoSheet.create(ref host.root)
    view.describeInformation(sheet)
    let text = sheet.text()
    Swag.require(Utf8.contains(text, Format.toString("Version\n%", face.version).toString()), text)
    Swag.require(Utf8.contains(text, Format.toString("Copyright\n%", face.copyright).toString()), text)
    if not face.designer.isEmpty()
    {
        Swag.require(Utf8.contains(text, Format.toString("Designer\n%", face.designer).toString()), text)
    }

    Swag.require(Utf8.contains(text, "Full name\nSwag Scope Arabic Fixture Regular"), text)
    Swag.require(Utf8.contains(text, "PostScript name\nSwagScopeArabicFixture-Regular"), text)
    Swag.require(Utf8.contains(text, "Unique identifier\nSwagScopeFixtureArabic-Regular-1"), text)
    Swag.require(Utf8.contains(text, "Manufacturer\nMonotype Imaging Inc."), text)
    Swag.require(Utf8.contains(text, "Vendor ID\nGOOG"), text)
    Swag.require(Utf8.contains(text, "Description\nDesigned by Monotype Design Team"), text)
    Swag.require(Utf8.contains(text, "License\nThis Font Software is licensed under the SIL Open Font License, Version 1.1."), text)
    Swag.require(Utf8.contains(text, "License URL\nhttp://scripts.sil.org/OFL"), text)

    // The sheet counts what the face maps of each block the character map jumps to.
    Swag.require(Utf8.contains(text, "Coverage\nBasic Latin\n14 characters"), text)

    // The OS/2 table gives the weight class and the embedding permissions, named as written.
    Swag.require(Utf8.contains(text, "Weight\n400 · Regular"), text)
    Swag.require(Utf8.contains(text, "Embedding\n"), text)
    Swag.require(Typeface.embeddingText(0) == "installable" and Typeface.embeddingText(0x0104) == "preview and print · no subsetting")
    Swag.require(Typeface.embeddingText(0x000C) == "editable" and Typeface.weightText(680) == "680 · Bold")
}

// A click on a cell of the map marks its character; the information sheet then gives its code
// point and glyph, and the lens copies it.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, fontFixturePath(), false)
    let view   = assume cast(*Typeface.Panel, window.instances[window.activeChoiceIndex].view)
    let doc    = view.document
    doc.showCharacter('ع')
    discard host.render(ref host.surfaceWnd)
    doc.shown = 0

    // The Arabic fixture cell is found back from a point inside it, as a click reads it.
    var index = Swag.U64.Max
    for cell, at in doc.cells where cell.character == 'ع'
    {
        index = at
    }

    Swag.require(index != Swag.U64.Max)
    let pitch = doc.layout.cellHeight + Typeface.CellGap
    let point = Math.Point{doc.layout.gridLeft + cast(f32, index % doc.layout.columns) * (Typeface.CellWidth + Typeface.CellGap) + 10,
                           doc.layout.gridTop + cast(f32, index / doc.layout.columns) * pitch + 10}
    Swag.require(doc.cellAt(point) == index and doc.cellAt({doc.layout.gridLeft - 4, point.y}) == Swag.U64.Max)

    doc.shown = 'ع'
    let sheet = InfoSheet.create(ref host.surfaceWnd)
    view.describeInformation(sheet)
    let text = sheet.text()
    Swag.require(Utf8.contains(text, "Unicode\nU+0639 · ع") and Utf8.contains(text, "Glyph index\n"), text)

    var results = Testing.lensResults("copy")
    var entries = Viewer.LensEntries.create(ref results, "Font", host.theme)
    view.describeLens(ref entries)
    var found = false
    for ref entry in results.sections[0]!.entries where entry.title == Format.toString(Typeface.texts().ui_CopyCharacter, "ع")
    {
        found = true
    }

    Swag.require(found)
}

// A WOFF1 font, by extension or renamed, opens in the font viewer with its glyph coverage.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("woff/arabic.woff"), false)
    let view   = assume cast(*Typeface.Panel, window.instances[window.activeChoiceIndex].view)
    completeViewerBackgroundLoad(ref host, ref view.load)
    Swag.require(view.document.face != null and view.document.hasCharacter('ع'))

    let renamed = Testing.tempFilePath("scope-font-woff-", ".dat")
    defer discard catch File.delete(renamed)
    let bytes = expect File.readAllBytes(scopeTestFixturePath("woff/arabic.woff"))
    expect File.writeAllBytes(renamed, bytes.toSlice())
    let registry = createViewerPluginRegistry()
    var found    = false
    for choice in registry.choices(renamed) where choice.key == "font"
    {
        found = true
    }

    Swag.require(found)
}
